//
//  IGKeyModule.h
//  注入到 CheryCar.app 的蓝牙钥匙核心模块。
//
//  实现严格对齐 zhilian-car-control 仓库 IngeekVendorBridge 的安全链路：
//    sharedInstance → initWithConfiguration → updateUser → updateAppToken
//    → initSecureKeyWithConfiguration:success:failure: → 只读查本机钥匙
//    → connectVehicleWithProperty
//  全程不重放 op 00/110/35/31/50、enableVirtualkey、sendUserSession，
//  不会改动官方钥匙的激活状态。
//

#import <Foundation/Foundation.h>

@interface IGKeyModule : NSObject

+ (instancetype)shared;

// 运行时解析后的账号 / 车辆信息（初始化时从钥匙串读取，CI 兜底）
@property (nonatomic, copy, readonly) NSString *userId;     // dtspId
@property (nonatomic, copy, readonly) NSString *mobile;     // phone
@property (nonatomic, copy, readonly) NSString *appToken;   // sdkToken
@property (nonatomic, copy, readonly) NSString *vin;
@property (nonatomic, copy, readonly) NSString *bleId;      // 12 位十六进制

/// 从本机已登录的 cherycar 会话（钥匙串 chery.session.v1）读取账号+车辆信息。
/// 返回读取来源描述，便于界面显示"从你的账号读取"还是"用 CI 兜底"。
- (NSString *)loadSessionFromKeychain;

/// 步骤①：安全初始化（仓库 bootstrap: 的同构实现）
- (void)initializeSDKWithCompletion:(void (^)(BOOL ok, NSString *message))completion;

/// 步骤②：只读查询本机钥匙状态（queryLocalKey/canConnectWithLocalKey，不领料）
- (NSString *)localKeyStatus;

/// 步骤③：连接车辆（仓库 connectVehicle: 的同构实现）
- (void)connectVehicleWithCompletion:(void (^)(BOOL ok, NSString *message))completion;

/// 步骤④：认证后发命令（仓库未验证闭环，仅保留原语）
- (void)sendCommand:(int64_t)command tag:(unsigned char)tag
              bytes:(NSData * _Nullable)bytes
         completion:(void (^ _Nullable)(BOOL ok, NSString *message))completion;

/// 步骤⑤：断开
- (void)disconnect;

@end
