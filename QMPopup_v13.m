// ============================================================================
// QMPopup_v13.m —— 按原包 RemotePopup.dylib 的结构实现
//
// 编译开关：
//   QM_USE_REAL_SDK   —— 用真 iOS SDK（CI），跳过 stub 补充声明
//   QM_ENABLE_MOTION  —— 启用 CoreMotion 轻微 3D 倾斜
//   QM_CFG_REMOTE     —— 配置从远程 JSON 拉取（失败可回退内置）
//   QM_CFG_NO_BUILTIN —— 编译期剔除内置文案，二进制不留写死配置
// ============================================================================

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#if QM_ENABLE_MOTION
#import <CoreMotion/CoreMotion.h>
#endif
#import <QuartzCore/QuartzCore.h>
#ifndef QM_USE_REAL_SDK
#import "UIKitExt.h"
#import "QMExt13.h"
#endif
#import "qm_logo.h"

// ============================================================================
// 一、纯 libSystem 日志
// ============================================================================
#ifdef QM_USE_REAL_SDK
#import <stdio.h>
#import <unistd.h>
#import <dlfcn.h>
#import <stdarg.h>
#import <objc/runtime.h>
#else
extern int    open(const char *, int, ...);
extern long   write(int, const void *, unsigned long);
extern int    snprintf(char *, unsigned long, const char *, ...);
extern int    vsnprintf(char *, unsigned long, const char *, __builtin_va_list);
extern void  *dlsym(void *, const char *);
extern char  *getenv(const char *);
extern char  *strncpy(char *, const char *, unsigned long);
extern int    getpid(void);
#endif

#define QM_RTLD ((void *)-2L)

static int g_pfd = -1;

static const char *qm_home(void) {
    static char dir[512];
    static int inited = 0;
    if (inited) return dir[0] ? dir : 0;
    inited = 1; dir[0] = 0;
    void *fn = dlsym(QM_RTLD, "NSHomeDirectory");
    if (fn) {
        const char *h = ((const char *(*)(void))fn)();
        if (h) { strncpy(dir, h, 511); dir[511] = 0; }
    }
    if (!dir[0]) {
        const char *t = getenv("HOME");
        if (t) { strncpy(dir, t, 511); dir[511] = 0; }
    }
    return dir[0] ? dir : 0;
}

static void qm_log_open(void) {
    if (g_pfd >= 0) return;
    const char *h = qm_home();
    if (!h) return;
    char p[640];
    snprintf(p, sizeof(p), "%s/Documents/qm_popup.log", h);
    g_pfd = open(p, 0x601 /*O_WRONLY|O_CREAT|O_TRUNC*/, 0644);
    if (g_pfd < 0) {
        snprintf(p, sizeof(p), "%s/qm_popup.log", h);
        g_pfd = open(p, 0x601, 0644);
    }
}

static void qm_log(const char *fmt, ...) {
    if (g_pfd < 0) return;
    char b[1024];
    int n = 0;
    b[n++] = '['; n += snprintf(b + n, sizeof(b) - n, "%d", getpid()); b[n++] = ']'; b[n++] = ' ';
    __builtin_va_list ap;
    __builtin_va_start(ap, fmt);
    int m = vsnprintf(b + n, sizeof(b) - n - 2, fmt, ap);
    __builtin_va_end(ap);
    if (m > 0) n += m;
    b[n++] = '\n';
    write(g_pfd, b, (unsigned long)n);
}

// ============================================================================
// 二、配置 schema
//    enabled / revision / frequency{interval, everyN} /
//    brand{title, message, color, avatar} /
//    buttons[{title, color, url, dismiss}] / footer
// ============================================================================
static NSString *const QM_HOME_URL  = @"https://www.heiruan.com.cn/";
static NSString *const QM_GROUP_URL = @"http://qm.qq.com/cgi-bin/qm/qr?_wv=1027&k=4jV8xF0eRM5L_Gfzz4j_g3tPdCKLkwiK&authKey=vlrMFsRuAE66uVChJ4m0ltrfuKD%2FpYOrCZhZQkGF9vG%2BaGbTVa6hSVM3D4Ol%2BYL&noverify=0&group_code=468044271";
static NSString *const QM_BUY_URL   = @"https://www.heiruan.com.cn/shop/detail/cert";
static NSString *const QM_CONFIG_URL = @"https://www.heiruan.com.cn/api/popup.json";

static NSString *const QM_SHOWN_KEY = @"qm.popup.v13.shown";
static NSString *const QM_COUNT_KEY = @"qm.popup.v13.launchCount";

