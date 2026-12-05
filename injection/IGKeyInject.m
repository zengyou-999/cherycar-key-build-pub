//
//  IGKeyInject.m
//  注入 CheryCar.app 后的入口（全自动，无手动面板）
//    1. 自动读登录态（支持 JSON / 二进制 plist / 遍历 UserDefaults）
//    2. 登录后自动 start -> 自动激活 -> 自动连接，失败静默重试
//    3. 顶部设置旁放一个蓝牙图标，点开只显示日志
//

#import "IGKeyInject.h"
#import "IGKeyModule.h"
#import "IGKeyConfig.h"
#import <UIKit/UIKit.h>
#import <signal.h>
#import <unistd.h>
#import <fcntl.h>

@class IGKeyInject;
@interface IGKeyInject (IGLogAccess)
+ (instancetype)shared;
- (NSString *)logText;
- (void)appendLog:(NSString *)line;
- (void)diag:(NSString *)msg;
@end

#pragma mark - 崩溃捕获（写日志，便于下次打开日志页看到堆栈）

static char gIGCrashPath[1024] = {0};

static void IGSignalHandler(int sig) {
    if (gIGCrashPath[0]) {
        int fd = open(gIGCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) {
            char buf[64];
            int n = snprintf(buf, sizeof(buf), "SIGNAL %d\n", sig);
            if (n > 0) write(fd, buf, (size_t)n);
            close(fd);
        }
    }
    _exit(1);
}

static void IGExceptionHandler(NSException *exception) {
    NSString *text = [NSString stringWithFormat:@"崩溃：%@ | %@\n%@",
                      exception.name, exception.reason,
                      [[exception callStackSymbols] componentsJoinedByString:@"\n"]];
    [[IGKeyInject shared] performSelector:@selector(appendLog:) withObject:text];
    if (gIGCrashPath[0]) {
        const char *s = [text UTF8String];
        int fd = open(gIGCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) { write(fd, s, strlen(s)); close(fd); }
    }
}

#pragma mark - 兜底参数（公开仓库里是空值，构建时由 Secrets 注入）

#define IG_FALLBACK_USERID  @""
#define IG_FALLBACK_MOBILE  @""
#define IG_FALLBACK_BLEID   @""
#define IG_FALLBACK_VIN     @""

#pragma mark - 透传触摸的窗口

@interface IGPassWindow : UIWindow
@end
@implementation IGPassWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // 日志弹窗显示期间：浮窗接管全部触摸，绝不穿透到宿主车控 App。
    // 关键：UIAlertController 的按钮是私有类 _UIAlertActionButton（非 UIButton），
    // 旧逻辑会判成「非图标」而 return nil，导致点关闭/刷新穿透到下面的车控功能。
    UIViewController *root = self.rootViewController;
    if (root && root.presentedViewController) {
        return [super hitTest:point withEvent:event];
    }
    UIView *v = [super hitTest:point withEvent:event];
    // 平时：只命中图标才拦截，其余穿透给宿主 App。
    if ([v isKindOfClass:[UIButton class]]) {
        [[IGKeyInject shared] diag:@"hitTest=按钮，拦截"];
        return v;
    }
    return nil;
}
@end

#pragma mark - 日志页

@interface IGLogViewController : UIViewController
@property (nonatomic, strong) UITextView *textView;
@end

