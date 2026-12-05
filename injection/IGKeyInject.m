//
//  IGKeyInject.m
//  注入 CheryCar.app 后的入口。
//
//  做三件事：
//    1. 从 App 的 UserDefaults「chery.session.v1」读登录态（phone / vin / asdId / sdkToken）
//    2. 把参数喂给 IGKeyModule 并初始化 SDK
//    3. 在界面上加一个悬浮按钮，提供激活 / 连接 / 下发指令的入口（不需要改 App 的 UI 代码）
//

#import "IGKeyInject.h"
#import "IGKeyModule.h"
#import "IGKeyConfig.h"
#import <UIKit/UIKit.h>

#pragma mark - 兜底参数（你自己的车，来自智云互联日志）

// 如果从 session 里读不到 userId，就用这个值。也可以写 UserDefaults 的 ig.overrideUserId 覆盖。
#define IG_FALLBACK_USERID  @""
// 车辆蓝牙 MAC，CheryCar 的 session 里没有这个字段，只能按车写死
#define IG_FALLBACK_BLEID   @""
// 兜底 VIN（正常会从 session 读 vin）
#define IG_FALLBACK_VIN     @""

#pragma mark - 让悬浮窗不拦截其它触摸

@interface IGPassWindow : UIWindow
@end
@implementation IGPassWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self || v == self.rootViewController.view) ? nil : v;
}
@end

#pragma mark - 注入入口

@interface IGKeyInject () <IGKeyModuleDelegate>
@property (nonatomic, strong) IGPassWindow *floatWindow;
@property (nonatomic, strong) UIButton *floatButton;
@property (nonatomic, copy) NSString *currentUserId;
@property (nonatomic, copy) NSString *currentMobile;
@property (nonatomic, copy) NSString *currentVin;
@property (nonatomic, copy) NSString *currentBleId;
@end

@implementation IGKeyInject

+ (instancetype)shared {
    static IGKeyInject *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [IGKeyInject new]; });
    return s;
}

+ (void)load {
    // +load 阶段 UIApplication 还没准备好，延后一拍
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[self shared] install];
    });
}

#pragma mark - 读 App 的登录态

- (NSDictionary *)readSession {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    id raw = [ud objectForKey:@"chery.session.v1"];
    if (!raw) {
        NSUserDefaults *grp = [[NSUserDefaults alloc] initWithSuiteName:@"com.lu6618.cherycar.shared"];
        raw = [grp objectForKey:@"chery.session.v1"];
    }
    if ([raw isKindOfClass:[NSDictionary class]]) return raw;

    NSData *json = nil;
    if ([raw isKindOfClass:[NSData class]]) json = raw;
    else if ([raw isKindOfClass:[NSString class]]) json = [(NSString *)raw dataUsingEncoding:NSUTF8StringEncoding];
    if (!json) return nil;

    NSError *e = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:json options:0 error:&e];
    return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

- (NSString *)pick:(NSString *)key from:(NSDictionary *)session fallback:(NSString *)fallback {
    id v = session[key];
    if ([v isKindOfClass:[NSString class]] && [v length] > 0) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v stringValue];
    return fallback;
}

- (void)collectParams {
    NSDictionary *s = [self readSession] ?: @{};
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    // 手动覆盖优先，方便调试
    NSString *uidOverride = [ud stringForKey:@"ig.overrideUserId"];
    NSString *bleOverride = [ud stringForKey:@"ig.overrideBleId"];
    NSString *vinOverride = [ud stringForKey:@"ig.overrideVin"];

    // session 里没有 userId，asdId / dtspId 是奇瑞账号体系里的 ID，先用它们试
    NSString *uid = uidOverride ?: [self pick:@"asdId" from:s fallback:nil];
    if (!uid) uid = [self pick:@"dtspId" from:s fallback:nil];
    if (!uid) uid = IG_FALLBACK_USERID;

    self.currentUserId = uid;
    self.currentMobile = [self pick:@"phone" from:s fallback:@""];
    self.currentVin = vinOverride ?: [self pick:@"vin" from:s fallback:IG_FALLBACK_VIN];
    self.currentBleId = bleOverride ?: IG_FALLBACK_BLEID;
}

#pragma mark - 安装

- (void)install {
    [self installFloatButton];
    [self collectParams];

    if (![IGKeyModule isAvailable]) {
        [self alert:@"钥匙模块没加载" message:@"IngeekDK.framework / Ares.framework 没有随包打进去，或签名后 dyld 拒绝加载。"];
        return;
    }

    IGKeyModule *m = [IGKeyModule shared];
    m.delegate = self;
    [m bindAccountWithUserId:self.currentUserId mobile:self.currentMobile];
    [m bindVehicleWithVin:self.currentVin bleId:self.currentBleId];

    __weak typeof(self) weakSelf = self;
    [m startWithCompletion:^(NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (error) {
            NSLog(@"[IGKeyInject] 初始化失败: %@", error);
        } else {
            NSLog(@"[IGKeyInject] SDK 就绪 vin=%@ user=%@ mobile=%@", self.currentVin, self.currentUserId, self.currentMobile);
        }
    }];
}

