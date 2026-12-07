//
//  IGKeyInject.h
//  dylib 注入入口：+load 时在 window 上叠加一个悬浮钥匙面板。
//

#import <Foundation/Foundation.h>

@interface IGKeyInject : NSObject
+ (void)install;
@end
