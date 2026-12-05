//
//  IGKeyModule.h
//  数字钥匙模块（对业务层只暴露这一个头文件）
//
//  用法三步：
//      1. 登录成功后  -> bindAccount:mobile:
//      2. 选中车辆后  -> bindVehicle:bleId:
//      3. start -> （首次）activateInCar -> connect -> sendCommand
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, IGKeyState) {
    IGKeyStateUnavailable = -1,  // framework 没加载 / 类找不到
    IGKeyStateIdle        = 0,   // 还没 start
    IGKeyStateInitializing,      // 正在初始化 SDK
    IGKeyStateReady,             // 初始化完成，可激活/连接
    IGKeyStateActivating,        // 正在激活（首次必须在车里）
    IGKeyStateActivated,         // 本机已有钥匙
    IGKeyStateConnecting,
    IGKeyStateConnected,
    IGKeyStateFailed,
};

typedef NS_ENUM(NSInteger, IGKeyError) {
    IGKeyErrorSDKMissing          = 1001,
    IGKeyErrorNotInitialized      = 1002,
    IGKeyErrorAccountMissing      = 1003,
    IGKeyErrorVehicleMissing      = 1004,
    IGKeyErrorAmbiguousSelector   = 1005,  // runtime 找不到匹配的方法签名
    IGKeyErrorSDKCallback         = 1006,  // SDK 返回失败，userInfo 里有原始 error
};

extern NSString *const IGKeyDomain;

@class IGKeyModule;

@protocol IGKeyModuleDelegate <NSObject>
@optional

/// 状态变化（主线程回调）
- (void)keyModule:(IGKeyModule *)module didChangeState:(IGKeyState)state error:(nullable NSError *)error;

/// 车辆实时状态原始数据（SDK 的 didReceiveVehicleStatusData:）
- (void)keyModule:(IGKeyModule *)module didReceiveVehicleStatus:(NSData *)data;

/// 指令执行结果（SDK 的 didReceiveCommandResult:response:error:）
/// response 是 IngeekVehicleCommandResponseEx，用 KVC 取 result / reason / command / tag
- (void)keyModule:(IGKeyModule *)module didReceiveCommandResult:(nullable id)response
            error:(nullable NSError *)error;

/// 配对码（部分车型首次激活需要用户在车机输入）
- (void)keyModule:(IGKeyModule *)module didReceivePairCode:(NSString *)code vin:(nullable NSString *)vin;

/// 首次激活完成（本机 SE 密钥已生成并写入）
- (void)keyModuleDidFinishPairing:(IGKeyModule *)module;

/// SDK 内部日志（调试用，正式包关掉）
- (void)keyModule:(IGKeyModule *)module didLog:(NSString *)line level:(NSInteger)level;

@end

@interface IGKeyModule : NSObject

+ (instancetype)shared;

@property (nonatomic, weak, nullable) id<IGKeyModuleDelegate> delegate;
@property (nonatomic, assign, readonly) IGKeyState state;

/// 已绑定的 VIN（只读）
@property (nonatomic, copy, nullable, readonly) NSString *vin;

/// SDK 是否可用
@property (class, nonatomic, readonly) BOOL isAvailable;

#pragma mark - 第一步：账号（登录成功后调用）

/// userId / mobile 来自你自己的登录态，不是写死的常量
- (void)bindAccountWithUserId:(NSString *)userId mobile:(NSString *)mobile;

#pragma mark - 第二步：车辆（车辆列表接口拿到后调用）

/// vin 和 bleId(bleMac) 来自车辆信息接口，同样不需要到车旁
- (void)bindVehicleWithVin:(NSString *)vin bleId:(nullable NSString *)bleId;

#pragma mark - 第三步：启动

/// 初始化 SDK。可重复调用，已初始化会直接回调成功
- (void)startWithCompletion:(void (^_Nullable)(NSError *_Nullable error))completion;

/// 关掉 SDK（退出登录时调用）
- (void)shutdown;

#pragma mark - 激活 / 连接

/// 本机是否已有该 VIN 的钥匙
- (BOOL)hasLocalKey;

/// 首次激活。必须在车里、车机通电、手机靠近中控，约 15~40 秒
- (void)activateInCarWithCompletion:(void (^_Nullable)(NSError *_Nullable error))completion;

/// 连接车辆（已激活后随时可用，10 米内）
- (void)connectWithCompletion:(void (^_Nullable)(NSError *_Nullable error))completion;

- (void)disconnect;

/// SDK 连接状态：0 未连接 / 1 连接中 / 2 已连接（不同版本可能略有差异）
- (NSInteger)connectionStatus;

#pragma mark - 车控指令

/// command / tag 来自云端下发的车辆能力集（IngeekCommandListItem.command / .tag）
/// value 是 TLV 负载，无负载传 nil
- (void)sendCommand:(NSInteger)command
                tag:(uint8_t)tag
              value:(nullable NSData *)value
         completion:(void (^_Nullable)(id _Nullable response, NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
