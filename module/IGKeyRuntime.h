//
//  IGKeyRuntime.h
//  运行时反射调用工具（不依赖任何 SDK 头文件）
//
//  IngeekDK.framework 是纯二进制、无 Headers 的 SDK。
//  所有调用都通过 NSClassFromString + NSInvocation 完成，
//  这样你的工程完全不需要引入 SDK 的 .h，也不会因为版本差异编译失败。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// SDK 是否已被 dyld 加载（两个 framework 都到位才算可用）
FOUNDATION_EXPORT BOOL IGRtAvailable(void);

/// 取类；不存在返回 Nil
FOUNDATION_EXPORT Class _Nullable IGRtClass(NSString *className);

/// [[cls alloc] init]，cls 不存在返回 nil
FOUNDATION_EXPORT id _Nullable IGRtNew(NSString *className);

/// 取单例：[cls sharedInstance] / [cls defaultService]
FOUNDATION_EXPORT id _Nullable IGRtShared(NSString *className, NSString *sharedSel);

/// 对象是否能响应某个方法
FOUNDATION_EXPORT BOOL IGRtResponds(id obj, NSString *selName);

/// 通用调用，参数全部按对象传（nil 请用 NSNull 占位）
FOUNDATION_EXPORT id _Nullable IGRtCall(id obj, NSString *selName, NSArray *_Nullable args);

/// 通用调用，返回 BOOL
FOUNDATION_EXPORT BOOL IGRtCallBool(id obj, NSString *selName, NSArray *_Nullable args);

/// 通用调用，返回 long long（q / Q 类型）
FOUNDATION_EXPORT long long IGRtCallInt(id obj, NSString *selName, NSArray *_Nullable args);

/// 通用调用，忽略返回值
FOUNDATION_EXPORT void IGRtCallVoid(id obj, NSString *selName, NSArray *_Nullable args);

/// 第一个参数是整数（q/Q 编码），后面跟对象参数
FOUNDATION_EXPORT void IGRtCallVoidInt(id obj,
                                      NSString *selName,
                                      long long intValue,
                                      NSArray *_Nullable args);

/// 通过 KVC 安全赋值（属性名写错不会崩，只会返回 NO）
FOUNDATION_EXPORT BOOL IGRtSet(id obj, NSString *key, id _Nullable value);

/// KVC 读值
FOUNDATION_EXPORT id _Nullable IGRtGet(id obj, NSString *key);

NS_ASSUME_NONNULL_END