static NSDictionary *QMBuiltinConfig(void) {
#if QM_CFG_NO_BUILTIN
    // 纯远程构建：整段内置文案在编译期被排除，二进制里不留任何写死配置
    return nil;
#else
    NSMutableDictionary *brand = [NSMutableDictionary dictionary];
    [brand setObject:@"黑软 iPA" forKey:@"title"];
    [brand setObject:@"欢迎使用黑软 iPA\n如有需要请点击下方按钮" forKey:@"message"];
    [brand setObject:@"#D66920" forKey:@"color"];
    [brand setObject:@"" forKey:@"avatar"];

    NSMutableArray *btns = [NSMutableArray array];

    NSMutableDictionary *b1 = [NSMutableDictionary dictionary];
    [b1 setObject:@"进入官网" forKey:@"title"];
    [b1 setObject:@"#D66920" forKey:@"color"];
    [b1 setObject:QM_HOME_URL forKey:@"url"];
    [b1 setObject:[NSNumber numberWithBool:YES] forKey:@"dismiss"];
    [btns addObject:b1];

    NSMutableDictionary *b2 = [NSMutableDictionary dictionary];
    [b2 setObject:@"加入交流群" forKey:@"title"];
    [b2 setObject:@"#2F86D9" forKey:@"color"];
    [b2 setObject:QM_GROUP_URL forKey:@"url"];
    [b2 setObject:[NSNumber numberWithBool:YES] forKey:@"dismiss"];
    [btns addObject:b2];

    NSMutableDictionary *b3 = [NSMutableDictionary dictionary];
    [b3 setObject:@"购买证书" forKey:@"title"];
    [b3 setObject:@"#2DC25B" forKey:@"color"];
    [b3 setObject:QM_BUY_URL forKey:@"url"];
    [b3 setObject:[NSNumber numberWithBool:YES] forKey:@"dismiss"];
    [btns addObject:b3];

    NSMutableDictionary *freq = [NSMutableDictionary dictionary];
    [freq setObject:@"once" forKey:@"interval"];

    NSMutableDictionary *cfg = [NSMutableDictionary dictionary];
    [cfg setObject:[NSNumber numberWithBool:YES] forKey:@"enabled"];
    [cfg setObject:@"idst-2026-12" forKey:@"revision"];
    [cfg setObject:brand forKey:@"brand"];
    [cfg setObject:btns forKey:@"buttons"];
    [cfg setObject:freq forKey:@"frequency"];
    [cfg setObject:@"All Rights Reserved By heiruan.com.cn" forKey:@"footer"];
    return cfg;
#endif
}

// ============================================================================
// 三、小工具
// ============================================================================
static UIColor *QMColorHex(NSString *hex) {
    if (!hex || [hex length] == 0) return [UIColor colorWithRed:0.84 green:0.41 blue:0.13 alpha:1.0];
    NSString *s = [hex hasPrefix:@"#"] ? [hex substringFromIndex:1] : hex;
    unsigned long v = 0;
    const char *p = [s UTF8String];
    if (!p) return [UIColor colorWithRed:0.84 green:0.41 blue:0.13 alpha:1.0];
    while (*p) {
        char c = *p++;
        v <<= 4;
        if (c >= '0' && c <= '9') v |= (unsigned long)(c - '0');
        else if (c >= 'a' && c <= 'f') v |= (unsigned long)(c - 'a' + 10);
        else if (c >= 'A' && c <= 'F') v |= (unsigned long)(c - 'A' + 10);
        else return [UIColor colorWithRed:0.84 green:0.41 blue:0.13 alpha:1.0];
    }
    return [UIColor colorWithRed:((v >> 16) & 0xff) / 255.0
                           green:((v >> 8) & 0xff) / 255.0
                            blue:(v & 0xff) / 255.0
                           alpha:1.0];
}

static CGFloat QMTextHeight(UILabel *label, CGFloat width) {
    if (width < 1) width = 1;
    CGSize sz = [label sizeThatFits:CGSizeMake(width, 100000.0)];
    CGFloat h = sz.height;
    if (h < 1) {
        CGFloat fs = 14.0;
        NSUInteger n = [[label text] length];
        CGFloat per = width / (fs * 0.6);
        if (per < 1) per = 1;
        NSUInteger lines = (NSUInteger)((double)n / (double)per) + 1;
        h = (CGFloat)lines * fs * 1.4;
    }
    return h + 0.5;
}

static CGFloat QMConfigHeight(NSDictionary *cfg, CGFloat width) {
    NSDictionary *brand = cfg ? [cfg objectForKey:@"brand"] : nil;
    NSString *msg = brand ? [brand objectForKey:@"message"] : nil;
    CGFloat innerW = width - 40.0;

    CGFloat h = 22.0;
    h += 64.0 + 12.0;
    h += 18.0 + 6.0;
    NSUInteger n = [msg length];
    CGFloat per = innerW / (17.0 * 0.62);
    if (per < 1) per = 1;
    NSUInteger lines = (NSUInteger)((double)n / (double)per) + 1;
    h += (CGFloat)lines * 24.0 + 6.0;
    h += 6.0;

    NSArray *btns = cfg ? [cfg objectForKey:@"buttons"] : nil;
    NSUInteger bn = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    if (bn > 0) h += (CGFloat)bn * 46.0 + (CGFloat)(bn - 1) * 10.0;
    h += 6.0 + 34.0 + 30.0;
    h += 16.0 + 16.0;
    return h < 200.0 ? 200.0 : h;
}

// ============================================================================
// 四、QMCardPresentation
// ============================================================================
@protocol QMPopupConfigProviding
- (id)config;
@end

@interface QMCardPresentation : UIPresentationController
@end

@implementation QMCardPresentation