@implementation IGLogViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"钥匙日志";
    self.view.backgroundColor = [UIColor systemBackgroundColor];

    self.textView = [[UITextView alloc] initWithFrame:CGRectMake(0, 0, 0, 0)];
    self.textView.translatesAutoresizingMaskIntoConstraints = NO;
    self.textView.editable = NO;
    self.textView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.textView.textColor = [UIColor labelColor];
    self.textView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    self.textView.text = [[IGKeyInject shared] logText];
    [self.view addSubview:self.textView];

    [NSLayoutConstraint activateConstraints:@[
        [self.textView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [self.textView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [self.textView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [self.textView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
    ]];

    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction
                                                      target:self action:@selector(shareLog)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                      target:self action:@selector(refreshLog)],
    ];
}

- (void)refreshLog {
    self.textView.text = [[IGKeyInject shared] logText];
    [self.textView scrollRangeToVisible:NSMakeRange(self.textView.text.length, 0)];
}

- (void)shareLog {
    NSArray *items = @[[[IGKeyInject shared] logText]];
    UIActivityViewController *vc = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    vc.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.firstObject;
    [self presentViewController:vc animated:YES completion:nil];
}

@end

#pragma mark - 注入入口

@interface IGKeyInject () <IGKeyModuleDelegate>
@property (nonatomic, strong) IGPassWindow *floatWindow;
@property (nonatomic, strong) UIWindow *logWindow;
@property (nonatomic, strong) UIButton *floatButton;
@property (nonatomic, strong) NSMutableString *logBuffer;
@property (nonatomic, strong) NSTimer *autoTimer;
@property (nonatomic, copy) NSString *currentUserId;
@property (nonatomic, copy) NSString *currentMobile;
@property (nonatomic, copy) NSString *currentVin;
@property (nonatomic, copy) NSString *currentBleId;
@property (nonatomic, assign) BOOL bound;
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL activating;
@property (nonatomic, assign) BOOL connecting;
@property (nonatomic, assign) NSInteger tickCount;
@property (nonatomic, assign) NSTimeInterval lastActivateTry;
@property (nonatomic, assign) NSTimeInterval lastConnectTry;
@property (nonatomic, assign) IGKeyState currentState;
@end

@implementation IGKeyInject

+ (instancetype)shared {
    static IGKeyInject *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [IGKeyInject new]; });
    return s;
}

+ (void)load {
    // 崩溃信息写到 App Caches，下次打开日志页会读出来
    NSString *dir = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (dir.length) {
        NSString *p = [dir stringByAppendingPathComponent:@"ig_crash.log"];
        strncpy(gIGCrashPath, [p fileSystemRepresentation], sizeof(gIGCrashPath) - 1);
    }
    NSSetUncaughtExceptionHandler(&IGExceptionHandler);
    signal(SIGSEGV, IGSignalHandler);
    signal(SIGBUS, IGSignalHandler);
    signal(SIGABRT, IGSignalHandler);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[self shared] install];
    });
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _logBuffer = [NSMutableString string];
        [self appendLog:@"模块已注入，等待登录态…"];
        // 读取上次崩溃记录
        if (gIGCrashPath[0]) {
            NSData *d = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:gIGCrashPath]];
            if (d.length) {
                NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
                if (s.length) {
                    [self appendLog:[NSString stringWithFormat:@"=== 上次崩溃 ===\n%@", s]];
                    [@"" writeToFile:[NSString stringWithUTF8String:gIGCrashPath]
                          atomically:YES encoding:NSUTF8StringEncoding error:nil];
                }
            }
        }
    }
    return self;
}

#pragma mark - 日志

- (NSString *)logText {
    @synchronized (self.logBuffer) {
        return [self.logBuffer copy];
    }
}

- (void)appendLog:(NSString *)line {
    if (!line) return;
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"HH:mm:ss";
    NSString *stamp = [df stringFromDate:[NSDate date]];
    NSString *entry = [NSString stringWithFormat:@"[%@] %@\n", stamp, line];
    @synchronized (self.logBuffer) {
        [self.logBuffer appendString:entry];
        if (self.logBuffer.length > 200000) {
            [self.logBuffer deleteCharactersInRange:NSMakeRange(0, self.logBuffer.length - 150000)];
        }
    }
    NSLog(@"[IGKeyInject] %@", line);
}

/// 诊断写入文件（真机 NSLog 会被 <private> 遮蔽，文件不会）。
/// 路径：Caches/ig_diag.log，爱思「文件共享/App 容器」可直接导出。
- (void)diag:(NSString *)msg {
    if (!msg) return;
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"HH:mm:ss.SSS";
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [df stringFromDate:[NSDate date]], msg];
    @synchronized (self.logBuffer) {
        [self.logBuffer appendString:line];
    }
    if (!gIGCrashPath[0]) return;
    NSString *dir = [[NSString stringWithUTF8String:gIGCrashPath] stringByDeletingLastPathComponent];
    NSString *p = [dir stringByAppendingPathComponent:@"ig_diag.log"];
    int fd = open([p fileSystemRepresentation], O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        const char *s = [line UTF8String];
        write(fd, s, strlen(s));
        close(fd);
    }
}

#pragma mark - 会话读取（JSON / plist / 全量扫描）

