//
//  IGKeyModule.m
//
//  调用顺序严格复刻智云互联 2.0.017 的实测序列（来自 VCKLog 解密）：
//
//    IngeekSecureKeyKit sharedInstance
//    → initSecureKeyWithConfiguration:success:failure:
//    → setVehicleActivationType:2
//    → setRtcCalibrationType:1
//    → setBlePeripheralProperty:{CHR, locationType1, mtu180, nameType1, advType1}
//    → enableProfileSetting:0
//    → setCommandDelegate / setConnectDelegate / setCalibrateDelegate
//    → (首次) enableSecurekey:bleId:ven:success:failure:
//    → updateVehicleProperty: + connectVehicleWithProperty:
//    → sendCommand:success:failure:
//

#import "IGKeyModule.h"
#import "IGKeyConfig.h"
#import "IGKeyRuntime.h"
#import <UIKit/UIKit.h>

NSString *const IGKeyDomain = @"IGKeyDomain";

static NSError *IGMakeError(IGKeyError code, NSString *msg, NSError *underlying) {
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    info[NSLocalizedDescriptionKey] = msg ?: @"";
    if (underlying) info[NSUnderlyingErrorKey] = underlying;
    return [NSError errorWithDomain:IGKeyDomain code:code userInfo:info];
}

@interface IGKeyModule ()
@property (nonatomic, assign) IGKeyState state;
@property (nonatomic, copy, nullable) NSString *userId;
@property (nonatomic, copy, nullable) NSString *mobile;
@property (nonatomic, copy, nullable) NSString *vin;
@property (nonatomic, copy, nullable) NSString *bleId;
@property (nonatomic, strong, nullable) id kit;          // IngeekSecureKeyKit
@property (nonatomic, strong, nullable) id digitalKit;   // IngeekDigitalKeyKit
@property (nonatomic, strong, nullable) id vehicleProp;  // IngeekVehicleProperty
@property (nonatomic, assign) BOOL initializing;
@property (nonatomic, assign) BOOL profileApplied;
@property (nonatomic, copy, nullable) void (^initCompletion)(NSError *_Nullable);
@property (nonatomic, copy, nullable) void (^activateCompletion)(NSError *_Nullable);
@property (nonatomic, copy, nullable) void (^connectCompletion)(NSError *_Nullable);
@property (nonatomic, copy, nullable) void (^commandCompletion)(id _Nullable, NSError *_Nullable);

- (void)setStateInternal:(IGKeyState)state;
- (void)applyRuntimeProfile;
- (id)buildVehicleProperty;
- (void)pollConnectionStatusAttempt:(NSInteger)attempt;
- (void)handleDidBecomeActive;
@end

@implementation IGKeyModule

+ (instancetype)shared {
    static IGKeyModule *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [IGKeyModule new]; });
    return s;
}

+ (BOOL)isAvailable { return IGRtAvailable(); }

- (instancetype)init {
    self = [super init];
    if (self) {
        _state = IGRtAvailable() ? IGKeyStateIdle : IGKeyStateUnavailable;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(handleDidBecomeActive)
                                                     name:UIApplicationDidBecomeActiveNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - 状态

- (void)setState:(IGKeyState)state error:(nullable NSError *)error {
    _state = state;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self.delegate keyModule:self didChangeState:state error:error];
        if (state == IGKeyStateFailed) {
            if (self.initCompletion)     { self.initCompletion(error);     self.initCompletion = nil; }
            if (self.activateCompletion) { self.activateCompletion(error); self.activateCompletion = nil; }
            if (self.connectCompletion)  { self.connectCompletion(error);  self.connectCompletion = nil; }
        }
    });
}

- (void)setStateInternal:(IGKeyState)state { [self setState:state error:nil]; }

#pragma mark - 账号 / 车辆

- (void)bindAccountWithUserId:(NSString *)userId mobile:(NSString *)mobile {
    self.userId = [userId copy];
    self.mobile = [mobile copy];
    // 账号变了要重新初始化
    if (self.kit) [self shutdown];
    if (self.state == IGKeyStateUnavailable) return;
    if (self.state != IGKeyStateInitializing) [self setStateInternal:IGKeyStateIdle];
}