- (CGRect)frameOfPresentedViewInContainerView {
    UIView *container = [self containerView];
    if (!container) return CGRectZero;
    CGRect b = [container bounds];
    CGFloat w = b.size.width - 32.0;
    if (w > 380.0) w = 380.0;
    if (w < 200.0) w = 200.0;

    NSDictionary *cfg = nil;
    UIViewController *vc = [self presentedViewController];
    if (vc && [vc respondsToSelector:@selector(config)]) cfg = [(id<QMPopupConfigProviding>)vc config];
    CGFloat h = QMConfigHeight(cfg, w);

    if (h > b.size.height - 40.0) h = b.size.height - 40.0;
    CGFloat x = (b.size.width - w) * 0.5;
    CGFloat y = (b.size.height - h) * 0.5;
    if (y < 0) y = 0;
    return CGRectMake(x, y, w, h);
}

- (void)containerViewWillLayoutSubviews {
    UIView *pv = [self presentedView];
    if (!pv) return;
    pv.frame = [self frameOfPresentedViewInContainerView];
    CALayer *l = [pv layer];
    if (l) [l setCornerRadius:18.0];
    [pv setClipsToBounds:YES];
}

- (void)presentationTransitionWillBegin {
    UIView *container = [self containerView];
    if (!container) return;
    [container setBackgroundColor:[UIColor colorWithWhite:0.0 alpha:0.16]];
}

- (BOOL)shouldRemovePresentersView {
    return NO;
}

@end

// ============================================================================
// 五、QMCardTransition
// ============================================================================
@interface QMCardTransition : NSObject <UIViewControllerTransitioningDelegate>
@end

@implementation QMCardTransition

- (UIPresentationController *)presentationControllerForPresentedViewController:(UIViewController *)presented
                                                      presentingViewController:(UIViewController *)presenting
                                                          sourceViewController:(UIViewController *)source {
    qm_log("TRANSITION 请求 presentationController");
    return [[QMCardPresentation alloc] initWithPresentedViewController:presented
                                              presentingViewController:presenting];
}

@end

// ============================================================================
// 六、QMPopup
// ============================================================================
@interface QMPopup : UIViewController
@property (nonatomic, copy)   void (^closed)(void);
@property (nonatomic, strong) NSDictionary *config;
@property (nonatomic, strong) UIView       *cardView;
@property (nonatomic, strong) UIImageView  *iconView;
@property (nonatomic, strong) UILabel      *brandLabel;
@property (nonatomic, strong) UILabel      *headlineLabel;
@property (nonatomic, strong) UILabel      *noticeLabel;
@property (nonatomic, strong) UILabel      *footerLabel;
@property (nonatomic, strong) NSMutableArray *buttonURLs;
- (void)layoutCard;
@end

@implementation QMPopup