- (NSDictionary *)parseSessionValue:(id)raw {
    if ([raw isKindOfClass:[NSDictionary class]]) return raw;
    NSData *data = nil;
    if ([raw isKindOfClass:[NSData class]]) data = raw;
    else if ([raw isKindOfClass:[NSString class]]) data = [(NSString *)raw dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return nil;

    NSError *e = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&e];
    if ([obj isKindOfClass:[NSDictionary class]]) return obj;

    e = nil;
    obj = [NSPropertyListSerialization propertyListWithData:data
                                                    options:NSPropertyListImmutable
                                                     format:NULL error:&e];
    return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

- (NSDictionary *)findSession {
    NSArray *keys = @[@"chery.session.v1", @"chery.session", @"session", @"Session", @"userInfo"];
    NSArray *suites = @[@"com.lu6618.cherycar.shared", @"group.com.lu6618.cherycar", @"com.lu6618.cherycar"];
    NSMutableArray *stores = [NSMutableArray arrayWithObject:[NSUserDefaults standardUserDefaults]];
    for (NSString *name in suites) {
        NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:name];
        if (d) [stores addObject:d];
    }

    for (NSUserDefaults *store in stores) {
        for (NSString *key in keys) {
            NSDictionary *d = [self parseSessionValue:[store objectForKey:key]];
            if (d) return d;
        }
        NSDictionary *all = [store dictionaryRepresentation];
        for (NSString *key in all) {
            NSDictionary *d = [self parseSessionValue:all[key]];
            if (d && (d[@"phone"] || d[@"mobile"] || d[@"vin"] || d[@"asdId"])) return d;
        }
    }
    return nil;
}

- (NSString *)pick:(NSArray *)keys from:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    for (NSString *key in keys) {
        id v = dict[key];
        if ([v isKindOfClass:[NSString class]] && [v length] > 0) return v;
        if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v stringValue];
    }
    id user = dict[@"user"];
    if ([user isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in keys) {
            id v = ((NSDictionary *)user)[key];
            if ([v isKindOfClass:[NSString class]] && [v length] > 0) return v;
            if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v stringValue];
        }
    }
    return nil;
}

- (void)collectParams {
    NSDictionary *s = [self findSession] ?: @{};
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    NSString *uid = [ud stringForKey:@"ig.overrideUserId"]
                  ?: [self pick:@[@"asdId", @"dtspId", @"userId", @"uid", @"id"] from:s]
                  ?: IG_FALLBACK_USERID;
    NSString *mobile = [ud stringForKey:@"ig.overrideMobile"]
                     ?: [self pick:@[@"phone", @"mobile", @"Mobile", @"userPhone", @"telephone"] from:s]
                     ?: IG_FALLBACK_MOBILE;
    NSString *vin = [ud stringForKey:@"ig.overrideVin"]
                  ?: [self pick:@[@"vin", @"VIN", @"vinCode", @"vehicleVin"] from:s]
                  ?: IG_FALLBACK_VIN;
    NSString *ble = [ud stringForKey:@"ig.overrideBleId"] ?: IG_FALLBACK_BLEID;

    BOOL changed = ![uid isEqualToString:self.currentUserId] ||
                   ![mobile isEqualToString:self.currentMobile] ||
                   ![vin isEqualToString:self.currentVin];
    self.currentUserId = uid;
    self.currentMobile = mobile;
    self.currentVin = vin;
    self.currentBleId = ble;

    if (changed) {
        [self appendLog:[NSString stringWithFormat:@"读到账号 user=%@ mobile=%@ vin=%@", uid, mobile, vin]];
        self.bound = NO;
        self.started = NO;
    }
}

#pragma mark - 安装 UI

- (void)install {
    [self installBluetoothButton];
    [self collectParams];

    if (![IGKeyModule isAvailable]) {
        [self appendLog:@"框架未加载：IngeekDK / Ares 缺失或签名无效"];
        return;
    }

    [IGKeyModule shared].delegate = self;
    self.autoTimer = [NSTimer scheduledTimerWithTimeInterval:2.0
                                                      target:self
                                                    selector:@selector(autoTick)
                                                    userInfo:nil
                                                     repeats:YES];
    [self autoTick];
}

#pragma mark - 图标定位 / 状态外观