- (void)bindVehicleWithVin:(NSString *)vin bleId:(nullable NSString *)bleId {
    self.vin = [vin copy];
    self.bleId = [bleId copy];
}

#pragma mark - 启动

- (void)shutdown {
    if (self.kit) IGRtCallVoid(self.kit, @"logout", nil);
    self.kit = nil;
    self.digitalKit = nil;
    self.vehicleProp = nil;
    self.initializing = NO;
    self.profileApplied = NO;
    if (self.state != IGKeyStateUnavailable) [self setStateInternal:IGKeyStateIdle];
}

- (void)startWithCompletion:(void (^)(NSError *_Nullable))completion {
    if (!IGRtAvailable()) {
        NSError *e = IGMakeError(IGKeyErrorSDKMissing,
                                 @"IngeekDK.framework / Ares.framework 未加载", nil);
        self.state = IGKeyStateUnavailable;
        if (completion) completion(e);
        return;
    }
    if (self.state == IGKeyStateReady || self.state == IGKeyStateActivated || self.state == IGKeyStateConnected) {
        if (completion) completion(nil);
        return;
    }
    if (!self.userId.length || !self.mobile.length) {
        NSError *e = IGMakeError(IGKeyErrorAccountMissing, @"还没绑定账号（userId/mobile）", nil);
        if (completion) completion(e);
        return;
    }
    if (self.initializing) { self.initCompletion = [completion copy]; return; }

    self.initializing = YES;
    self.initCompletion = [completion copy];
    [self setStateInternal:IGKeyStateInitializing];

    id kit = IGRtShared(@"IngeekSecureKeyKit", @"sharedInstance");
    if (!kit) {
        NSError *e = IGMakeError(IGKeyErrorSDKMissing, @"[IngeekSecureKeyKit sharedInstance] 返回 nil", nil);
        self.initializing = NO;
        [self setState:IGKeyStateFailed error:e];
        return;
    }
    self.kit = kit;
    self.digitalKit = IGRtShared(@"IngeekDigitalKeyKit", @"sharedInstance");

    // 构造 IngeekConfiguration
    id cfg = IGRtNew(@"IngeekConfiguration");
    if (!cfg) {
        NSError *e = IGMakeError(IGKeyErrorSDKMissing, @"IngeekConfiguration 无法实例化", nil);
        self.initializing = NO;
        [self setState:IGKeyStateFailed error:e];
        return;
    }
    IGRtSet(cfg, @"appId", IGAppId);
    IGRtSet(cfg, @"userId", self.userId);
    IGRtSet(cfg, @"mobile", self.mobile);
    IGRtSet(cfg, @"baseUrl", IGBaseUrl);
    IGRtSet(cfg, @"path", IGServicePath);
    IGRtSet(cfg, @"companyId", IGCompanyId);
    // appToken / session / usersig：原 App 没有传，SDK 内部用 appId 换会话，留空即可

    __weak typeof(self) weakSelf = self;
    void (^okBlock)(id) = ^(id result) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self.initializing = NO;
        [self applyRuntimeProfile];
        [self setStateInternal:IGKeyStateReady];
        if (self.initCompletion) { self.initCompletion(nil); self.initCompletion = nil; }
    };
    void (^failBlock)(NSError *) = ^(NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self.initializing = NO;
        NSError *e = error ?: IGMakeError(IGKeyErrorSDKCallback, @"SDK 初始化失败", nil);
        [self setState:IGKeyStateFailed error:e];
    };

    if (!IGRtResponds(kit, @"initSecureKeyWithConfiguration:success:failure:")) {
        NSError *e = IGMakeError(IGKeyErrorAmbiguousSelector, @"找不到 initSecureKeyWithConfiguration", nil);
        self.initializing = NO;
        [self setState:IGKeyStateFailed error:e];
        return;
    }
    IGRtCallVoid(kit, @"initSecureKeyWithConfiguration:success:failure:", @[cfg, okBlock, failBlock]);
}