- (void)viewDidLoad {
    [super viewDidLoad];
    qm_log("POPUP viewDidLoad");

    NSDictionary *cfg   = self.config;
    NSDictionary *brand = cfg ? [cfg objectForKey:@"brand"] : nil;
    NSString *colorHex  = brand ? [brand objectForKey:@"color"] : nil;
    UIColor  *accent    = QMColorHex(colorHex);

    UIView *v = [self view];
    [v setBackgroundColor:[UIColor colorWithWhite:1.0 alpha:1.0]];
    CALayer *vl = [v layer];
    if (vl) [vl setCornerRadius:18.0];
    [v setClipsToBounds:YES];

    UIImageView *icon = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 64, 64)];
    {
        UIImage *img = nil;
        NSData *d = [[NSData alloc] initWithBase64EncodedString:QM_LOGO_B64 options:0];
        if (d && [d respondsToSelector:@selector(length)] && [d length] > 0) img = [UIImage imageWithData:d];
        if (img) [icon setImage:img];
        [icon setContentMode:UIViewContentModeScaleAspectFill];
        [icon setClipsToBounds:YES];
        CALayer *il = [icon layer];
        if (il) [il setCornerRadius:16.0];
        [v addSubview:icon];
    }

    UILabel *brandLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
    {
        NSString *t = brand ? [brand objectForKey:@"title"] : nil;
        [brandLabel setText:(t ? t : @"")];
        [brandLabel setFont:[UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium]];
        [brandLabel setTextColor:accent];
        [brandLabel setTextAlignment:NSTextAlignmentCenter];
        [brandLabel setAdjustsFontSizeToFitWidth:YES];
        [v addSubview:brandLabel];
    }

    UILabel *headline = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
    {
        NSString *t = brand ? [brand objectForKey:@"message"] : nil;
        [headline setText:(t ? t : @"")];
        [headline setNumberOfLines:0];
        [headline setTextAlignment:NSTextAlignmentCenter];
        [headline setFont:[UIFont systemFontOfSize:17.0 weight:UIFontWeightMedium]];
        [headline setTextColor:[UIColor colorWithRed:0.16 green:0.13 blue:0.10 alpha:1.0]];
        [v addSubview:headline];
    }

    UILabel *notice = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
    {
        [notice setText:@""];
        [notice setNumberOfLines:0];
        [notice setTextAlignment:NSTextAlignmentCenter];
        [notice setFont:[UIFont systemFontOfSize:13.0]];
        [notice setTextColor:[UIColor colorWithRed:0.48 green:0.42 blue:0.36 alpha:1.0]];
        [v addSubview:notice];
    }

    NSArray *btns = cfg ? [cfg objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    self.buttonURLs = [NSMutableArray array];

    CGFloat btnH = 46.0;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        NSString *title = bd ? [bd objectForKey:@"title"] : nil;
        NSString *cu = bd ? [bd objectForKey:@"url"] : nil;
        [btn setTitle:(title ? title : @"") forState:UIControlStateNormal];
        [btn setTitleColor:[UIColor colorWithWhite:1.0 alpha:1.0] forState:UIControlStateNormal];
        UILabel *tl = [btn titleLabel];
        if (tl) {
            [tl setFont:[UIFont systemFontOfSize:16.0 weight:UIFontWeightMedium]];
            [tl setAdjustsFontSizeToFitWidth:YES];
        }
        [btn setBackgroundColor:QMColorHex(bd ? [bd objectForKey:@"color"] : nil)];
        CALayer *bl = [btn layer];
        if (bl) [bl setCornerRadius:12.0];
        [btn setTag:(NSInteger)i];
        [btn addTarget:self action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
        [btn setFrame:CGRectMake(20, 0, 10, btnH)];
        [v addSubview:btn];
        [self.buttonURLs addObject:(cu ? cu : @"")];
    }

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    {
        [closeBtn setTitle:@"关闭" forState:UIControlStateNormal];
        [closeBtn setTitleColor:[UIColor colorWithRed:0.55 green:0.55 blue:0.55 alpha:1.0]
                       forState:UIControlStateNormal];
        UILabel *cl = [closeBtn titleLabel];
        if (cl) [cl setFont:[UIFont systemFontOfSize:14.0]];
        [closeBtn addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
        [closeBtn setFrame:CGRectMake(20, 0, 10, 36)];
        [v addSubview:closeBtn];
    }

    UILabel *footer = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
    {
        NSString *t = cfg ? [cfg objectForKey:@"footer"] : nil;
        [footer setText:(t ? t : @"")];
        [footer setNumberOfLines:0];
        [footer setTextAlignment:NSTextAlignmentCenter];
        [footer setFont:[UIFont systemFontOfSize:11.0]];
        [footer setTextColor:[UIColor colorWithRed:0.66 green:0.61 blue:0.56 alpha:1.0]];
        [v addSubview:footer];
    }

    self.cardView      = v;
    self.iconView      = icon;
    self.brandLabel    = brandLabel;
    self.headlineLabel = headline;
    self.noticeLabel   = notice;
    self.footerLabel   = footer;

    [self setModalInPresentation:YES];

    [self layoutCard];
    qm_log("POPUP viewDidLoad 完成，按钮数=%d", (int)n);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutCard];
}

