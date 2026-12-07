//
//  IGKeyConfig.h
//  账号 / 车辆 / SDK 接入身份参数。
//
//  ★ 参数来源分级（不要写死任何人的测试数据）★
//
//  1) 登录态（userId / mobile / appToken）——优先在运行时从本机已登录的
//     cherycar 钥匙串 service "chery.session.v1" 读取，读不到才用下面 CI 兜底。
//  2) 车辆（VIN / bleId）——从 cherycar 的 AppStore 或钥匙串会话里的 vin 读，
//     bleId 从车辆数据读；读不到用 CI 兜底。
//  3) SDK 接入身份（appId / baseUrl / apiPath / companyId）——这是"SDK 客户端是谁"
//     的注册身份，不随账号变，无法从设备读取。
//     下面三项取自官方「智云互联」连接成功日志的实证值：
//       appId   50e936520532bed5  —— 官方 SDK 客户端身份（不是账号数据）
//       baseUrl cloudriveapp.mychery.com:5081 —— 全品牌共用服务端点
//       apiPath /DKtrans/business —— 通用网关路径
//     注意：钥匙被搞成"激活失败"的根因是重放 op 35/31/50、enableVirtualkey、
//     sendUserSession 这些云端领料/激活码，不是 appId 本身。本模块已彻底移除
//     那些调用，仅用 appId 做只读安全初始化，不会改你的钥匙状态。
//     companyId / vehicleModel 官方连接时分别是 0000 / (null)，保持空即可。
//     CI Secrets 若填了值会覆盖下面默认值。
//

#pragma mark - SDK 接入身份（官方日志实证值）

#ifndef IG_APP_ID
#define IG_APP_ID        @"50e936520532bed5"
#endif
#ifndef IG_BASE_URL
#define IG_BASE_URL      @"https://cloudriveapp.mychery.com:5081"
#endif
#ifndef IG_API_PATH
#define IG_API_PATH      @"/DKtrans/business"
#endif
#ifndef IG_COMPANY_ID
#define IG_COMPANY_ID    @""
#endif
#ifndef IG_VEHICLE_MODEL
#define IG_VEHICLE_MODEL @""
#endif

#pragma mark - 登录态 / 车辆兜底（优先运行时从钥匙串读，这里只是兜底）

#ifndef IG_FALLBACK_USERID
#define IG_FALLBACK_USERID  @""
#endif
#ifndef IG_FALLBACK_MOBILE
#define IG_FALLBACK_MOBILE  @""
#endif
#ifndef IG_FALLBACK_APPTOKEN
#define IG_FALLBACK_APPTOKEN @""
#endif
#ifndef IG_FALLBACK_VIN
#define IG_FALLBACK_VIN     @""
#endif
#ifndef IG_FALLBACK_BLEID
#define IG_FALLBACK_BLEID   @""
#endif

#pragma mark - 钥匙串读取（运行时从已登录的 cherycar 拿，真正的来源）

// cherycar 把会话存在 GenericPassword，service = chery.session.v1。
// 会话 JSON 字段（二进制中实证）：sdkToken / asdId / dtspId / vin / phone /
// accessToken / refreshToken / channel / platform / iccid / sn / stspId。
#ifndef IG_KEYCHAIN_SERVICE
#define IG_KEYCHAIN_SERVICE  @"chery.session.v1"
#endif