/// 初始化成功后的固定参数与代理，顺序与日志一致
- (void)applyRuntimeProfile {
    if (self.profileApplied) return;
    self.profileApplied = YES;

    id kit = self.kit;

    IGRtCallVoidInt(kit, @"setVehicleActivationType:", IGActivationType, nil);
    IGRtCallVoidInt(kit, @"setRtcCalibrationType:", IGRtcCalibrationType, nil);

    id peri = IGRtNew(@"IngeekBlePeripheralProperty");
    if (peri) {
        IGRtSet(peri, @"bleNamePrefix", IGBleNamePrefix);
        IGRtSet(peri, @"locationType", @(IGBleLocationType));
        IGRtSet(peri, @"bleMtuSize", @(IGBleMtuSizeIOS));
        IGRtSet(peri, @"bleNameType", @(IGBleNameType));
        IGRtSet(peri, @"bleAdvertisingType", @(IGBleAdvertisingType));
        IGRtCallVoid(kit, @"setBlePeripheralProperty:", @[peri]);
    }

    // 原 App 关闭个性化 Profile（enableProfileSetting:0）
    IGRtCallVoidInt(kit, @"enableProfileSetting:", 0, nil);

    // 回调代理
    IGRtCallVoid(kit, @"setCommandDelegate:", @[self]);
    IGRtCallVoid(kit, @"setConnectDelegate:", @[self]);
    IGRtCallVoid(kit, @"setCalibrateDelegate:", @[self]);

    // 打开 SDK 日志（调试期），正式包可注释
    IGRtCallVoidInt(kit, @"enableLog:", 1, nil);
}

#pragma mark - 车辆属性对象

- (id)buildVehicleProperty {
    if (!self.vin.length) return nil;
    id p = IGRtNew(@"IngeekVehicleProperty");
    if (!p) return nil;
    IGRtSet(p, @"vin", self.vin);
    if (self.bleId.length) IGRtSet(p, @"bleId", self.bleId);
    IGRtSet(p, @"secureKeyPolicy", @(IGSecureKeyPolicy));
    // ven / vehicleModel / peripheralType / certificateInfo / pairType 由 SDK 自行补齐
    return p;
}

#pragma mark - 激活

- (BOOL)hasLocalKey {
    if (!self.kit || !self.vin.length) return NO;
    if (!IGRtResponds(self.kit, @"queryLocalKey:")) {
        NSLog(@"[IGKeyModule] queryLocalKey 不响应");
        return NO;
    }
    id key = nil;
    @try {
        key = IGRtCall(self.kit, @"queryLocalKey:", @[self.vin]);
    } @catch (NSException *e) {
        NSLog(@"[IGKeyModule] queryLocalKey 抛异常：%@ | %@", e.name, e.reason ?: @"");
        return NO;
    }
    NSLog(@"[IGKeyModule] queryLocalKey 返回：%@", [key class]);
    if (!key || key == [NSNull null]) return NO;
    // 有些版本返回数组/字典，空集合也算没有
    if ([key isKindOfClass:[NSArray class]]) return [(NSArray *)key count] > 0;
    if ([key isKindOfClass:[NSDictionary class]]) return [(NSDictionary *)key count] > 0;
    return YES;
}

- (void)activateInCarWithCompletion:(void (^)(NSError *_Nullable))completion {
    if (!self.kit) {
        NSError *e = IGMakeError(IGKeyErrorNotInitialized, @"先调 startWithCompletion", nil);
        if (completion) completion(e);
        return;
    }
    if (!self.vin.length || !self.bleId.length) {
        NSError *e = IGMakeError(IGKeyErrorVehicleMissing, @"缺 vin 或 bleId", nil);
        if (completion) completion(e);
        return;
    }
    if (self.hasLocalKey) {
        [self setStateInternal:IGKeyStateActivated];
        if (completion) completion(nil);
        return;
    }

    self.activateCompletion = [completion copy];
    [self setStateInternal:IGKeyStateActivating];

    __weak typeof(self) weakSelf = self;
    void (^okBlock)(id) = ^(id result) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self setStateInternal:IGKeyStateActivated];
        if (self.activateCompletion) { self.activateCompletion(nil); self.activateCompletion = nil; }
    };
    void (^failBlock)(NSError *) = ^(NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSError *e = error ?: IGMakeError(IGKeyErrorSDKCallback, @"激活失败", nil);
        [self setState:IGKeyStateFailed error:e];
    };

    // enableSecurekey:bleId:ven:success:failure:
    IGRtCallVoid(self.kit, @"enableSecurekey:bleId:ven:success:failure:",
                 @[self.vin, self.bleId, [NSNull null], okBlock, failBlock]);
}

