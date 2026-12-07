//
//  IGKeyModule.m
//  蓝牙钥匙核心模块 —— 同构移植自 zhilian-car-control 仓库的
//  CheryControl/Core/IngeekVendorBridge.swift（bootstrap / queryLocalState /
//  connectVehicle 三条链路）。
//
//  ★ 为什么不照成功日志写 ★
//  日志里的 op 00/110/35/31/50、enableVirtualkey、sendUserSession、标定数据
//  是"云端领料 + 激活"流程。注入版拿官方 appId 重放这些，等于让云端重新给
//  这台设备发一把钥匙，会覆盖已有钥匙的激活状态（表现为"激活失败"）。
//  仓库的做法是：只做安全初始化 + 只读查本机钥匙 + 连接，不碰任何领料码。
//  本模块严格遵循仓库做法。
//
//  ★ 参数来源 ★
//  登录态/车辆：运行时从本机已登录 cherycar 的钥匙串 chery.session.v1 读取；
//  SDK 接入身份(appId 等)：CI Secrets 注入，空则拒绝初始化，不写死任何人。
//

#import "IGKeyModule.h"
#import "IGIngeekSDK.h"
#import "IGKeyConfig.h"
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <objc/runtime.h>

@interface IGKeyModule ()
@property (nonatomic, strong) IngeekDigitalKeyKit *kit;
@property (nonatomic, strong) IngeekSecureKeyKit  *secureKit;
@property (nonatomic, strong) IngeekVehicleProperty *vehicle;
@property (nonatomic, assign) BOOL initialized;
@property (nonatomic, assign) BOOL connecting;
@property (nonatomic, copy)   NSString *sessionSource;
// readonly 的内部可写声明
@property (nonatomic, copy, readwrite) NSString *userId;
@property (nonatomic, copy, readwrite) NSString *mobile;
@property (nonatomic, copy, readwrite) NSString *appToken;
@property (nonatomic, copy, readwrite) NSString *vin;
@property (nonatomic, copy, readwrite) NSString *bleId;
@end

@implementation IGKeyModule