- (void)layoutCard {
    UIView *v = [self view];
    if (!v) return;
    CGRect b = [v bounds];
    CGFloat W = b.size.width;
    if (W < 60.0) { qm_log("POPUP layoutCard 跳过：宽度未就绪 %.1f", W); return; }
    CGFloat padX = 20.0;
    CGFloat innerW = W - padX * 2;
    CGFloat y = 22.0;

    UIImageView *icon = self.iconView;
    if (icon) {
        [icon setFrame:CGRectMake((W - 64.0) * 0.5, y, 64.0, 64.0)];
        y += 64.0 + 12.0;
    }
    UILabel *brand = self.brandLabel;
    if (brand) {
        CGFloat h = 18.0;
        [brand setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 6.0;
    }
    UILabel *headline = self.headlineLabel;
    if (headline) {
        CGFloat h = QMTextHeight(headline, innerW);
        [headline setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 6.0;
    }
    UILabel *notice = self.noticeLabel;
    if (notice && [[notice text] length] > 0) {
        CGFloat h = QMTextHeight(notice, innerW);
        [notice setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 8.0;
    } else if (notice) {
        [notice setFrame:CGRectMake(padX, y, innerW, 0)];
    }
    y += 6.0;

    NSUInteger n = self.buttonURLs ? [self.buttonURLs count] : 0;
    CGFloat btnH = 46.0, btnGap = 10.0;
    NSArray *subs = [v subviews];
    NSUInteger k = 0;
    for (NSUInteger i = 0; i < [subs count]; i++) {
        id sv = [subs objectAtIndexedSubscript:i];
        if (![sv isKindOfClass:[UIButton class]]) continue;
        if (k < n) {
            [sv setFrame:CGRectMake(padX, y, innerW, btnH)];
            y += btnH + btnGap;
            k++;
        } else {
            [sv setFrame:CGRectMake(padX, y + 2.0, innerW, 34.0)];
        }
    }
    y += 30.0;

    UILabel *footer = self.footerLabel;
    if (footer) {
        CGFloat h = QMTextHeight(footer, innerW);
        [footer setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 16.0;
    }
    qm_log("POPUP layoutCard 内容高度=%.1f (卡片宽=%.1f)", y, W);
}

- (void)open:(id)sender {
    NSInteger tag = 0;
    if ([sender respondsToSelector:@selector(tag)]) tag = [sender tag];
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    if (!btns || tag < 0 || (NSUInteger)tag >= [btns count]) {
        qm_log("OPEN tag=%d 越界", (int)tag);
        return;
    }
    NSDictionary *bd = [btns objectAtIndexedSubscript:(NSUInteger)tag];
    NSString *us = bd ? [bd objectForKey:@"url"] : nil;
    if (!us || [us length] == 0) { qm_log("OPEN tag=%d 无 url", (int)tag); [self close]; return; }

    NSURL *u = [NSURL URLWithString:us];
    NSString *scheme = u ? [[u scheme] lowercaseString] : nil;
    if (!scheme || [scheme length] == 0) {
        qm_log("OPEN tag=%d url 非法", (int)tag);
        [self close];
        return;
    }
    qm_log("OPEN tag=%d scheme=%s", (int)tag, [scheme UTF8String]);
    [[UIApplication sharedApplication] openURL:u options:nil completionHandler:nil];

    id dv = bd ? [bd objectForKey:@"dismiss"] : nil;
    BOOL dismiss = dv ? [dv boolValue] : YES;
    if (dismiss) [self close];
}

- (void)close {
    void (^cb)(void) = self.closed;
    qm_log("POPUP close，closed block=%p", cb);
    if (cb) cb();
}

@end

// ============================================================================
// 七、QMDeviceOverlay
// ============================================================================
static NSString *const QM_ORIENT_KEY = @"UIDeviceOrientationDidChangeNotification";

@interface QMDeviceOverlay : UIViewController
@property (nonatomic, strong) QMPopup *card;
#if QM_ENABLE_MOTION
@property (nonatomic, strong) CMMotionManager *motion;
#endif
@property (nonatomic, strong) UIView *container;
@property (nonatomic) NSInteger physical;
@property (nonatomic) double tiltX;
@property (nonatomic) double tiltY;
- (void)deviceChanged:(id)n;
- (void)removeOverlay;
@end

@implementation QMDeviceOverlay

- (void)viewDidLoad {
    [super viewDidLoad];
    qm_log("OVERLAY viewDidLoad");

    UIView *v = [self view];
    [v setBackgroundColor:[UIColor colorWithWhite:0.0 alpha:0.16]];
    [v setUserInteractionEnabled:YES];

    QMPopup *card = self.card ? self.card : [[QMPopup alloc] init];
    self.card = card;

    [self addChildViewController:card];
    [v addSubview:[card view]];
    [card didMoveToParentViewController:self];

    UIView *cv = [card view];
    CALayer *cl = [cv layer];
    if (cl) [cl setCornerRadius:18.0];
    [cv setClipsToBounds:YES];

    UIDevice *dev = [UIDevice currentDevice];
    self.physical = dev ? [dev orientation] : 1;

#if QM_ENABLE_MOTION
    CMMotionManager *mm = [[CMMotionManager alloc] init];
    self.motion = mm;
    [mm setAccelerometerUpdateInterval:0.12];
    if ([mm isAccelerometerAvailable]) {
        __weak QMDeviceOverlay *weakSelf = self;
        [mm startAccelerometerUpdatesToQueue:[NSOperationQueue mainQueue]
                                withHandler:^(CMAccelerometerData *d, NSError *err) {
            QMDeviceOverlay *ss = weakSelf;
            if (!ss || !d) return;
            CMAcceleration a = [d acceleration];
            ss.tiltX = a.x;
            ss.tiltY = a.y;
            UIView *pv = [ss view];
            if (pv) [pv setNeedsLayout];
        }];
    }
    qm_log("OVERLAY 加速度计=%d", (int)[mm isAccelerometerAvailable]);
#endif
    [dev beginGeneratingDeviceOrientationNotifications];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(deviceChanged:)
                                                 name:QM_ORIENT_KEY
                                               object:nil];

    [v setNeedsLayout];
    [v layoutIfNeeded];
}

- (void)deviceChanged:(id)n {
    UIDevice *dev = [UIDevice currentDevice];
    if (dev) self.physical = [dev orientation];
    UIView *v = [self view];
    if (v) {
        [UIView animateWithDuration:0.2 animations:^{
            [v setNeedsLayout];
            [v layoutIfNeeded];
        }];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *v = [self view];
    if (!v) return;
    CGRect b = [v bounds];
    CGFloat W = b.size.width;
    if (W < 60.0 || b.size.height < 80.0) return;

    QMPopup *card = self.card;
    UIView *cv = card ? [card view] : nil;
    if (!cv) return;

    CGFloat w = W - 32.0;
    if (w > 380.0) w = 380.0;
    if (w < 200.0) w = 200.0;

    CGFloat h = QMConfigHeight([card config], w);
    if (h > b.size.height - 40.0) h = b.size.height - 40.0;

    [cv setFrame:CGRectMake((W - w) * 0.5, (b.size.height - h) * 0.5, w, h)];
    [card layoutCard];

#if QM_ENABLE_MOTION
    double ax = self.tiltY;
    double ay = self.tiltX;
    if (ax > 0.5) ax = 0.5;
    if (ax < -0.5) ax = -0.5;
    if (ay > 0.5) ay = 0.5;
    if (ay < -0.5) ay = -0.5;
    CALayer *l = [cv layer];
    if (l) {
        CATransform3D t = CATransform3DMakeRotation(ax * 0.18, 0.0, 1.0, 0.0);
        [l setTransform:t];
        (void)ay;
    }
#endif
    qm_log("OVERLAY 布局 card=(%.1f,%.1f,%.1f,%.1f)", cv.frame.origin.x, cv.frame.origin.y,
           cv.frame.size.width, cv.frame.size.height);
}

- (void)removeOverlay {
    qm_log("OVERLAY removeOverlay");
#if QM_ENABLE_MOTION
    CMMotionManager *mm = self.motion;
    if (mm) { [mm stopAccelerometerUpdates]; self.motion = nil; }
#endif
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [[UIDevice currentDevice] endGeneratingDeviceOrientationNotifications];
    QMPopup *card = self.card;
    if (card) {
        [card willMoveToParentViewController:nil];
        [[card view] removeFromSuperview];
        [card removeFromParentViewController];
        self.card = nil;
    }
}

@end

// ============================================================================
// 八、QMManager
// ============================================================================
@interface QMManager : NSObject
@property (nonatomic, strong) NSDictionary *config;
@property (nonatomic, strong) UIWindow *displayWindow;
@property (nonatomic, strong) QMPopup *popup;
@property (nonatomic, strong) QMDeviceOverlay *overlay;
@property (nonatomic, strong) QMCardTransition *transition;
@property (nonatomic) BOOL shownThisLaunch;
@property (nonatomic) BOOL loading;
@property (nonatomic) NSInteger retryCount;
+ (instancetype)shared;
- (BOOL)valid:(NSDictionary *)cfg;
- (id)activeScene;
- (void)show:(NSDictionary *)cfg;
- (void)poll;
- (void)teardown;
@end

static QMManager *g_manager = nil;

@implementation QMManager

+ (instancetype)shared {
    if (!g_manager) g_manager = [[QMManager alloc] init];
    return g_manager;
}

- (id)activeScene {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return nil;
    NSSet *scenes = [app connectedScenes];
    if (!scenes) return nil;
    NSArray *arr = [scenes allObjects];
    id fallback = nil;
    for (NSUInteger i = 0; i < [arr count]; i++) {
        id s = [arr objectAtIndexedSubscript:i];
        if (![s isKindOfClass:objc_getClass("UIWindowScene")]) continue;
        NSInteger st = [s activationState];
        if (st == UISceneActivationStateForegroundActive) return s;
        if (st == UISceneActivationStateForegroundInactive) fallback = s;
    }
    return fallback;
}

- (BOOL)valid:(NSDictionary *)cfg {
    if (!cfg) return NO;
    id en = [cfg objectForKey:@"enabled"];
    if (en && ![en boolValue]) return NO;
    id brand = [cfg objectForKey:@"brand"];
    if (!brand) return NO;
    id msg = [brand objectForKey:@"message"];
    if (!msg || [msg length] == 0) return NO;
    id btns = [cfg objectForKey:@"buttons"];
    if (!btns || [btns count] == 0) return NO;
    return YES;
}

- (void)teardown {
    qm_log("MANAGER teardown");
    if (self.overlay) { [self.overlay removeOverlay]; self.overlay = nil; }
    UIWindow *w = self.displayWindow;
    if (w) {
        [w setHidden:YES];
        [w setRootViewController:nil];
        self.displayWindow = nil;
    }
    self.popup = nil;
    self.transition = nil;
}

- (void)show:(NSDictionary *)cfg {
    if (![self valid:cfg]) {
        qm_log("MANAGER show 配置无效，跳过");
        [[UIPasteboard generalPasteboard] setString:@"QM15-E1 配置校验未通过"];
        return;
    }

    [self teardown];

    id scene = [self activeScene];
    if (!scene) {
        if (self.retryCount < 20) {
            self.retryCount++;
            qm_log("MANAGER 暂无前台 scene，第 %d 次重试", (int)self.retryCount);
            char _b[96];
            snprintf(_b, sizeof(_b), "QM15-2 等待App进前台(第%d次重试)", (int)self.retryCount);
            [[UIPasteboard generalPasteboard] setString:[NSString stringWithUTF8String:_b]];
            __weak QMManager *ws = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                QMManager *ss = ws;
                if (ss) [ss show:cfg];
            });
        } else {
            qm_log("MANAGER 重试 20 次仍无前台 scene，放弃");
        }
        return;
    }

    CGRect bounds = [UIScreen mainScreen].bounds;
    UIWindow *win = [[UIWindow alloc] initWithWindowScene:scene];
    if (!win) {
        qm_log("MANAGER 建 window 失败");
        [[UIPasteboard generalPasteboard] setString:@"QM15-E3 UIWindow创建失败"];
        return;
    }
    [win setFrame:bounds];
    [win setBackgroundColor:[UIColor clearColor]];
    [win setWindowLevel:UIWindowLevelAlert + 1];

    QMPopup *popup = [[QMPopup alloc] init];
    popup.config = cfg;
    __weak QMManager *weakSelf = self;
    popup.closed = ^{
        QMManager *ss = weakSelf;
        if (ss) [ss teardown];
    };

    QMDeviceOverlay *ov = [[QMDeviceOverlay alloc] init];
    ov.card = popup;

    [win setRootViewController:ov];
    [win makeKeyAndVisible];
    [win layoutIfNeeded];

    qm_log("MANAGER window hidden=%d key=%d frame=(%.0f,%.0f,%.0f,%.0f) level=%.0f",
           (int)[win isHidden], (int)[win isKeyWindow],
           win.frame.origin.x, win.frame.origin.y,
           win.frame.size.width, win.frame.size.height, [win windowLevel]);

    self.displayWindow = win;
    self.overlay = ov;
    self.popup = popup;
    self.retryCount = 0;

    qm_log("MANAGER 已挂载 window=0x%lx level=%.0f", (unsigned long)win, [win windowLevel]);
    {
        char _pb[192];
        UIView *cv1 = [popup view];
        snprintf(_pb, sizeof(_pb), "QM15-OK win h=%d key=%d %.0fx%.0f card=%.0fx%.0f",
                 (int)[win isHidden], (int)[win isKeyWindow],
                 win.frame.size.width, win.frame.size.height,
                 cv1 ? cv1.frame.size.width : 0.0, cv1 ? cv1.frame.size.height : 0.0);
        [[UIPasteboard generalPasteboard] setString:[NSString stringWithUTF8String:_pb]];
    }

    self.shownThisLaunch = YES;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:YES forKey:QM_SHOWN_KEY];
    [d synchronize];
}

- (void)poll {
    if (self.loading) return;
    self.loading = YES;
    NSURL *u = [NSURL URLWithString:QM_CONFIG_URL];
    if (!u) { self.loading = NO; return; }
    qm_log("MANAGER poll 开始 %s", [QM_CONFIG_URL UTF8String]);
    self.loading = NO;
}

@end

// ============================================================================
// 九、构造：dylib 被 dyld 加载后执行
// ============================================================================
static void qm_show_with_cfg(NSDictionary *cfg) {
    if (!cfg) {
        qm_log("POPUP 无可用配置，放弃弹出");
        [[UIPasteboard generalPasteboard] setString:@"QM15-E8 无可用配置，未弹窗"];
        return;
    }
    QMManager *m = [QMManager shared];
    m.config = cfg;

    // ---- 频率策略：完全由配置的 frequency 决定，改 JSON 即生效，无需重发 dylib ----
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];

    // 本次启动只统计一次（3s 兜底可能重复调用本函数）
    static int g_launchCounted = 0;
    NSInteger launchCount = (NSInteger)[d integerForKey:QM_COUNT_KEY];
    if (!g_launchCounted) {
        g_launchCounted = 1;
        launchCount += 1;
        [d setInteger:launchCount forKey:QM_COUNT_KEY];
        [d synchronize];
    }

    NSDictionary *freq = [cfg objectForKey:@"frequency"];
    NSString *interval = nil;
    NSInteger everyN = 1;
    if (freq && [freq isKindOfClass:[NSDictionary class]]) {
        id iv = [freq objectForKey:@"interval"];
        if (iv && [iv isKindOfClass:[NSString class]]) interval = (NSString *)iv;
        id en = [freq objectForKey:@"everyN"];
        if (en && [en respondsToSelector:@selector(integerValue)]) everyN = [en integerValue];
    }
    if (!interval) interval = @"once";
    if (everyN < 1) everyN = 1;

    BOOL shouldShow = YES;
    if ([interval isEqualToString:@"always"]) {
        shouldShow = YES;
    } else if ([interval isEqualToString:@"everyN"]) {
        shouldShow = (((launchCount - 1) % everyN) == 0);
    } else {
        shouldShow = ([d boolForKey:QM_SHOWN_KEY] == NO);
    }

    qm_log("POPUP 频率 interval=%s everyN=%d launch=%d shown=%d -> %s",
           [interval UTF8String], (int)everyN, (int)launchCount,
           (int)[d boolForKey:QM_SHOWN_KEY], shouldShow ? "弹" : "跳过");

    if (!shouldShow) {
        [[UIPasteboard generalPasteboard] setString:@"QM15-SKIP 按频率策略跳过（本次不弹）"];
        return;
    }

    id rev = [cfg objectForKey:@"revision"];
    qm_log("POPUP 准备弹出 rev=%s", rev ? [[rev description] UTF8String] : "-");
    [m show:cfg];
}