#pragma mark - 连接

- (void)connectWithCompletion:(void (^)(NSError *_Nullable))completion {
    if (!self.kit) {
        NSError *e = IGMakeError(IGKeyErrorNotInitialized, @"先调 startWithCompletion", nil);
        if (completion) completion(e);
        return;
    }
    if (!self.vin.length || !self.bleId.length) {
        NSError *e = IGMakeError(IGKeyErrorVehicleMissing, @"缺 vin 或 bleId", nil);
        if (completion) completion(e);
        return;
    }
    if (!self.hasLocalKey) {
        NSError *e = IGMakeError(IGKeyErrorSDKCallback,
                                 @"本机还没有钥匙，先在车里激活一次（activateInCar）", nil);
        if (completion) completion(e);
        return;
    }

    self.connectCompletion = [completion copy];
    [self setStateInternal:IGKeyStateConnecting];

    id prop = [self buildVehicleProperty];
    if (!prop) {
        NSError *e = IGMakeError(IGKeyErrorAmbiguousSelector, @"IngeekVehicleProperty 构造失败", nil);
        [self setState:IGKeyStateFailed error:e];
        return;
    }
    self.vehicleProp = prop;

    // 日志实测顺序：先 update（IngeekDigitalKeyKit 上的方法），再 connect
    if (self.digitalKit && IGRtResponds(self.digitalKit, @"updateVehicleProperty:")) {
        IGRtCallVoid(self.digitalKit, @"updateVehicleProperty:", @[prop]);
    }
    IGRtCallVoid(self.kit, @"connectVehicleWithProperty:", @[prop]);

    // SDK 连接是异步的，且成功回调在部分版本不触发，这里轮询连接状态兜底
    [self pollConnectionStatusAttempt:0];
}

- (void)pollConnectionStatusAttempt:(NSInteger)attempt {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (self.state != IGKeyStateConnecting) return;   // 已被回调处理

        NSInteger st = [self connectionStatus];
        if (st == 2) {
            [self setStateInternal:IGKeyStateConnected];
            if (self.connectCompletion) { self.connectCompletion(nil); self.connectCompletion = nil; }
            return;
        }
        if (attempt >= 40) {   // 20 秒
            NSError *e = IGMakeError(IGKeyErrorSDKCallback,
                                     @"连接超时：确认车已通电、手机蓝牙开、距离 3 米内，且已完成过激活", nil);
            if (self.connectCompletion) { self.connectCompletion(e); self.connectCompletion = nil; }
            [self setState:IGKeyStateFailed error:e];
            return;
        }
        [self pollConnectionStatusAttempt:attempt + 1];
    });
}

- (void)disconnect {
    if (self.kit) IGRtCallVoid(self.kit, @"disconnectVehicle:", @[self.vin ?: @""]);
    if (self.state == IGKeyStateConnected) [self setStateInternal:IGKeyStateActivated];
}

- (NSInteger)connectionStatus {
    if (!self.kit || !self.vin.length) return 0;
    return (NSInteger)IGRtCallInt(self.kit, @"getVehicleConnectionStatus:", @[self.vin]);
}

#pragma mark - 指令