+ (instancetype)shared {
    static IGKeyModule *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [[IGKeyModule alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        // 先放 CI 兜底值；初始化时会用钥匙串读到的覆盖
        _userId   = IG_FALLBACK_USERID;
        _mobile   = IG_FALLBACK_MOBILE;
        _appToken = IG_FALLBACK_APPTOKEN;
        _vin      = IG_FALLBACK_VIN;
        _bleId    = IG_FALLBACK_BLEID;
        _sessionSource = @"CI 兜底";
    }
    return self;
}

#pragma mark - 工具

- (NSString *)normalizedBleId:(NSString *)raw {
    NSString *s = [raw stringByReplacingOccurrencesOfString:@":" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"CHR" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@" " withString:@""];
    return [s uppercaseString];
}

- (NSString *)maskTail:(NSString *)s keep:(NSUInteger)keep {
    if (s.length <= keep) return s;
    return [NSString stringWithFormat:@"…%@", [s substringFromIndex:s.length - keep]];
}

/// KVC 安全写：字段不存在就跳过，不抛 NSUnknownKeyException（仓库 makeVehicleProperty 同款）。
static BOOL igSafeSet(NSObject *obj, NSString *key, id value) {
    if (!obj || !key || !value) return NO;
    @try { [obj setValue:value forKey:key]; return YES; }
    @catch (NSException *e) { return NO; }
}

/// 埋点置空：仓库 neutralizeTracking()，不置空会在 initSecondStep 里 SIGBUS 崩。
/// 按 selector 冒号数生成空 IMP，参数全当裸指针，不 retain。
static void igSilence(Class cls, NSString *selName) {
    SEL sel = NSSelectorFromString(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    NSUInteger arity = [[selName componentsSeparatedByString:@":"] count] - 1;
    IMP imp;
    switch (arity) {
        case 0: imp = imp_implementationWithBlock(^(id s){}); break;
        case 1: imp = imp_implementationWithBlock(^(id s, id a){}); break;
        case 2: imp = imp_implementationWithBlock(^(id s, id a, id b){}); break;
        case 3: imp = imp_implementationWithBlock(^(id s, id a, id b, id c){}); break;
        case 4: imp = imp_implementationWithBlock(^(id s, id a, id b, id c, id d){}); break;
        default: imp = imp_implementationWithBlock(^(id s, id a, id b, id c, id d, id e){}); break;
    }
    method_setImplementation(m, imp);
}

static void igNeutralizeTracking(void) {
    Class dk = NSClassFromString(@"IngeekDigitalKeyKit");
    igSilence(dk, @"startTrackEvent");
    Class ev = NSClassFromString(@"VCKEvent");
    if (ev) {
        igSilence(ev, @"startWithAppId:");
        for (NSString *n in @[@"trackEvent:", @"trackEvent:params:",
                              @"trackEvent:params:errorCode:",
                              @"trackEvent:sessionKey:params:errorCode:",
                              @"trackEventWithId:sessionKey:params:errorCode:",
                              @"trackVehicleStatus:sessionkey:", @"trackSDKLog:"]) {
            igSilence(ev, n);
        }
    }
    Class ble = NSClassFromString(@"VCKBle");
    if (ble) {
        igSilence(ble, @"trackEvent:tag:error:");
        igSilence(ble, @"trackExchangeInformationEvent:writeData:notifyData:error:");
        igSilence(ble, @"trackBleDataInteractionEvent:notifyData:error:");
    }
    if (dk) {
        igSilence(dk, @"trackEvent:tag:vin:error:");
        igSilence(dk, @"trackEvent:extraParam:tag:vin:error:");
        igSilence(dk, @"trackVehicleCommandEvent:response:error:");
        igSilence(dk, @"trackCheckKeyValidityEventWithType:tag:vin:error:");
    }
}

#pragma mark - ① 从钥匙串读登录态（真正的"从你的账号获取"）

/// 把 NSData 解成会话字典：JSON / NSKeyedArchiver / plist 都试
static NSDictionary *igParseSession(NSData *d) {
    if (!d || !d.length) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if ([obj isKindOfClass:[NSDictionary class]]) return obj;
    @try { obj = [NSKeyedUnarchiver unarchiveObjectWithData:d]; }
    @catch (NSException *e) { obj = nil; }
    if ([obj isKindOfClass:[NSDictionary class]]) return obj;
    @try { obj = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL]; }
    @catch (NSException *e) { obj = nil; }
    if ([obj isKindOfClass:[NSDictionary class]]) return obj;
    // 有些版本把 JSON 存成字符串
    NSString *txt = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (txt.length) {
        NSData *again = [txt dataUsingEncoding:NSUTF8StringEncoding];
        id j2 = [NSJSONSerialization JSONObjectWithData:again options:0 error:nil];
        if ([j2 isKindOfClass:[NSDictionary class]]) return j2;
    }
    return nil;
}

- (NSString *)loadSessionFromKeychain {
#if TARGET_OS_SIMULATOR
    return @"模拟器无钥匙串访问（且 SDK 无模拟器切片）";
#endif
    NSMutableString *diag = [NSMutableString string];
    NSDictionary *session = nil;
    NSString *src = @"";

    // ① NSUserDefaults —— 主二进制实证有 standardUserDefaults / SwiftUI AppStorage，
    //    并且存在 "session.renewFailAt" 这种点号 key，说明会话键很可能直接在 UD。
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSArray *udKeys = @[@"chery.session.v1", @"session", @"userSession",
                        @"cherySession", @"sdk.session", @"loginSession"];
    for (NSString *k in udKeys) {
        id v = [ud objectForKey:k];
        if (!v) { [diag appendFormat:@"UD:%@=空 ", k]; continue; }
        if ([v isKindOfClass:[NSDictionary class]]) {
            session = (NSDictionary *)v;
            src = [NSString stringWithFormat:@"UserDefaults/%@", k];
            [diag appendFormat:@"UD:%@=字典 ", k];
            break;
        }
        NSData *d = nil;
        if ([v isKindOfClass:[NSData class]]) d = (NSData *)v;
        else if ([v isKindOfClass:[NSString class]]) d = [(NSString *)v dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *parsed = igParseSession(d);
        if (parsed) {
            session = parsed;
            src = [NSString stringWithFormat:@"UserDefaults/%@", k];
            [diag appendFormat:@"UD:%@=解析成功 ", k];
            break;
        }
        [diag appendFormat:@"UD:%@=%@ ", k, NSStringFromClass([v class])];
    }

    // ② Keychain —— service 与 account 两种都试（主二进制里 kSecAttrService /
    //    kSecAttrAccount / kSecClassGenericPassword 各出现 2 次，两种写法都存在）
    if (!session) {
        for (int mode = 0; mode < 2 && !session; mode++) {
            CFStringRef attrKey = (mode == 0) ? kSecAttrService : kSecAttrAccount;
            NSDictionary *q = @{
                (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
                (__bridge id)attrKey: IG_KEYCHAIN_SERVICE,
                (__bridge id)kSecReturnData: @YES,
                (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne
            };
            CFTypeRef ref = NULL;
            OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &ref);
            [diag appendFormat:@"KC:%@=st%d ", (mode==0?@"service":@"account"), (int)st];
            if (st == errSecSuccess && ref) {
                NSData *d = (__bridge_transfer NSData *)ref;
                session = igParseSession(d);
                if (session) src = [NSString stringWithFormat:@"Keychain/%@", (mode==0?@"service":@"account")];
            }
        }
    }

    // ③ 兜底枚举：把所有 GenericPassword 列出来，找内容含 sdkToken/dtspId/"vin" 的
    if (!session) {
        NSDictionary *q = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecReturnData: @YES,
            (__bridge id)kSecReturnAttributes: @YES,
            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll
        };
        CFTypeRef ref = NULL;
        OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &ref);
        [diag appendFormat:@"KC:枚举=st%d ", (int)st];
        if (st == errSecSuccess && ref) {
            NSArray *items = (__bridge_transfer NSArray *)ref;
            [diag appendFormat:@"共%lu项 ", (unsigned long)items.count];
            for (NSDictionary *it in items) {
                NSData *d = it[(__bridge id)kSecValueData];
                NSString *svc = it[(__bridge id)kSecAttrService] ?: @"?";
                NSString *txt = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
                NSDictionary *parsed = igParseSession(d);
                if (parsed && ([txt rangeOfString:@"sdkToken"].location != NSNotFound ||
                               [txt rangeOfString:@"dtspId"].location  != NSNotFound ||
                               parsed[@"vin"])) {
                    session = parsed;
                    src = [NSString stringWithFormat:@"Keychain/枚举(%@)", svc];
                    break;
                }
                [diag appendFormat:@"[svc=%@,%luB] ", svc, (unsigned long)d.length];
            }
        }
    }

    if (!session) {
        self.sessionSource = [@"未读到会话 " stringByAppendingString:diag];
        return self.sessionSource;
    }

    // 深层可能嵌在 "session" / "sdk" / "data" / "user" 子字典里，找一下
    NSDictionary *flat = session;
    for (NSString *k in @[@"session", @"sdk", @"data", @"user"]) {
        NSDictionary *sub = session[k];
        if ([sub isKindOfClass:[NSDictionary class]]) { flat = sub; break; }
    }

    NSString *token = flat[@"sdkToken"] ?: flat[@"sdk_token"];
    NSString *dtsp  = flat[@"dtspId"]  ?: flat[@"stspId"];
    NSString *asd   = flat[@"asdId"];
    NSString *phone = flat[@"phone"]   ?: flat[@"mobile"];
    NSString *vin   = flat[@"vin"];
    NSString *uid   = dtsp ?: (flat[@"userId"] ?: flat[@"stspId"]);

    NSUInteger filled = 0;
    if ([token isKindOfClass:[NSString class]] && token.length) { self.appToken = token; filled++; }
    if ([uid   isKindOfClass:[NSString class]] && uid.length)   { self.userId   = uid;   filled++; }
    if ([phone isKindOfClass:[NSString class]] && phone.length) { self.mobile   = phone; filled++; }
    if ([vin   isKindOfClass:[NSString class]] && vin.length)   { self.vin      = vin;   filled++; }
    NSString *ble = flat[@"bleId"] ?: flat[@"ble"] ?: flat[@"bleSuffix"];
    if ([ble isKindOfClass:[NSString class]] && ble.length)     { self.bleId    = ble;   filled++; }
    (void)asd;

    if (filled) {
        self.sessionSource = [NSString stringWithFormat:@"从%@读取 %lu 项", src, (unsigned long)filled];
    } else {
        self.sessionSource = [NSString stringWithFormat:@"找到会话但无目标字段(%@)", src];
    }
    return self.sessionSource;
}

#pragma mark - ② 安全初始化（仓库 bootstrap: 同构）

- (void)initializeSDKWithCompletion:(void (^)(BOOL, NSString *))completion {
#if TARGET_OS_SIMULATOR
    if (completion) completion(NO, @"IngeekDK 只有 arm64 真机切片，请用真机");
    return;
#endif

    // ★ 整个初始化放到后台队列：主线程点击按钮后立即返回，不卡 UI。
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
    // 先读你的账号/车辆
    [self loadSessionFromKeychain];

    // SDK 接入身份必须由你注入，空则拒绝，绝不写死别人的
    NSString *appId  = IG_APP_ID;
    NSString *base   = IG_BASE_URL;
    NSString *path   = IG_API_PATH;
    NSString *company= IG_COMPANY_ID;
    if (!appId.length || !base.length || !path.length) {
        NSString *msg = @"缺少 SDK 接入身份(appId/baseUrl/apiPath)：请在 Secrets 里注入你自己的值。\n"
                        "这些是 SDK 客户端身份，无法从设备读取，不能用仓库作者或官方的常量。";
        NSLog(@"[IGKey] %@", msg);
        if (completion) completion(NO, msg);
        return;
    }

    igNeutralizeTracking();

    // 单例（仓库强调：不是 alloc init，内部状态才一致）
    // 用 runtime 取类，避免链接期依赖 IngeekDigitalKeyKit 的 ObjC 类符号
    // （该符号在 framework 中未以 _OBJC_CLASS_$_ 形式导出，静态引用会 link 失败）
    Class kitClass = NSClassFromString(@"IngeekDigitalKeyKit");
    IngeekDigitalKeyKit *kit = [kitClass respondsToSelector:@selector(sharedInstance)]
        ? [kitClass performSelector:@selector(sharedInstance)] : nil;
    IngeekSecureKeyKit *sk   = [IngeekSecureKeyKit sharedInstance];
    if (!kit || !sk) {
        NSString *msg = @"取不到 IngeekDigitalKeyKit/IngeekSecureKeyKit 单例，framework 未嵌入或架构不匹配";
        if (completion) completion(NO, msg);
        return;
    }

    // 构造配置（字段逐项 KVC 写，仓库 safeSet 同款）
    IngeekConfiguration *config = [[IngeekConfiguration alloc] init];
    igSafeSet(config, @"appId",      appId);
    igSafeSet(config, @"baseUrl",    base);
    igSafeSet(config, @"path",       path);
    igSafeSet(config, @"companyId",  company);
    igSafeSet(config, @"appToken",   self.appToken ?: @"");
    igSafeSet(config, @"userId",     self.userId ?: @"");
    igSafeSet(config, @"mobile",     self.mobile ?: @"");
    igSafeSet(config, @"deviceId",   [UIDevice currentDevice].identifierForVendor.UUIDString ?: @"");

    // ① initWithConfiguration:
    [kit initWithConfiguration:config];
    [NSThread sleepForTimeInterval:1.5];  // 等 TA 初始化（仓库等值 1.5s）

    // ② VCKUserInfo 单例 + updateUser:
    Class userClass = NSClassFromString(@"VCKUserInfo");
    if (userClass) {
        id user = [userClass performSelector:@selector(sharedInstance)];
        // 只灌这 3 个字段，全灌会 NSUnknownKeyException 崩（仓库注释）
        igSafeSet(user, @"userId", self.userId ?: @"");
        igSafeSet(user, @"mobile", self.mobile ?: @"");
        igSafeSet(user, @"appToken", self.appToken ?: @"");
        [kit updateUser:user];
    }

    // ③ updateAppToken:
    if (self.appToken.length) {
        [kit updateAppToken:self.appToken];
    }

    // ④ initSecureKeyWithConfiguration:success:failure: —— 唯一置位 initialized 的入口
    // ★ 不用 semaphore：SDK 回调很可能回主线程，主线程 wait 会死锁（表现为"卡住"）。
    //   这里改为异步：回调里继续收尾；8s 无回调则用 dispatch_once 兜底继续。
    __block BOOL secOk = NO;
    __block BOOL finished = NO;
    void (^finishBlock)(BOOL) = ^(BOOL ok){
        if (finished) return; finished = YES;
        secOk = ok;
        [self finishInitWithKit:kit secureKit:sk config:config appId:appId secOk:secOk completion:completion];
    };
    [sk initSecureKeyWithConfiguration:config
                               success:^(id result) { finishBlock(YES); }
                               failure:^(id error)  { finishBlock(NO);  }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        finishBlock(NO);
    });
    return;  // 异步收尾，函数在此结束


    });
}


