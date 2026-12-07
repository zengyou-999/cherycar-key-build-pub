//
//  IGIngeekSDK.h
//  官方 IngeekDK.framework 的 Objective-C 接口声明。
//
//  签名来源：从智云互联 cn 2.0.017 的 IngeekDK Mach-O 里 dump 的
//  ObjC runtime 元数据（ingeekdk_classes.json，209 个类），非手写猜测。
//  只声明注入模块实际用到的类和方法。
//

#import <Foundation/Foundation.h>

@class IngeekConfiguration, IngeekVehicleProperty, IngeekCertificateInfo;

#pragma mark - 配置

@interface IngeekConfiguration : NSObject
@property (nonatomic, copy) NSString *appId;
@property (nonatomic, copy) NSString *appToken;
@property (nonatomic, copy) NSString *userId;
@property (nonatomic, copy) NSString *mobile;
@property (nonatomic, copy) NSString *baseUrl;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *session;
@property (nonatomic, copy) NSString *companyId;
@property (nonatomic, copy) NSString *deviceId;
@property (nonatomic, strong) NSDictionary *launchOptions;
@property (nonatomic, strong) NSDictionary *extra;
@end

#pragma mark - 车辆属性

@interface IngeekCertificateInfo : NSObject
@property (nonatomic, copy) NSString *serialNumber;
@property (nonatomic, assign) NSUInteger keyStyle;
@property (nonatomic, strong) NSDate *startDate;
@property (nonatomic, strong) NSDate *endDate;
- (BOOL)isSharedKey;
- (BOOL)needUpdateKeyCertificate;
+ (instancetype)certificateInfo:(int64_t)type data:(NSData *)data;
@end

@interface IngeekVehicleProperty : NSObject
@property (nonatomic, copy) NSString *vin;
@property (nonatomic, copy) NSString *ven;
@property (nonatomic, copy) NSString *bleId;
@property (nonatomic, copy) NSString *vehicleModel;
@property (nonatomic, assign) NSUInteger peripheralType;
@property (nonatomic, assign) NSUInteger secureKeyPolicy;
@property (nonatomic, strong) IngeekCertificateInfo *certificateInfo;
@property (nonatomic, assign) NSUInteger pairType;
@property (nonatomic, assign) BOOL iBeaconEnable;
// 以下用 KVC 写（仓库 dump 显示存在 ivar，但头文件未声明为 property）
@end

#pragma mark - 车控命令

@interface IngeekVehicleCommand : NSObject
- (instancetype)initWithCommand:(int64_t)command;
- (instancetype)initWithTag:(unsigned char)tag;
- (instancetype)initWithData:(NSData *)data;
@property (nonatomic, assign, readonly) int64_t command;
@property (nonatomic, assign, readonly) unsigned char tag;
@property (nonatomic, strong, readonly) NSData *value;
@property (nonatomic, assign) int64_t command_;
@property (nonatomic, assign) unsigned char tag_;
@property (nonatomic, strong) NSMutableData *value_;
@property (nonatomic, copy) NSString *vin;
@property (nonatomic, assign) double timeout;
- (void)setCommand_:(int64_t)value;
- (void)setTag_:(unsigned char)value;
- (void)appendInt8:(unsigned char)value;
- (void)appendInt16:(unsigned short)value;
- (void)appendInt32:(unsigned int)value;
- (void)appendString:(NSString *)value;
- (void)appendASCIIString:(NSString *)value;
- (void)appendData:(NSData *)value;
@end

@interface IngeekVehicleCommandResponse : NSObject
@end

#pragma mark - 主钥匙套件

@interface IngeekDigitalKeyKit : NSObject
+ (instancetype)sharedInstance;
- (void)initWithConfiguration:(IngeekConfiguration *)configuration;
- (void)initSecondStep:(id)arg;
- (void)queryServerVersionInfo;
- (id)getAccessToken:(id)arg1 mobile:(id)arg2 usersig:(id)arg3 companyId:(id)arg4 url:(id)arg5;

// ==== bootstrap 链路（仓库 bootstrap:，安全初始化，不重放任何领料/激活码）====
- (void)updateUser:(id)user;                 // 参数是 VCKUserInfo 单例
- (void)updateAppToken:(NSString *)token;

// ==== 只读钥匙状态（仓库 queryLocalState:，不调 35/31，不消耗配额）====
- (BOOL)isPairedWithVin:(NSString *)vin;
- (BOOL)hasBleId:(NSString *)vin;
- (BOOL)hasSlotNo:(NSString *)vin;
- (BOOL)canConnectWithLocalKey:(IngeekVehicleProperty *)property;  // 参数是车辆对象，不是 vin 字符串
- (id)queryLocalKey:(NSString *)vin;
- (id)checkBleId:(id)arg;
- (id)getBle:(NSString *)vin;
- (NSDictionary *)vehicleDictionary;
- (NSDictionary *)vin2ble;

// ==== 连接（仓库 connectVehicle:）====
- (void)checkKeyStatus:(IngeekVehicleProperty *)property;          // 参数是车辆对象
- (void)connectVehicleWithProperty:(IngeekVehicleProperty *)property;
- (void)updateVehicleProperty:(IngeekVehicleProperty *)property;
- (void)disconnectVehicle:(NSString *)vin;

// ==== 认证后发命令（仓库未验证闭环，仅保留原语）====
- (void)sendVehicleCommand:(IngeekVehicleCommand *)command;
@end

#pragma mark - 用户信息（bootstrap 里通过 updateUser: 灌入的单例）

@interface VCKUserInfo : NSObject
+ (instancetype)sharedInstance;
@property (nonatomic, copy) NSString *userId;
@property (nonatomic, copy) NSString *mobile;
@property (nonatomic, copy) NSString *appToken;
@end

@interface IngeekSecureKeyKit : NSObject
+ (instancetype)sharedInstance;
- (void)initSecureKeyWithConfiguration:(IngeekConfiguration *)configuration
                               success:(void (^)(id))success
                               failure:(void (^)(id))failure;
- (void)updateAppToken:(NSString *)token;
- (int64_t)setVehicleActivationType:(int64_t)type;
- (int64_t)setBlePeripheralProperty:(id)property;
- (int64_t)setRtcCalibrationType:(NSUInteger)type;
- (int64_t)setGattVersion:(int64_t)version;
- (void)secureKeyEnabled:(id)arg success:(void (^)(id))success failure:(void (^)(id))failure;
- (id)queryLocalKey:(NSString *)vin;
- (void)connectVehicle:(NSString *)vin;
- (void)connectVehicle:(NSString *)vin withBleId:(NSString *)bleId;
- (void)connectVehicleWithProperty:(IngeekVehicleProperty *)property;
- (void)disconnectVehicle:(NSString *)vin;
- (BOOL)connectVehicleInProcess;
- (void)didReceiveCommandResult:(id)arg1 response:(id)arg2 error:(id)arg3;
- (void)didReceivedCommandData:(id)arg1 data:(id)arg2 error:(id)arg3;
- (void)sendVehicleCommand:(IngeekVehicleCommand *)command
                   success:(void (^)(id))success
                   failure:(void (^)(id))failure;
@end

@interface IngeekBlePeripheralProperty : NSObject
@end

@interface IngeekTAManager : NSObject
@end

@interface IngeekFeatureManager : NSObject
@end

@interface VCKBle : NSObject
- (void)sendVehicleCommand:(IngeekVehicleCommand *)command complete:(void (^)(id))complete;
- (id)authenticate;
@end