- (void)sendCommand:(NSInteger)command
                tag:(uint8_t)tag
              value:(nullable NSData *)value
         completion:(void (^)(id _Nullable, NSError *_Nullable))completion {

    if (!self.kit) {
        NSError *e = IGMakeError(IGKeyErrorNotInitialized, @"先调 startWithCompletion", nil);
        if (completion) completion(nil, e);
        return;
    }
    if (self.state != IGKeyStateConnected) {
        NSError *e = IGMakeError(IGKeyErrorNotInitialized, @"未连接车辆，先 connectWithCompletion", nil);
        if (completion) completion(nil, e);
        return;
    }

    id item = IGRtNew(@"IngeekCommandListItem");
    if (!item) {
        NSError *e = IGMakeError(IGKeyErrorSDKMissing, @"IngeekCommandListItem 无法实例化", nil);
        if (completion) completion(nil, e);
        return;
    }
    IGRtSet(item, @"command", @(command));
    IGRtSet(item, @"tag", @(tag));
    if (value) IGRtSet(item, @"value", value);
    IGRtSet(item, @"timeout", @(10));
    IGRtSet(item, @"kpre", @(0));

    self.commandCompletion = [completion copy];

    __weak typeof(self) weakSelf = self;
    void (^okBlock)(id) = ^(id result) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        // 真正的执行结果走 didReceiveCommandResult:，这里只是「已下发」
        if (self.commandCompletion) {
            self.commandCompletion(result, nil);
            self.commandCompletion = nil;
        }
    };
    void (^failBlock)(NSError *) = ^(NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSError *e = error ?: IGMakeError(IGKeyErrorSDKCallback, @"指令下发失败", nil);
        if (self.commandCompletion) {
            self.commandCompletion(nil, e);
            self.commandCompletion = nil;
        }
    };

    IGRtCallVoid(self.kit, @"sendCommand:success:failure:", @[item, okBlock, failBlock]);
}

#pragma mark - 生命周期

- (void)handleDidBecomeActive {
    // 从后台回来时 SDK 的 CoreBluetooth 可能已断开，这里只做状态同步，不自动重连
    if (self.state == IGKeyStateConnected && [self connectionStatus] == 0) {
        [self setStateInternal:IGKeyStateActivated];
    }
}

#pragma mark - SDK 代理回调（方法名即协议，SDK 用 respondsToSelector 判断）

/// selector 是 didReceiveCommandResult:response:error:
- (void)didReceiveCommandResult:(id)ctx response:(id)response error:(id)error {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self.delegate keyModule:self didReceiveCommandResult:response error:error];
    });
}

/// selector 是 didReceiveVehicleStatusData:data:
- (void)didReceiveVehicleStatusData:(id)ctx data:(id)data {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self.delegate keyModule:self didReceiveVehicleStatus:(data ?: [NSData data])];
    });
}

/// 注意：SDK 的 selector 是三段 didReceivePairCode:vin:pairCode:
- (void)didReceivePairCode:(id)ctx vin:(id)vin pairCode:(id)code {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self.delegate keyModule:self didReceivePairCode:(code ? [code description] : @"")
                             vin:(vin ? [vin description] : nil)];
    });
}

/// selector 是 didFinishPairing:（带一个参数）
- (void)didFinishPairing:(id)info {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self setStateInternal:IGKeyStateActivated];
        [self.delegate keyModuleDidFinishPairing:self];
    });
}

/// selector 是 didInitDigitalKey:info:
- (void)didInitDigitalKey:(id)ctx info:(id)info {
    // 首次初始化完成，说明云端的钥匙信息已同步到本机
    if (self.state == IGKeyStateInitializing) {
        [self setStateInternal:IGKeyStateReady];
    }
}

/// selector 是 handleConnectToVehicle:vin:interval:（v36@0:8q16r*24f32）
/// 首参含义未验证，连接结果统一以 getVehicleConnectionStatus 轮询为准，这里不做状态推进
- (void)handleConnectToVehicle:(long long)code vin:(const char *)vin interval:(float)interval {
    if (code == 0 && self.state == IGKeyStateConnected) {
        [self setStateInternal:IGKeyStateActivated];
    }
}

/// selector 是 didReceiveLog:logLevel:，注意 logLevel 编码是 @（NSNumber），不是 q
- (void)didReceiveLog:(id)log logLevel:(id)level {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self.delegate keyModule:self didLog:(log ? [log description] : @"")
                           level:[level respondsToSelector:@selector(integerValue)] ? [level integerValue] : 0];
    });
}

@end