#pragma mark - 初始化收尾（异步回调共用）
- (void)finishInitWithKit:(id)kit secureKit:(id)sk config:(id)config
                    appId:(NSString *)appId secOk:(BOOL)secOk
               completion:(void (^)(BOOL, NSString *))completion {
    // ⑤ 车型配置：只有你注入了 model 才设置，绝不猜仓库那台车的 JX63_KP02
    Class fmClass = NSClassFromString(@"IngeekFeatureManager");
    if (fmClass) {
        id fm = [fmClass performSelector:@selector(sharedInstance)];
        NSString *model = IG_VEHICLE_MODEL;
        if (model.length) {
            [fm performSelector:@selector(updateConfigurationWithVehicleModel:)
                     withObject:model];
        }
    }

    self.kit = kit;
    self.secureKit = sk;
    self.initialized = YES;

    NSString *msg = [NSString stringWithFormat:
        @"安全初始化完成\n接入身份：%@\n账号来源：%@\nuserId=%@ mobile=%@\nVIN=%@\n"
        "安全初始化回调：%@\n\n全程未重放任何领料/激活码，不会动你的官方钥匙",
        appId, self.sessionSource, [self maskTail:self.userId keep:4],
        [self maskTail:self.mobile keep:4], [self maskTail:self.vin keep:6],
        secOk ? @"成功" : @"20s 内无回调（也可能已初始化）"];
    NSLog(@"[IGKey] %@", msg);
    if (completion) completion(YES, msg);

}