#if QM_CFG_REMOTE
static NSArray *qm_cfg_urls(void) {
    static NSArray *a = nil;
    if (!a) {
        a = [[NSArray alloc] initWithObjects:
             @"https://www.heiruan.com.cn/popup.json",
             @"https://cdn.jsdelivr.net/gh/zh275401879-pixel/heiruan-popup-build@main/popup.json",
             @"https://raw.githubusercontent.com/zh275401879-pixel/heiruan-popup-build/main/popup.json",
             nil];
    }
    return a;
}

static NSDictionary *qm_normalize(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *d = (NSDictionary *)obj;
    id inner = [d objectForKey:@"data"];
    if (inner && [inner isKindOfClass:[NSDictionary class]]) d = (NSDictionary *)inner;

    if ([d objectForKey:@"brand"]) return d;

    id msgObj = [d objectForKey:@"msg"];
    id btnsObj = [d objectForKey:@"btns"];
    if (!msgObj && !btnsObj) return nil;

    NSMutableDictionary *brand = [NSMutableDictionary dictionary];
    id t = [d objectForKey:@"title"];
    [brand setObject:(t ? t : @"") forKey:@"title"];
    [brand setObject:(msgObj ? msgObj : @"") forKey:@"message"];
    id c = [d objectForKey:@"color"];
    [brand setObject:(c ? c : @"#D66920") forKey:@"color"];

    NSMutableArray *bs = [NSMutableArray array];
    if ([btnsObj isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)btnsObj;
        for (NSUInteger i = 0; i < [arr count]; i++) {
            id b = [arr objectAtIndexedSubscript:i];
            if (![b isKindOfClass:[NSDictionary class]]) continue;
            NSString *bt = [b objectForKey:@"t"];
            NSString *bv = [b objectForKey:@"v"];
            NSString *ba = [b objectForKey:@"a"];
            if (!bt && !bv) continue;
            NSMutableDictionary *nb = [NSMutableDictionary dictionary];
            [nb setObject:(bt ? bt : @"") forKey:@"title"];
            [nb setObject:@"#D66920" forKey:@"color"];
            BOOL isURL = (!ba || [ba isEqualToString:@"url"]);
            [nb setObject:(isURL && bv ? bv : @"") forKey:@"url"];
            [nb setObject:[NSNumber numberWithBool:YES] forKey:@"dismiss"];
            [bs addObject:nb];
        }
    }

    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    [out setObject:brand forKey:@"brand"];
    [out setObject:bs forKey:@"buttons"];
    id f = [d objectForKey:@"footer"];
    [out setObject:(f ? f : @"") forKey:@"footer"];
    [out setObject:[NSNumber numberWithBool:YES] forKey:@"enabled"];
    id rv = [d objectForKey:@"revision"];
    if (!rv) rv = [d objectForKey:@"version"];
    if (rv) [out setObject:rv forKey:@"revision"];
    id fq = [d objectForKey:@"frequency"];
    if (fq) [out setObject:fq forKey:@"frequency"];
    return out;
}