/// 递归收集宿主 window 视图树里所有"看起来像右上角圆形图标按钮"的视图。
/// 这个 App 用 SwiftUI 自定义顶栏，没有 UINavigationBar，只能按几何特征找。
- (void)collectTappableViews:(UIView *)v into:(NSMutableArray *)out {
    for (UIView *s in v.subviews) {
        BOOL tappable = [s isKindOfClass:[UIControl class]] ||
                        s.gestureRecognizers.count > 0 ||
                        s.userInteractionEnabled;
        if (tappable) [out addObject:s];
        [self collectTappableViews:s into:out];
    }
}

/// 找右上角那个设置齿轮（圆形、约 26~44pt、位于顶部 1/4 且靠右），作为对齐参照。
- (CGRect)anchorFrameInScene:(UIWindowScene *)scene {
    for (UIWindow *win in scene.windows) {
        if (win == self.floatWindow || win.hidden) continue;
        UIView *root = win.rootViewController.view;
        if (!root) continue;
        NSMutableArray *cands = [NSMutableArray new];
        [self collectTappableViews:root into:cands];
        CGFloat W = win.bounds.size.width;
        CGFloat H = win.bounds.size.height;
        CGRect best = (CGRect){0,0,0,0};
        for (UIView *v in cands) {
            if (v.hidden || v.alpha < 0.05) continue;
            CGRect f = [v convertRect:v.bounds toView:win];
            if (f.size.width < 24 || f.size.width > 46) continue;
            if (f.size.height < 24 || f.size.height > 46) continue;
            // 接近正方形（圆形图标）
            if (fabs(f.size.width - f.size.height) > 8) continue;
            // 右上角区域：x 在后 40%、y 在顶部 22%
            if (f.origin.x < W * 0.60) continue;
            if (f.origin.y > H * 0.22) continue;
            // 取最靠右的那个
            if (best.size.width == 0 || f.origin.x > best.origin.x) best = f;
        }
        if (best.size.width > 0) return best;
    }
    return (CGRect){0,0,0,0};
}

/// 未连接=灰色呼吸闪烁，连接成功=蓝色常亮。
- (void)applyButtonAppearance {
    UIButton *b = self.floatButton;
    if (!b) return;
    BOOL connected = (self.currentState == IGKeyStateConnected);
    [b.layer removeAllAnimations];
    b.alpha = 1.0;
    if (connected) {
        b.tintColor = [UIColor systemBlueColor];
        b.backgroundColor = [UIColor colorWithWhite:0.12 alpha:0.90];
    } else {
        b.tintColor = [UIColor lightGrayColor];
        b.backgroundColor = [UIColor colorWithWhite:0.20 alpha:0.72];
        // 必须带 AllowUserInteraction：否则无限循环动画期间 UIKit 默认禁用
        // 视图交互，按钮在呼吸闪烁时完全点不动（这正是点不开日志页的根因）。
        [UIView animateWithDuration:0.9
                              delay:0.0
                            options:UIViewAnimationOptionCurveEaseInOut |
                                    UIViewAnimationOptionRepeat |
                                    UIViewAnimationOptionAutoreverse |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:^{ b.alpha = 0.5; }
                         completion:nil];
    }
}

- (void)placeButtonInScene:(UIWindowScene *)scene {
    UIButton *b = self.floatButton;
    if (!b || !self.floatWindow) return;
    CGFloat side = b.frame.size.width;
    CGRect anchor = [self anchorFrameInScene:scene];
    CGFloat x, y;
    if (anchor.size.width > 0) {
        // 找到设置齿轮：放它左边紧邻、垂直居中对齐
        y = anchor.origin.y + (anchor.size.height - side) / 2;
        x = anchor.origin.x - side - 6;
    } else {
        // 找不到：一律右上角固定位置，绝不放左上角（那里是车款下拉框）。
        // 设置齿轮通常在右边缘内 16pt，直径 ~34pt，y 约在安全区下方 14pt。
        x = self.floatWindow.bounds.size.width - side - 62;
        y = self.floatWindow.safeAreaInsets.top + 12;
    }
    b.frame = CGRectMake(x, y, side, side);
}