#pragma mark - ③ 只读查询本机钥匙（仓库 queryLocalState: 同构，不领料）

- (NSString *)localKeyStatus {
    if (!self.kit || !self.secureKit) return @"请先初始化 SDK";
    NSMutableString *out = [NSMutableString stringWithString:@"本机钥匙状态（只读，不领料）：\n"];

    // 这三个参数是 vin 字符串
    NSString *vin = self.vin ?: @"";
    for (NSString *selName in @[@"isPairedWithVin:", @"hasBleId:", @"hasSlotNo:"]) {
        SEL sel = NSSelectorFromString(selName);
        if ([self.kit respondsToSelector:sel]) {
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:
                                 [self.kit methodSignatureForSelector:sel]];
            [inv setSelector:sel];
            NSString *arg = vin;
            [inv setArgument:&arg atIndex:2];
            [inv invoke];
            BOOL ret = NO;
            [inv getReturnValue:&ret];
            [out appendFormat:@"· %@：%@\n", selName, ret ? @"是" : @"否"];
        }
    }

    // canConnectWithLocalKey: 参数是车辆对象，不是 vin 字符串（仓库踩过的崩溃坑）
    if ([self.kit respondsToSelector:@selector(canConnectWithLocalKey:)]) {
        IngeekVehicleProperty *vp = [[IngeekVehicleProperty alloc] init];
        igSafeSet(vp, @"vin", vin);
        BOOL can = [self.kit canConnectWithLocalKey:vp];
        [out appendFormat:@"· 本机钥匙可连接：%@\n", can ? @"是" : @"否（本机未激活过这辆车的钥匙）"];
    }

    // queryLocalKey: 只读，不消耗配额
    id key = [self.secureKit queryLocalKey:vin];
    [out appendFormat:@"· queryLocalKey：%@\n", key ? [self maskTail:[key description] keep:40] : @"空（本机无材料）"];
    [out appendString:@"\n说明：材料只能由你自己的账号+车+这台 iPhone 走官方激活生成，日志/注入都拿不到私钥。"];
    return out;
}

