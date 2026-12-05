//
//  IGKeyConfig.h
//  从智云互联 2.0.017 里逆向出来的固定常量。
//  这些都是「不随账号变化」的东西，直接写死在代码里，不需要登录就能有。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - 银基平台侧（奇瑞分配给这套 SDK 的身份）

/// 银基 appId，固定值
FOUNDATION_EXPORT NSString *const IGAppId;              // 50e936520532bed5

/// 数字钥匙业务网关
FOUNDATION_EXPORT NSString *const IGBaseUrl;            // https://cloudriveapp.mychery.com:5081

/// 网关路径
FOUNDATION_EXPORT NSString *const IGServicePath;        // /DKtrans/business

/// companyId：原 App 未传，SDK 内部补 0000
FOUNDATION_EXPORT NSString *const IGCompanyId;          // 0000

#pragma mark - 蓝牙侧（跟车型绑定，从车辆信息接口拿不到，但同车型固定）

/// 车辆广播名前缀。艾瑞泽8/M1E 是 CHR，不是 CHERY
FOUNDATION_EXPORT NSString *const IGBleNamePrefix;      // CHR

/// iOS 端 MTU
FOUNDATION_EXPORT const NSInteger IGBleMtuSizeIOS;      // 180

/// 广播名类型 / 定位类型 / 广播类型。按原样传 1，SDK 内部会做枚举偏移转换
FOUNDATION_EXPORT const NSInteger IGBleNameType;        // 1
FOUNDATION_EXPORT const NSInteger IGBleLocationType;    // 1
FOUNDATION_EXPORT const NSInteger IGBleAdvertisingType; // 1

/// 激活方式（原 App setVehicleActivationType:2）
FOUNDATION_EXPORT const NSInteger IGActivationType;     // 2

/// RTC 校准类型（原 App setRtcCalibrationType:1）
FOUNDATION_EXPORT const NSInteger IGRtcCalibrationType; // 1

/// 钥匙策略（IngeekVehicleProperty.secureKeyPolicy），日志里恒为 1
FOUNDATION_EXPORT const NSInteger IGSecureKeyPolicy;    // 1

NS_ASSUME_NONNULL_END