- (void)installBluetoothButton {
    if (self.floatButton) return;
    UIWindowScene *scene = nil;
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]] &&
            sc.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)sc;
            break;
        }
    }
    if (!scene) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self installBluetoothButton]; });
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

    CGFloat side = 30;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = CGRectMake(0, 0, side, side);
    b.layer.cornerRadius = side / 2;
    UIImage *img = [UIImage systemImageNamed:@"key.fill"];
    if (!img) img = [UIImage systemImageNamed:@"key"];
    if (img) [b setImage:img forState:UIControlStateNormal];
    else [b setTitle:@"🔑" forState:UIControlStateNormal];
    b.accessibilityLabel = @"钥匙日志";
    b.userInteractionEnabled = YES;
    [b addTarget:self action:@selector(openLog) forControlEvents:UIControlEventTouchUpInside];
    // 双保险：UIControl 事件若被动画吞掉，手势仍可触发。
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openLog)];
    [b addGestureRecognizer:tap];
    [w addSubview:b];
    self.floatButton = b;
    [self diag:@"图标已安装，绑定 openLog"];
    [self placeButtonInScene:scene];
    [self applyButtonAppearance];
    w.hidden = NO;

    // 导航栏稍后才布局完成，延迟再对齐一次
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self placeButtonInScene:scene]; });
}

#pragma mark - 全自动流程

- (void)autoTick {
    self.tickCount++;
    @try {
        [self autoTickInner];
    } @catch (NSException *e) {
        [self appendLog:[NSString stringWithFormat:@"自动流程异常：%@ | %@（已跳过本次，继续重试）",
                         e.name, e.reason ?: @""]];
    }
}

- (void)autoTickInner {
    [self collectParams];

    IGKeyModule *m = [IGKeyModule shared];
    if (!self.bound) {
        [m bindAccountWithUserId:self.currentUserId mobile:self.currentMobile];
        [m bindVehicleWithVin:self.currentVin bleId:self.currentBleId];
        self.bound = YES;
        [self appendLog:@"已绑定账号与车辆，准备初始化"];
    }

    if (!self.started) {
        if (m.state == IGKeyStateReady || m.state == IGKeyStateActivated || m.state == IGKeyStateConnected) {
            self.started = YES;
        } else if (m.state != IGKeyStateInitializing) {
            [self appendLog:@"初始化 SDK…"];
            __weak typeof(self) weakSelf = self;
            [m startWithCompletion:^(NSError *error) {
                __strong typeof(weakSelf) self = weakSelf;
                if (!self) return;
                if (error) {
                    [self appendLog:[NSString stringWithFormat:@"初始化失败：%@", error.localizedDescription]];
                    self.started = NO;
                } else {
                    self.started = YES;
                    [self appendLog:@"SDK 初始化完成"];
                }
            }];
        }
        return;
    }

    BOOL hasKey = NO;
    @try {
        hasKey = [m hasLocalKey];
    } @catch (NSException *e) {
        [self appendLog:[NSString stringWithFormat:@"查询本机钥匙异常：%@ | %@", e.name, e.reason ?: @""]];
        hasKey = NO;
    }
    [self appendLog:[NSString stringWithFormat:@"本机钥匙状态：%@", hasKey ? @"有" : @"无"]];

    if (!hasKey) {
        if (self.activating) return;
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - self.lastActivateTry < 30) return;
        self.lastActivateTry = now;
        self.activating = YES;
        [self appendLog:@"本机无钥匙，尝试自动激活（需要在车旁）…"];
        __weak typeof(self) weakSelf = self;
        [m activateInCarWithCompletion:^(NSError *error) {
            __strong typeof(weakSelf) self = weakSelf;
            self.activating = NO;
            if (!self) return;
            [self appendLog:error ? [NSString stringWithFormat:@"激活未成功：%@", error.localizedDescription]
                                   : @"本机钥匙已生成"];
        }];
        return;
    }

    if (m.state != IGKeyStateConnected) {
        if (self.connecting) return;
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - self.lastConnectTry < 15) return;
        self.lastConnectTry = now;
        self.connecting = YES;
        [self appendLog:@"尝试自动连接车辆…"];
        __weak typeof(self) weakSelf = self;
        [m connectWithCompletion:^(NSError *error) {
            __strong typeof(weakSelf) self = weakSelf;
            self.connecting = NO;
            if (!self) return;
            if (!error) {
                self.currentState = IGKeyStateConnected;
                [self applyButtonAppearance];
            }
            [self appendLog:error ? [NSString stringWithFormat:@"连接未成功：%@", error.localizedDescription]
                                   : @"车辆已连接，蓝牙钥匙可用"];
        }];
    }
}

#pragma mark - 日志页（独立窗口，不依赖宿主 VC 层级）

