//
//  IGKeyInject.m
//  dylib 加载后 +load 自动执行，给 SwiftUI APP 叠加一个悬浮钥匙面板。
//
//  为什么用悬浮按钮：CheryCar 是纯 SwiftUI，ObjC 类只有系统协议名，
//  没有可 Method Swizzling 的业务类。UIKit 的 window 层是唯一稳定的注入点。
//

#import "IGKeyInject.h"
#import "IGKeyModule.h"
#import <UIKit/UIKit.h>

@interface IGKeyPanel : UIView <UIAlertViewDelegate>
@property (nonatomic, strong) UIButton *toggle;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UITextView *logView;
+ (instancetype)existing;
+ (void)show;
@end

@implementation IGKeyInject

+ (void)load {
    // 只装一次
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // 等 UIApplication 起来后再挂到 window 上
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification * _Nonnull note) {
            [IGKeyInject install];
        }];
        // 也可能 +load 时 window 已在
        dispatch_async(dispatch_get_main_queue(), ^{
            [IGKeyInject install];
        });
    });
}

+ (void)install {
    if ([IGKeyPanel existing]) return;
    [IGKeyPanel show];
}

@end

#pragma mark - 悬浮面板

@implementation IGKeyPanel

+ (instancetype)existing {
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        for (UIView *sub in window.subviews) {
            if ([sub isKindOfClass:[IGKeyPanel class]]) return (IGKeyPanel *)sub;
        }
    }
    return nil;
}

+ (void)show {
    UIWindow *window = [UIApplication sharedApplication].keyWindow;
    if (!window) {
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w.isKeyWindow) { window = w; break; }
        }
    }
    if (!window) return;

    CGFloat w = window.bounds.size.width;
    IGKeyPanel *root = [[IGKeyPanel alloc] initWithFrame:CGRectMake(w - 64, 120, 56, 44)];
    root.backgroundColor = [UIColor clearColor];
    root.tag = 99001;

    // 悬浮圆钮
    UIButton *toggle = [UIButton buttonWithType:UIButtonTypeCustom];
    toggle.frame = root.bounds;
    toggle.layer.cornerRadius = 22;
    toggle.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.92];
    [toggle setTitle:@"🔑" forState:UIControlStateNormal];
    toggle.titleLabel.font = [UIFont systemFontOfSize:22];
    toggle.layer.shadowColor = [UIColor blackColor].CGColor;
    toggle.layer.shadowOpacity = 0.3;
    toggle.layer.shadowRadius = 4;
    toggle.layer.shadowOffset = CGSizeMake(0, 2);
    [toggle addTarget:root action:@selector(onToggle:) forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:toggle];
    root.toggle = toggle;

    // 操作面板（默认隐藏）
    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(w - 300, 174, 288, 420)];
    panel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.88];
    panel.layer.cornerRadius = 12;
    panel.hidden = YES;
    [window addSubview:panel];
    root.panel = panel;

    // 日志区
    UITextView *logView = [[UITextView alloc] initWithFrame:CGRectMake(12, 232, 264, 176)];
    logView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.08];
    logView.textColor = [UIColor whiteColor];
    logView.font = [UIFont systemFontOfSize:11];
    logView.editable = NO;
    logView.text = @"日志：\n";
    [panel addSubview:logView];
    root.logView = logView;

    NSArray *titles = @[@"① 读我的账号", @"② 安全初始化", @"③ 钥匙状态", @"④ 连接车辆", @"⑤ 断开"];
    NSArray *sels = @[@"actLoadSession", @"actInit", @"actKeyStatus", @"actConnect", @"actDisconnect"];
    for (NSInteger i = 0; i < titles.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(12, 12 + i * 42, 264, 36);
        b.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.7];
        [b setTitle:titles[i] forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.layer.cornerRadius = 8;
        [b addTarget:root action:NSSelectorFromString(sels[i]) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:b];
    }

    [window addSubview:root];
}

- (void)onToggle:(UIButton *)sender {
    self.panel.hidden = !self.panel.hidden;
    if (!self.panel.hidden) {
        [self.window bringSubviewToFront:self.panel];
    }
}

- (void)appendLog:(NSString *)text {
    NSString *old = self.logView.text ?: @"";
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"HH:mm:ss";
    NSString *ts = [f stringFromDate:[NSDate date]];
    self.logView.text = [NSString stringWithFormat:@"%@\n[%@] %@", old, ts, text];
    [self.logView scrollRangeToVisible:NSMakeRange(self.logView.text.length, 0)];
}

- (void)showResult:(BOOL)ok message:(NSString *)message {
    [self appendLog:[NSString stringWithFormat:@"%@ %@", ok ? @"✓" : @"✗", message]];
    if (@available(iOS 13.0, *)) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:ok ? @"完成" : @"失败"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        // 找到当前顶层控制器
        UIViewController *top = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w.isKeyWindow && [w.rootViewController isKindOfClass:[UIViewController class]]) {
                top = w.rootViewController;
                while (top.presentedViewController) top = top.presentedViewController;
                break;
            }
        }
        if (top) {
            dispatch_async(dispatch_get_main_queue(), ^{ [top presentViewController:ac animated:YES completion:nil]; });
        }
    }
}

#pragma mark - 按钮动作

- (void)actLoadSession {
    NSString *s = [[IGKeyModule shared] loadSessionFromKeychain];
    [self showResult:YES message:s];
}

- (void)actInit {
    // 初始化在后台队列执行；把回调统一派发回主线程再动 UI
    [[IGKeyModule shared] initializeSDKWithCompletion:^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showResult:ok message:message];
        });
    }];
}

- (void)actKeyStatus {
    NSString *s = [[IGKeyModule shared] localKeyStatus];
    [self showResult:YES message:s];
}

- (void)actConnect {
    [[IGKeyModule shared] connectVehicleWithCompletion:^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showResult:ok message:message];
        });
    }];
}

- (void)actDisconnect {
    [[IGKeyModule shared] disconnect];
    [self appendLog:@"已断开"];
}

@end