- (void)installFloatButton {
    if (self.floatWindow) return;

    UIWindowScene *scene = nil;
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]] && sc.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)sc;
            break;
        }
    }
    if (!scene) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self installFloatButton]; });
        return;
    }

    IGPassWindow *w = [[IGPassWindow alloc] initWithWindowScene:scene];
    w.windowLevel = UIWindowLevelAlert + 1;
    w.backgroundColor = [UIColor clearColor];
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = [UIColor clearColor];
    vc.view.userInteractionEnabled = NO;
    w.rootViewController = vc;
    self.floatWindow = w;

    CGFloat size = 48;
    CGFloat x = CGRectGetWidth(scene.coordinateBounds) - size - 12;
    CGFloat y = CGRectGetHeight(scene.coordinateBounds) - size - 90;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = CGRectMake(x, y, size, size);
    b.layer.cornerRadius = size / 2;
    b.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.82];
    b.tintColor = [UIColor whiteColor];
    [b setTitle:@"钥匙" forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [b addTarget:self action:@selector(openMenu) forControlEvents:UIControlEventTouchUpInside];
    [w addSubview:b];
    self.floatButton = b;
    w.hidden = NO;
}

#pragma mark - 面板

- (UIViewController *)topViewController {
    UIViewController *vc = self.floatWindow.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

- (void)alert:(NSString *)title message:(NSString *)message {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:message
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [[self topViewController] presentViewController:ac animated:YES completion:nil];
}

- (void)openMenu {
    IGKeyModule *m = [IGKeyModule shared];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"数字钥匙"
                                                                message:[NSString stringWithFormat:@"VIN %@\n用户 %@\n状态 %ld",
                                                                         self.currentVin ?: @"-", self.currentUserId ?: @"-", (long)m.state]
                                                         preferredStyle:UIAlertControllerStyleActionSheet];
    ac.popoverPresentationController.sourceView = self.floatButton;
    ac.popoverPresentationController.sourceRect = self.floatButton.bounds;

    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"查看状态" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        [self showStatus];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"首次激活（人到车里）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        [self activate];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"连接车辆" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        [self connect];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"断开" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [[IGKeyModule shared] disconnect];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"发送指令（command/tag）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        [self promptCommand];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [[self topViewController] presentViewController:ac animated:YES completion:nil];
}

- (void)showStatus {
    IGKeyModule *m = [IGKeyModule shared];
    NSString *msg = [NSString stringWithFormat:@"状态: %ld\n本机有钥匙: %@\n连接状态: %ld\nvin: %@\nuserId: %@\nmobile: %@\nbleId: %@",
                     (long)m.state, [m hasLocalKey] ? @"是" : @"否", (long)[m connectionStatus],
                     self.currentVin ?: @"-", self.currentUserId ?: @"-", self.currentMobile ?: @"-", self.currentBleId ?: @"-"];
    [self alert:@"钥匙状态" message:msg];
}

- (void)activate {
    __weak typeof(self) weakSelf = self;
    [[IGKeyModule shared] activateInCarWithCompletion:^(NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        [self alert:error ? @"激活失败" : @"激活成功"
            message:error ? error.localizedDescription : @"本机已生成钥匙，之后不用再到车边做这一步。"];
    }];
}

- (void)connect {
    __weak typeof(self) weakSelf = self;
    [[IGKeyModule shared] connectWithCompletion:^(NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        [self alert:error ? @"连接失败" : @"已连接"
            message:error ? error.localizedDescription : @"现在可以下发车控指令了。"];
    }];
}

- (void)promptCommand {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"发送指令"
                                                                message:@"command 与 tag 由云端车辆能力集下发，填十进制或 0x 十六进制"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"command，例如 0x50";
        tf.text = @"0x50";
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"tag，例如 0";
        tf.text = @"0";
    }];
    __weak typeof(self) weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:@"发送" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        __strong typeof(weakSelf) self = weakSelf;
        NSInteger cmd = [self parseNumber:ac.textFields[0].text];
        uint8_t tag = (uint8_t)[self parseNumber:ac.textFields[1].text];
        [[IGKeyModule shared] sendCommand:cmd tag:tag value:nil
                               completion:^(id response, NSError *error) {
            __strong typeof(weakSelf) self2 = weakSelf;
            NSString *msg = error ? error.localizedDescription : [NSString stringWithFormat:@"%@", response ?: @"已下发"];
            [self2 alert:error ? @"下发失败" : @"已下发" message:msg];
        }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [[self topViewController] presentViewController:ac animated:YES completion:nil];
}

- (NSInteger)parseNumber:(NSString *)s {
    unsigned long long v = 0;
    if ([[s lowercaseString] hasPrefix:@"0x"]) {
        [[NSScanner scannerWithString:[s substringFromIndex:2]] scanHexLongLong:&v];
    } else {
        v = [s longLongValue];
    }
    return (NSInteger)v;
}

#pragma mark - IGKeyModuleDelegate

- (void)keyModule:(IGKeyModule *)module didChangeState:(IGKeyState)state error:(NSError *)error {
    NSLog(@"[IGKeyInject] state=%ld error=%@", (long)state, error);
    NSString *title = @"钥匙状态变化";
    NSString *msg = [NSString stringWithFormat:@"%ld%@", (long)state, error ? [NSString stringWithFormat:@"\n%@", error.localizedDescription] : @""];
    [self alert:title message:msg];
}

- (void)keyModule:(IGKeyModule *)module didReceiveCommandResult:(id)response error:(NSError *)error {
    [self alert:error ? @"指令失败" : @"指令结果"
        message:[NSString stringWithFormat:@"%@", response ?: (error.localizedDescription ?: @"")]];
}

- (void)keyModule:(IGKeyModule *)module didReceivePairCode:(NSString *)code vin:(NSString *)vin {
    [self alert:@"配对码" message:code];
}

- (void)keyModuleDidFinishPairing:(IGKeyModule *)module {
    [self alert:@"配对完成" message:@"本机钥匙已生成。"];
}

@end