/// 取当前前台场景。日志页用它自己的 window 显示，避免 SwiftUI 自定义顶栏下
/// 找宿主 VC present 失败（这正是图标版点不开日志页的根因）。
- (UIWindowScene *)foregroundScene {
    for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
        if ([sc isKindOfClass:[UIWindowScene class]] &&
            sc.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)sc;
        }
    }
    return nil;
}

/// 连接状态摘要，放进 alert 标题，用户点图标立刻能看到是否连上。
- (NSString *)statusSummary {
    IGKeyModule *m = [IGKeyModule shared];
    NSString *conn = (self.currentState == IGKeyStateConnected) ? @"已连接" : @"未连接";
    NSString *key = @"?";
    @try { key = [m hasLocalKey] ? @"有" : @"无"; } @catch (__unused NSException *e) {}
    return [NSString stringWithFormat:@"蓝牙钥匙：%@\n本机钥匙：%@\nSDK 状态：%ld",
            conn, key, (long)m.state];
}

- (void)openLog {
    [self diag:@">>> openLog 被调用"];
    [self appendLog:@"[点击] 打开日志页"];

    NSString *title = [self statusSummary];
    NSString *body = [self logText];
    if (body.length > 1200) body = [body substringFromIndex:body.length - 1200];

    // 首选：复用中文版验证过能弹的路径——浮窗自己的 rootVC 弹 Alert。
    UIViewController *host = self.floatWindow.rootViewController;
    if (host && !host.presentedViewController) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                    message:body
                                                             preferredStyle:UIAlertControllerStyleAlert];
        [ac addAction:[UIAlertAction actionWithTitle:@"刷新" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            __weak typeof(self) ws = self;
            // 先关掉当前 Alert 再重开，否则 presentedViewController 非空会走兜底窗口。
            [host dismissViewControllerAnimated:NO completion:^{
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    [ws openLog];
                });
            }];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
        [host presentViewController:ac animated:YES completion:^{
            [self diag:@"Alert 弹出成功（浮窗 rootVC）"];
        }];
        [self diag:@"已调用 present（浮窗 rootVC）"];
        return;
    }

    // 兜底：独立窗口显示完整日志页。
    [self diag:[NSString stringWithFormat:@"浮窗 rootVC 不可用，走独立窗口 host=%@", host ?: @"nil"]];
    if (self.logWindow && !self.logWindow.hidden) {
        [self.logWindow makeKeyAndVisible];
        return;
    }
    UIWindowScene *scene = [self foregroundScene];
    if (!scene) {
        [self diag:@"兜底失败：未找到前台场景"];
        return;
    }
    UIWindow *w = [[UIWindow alloc] initWithWindowScene:scene];
    w.windowLevel = UIWindowLevelAlert + 2;
    w.backgroundColor = [UIColor systemBackgroundColor];
    IGLogViewController *logVC = [IGLogViewController new];
    logVC.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(closeLog)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:logVC];
    w.rootViewController = nav;
    self.logWindow = w;
    [w makeKeyAndVisible];
    [self diag:@"独立日志窗口已显示"];
}

- (void)closeLog {
    self.logWindow.hidden = YES;
    self.logWindow = nil;
    [self appendLog:@"[点击] 日志页已关闭"];
}

#pragma mark - IGKeyModuleDelegate

- (void)keyModule:(IGKeyModule *)module didChangeState:(IGKeyState)state error:(NSError *)error {
    self.currentState = state;
    [self applyButtonAppearance];
    [self appendLog:[NSString stringWithFormat:@"状态变化：%ld%@", (long)state,
                     error ? [NSString stringWithFormat:@"：%@", error.localizedDescription] : @""]];
}

- (void)keyModule:(IGKeyModule *)module didLog:(NSString *)line level:(NSInteger)level {
    [self appendLog:line];
}

- (void)keyModuleDidFinishPairing:(IGKeyModule *)module {
    self.activating = NO;
    [self appendLog:@"配对完成，本机钥匙已写入"];
}

- (void)keyModule:(IGKeyModule *)module didReceivePairCode:(NSString *)code vin:(NSString *)vin {
    [self appendLog:[NSString stringWithFormat:@"配对码：%@（VIN %@）", code, vin ?: @"-"]];
}

- (void)keyModule:(IGKeyModule *)module didReceiveCommandResult:(id)response error:(NSError *)error {
    [self appendLog:[NSString stringWithFormat:@"指令结果：%@ %@", response ?: @"-", error ?: @""]];
}

@end