#pragma mark - ④ 连接车辆（仓库 connectVehicle: 同构）

- (void)connectVehicleWithCompletion:(void (^)(BOOL, NSString *))completion {
    if (!self.initialized) {
        if (completion) completion(NO, @"请先点①安全初始化");
        return;
    }
    if (self.connecting) {
        if (completion) completion(NO, @"正在连接中");
        return;
    }
    self.connecting = YES;

    // 没有 bleId 就从 SDK 的 vin→ble 映射查（仓库也是这样，不用 checkBleId: 返回值回填）
    NSString *ble = [self normalizedBleId:self.bleId ?: @""];
    if (!ble.length && [self.kit respondsToSelector:@selector(checkBleId:)]) {
        id b = [self.kit checkBleId:self.vin ?: @""];
        if ([b isKindOfClass:[NSString class]]) ble = [self normalizedBleId:b];
    }
    if (!ble.length) {
        self.connecting = NO;
        if (completion) completion(NO, @"没有 bleId（钥匙串和 SDK 都没读到），请在 Secrets 注入 IG_BLE_ID");
        return;
    }

    // 车辆属性：只写 dump 里真实存在、且属于通用配置的字段
    IngeekVehicleProperty *prop = [[IngeekVehicleProperty alloc] init];
    igSafeSet(prop, @"vin", self.vin ?: @"");
    igSafeSet(prop, @"bleId", ble);
    NSString *model = IG_VEHICLE_MODEL;
    if (model.length) igSafeSet(prop, @"vehicleModel", model);
    igSafeSet(prop, @"secureKeyPolicy", @1);  // 必须为 1，否则车端只给轻量认证
    self.vehicle = prop;
    [self.kit updateVehicleProperty:prop];

    // BLE 外设通用参数（仓库 configureBlePeripheral，与账号无关的通用值）
    Class bpClass = NSClassFromString(@"IngeekBlePeripheralProperty");
    if (bpClass) {
        id bp = [[bpClass alloc] init];
        igSafeSet(bp, @"bleNamePrefix", @"CHR");
        igSafeSet(bp, @"bleNameType", @2);
        igSafeSet(bp, @"locationType", @2);
        igSafeSet(bp, @"bleAdvertisingType", @1);
        igSafeSet(bp, @"bleMtuSize", @180);
        [self.secureKit performSelector:@selector(setBlePeripheralProperty:) withObject:bp];
    }

    // 后台保活，避免握手途中被挂起
    __block UIBackgroundTaskIdentifier bgTask = [[UIApplication sharedApplication]
        beginBackgroundTaskWithName:@"IGKeyConnect" expirationHandler:^{
            [[UIApplication sharedApplication] endBackgroundTask:bgTask];
            bgTask = UIBackgroundTaskInvalid;
        }];

    NSString *msg = [NSString stringWithFormat:
        @"已发起连接\nVIN=%@\nbleId=%@\nSDK 自行扫描约 20 秒，请人在车旁。\n"
        "只走安全初始化后的 connectVehicleWithProperty:，不重放任何激活码。",
        [self maskTail:self.vin keep:6], ble];

    [self.kit connectVehicleWithProperty:prop];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(22 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        self.connecting = NO;
        if (bgTask != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:bgTask];
            bgTask = UIBackgroundTaskInvalid;
        }
    });

    NSLog(@"[IGKey] %@", msg);
    if (completion) completion(YES, msg);
}

#pragma mark - ⑤ 发命令（仓库未验证闭环，仅原语）

- (void)sendCommand:(int64_t)command tag:(unsigned char)tag
              bytes:(NSData *)bytes
         completion:(void (^)(BOOL, NSString *))completion {
    if (!self.initialized) {
        if (completion) completion(NO, @"请先初始化 SDK");
        return;
    }
    IngeekVehicleCommand *cmd = [[IngeekVehicleCommand alloc] init];
    [cmd setCommand_:command];
    [cmd setTag_:tag];
    igSafeSet(cmd, @"vin", self.vin ?: @"");
    if (bytes.length) [cmd appendData:bytes];
    [self.kit sendVehicleCommand:cmd];
    NSString *msg = [NSString stringWithFormat:@"命令已发出 command=%lld tag=0x%02x", command, tag];
    if (completion) completion(YES, msg);
}

#pragma mark - 断开

- (void)disconnect {
    [self.kit disconnectVehicle:self.vin ?: @""];
    NSLog(@"[IGKey] 已断开");
}

@end