static void qm_try_url(NSUInteger idx) {
    NSArray *urls = qm_cfg_urls();
    if (idx >= [urls count]) {
        qm_log("CFG 全部地址均失败");
#if QM_CFG_NO_BUILTIN
        [[UIPasteboard generalPasteboard] setString:@"QM15-E9 远程配置全失败（无内置兜底，未弹）"];
        qm_log("POPUP 纯远程模式无配置，结束");
#else
        [[UIPasteboard generalPasteboard] setString:@"QM15-FBK 远程失败，改用内置配置"];
        qm_log("POPUP 回退到内置配置");
        qm_show_with_cfg(QMBuiltinConfig());
#endif
        return;
    }

    NSString *us = [urls objectAtIndexedSubscript:idx];
    qm_log("CFG 拉取[%d] %s", (int)idx, [us UTF8String]);
    NSURL *u = [NSURL URLWithString:us];
    if (!u) { qm_try_url(idx + 1); return; }

    NSURLRequest *req = [NSURLRequest requestWithURL:u
                                         cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                     timeoutInterval:5.0];
    NSURLSession *sess = [NSURLSession sharedSession];
    NSURLSessionDataTask *task =
        [sess dataTaskWithRequest:req
                completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = 0;
        if (resp && [resp respondsToSelector:@selector(statusCode)]) {
            code = [(NSHTTPURLResponse *)resp statusCode];
        }
        NSUInteger len = data ? [data length] : 0;
        qm_log("CFG 响应[%d] http=%d bytes=%d", (int)idx, (int)code, (int)len);
        if (err) qm_log("CFG 错误[%d] %s", (int)idx, [[err localizedDescription] UTF8String]);

        NSDictionary *cfg = nil;
        if (len > 0 && code >= 200 && code < 300) {
            NSError *jerr = nil;
            id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jerr];
            if (obj) {
                cfg = qm_normalize(obj);
                if (!cfg) qm_log("CFG 结构不识别[%d]", (int)idx);
            } else {
                qm_log("CFG JSON 解析失败[%d]", (int)idx);
            }
        }

        if (cfg) {
            qm_log("CFG 使用远程配置[%d] 成功", (int)idx);
            dispatch_async(dispatch_get_main_queue(), ^{
                qm_show_with_cfg(cfg);
            });
        } else {
            qm_try_url(idx + 1);
        }
    }];
    [task resume];
}
#endif

static void qm_show_now(void) {
#if QM_CFG_REMOTE
    qm_try_url(0);
#else
    qm_show_with_cfg(QMBuiltinConfig());
#endif
}

__attribute__((constructor))
static void qm_popup_init(void) {
    qm_log_open();
    qm_log("=== POPUP MODULE v15 STARTED pid=%d ===", getpid());

    dispatch_async(dispatch_get_main_queue(), ^{
        [[UIPasteboard generalPasteboard] setString:@"QM15-1 插件已被dyld加载"];
    });

    [[NSNotificationCenter defaultCenter]
        addObserverForName:@"UIApplicationDidFinishLaunchingNotification"
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        qm_log("POPUP 收到 didFinishLaunching");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            qm_show_now();
        });
    }];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        QMManager *m = [QMManager shared];
        if (!m.displayWindow) {
            qm_log("POPUP 兜底触发（3s 后仍无窗口）");
            qm_show_now();
        }
    });
}
