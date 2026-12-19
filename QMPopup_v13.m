// ============================================================================
// QMPopup_v13.m —— 严格按原包 RemotePopup.dylib 的结构实现
//
// 原包（WasteCat.app/RemotePopup.dylib，177,168 B，thin arm64，minos 13.0）的形态：
//   LC_LOAD_DYLIB × 8 具名绑定（UIKit / Foundation / CoreMotion / QuartzCore /
//   CoreGraphics / libobjc.A / libSystem.B / CoreFoundation），
//   bind opcode 的 ordinal 分布 {1:29, 2:11, 3:1, 6:16, 7:9, 8:12}，无扁平查找。
//
// 本文件逐一对齐它的五个类与调用链：
//
//   RPCardPresentation : UIPresentationController   -> QMCardPresentation
//       -frameOfPresentedViewInContainerView   卡片在容器里的矩形
//       -containerViewWillLayoutSubviews       给 presentedView 落 frame + 圆角
//       -presentationTransitionWillBegin       containerView 铺 colorWithWhite:0 alpha:0.16
//       -shouldRemovePresentersView            返回 NO（保留宿主视图）
//
//   RPCardTransition                              -> QMCardTransition
//       -presentationControllerForPresentedViewController:presentingViewController:sourceViewController:
//
//   RPPopup : UIViewController                    -> QMPopup
//       -viewDidLoad   白底圆角卡片，内部自上而下：
//                      iconView / brandLabel / headlineLabel / noticeLabel /
//                      buttons（主按钮 + 关闭按钮）/ footerLabel
//       -open:         按 button.tag 取 buttons[tag][url]，校验 scheme 后 openURL
//       -close         只做一件事：调用 self.closed block（销毁权不在自己手上）
//       closed         copy block 属性
//
//   RPDeviceOverlay : UIViewController             -> QMDeviceOverlay
//       -viewDidLoad          遮罩 colorWithWhite:0 alpha:0.16 + 把卡片作为 childVC 挂上
//       -deviceChanged:       设备方向变化
//       -viewDidLayoutSubviews 卡片居中 + 按加速度做轻微 3D 倾斜
//       -removeOverlay        停加速度计、移除通知、拆父子关系
//
//   RPManager                                     -> QMManager
//       +shared / -valid: / -show: / -poll
//       -show:  拆旧窗口 -> 找前台 active 的 UIWindowScene -> 建 UIWindow
//               -> 透明 rootViewController -> windowLevel -> 建 card -> present
//       -poll   后台刷新远程配置（失败不影响本次弹出）
//
// 与原包的差异（仅两处，均不影响上面这张结构表）：
//   1) 布局用 frame 手算，不用 AutoLayout/UIStackView —— 编译环境无 iOS SDK，
//      anchor/constraint 需要大量类型声明，手算更稳；视图类型、嵌套关系、
//      添加顺序与原包一致。
//   2) 配置默认走内置字典，-poll 拉到远程配置后只更新「下次」使用的配置，
//      不阻塞本次弹出（原包是拉到才弹）。
// ============================================================================

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#if QM_ENABLE_MOTION
#import <CoreMotion/CoreMotion.h>
#endif
#import <QuartzCore/QuartzCore.h>
// 真 iOS SDK（GitHub Actions macos runner）下 QM_USE_REAL_SDK 已定义：
// 系统 SDK 头文件齐全，跳过 stub 补充声明，避免 duplicate interface 冲突。
#ifndef QM_USE_REAL_SDK
#import "UIKitExt.h"
#import "QMExt13.h"
#endif
#import "qm_logo.h"

// ============================================================================
// 一、纯 libSystem 日志（不依赖 UIKit，dylib 一被加载就能落盘）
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
// 二、配置
//
// 原则：
//   - 正常路径：全部内容来自 API，dylib 不写业务文案
//   - 兜底路径：API 不可用且无缓存时，用「常青入口」——固定 4 个按钮，
//     保证用户任何情况下都能进官网/买证书/加群/复制源
// ============================================================================

// 配置 API 地址（新站）。appKey 运行时读宿主 bundleIdentifier，禁止写死（一份 dylib 通吃所有宿主）。
static NSString *const QM_API_BASE   = @"https://www.heiruan.com.cn";
static NSString *const QM_API_PATH   = @"/api/popup/config";

// 兜底常青入口地址
static NSString *const QM_SITE_URL   = @"https://www.heiruan.com.cn/";
static NSString *const QM_BUY_URL    = @"https://www.heiruan.com.cn/shop/detail/cert";
static NSString *const QM_GROUP_URL  = @"http://qm.qq.com/cgi-bin/qm/qr?_wv=1027&k=4jV8xF0eRM5L_Gfzz4j_g3tPdCKLkwiK&authKey=vlrMFsRuAE66uVChJ4m0ltrfuKD%2FpYOrCZhZQkGF9vG%2BaGbTVa6hSVM3D4Ol%2BYL&noverify=0&group_code=468044271";
// 软件源地址：仅用于「复制」动作，不跳转。待确认后替换。
static NSString *const QM_SOURCE_URL = @"https://www.heiruan.com.cn/";

static NSString *const QM_SHOWN_KEY = @"qm.popup.v13.shown";
static NSString *const QM_COUNT_KEY = @"qm.popup.v13.launchCount";

static NSMutableDictionary *QMBtn(NSString *title, NSString *color,
                                  NSString *action, NSString *url, BOOL dismiss) {
    NSMutableDictionary *b = [NSMutableDictionary dictionary];
    [b setObject:(title ? title : @"") forKey:@"title"];
    [b setObject:(color ? color : @"") forKey:@"color"];
    [b setObject:(action ? action : @"close") forKey:@"action"];
    [b setObject:(url ? url : @"") forKey:@"url"];
    [b setObject:[NSNumber numberWithBool:dismiss] forKey:@"dismiss"];
    return b;
}

// 兜底：4 个常青入口（橙 2 + 蓝 2），「复制软件源」只复制不跳转
static NSDictionary *QMFallbackConfig(void) {
    NSMutableDictionary *brand = [NSMutableDictionary dictionary];
    // 2026-12-14 字段语义：title=主标题 / message=正文 / subtitle=副标题
    [brand setObject:@"黑软iPA-免费软件源" forKey:@"title"];
    [brand setObject:@"欢迎使用黑软软件源" forKey:@"message"];
    [brand setObject:@"" forKey:@"subtitle"];
    [brand setObject:@"#D66920" forKey:@"color"];
    [brand setObject:@"" forKey:@"avatar"];

    NSMutableArray *btns = [NSMutableArray array];
    [btns addObject:QMBtn(@"黑软官网",   @"#D66920", @"url",  QM_SITE_URL,   YES)];
    [btns addObject:QMBtn(@"购买证书",   @"#D66920", @"url",  QM_BUY_URL,    YES)];
    [btns addObject:QMBtn(@"进交流群",   @"#2F86D9", @"url",  QM_GROUP_URL,  YES)];
    [btns addObject:QMBtn(@"复制软件源", @"#2F86D9", @"copy", QM_SOURCE_URL, NO)];

    NSMutableDictionary *freq = [NSMutableDictionary dictionary];
    // 兜底不受频率限制：API 挂掉时每次启动都应能看到应急入口
    [freq setObject:@"always" forKey:@"interval"];

    NSMutableDictionary *cfg = [NSMutableDictionary dictionary];
    [cfg setObject:[NSNumber numberWithBool:YES] forKey:@"enabled"];
    [cfg setObject:@"fallback" forKey:@"revision"];
    [cfg setObject:brand forKey:@"brand"];
    [cfg setObject:btns forKey:@"buttons"];
    [cfg setObject:freq forKey:@"frequency"];
    // 关闭按钮下方灰色小字（UI 规范 caption 11px / t3 灰）
    [cfg setObject:@"我们为爱发电  一切应用资源官网免费使用！" forKey:@"footer"];
    return cfg;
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

// UILabel 量高：真实 UIKit 的 sizeThatFits:，失败时按行高兜底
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

// ---- 文本估算（与 QMTextHeight 同口径，用于 QMConfigHeight 预排）----
static NSUInteger QMEstLines(NSString *s, CGFloat width, CGFloat fs) {
    NSUInteger n = [s length];
    if (n == 0) return 0;
    CGFloat per = width / (fs * 0.62);
    if (per < 1) per = 1;
    return (NSUInteger)((double)n / (double)per) + 1;
}
static CGFloat QMEstTextH(NSString *s, CGFloat width, CGFloat fs, CGFloat mul) {
    if ([s length] == 0) return 0.0;
    return (CGFloat)QMEstLines(s, width, fs) * fs * mul + 4.0;
}
static NSString *QMStr(NSDictionary *d, NSString *k) {
    if (!d) return @"";
    id v = [d objectForKey:k];
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    return v ? [v description] : @"";
}
static NSInteger QMTpl(NSDictionary *cfg) {
    id t = cfg ? [cfg objectForKey:@"tpl"] : nil;
    if (t && [t respondsToSelector:@selector(integerValue)]) {
        NSInteger v = [t integerValue];
        if (v >= 0 && v <= 4) return v;
    }
    return 0;
}
static UIImageView *QMLogoView(CGFloat size, CGFloat radius) {
    UIImageView *icon = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, size, size)];
    UIImage *img = nil;
    NSData *d = [[NSData alloc] initWithBase64EncodedString:QM_LOGO_B64 options:0];
    if (d && [d length] > 0) img = [UIImage imageWithData:d];
    if (img) [icon setImage:img];
    [icon setContentMode:UIViewContentModeScaleAspectFill];
    [icon setClipsToBounds:YES];
    CALayer *il = [icon layer];
    if (il) [il setCornerRadius:radius];
    return icon;
}
static UIImage *QMBase64Image(NSString *b64) {
    if ([b64 length] == 0) return nil;
    NSString *s = b64;
    NSRange r = [s rangeOfString:@","];
    if (r.location != NSNotFound && r.location + 1 < [s length]) s = [s substringFromIndex:r.location + 1];
    NSData *d = [[NSData alloc] initWithBase64EncodedString:s options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (!d || [d length] == 0) return nil;
    UIImage *img = [UIImage imageWithData:d];
    return img;
}
static CAGradientLayer *QMGradient(NSArray *hexes, CGFloat radius) {
    NSMutableArray *cols = [NSMutableArray array];
    for (NSUInteger i = 0; i < [hexes count]; i++) {
        [cols addObject:(id)[QMColorHex([hexes objectAtIndexedSubscript:i]) CGColor]];
    }
    CAGradientLayer *g = [CAGradientLayer layer];
    [g setColors:cols];
    [g setStartPoint:CGPointMake(0.5, 0.0)];
    [g setEndPoint:CGPointMake(0.5, 1.0)];
    [g setCornerRadius:radius];
    return g;
}

// 卡片高度估算：presentationController 与 overlay 共用同一个函数，
// 保证「给 presentedView 的矩形」和「卡片内部排版」用的是同一套尺寸。
// 2026-12-14 v2：按 5 套【独立布局】分别估算：
//   0 iOS弹窗(白卡双按钮并排) / 1 红包(福字+通栏金CTA) / 2 公告卡(浮图标+纵向按钮)
//   3 底部抽屉(拖动条+海报位+黑按钮) / 4 应用信息卡(绿红双按钮+我知道了)
// 卡片高度估算：与 5 套独立布局一一对应（2026-12-14 v3 按设计图重写）
static CGFloat QMConfigHeight(NSDictionary *cfg, CGFloat width) {
    NSDictionary *brand = cfg ? [cfg objectForKey:@"brand"] : nil;
    NSString *title  = QMStr(brand, @"title");
    NSString *sub    = QMStr(brand, @"subtitle");
    NSString *msg    = QMStr(brand, @"message");
    NSString *footer = QMStr(cfg, @"footer");
    NSInteger tpl = QMTpl(cfg);
    NSArray *btns = cfg ? [cfg objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;

    // 主按钮 / 取消类按钮拆分（取消类统一排在最后）
    NSUInteger mainCount = 0, closeCount = 0;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        NSString *act = QMStr(bd, @"action");
        NSString *ttl = QMStr(bd, @"title");
        BOOL isClose = ([act isEqualToString:@"close"] || [ttl rangeOfString:@"取消"].location != NSNotFound);
        if (isClose) closeCount++; else mainCount++;
    }

    switch (tpl) {
        case 1: { // 红包：福字 + 通栏金色 CTA
            CGFloat iw = width - 36.0;
            CGFloat h = 22.0 + 44.0 + 12.0;
            h += QMEstTextH(title, iw, 20.0, 1.35) + 6.0;
            h += QMEstTextH(sub, iw, 12.0, 1.35) + 5.0;
            h += QMEstTextH(msg, iw, 11.0, 1.5) + 16.0;
            if (n > 1) h += (CGFloat)(n - 1) * 36.0 + (CGFloat)(n - 2 > 0 ? n - 2 : 0) * 8.0;
            if (n > 0) h += 46.0 + 12.0;
            h += QMEstTextH(footer, iw, 9.5, 1.3) + 12.0;
            return h < 210.0 ? 210.0 : h;
        }
        case 2: { // 公告卡：半悬浮图标 + 纵向单列按钮 + 居中取消
            CGFloat iw = width - 36.0;
            CGFloat h = 34.0;
            h += QMEstTextH(title, iw, 17.0, 1.35) + 5.0;
            h += QMEstTextH(sub, iw, 12.0, 1.35) + 10.0;
            h += QMEstTextH(msg, iw, 12.5, 1.6) + 16.0;
            if (mainCount > 0) h += (CGFloat)mainCount * 44.0 + (CGFloat)(mainCount - 1) * 10.0;
            if (closeCount > 0) h += 14.0 + 40.0;
            h += QMEstTextH(footer, iw, 9.5, 1.3) + 10.0;
            return h < 230.0 ? 230.0 : h;
        }
        case 3: { // 底部抽屉：拖动条 + 海报 + 统一黑底按钮
            CGFloat iw = width - 32.0;
            CGFloat h = 10.0 + 4.0 + 14.0;
            h += 132.0 + 14.0;
            h += QMEstTextH(title, iw, 16.0, 1.35) + 6.0;
            h += QMEstTextH(sub, iw, 11.5, 1.35) + 5.0;
            h += QMEstTextH(msg, iw, 11.0, 1.5) + 16.0;
            if (mainCount > 0) h += (CGFloat)mainCount * 48.0 + (CGFloat)(mainCount - 1) * 10.0;
            if (closeCount > 0) h += 2.0 + 24.0;
            h += QMEstTextH(footer, iw, 9.5, 1.3) + 10.0;
            return h < 280.0 ? 280.0 : h;
        }
        case 4: { // 应用信息卡：App 图标 + 绿红双按钮 + 我知道了
            CGFloat iw = width - 36.0;
            CGFloat h = 22.0 + 64.0 + 14.0;
            h += QMEstTextH(title, iw, 19.0, 1.35) + 6.0;
            h += QMEstTextH(sub, iw, 13.0, 1.35) + 7.0;
            h += QMEstTextH(msg, iw, 11.5, 1.5) + 16.0;
            h += 44.0 + 10.0;
            if (n > 2) h += (CGFloat)(n - 2) * 40.0 + (CGFloat)(n - 3 > 0 ? n - 3 : 0) * 8.0;
            h += 4.0 + 24.0;
            h += QMEstTextH(footer, iw, 8.5, 1.3) + 10.0;
            return h < 250.0 ? 250.0 : h;
        }
        default: { // 0 iOS 原生弹窗：深色卡 + 圆形图标 + 双按钮并排
            CGFloat iw = width - 36.0;
            CGFloat h = 20.0 + 56.0 + 13.0;
            h += QMEstTextH(title, iw, 17.0, 1.35) + 5.0;
            h += QMEstTextH(sub, iw, 13.0, 1.35) + 6.0;
            h += QMEstTextH(msg, iw, 13.0, 1.45) + 18.0;
            h += 44.0 + 10.0;
            if (n > 1) h += (CGFloat)(n - 1) * 40.0 + (CGFloat)(n - 2 > 0 ? n - 2 : 0) * 8.0;
            h += QMEstTextH(footer, iw, 9.5, 1.3) + 10.0;
            return h < 210.0 ? 210.0 : h;
        }
    }
}

// ============================================================================
// 四、QMCardPresentation  == 原包 RPCardPresentation
//    职责：只提供「容器内矩形」「遮罩色」「不摘宿主视图」三件事，不持有内容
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

    NSDictionary *cfg = nil;
    UIViewController *vc = [self presentedViewController];
    if (vc && [vc respondsToSelector:@selector(config)]) cfg = [(id<QMPopupConfigProviding>)vc config];
    NSInteger tpl = cfg ? QMTpl(cfg) : 0;

    // 模板 3：底部抽屉 —— 全宽贴底（只有顶部两角圆角）
    if (tpl == 3) {
        CGFloat w3 = b.size.width;
        CGFloat h3 = QMConfigHeight(cfg, w3);
        if (h3 > b.size.height - 40.0) h3 = b.size.height - 40.0;
        return CGRectMake(0, b.size.height - h3, w3, h3);
    }

    CGFloat w = b.size.width - 32.0;
    if (w > 380.0) w = 380.0;
    if (w < 200.0) w = 200.0;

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
    NSDictionary *cfg = nil;
    UIViewController *vc = [self presentedViewController];
    if (vc && [vc respondsToSelector:@selector(config)]) cfg = [(id<QMPopupConfigProviding>)vc config];
    NSInteger tpl = cfg ? QMTpl(cfg) : 0;
    if (l) {
        if (tpl == 3) {
            [l setCornerRadius:16.0];
            if ([l respondsToSelector:@selector(setMaskedCorners:)]) {
                [l setMaskedCorners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner];
            }
        } else {
            [l setCornerRadius:(tpl == 0 ? 12.0 : (tpl == 2 ? 14.0 : 16.0))];
        }
    }
    [pv setClipsToBounds:(tpl == 2 ? NO : YES)];
}

- (void)presentationTransitionWillBegin {
    UIView *container = [self containerView];
    if (!container) return;
    // 原包：containerView.backgroundColor = colorWithWhite:0 alpha:0.16
    [container setBackgroundColor:[UIColor colorWithWhite:0.0 alpha:0.16]];
}

- (BOOL)shouldRemovePresentersView {
    return NO;
}

@end

// ============================================================================
// 五、QMCardTransition  == 原包 RPCardTransition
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
// 六、QMPopup  == 原包 RPPopup
// ============================================================================
// ============================================================================
// 六、QMPopup  == 原包 RPPopup
// ============================================================================
@interface QMPopup : UIViewController
@property (nonatomic, copy)   void (^closed)(void);
@property (nonatomic, strong) NSDictionary *config;
@property (nonatomic, strong) UIView       *iconView;
@property (nonatomic, strong) UILabel      *bannerLabel;
@property (nonatomic, strong) UILabel      *titleLabel;
@property (nonatomic, strong) UILabel      *subtitleLabel;
@property (nonatomic, strong) UILabel      *bodyLabel;
@property (nonatomic, strong) UIButton     *closeButton;
@property (nonatomic, strong) UILabel      *footerLabel;
@property (nonatomic, strong) NSMutableArray *buttonURLs;
@property (nonatomic, strong) NSMutableArray *actionButtons;
@property (nonatomic, strong) CAGradientLayer *bgGradient;
@property (nonatomic, strong) CAGradientLayer *ctaGradient;
@property (nonatomic, strong) UIView       *dragHandle;     // 模板 3 拖动条
@property (nonatomic, strong) UIView       *bannerImageView;// 模板 3 海报图
// 5 套模板各自独立的构建 / 排版入口（不共用拼装逻辑）
- (void)buildTpl0IOSAlert;
- (void)buildTpl1RedPacket;
- (void)buildTpl2Announce;
- (void)buildTpl3BottomSheet;
- (void)buildTpl4AppInfo;
- (void)layoutTpl0IOSAlert;
- (void)layoutTpl1RedPacket;
- (void)layoutTpl2Announce;
- (void)layoutTpl3BottomSheet;
- (void)layoutTpl4AppInfo;
- (void)layoutCard;
// 内部小工具
- (UIColor *)accentColor;
- (UILabel *)qmLabelWithText:(NSString *)text font:(UIFont *)font color:(UIColor *)color;
- (UIButton *)qmButtonWithTitle:(NSString *)title font:(UIFont *)font titleColor:(UIColor *)tc bg:(UIColor *)bg radius:(CGFloat)r;
- (void)qmApplyLineHeight:(UILabel *)l multiple:(CGFloat)mul;
- (NSArray *)qmMainButtonIndexes;
- (NSArray *)qmCancelButtonIndexes;
- (UIColor *)qmBtnBg:(NSDictionary *)bd fallback:(UIColor *)fb;
@end

@implementation QMPopup

// ---------------------------------------------------------------- 内部小工具
- (UIColor *)accentColor {
    NSDictionary *brand = self.config ? [self.config objectForKey:@"brand"] : nil;
    NSString *hex = QMStr(brand, @"color");
    if ([hex length] == 0) hex = @"#D66920";
    return QMColorHex(hex);
}

// 按钮底色三级回退：按钮自带 color（插件管理每个按钮的颜色）
// → 主题色（插件管理「主题色/控制按钮色」，brand.color）→ 模板默认色
- (UIColor *)qmBtnBg:(NSDictionary *)bd fallback:(UIColor *)fb {
    NSString *hex = QMStr(bd, @"color");
    if ([hex length] > 0) {
        qm_log("POPUP 按钮色=按钮配置色 %s", [hex UTF8String]);
        return QMColorHex(hex);
    }
    qm_log("POPUP 按钮色=主题色回退");
    return [self accentColor] ? : fb;
}

- (UILabel *)qmLabelWithText:(NSString *)text font:(UIFont *)font color:(UIColor *)color {
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 10, 10)];
    [l setText:(text ? text : @"")];
    [l setFont:font];
    [l setTextColor:color];
    [l setNumberOfLines:0];
    [l setTextAlignment:NSTextAlignmentCenter];
    [l setLineBreakMode:NSLineBreakByWordWrapping];
    return l;
}

- (UIButton *)qmButtonWithTitle:(NSString *)title font:(UIFont *)font titleColor:(UIColor *)tc bg:(UIColor *)bg radius:(CGFloat)r {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    [btn setTitle:(title ? title : @"") forState:UIControlStateNormal];
    [btn setTitleColor:tc forState:UIControlStateNormal];
    [btn setBackgroundColor:bg];
    UILabel *tl = [btn titleLabel];
    if (tl) {
        [tl setFont:font];
        [tl setAdjustsFontSizeToFitWidth:YES];
        [tl setMinimumScaleFactor:0.8];
    }
    CALayer *bl = [btn layer];
    if (bl) [bl setCornerRadius:r];
    return btn;
}

- (void)qmApplyLineHeight:(UILabel *)l multiple:(CGFloat)mul {
    NSString *t = [l text];
    if (!t || [t length] == 0) return;
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    [ps setLineHeightMultiple:mul];
    NSMutableDictionary *attr = [NSMutableDictionary dictionary];
    [attr setObject:ps forKey:NSParagraphStyleAttributeName];
    [attr setObject:[l font] forKey:NSFontAttributeName];
    [attr setObject:[l textColor] forKey:NSForegroundColorAttributeName];
    [l setAttributedText:[[NSAttributedString alloc] initWithString:t attributes:attr]];
}

/** 主按钮下标（排除取消类） */
- (NSArray *)qmMainButtonIndexes {
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        NSString *act = QMStr(bd, @"action");
        NSString *ttl = QMStr(bd, @"title");
        BOOL isCancel = ([act isEqualToString:@"close"] || [ttl rangeOfString:@"取消"].location != NSNotFound);
        if (!isCancel) [out addObject:@(i)];
    }
    return out;
}

/** 取消类按钮下标（action=close 或文案含「取消」） */
- (NSArray *)qmCancelButtonIndexes {
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    NSMutableArray *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        NSString *act = QMStr(bd, @"action");
        NSString *ttl = QMStr(bd, @"title");
        BOOL isCancel = ([act isEqualToString:@"close"] || [ttl rangeOfString:@"取消"].location != NSNotFound);
        if (isCancel) [out addObject:@(i)];
    }
    return out;
}

// ---------------------------------------------------------------- viewDidLoad
- (void)viewDidLoad {
    [super viewDidLoad];
    qm_log("POPUP viewDidLoad");

    NSDictionary *cfg = self.config;
    NSInteger tpl = QMTpl(cfg);

    self.actionButtons = [NSMutableArray array];
    self.buttonURLs = [NSMutableArray array];

    // ⚠️ 5 套模板各自独立构建（不共用任何拼装逻辑）
    switch (tpl) {
        case 1: [self buildTpl1RedPacket]; break;
        case 2: [self buildTpl2Announce]; break;
        case 3: [self buildTpl3BottomSheet]; break;
        case 4: [self buildTpl4AppInfo]; break;
        default: [self buildTpl0IOSAlert]; break;
    }

    // 模板 3：允许点遮罩关闭（其余模板维持原包行为——只能走按钮）
    [self setModalInPresentation:(tpl != 3)];

    NSArray *btns = cfg ? [cfg objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    [self layoutCard];
    qm_log("POPUP viewDidLoad 完成 tpl=%d 按钮数=%d", (int)tpl, (int)n);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutCard];
}

// ============================================================================
// 模板 0：iOS 原生弹窗（深色卡 + 顶部圆形图标 + 双按钮并排）
// ============================================================================
- (void)buildTpl0IOSAlert {
    UIView *v = [self view];
    NSDictionary *brand = self.config ? [self.config objectForKey:@"brand"] : nil;
    UIColor *accent = [self accentColor];
    UIImage *custom = QMBase64Image(QMStr(brand, @"icon"));

    [v setBackgroundColor:QMColorHex(@"#1C1C1E")];
    CALayer *vl = [v layer];
    if (vl) {
        [vl setCornerRadius:14.0];
        [vl setBorderWidth:1.0];
        [vl setBorderColor:[[UIColor colorWithWhite:1.0 alpha:0.08] CGColor]];
    }
    [v setClipsToBounds:YES];

    // 顶部圆形图标
    UIView *icon = nil;
    if (custom) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:custom];
        [iv setContentMode:UIViewContentModeScaleAspectFill];
        [iv setClipsToBounds:YES];
        CALayer *il = [iv layer];
        if (il) [il setCornerRadius:28.0];
        icon = iv;
    } else {
        UIView *circle = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 56, 56)];
        [circle setBackgroundColor:QMColorHex(@"#2C2C2E")];
        CALayer *cl = [circle layer];
        if (cl) [cl setCornerRadius:28.0];
        UILabel *mg = [self qmLabelWithText:@"📢" font:[UIFont systemFontOfSize:24.0] color:[UIColor whiteColor]];
        [mg setFrame:CGRectMake(0, 0, 56, 56)];
        [circle addSubview:mg];
        icon = circle;
    }
    [v addSubview:icon];
    self.iconView = icon;

    // 标题 / 副标题 / 正文
    NSString *tstr = QMStr(brand, @"title");
    if ([tstr length] == 0) tstr = @"温馨提示";
    UILabel *title = [self qmLabelWithText:tstr font:[UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold] color:[UIColor whiteColor]];
    [v addSubview:title];
    self.titleLabel = title;

    NSString *sstr = QMStr(brand, @"subtitle");
    UILabel *sub = [self qmLabelWithText:sstr font:[UIFont systemFontOfSize:13.0] color:QMColorHex(@"#98989F")];
    [v addSubview:sub];
    self.subtitleLabel = sub;

    UILabel *body = [self qmLabelWithText:QMStr(brand, @"message") font:[UIFont systemFontOfSize:13.0] color:QMColorHex(@"#98989F")];
    [v addSubview:body];
    self.bodyLabel = body;

    // 动作按钮
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        NSString *bt = QMStr(bd, @"title");
        UIButton *btn = [self qmButtonWithTitle:bt font:[UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold]
                                     titleColor:[UIColor whiteColor] bg:[self qmBtnBg:bd fallback:accent] radius:10.0];
        [btn setTag:(NSInteger)i];
        [btn addTarget:self action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
        [v addSubview:btn];
        [self.actionButtons addObject:btn];
        [self.buttonURLs addObject:QMStr(bd, @"url")];
    }

    // 左槽「取消」：灰底白字
    UIButton *cb = [self qmButtonWithTitle:@"取消" font:[UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium]
                                 titleColor:[UIColor whiteColor] bg:QMColorHex(@"#48484A") radius:10.0];
    [cb addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [v addSubview:cb];
    self.closeButton = cb;

    // 页脚
    UILabel *footer = [self qmLabelWithText:QMStr(self.config, @"footer") font:[UIFont systemFontOfSize:9.5] color:QMColorHex(@"#636366")];
    [v addSubview:footer];
    self.footerLabel = footer;
}

- (void)layoutTpl0IOSAlert {
    UIView *v = [self view];
    CGFloat W = [v bounds].size.width;
    CGFloat padX = 18.0;
    CGFloat innerW = W - padX * 2;
    CGFloat y = 20.0;

    if (self.iconView) {
        [self.iconView setFrame:CGRectMake((W - 56.0) * 0.5, y, 56.0, 56.0)];
        y += 56.0 + 13.0;
    }
    if (self.titleLabel) {
        CGFloat h = QMTextHeight(self.titleLabel, innerW);
        if (h < 22.0) h = 22.0;
        [self.titleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 5.0;
    }
    if (self.subtitleLabel && [[self.subtitleLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.subtitleLabel, innerW);
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 6.0;
    } else if (self.subtitleLabel) {
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }
    if (self.bodyLabel && [[self.bodyLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.bodyLabel, innerW);
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 18.0;
    } else if (self.bodyLabel) {
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }

    // 双按钮并排等宽：左取消（灰） + 右首个配置按钮（主题色）
    CGFloat gap = 10.0;
    CGFloat bw = (innerW - gap) * 0.5;
    if (self.closeButton) [self.closeButton setFrame:CGRectMake(padX, y, bw, 44.0)];
    if ([self.actionButtons count] > 0) {
        UIButton *b0 = [self.actionButtons objectAtIndex:0];
        [b0 setFrame:CGRectMake(padX + bw + gap, y, bw, 44.0)];
    }
    y += 44.0 + 10.0;

    // 第 3 个起的按钮：深灰卡片式纵排
    for (NSUInteger i = 1; i < [self.actionButtons count]; i++) {
        UIButton *b0 = [self.actionButtons objectAtIndexedSubscript:i];
        [b0 setFrame:CGRectMake(padX, y, innerW, 40.0)];
        y += 40.0 + 8.0;
    }

    if (self.footerLabel && [[self.footerLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.footerLabel, innerW);
        [self.footerLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 10.0;
    }
}

// ============================================================================
// 模板 1：红包福利（红金渐变 + 右上× + 福字 + 通栏金色 CTA 带箭头）
// ============================================================================
- (void)buildTpl1RedPacket {
    UIView *v = [self view];
    NSDictionary *brand = self.config ? [self.config objectForKey:@"brand"] : nil;
    UIImage *custom = QMBase64Image(QMStr(brand, @"icon"));

    [v setBackgroundColor:QMColorHex(@"#E53935")];
    CALayer *vl = [v layer];
    if (vl) {
        [vl setCornerRadius:16.0];
        [vl setBorderWidth:1.0];
        [vl setBorderColor:[[UIColor colorWithRed:1.0 green:0.835 blue:0.31 alpha:0.5] CGColor]];
        CAGradientLayer *g = QMGradient(@[@"#FF5252", @"#E53935"], 16.0);
        [g setZPosition:0.0];
        [vl insertSublayer:g atIndex:0];
        self.bgGradient = g;
    }
    [v setClipsToBounds:YES];

    // 右上角半透明关闭键
    UIButton *cb = [self qmButtonWithTitle:@"✕" font:[UIFont systemFontOfSize:11.0 weight:UIFontWeightBold]
                                 titleColor:[UIColor whiteColor] bg:[UIColor colorWithWhite:1.0 alpha:0.28] radius:11.0];
    [cb addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [v addSubview:cb];
    self.closeButton = cb;

    // 福字图标
    UIView *icon = nil;
    if (custom) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:custom];
        [iv setContentMode:UIViewContentModeScaleAspectFill];
        [iv setClipsToBounds:YES];
        CALayer *il = [iv layer];
        if (il) [il setCornerRadius:10.0];
        icon = iv;
    } else {
        UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44, 44)];
        [box setBackgroundColor:QMColorHex(@"#B71C1C")];
        CALayer *bl = [box layer];
        if (bl) {
            [bl setCornerRadius:10.0];
            [bl setBorderWidth:2.0];
            [bl setBorderColor:[QMColorHex(@"#FFD54F") CGColor]];
        }
        UILabel *fu = [self qmLabelWithText:@"福" font:[UIFont boldSystemFontOfSize:22.0] color:QMColorHex(@"#FFD54F")];
        [fu setFrame:CGRectMake(0, 0, 44, 44)];
        [box addSubview:fu];
        icon = box;
    }
    [v addSubview:icon];
    self.iconView = icon;

    NSString *tstr = QMStr(brand, @"title");
    if ([tstr length] == 0) tstr = @"限时福利";
    UILabel *title = [self qmLabelWithText:tstr font:[UIFont systemFontOfSize:20.0 weight:UIFontWeightBold] color:[UIColor whiteColor]];
    [v addSubview:title];
    self.titleLabel = title;

    UILabel *sub = [self qmLabelWithText:QMStr(brand, @"subtitle") font:[UIFont systemFontOfSize:12.0] color:[UIColor colorWithWhite:1.0 alpha:0.86]];
    [v addSubview:sub];
    self.subtitleLabel = sub;

    UILabel *body = [self qmLabelWithText:QMStr(brand, @"message") font:[UIFont systemFontOfSize:11.0] color:[UIColor colorWithWhite:1.0 alpha:0.80]];
    [v addSubview:body];
    self.bodyLabel = body;

    // 动作按钮：首个 = 通栏金色 CTA（带箭头），其余 = 半透明白胶囊
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        NSString *bt = QMStr(bd, @"title");
        UIButton *btn = nil;
        if (i == 0) {
            NSString *ct = ([bt length] ? bt : @"立即领取");
            // CTA 底色改读配置（按钮自带 color → 主题色），不再写死金色
            btn = [self qmButtonWithTitle:[NSString stringWithFormat:@"%@ →", ct]
                                     font:[UIFont systemFontOfSize:15.0 weight:UIFontWeightBold]
                               titleColor:[UIColor whiteColor] bg:[self qmBtnBg:bd fallback:QMColorHex(@"#FFB300")] radius:23.0];
        } else {
            btn = [self qmButtonWithTitle:bt font:[UIFont systemFontOfSize:13.0] titleColor:[UIColor whiteColor]
                                       bg:[UIColor colorWithWhite:1.0 alpha:0.18] radius:18.0];
        }
        [btn setTag:(NSInteger)i];
        [btn addTarget:self action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
        [v addSubview:btn];
        [self.actionButtons addObject:btn];
        [self.buttonURLs addObject:QMStr(bd, @"url")];
    }

    UILabel *footer = [self qmLabelWithText:QMStr(self.config, @"footer") font:[UIFont systemFontOfSize:9.5] color:[UIColor colorWithWhite:1.0 alpha:0.60]];
    [v addSubview:footer];
    self.footerLabel = footer;
}

- (void)layoutTpl1RedPacket {
    UIView *v = [self view];
    CGFloat W = [v bounds].size.width;
    CGFloat padX = 18.0;
    CGFloat innerW = W - padX * 2;
    CGFloat y = 22.0;

    if (self.closeButton) [self.closeButton setFrame:CGRectMake(W - 34.0, 12.0, 24.0, 24.0)];
    if (self.bgGradient) [self.bgGradient setFrame:[v bounds]];

    if (self.iconView) {
        [self.iconView setFrame:CGRectMake((W - 44.0) * 0.5, y, 44.0, 44.0)];
        y += 44.0 + 12.0;
    }
    if (self.titleLabel) {
        CGFloat h = QMTextHeight(self.titleLabel, innerW);
        if (h < 26.0) h = 26.0;
        [self.titleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 6.0;
    }
    if (self.subtitleLabel && [[self.subtitleLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.subtitleLabel, innerW);
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 5.0;
    } else if (self.subtitleLabel) {
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }
    if (self.bodyLabel && [[self.bodyLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.bodyLabel, innerW);
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 16.0;
    } else if (self.bodyLabel) {
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }

    // 第 2 个起的按钮：半透明白胶囊
    for (NSUInteger i = 1; i < [self.actionButtons count]; i++) {
        UIButton *b0 = [self.actionButtons objectAtIndexedSubscript:i];
        [b0 setFrame:CGRectMake(padX, y, innerW, 36.0)];
        y += 36.0 + 8.0;
    }

    // 首个按钮 = 通栏金色 CTA
    if ([self.actionButtons count] > 0) {
        UIButton *b0 = [self.actionButtons objectAtIndex:0];
        [b0 setFrame:CGRectMake(padX, y, innerW, 46.0)];
        y += 46.0 + 12.0;
        if (self.ctaGradient) [self.ctaGradient setFrame:[b0 bounds]];
    }

    if (self.footerLabel && [[self.footerLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.footerLabel, innerW);
        [self.footerLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 12.0;
    }
}

// ============================================================================
// 模板 2：公告卡片（半悬浮紫圆图标 + 红字正文 + 纵向单列按钮）
// ============================================================================
- (void)buildTpl2Announce {
    UIView *v = [self view];
    NSDictionary *brand = self.config ? [self.config objectForKey:@"brand"] : nil;
    UIColor *accent = [self accentColor];
    UIImage *custom = QMBase64Image(QMStr(brand, @"icon"));

    // 米白底（不用渐变：卡片不裁剪，渐变层会露出方角）
    [v setBackgroundColor:QMColorHex(@"#FBF7F0")];
    CALayer *vl = [v layer];
    if (vl) [vl setCornerRadius:18.0];
    // 悬浮圆图标溢出卡片顶部，不裁剪
    [v setClipsToBounds:NO];

    // 半悬浮圆形图标（紫色渐变 + 米白描边）
    UIView *circle = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 56, 56)];
    CALayer *cl = [circle layer];
    if (cl) {
        [cl setCornerRadius:28.0];
        [cl setBorderWidth:3.0];
        [cl setBorderColor:[QMColorHex(@"#FBF7F0") CGColor]];
        [cl setShadowColor:[QMColorHex(@"#7C5CFF") CGColor]];
        [cl setShadowOpacity:0.38];
        [cl setShadowOffset:CGSizeMake(0, 6)];
        [cl setShadowRadius:10.0];
        CAGradientLayer *g = QMGradient(@[@"#A78BFA", @"#7C5CFF"], 28.0);
        [g setFrame:CGRectMake(0, 0, 56.0, 56.0)];
        [g setZPosition:0.0];
        [cl insertSublayer:g atIndex:0];
    }
    if (custom) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:custom];
        [iv setContentMode:UIViewContentModeScaleAspectFill];
        [iv setClipsToBounds:YES];
        CALayer *il = [iv layer];
        if (il) [il setCornerRadius:26.0];
        [iv setFrame:CGRectMake(3, 3, 50, 50)];
        [circle addSubview:iv];
    } else {
        UILabel *tap = [self qmLabelWithText:@"👆" font:[UIFont systemFontOfSize:26.0] color:[UIColor whiteColor]];
        [tap setFrame:CGRectMake(0, 0, 56, 56)];
        [circle addSubview:tap];
    }
    [v addSubview:circle];
    self.iconView = circle;

    NSString *tstr = QMStr(brand, @"title");
    if ([tstr length] == 0) tstr = @"👆温馨提示👆";
    UILabel *title = [self qmLabelWithText:tstr font:[UIFont systemFontOfSize:17.0 weight:UIFontWeightBold] color:QMColorHex(@"#E8442E")];
    [v addSubview:title];
    self.titleLabel = title;

    UILabel *sub = [self qmLabelWithText:QMStr(brand, @"subtitle") font:[UIFont systemFontOfSize:12.0] color:QMColorHex(@"#A09585")];
    [v addSubview:sub];
    self.subtitleLabel = sub;

    UILabel *body = [self qmLabelWithText:QMStr(brand, @"message") font:[UIFont systemFontOfSize:12.5] color:QMColorHex(@"#D4453A")];
    [self qmApplyLineHeight:body multiple:1.6];
    [v addSubview:body];
    self.bodyLabel = body;

    // 动作按钮（主按钮 = 主题色；取消类按钮单独处理）
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        NSString *bt = QMStr(bd, @"title");
        NSString *act = QMStr(bd, @"action");
        BOOL isCancel = ([act isEqualToString:@"close"] || [bt rangeOfString:@"取消"].location != NSNotFound);
        UIButton *btn = nil;
        if (isCancel) {
            // 取消按钮：主题色 15% 浅色底 + 主题色字（不再写死 #EFEAFF）
            UIColor *cbg = [self qmBtnBg:bd fallback:accent];
            btn = [self qmButtonWithTitle:bt font:[UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium]
                               titleColor:cbg bg:[cbg colorWithAlphaComponent:0.15] radius:12.0];
        } else {
            UIColor *mbg = [self qmBtnBg:bd fallback:accent];
            btn = [self qmButtonWithTitle:bt font:[UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold]
                               titleColor:[UIColor whiteColor] bg:mbg radius:12.0];
            CALayer *bl = [btn layer];
            if (bl) {
                [bl setShadowColor:[mbg CGColor]];
                [bl setShadowOpacity:0.30];
                [bl setShadowOffset:CGSizeMake(0, 4)];
                [bl setShadowRadius:8.0];
            }
        }
        [btn setTag:(NSInteger)i];
        [btn addTarget:self action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
        [v addSubview:btn];
        [self.actionButtons addObject:btn];
        [self.buttonURLs addObject:QMStr(bd, @"url")];
    }

    // 无独立关闭控件
    UIButton *cb = [self qmButtonWithTitle:@"" font:[UIFont systemFontOfSize:12.0] titleColor:[UIColor clearColor] bg:[UIColor clearColor] radius:0.0];
    [cb setHidden:YES];
    [v addSubview:cb];
    self.closeButton = cb;

    UILabel *footer = [self qmLabelWithText:QMStr(self.config, @"footer") font:[UIFont systemFontOfSize:9.5] color:QMColorHex(@"#B8AC9A")];
    [v addSubview:footer];
    self.footerLabel = footer;
}

- (void)layoutTpl2Announce {
    UIView *v = [self view];
    CGFloat W = [v bounds].size.width;
    CGFloat padX = 18.0;
    CGFloat innerW = W - padX * 2;
    CGFloat y = 34.0;

    if (self.bgGradient) [self.bgGradient setFrame:[v bounds]];
    if (self.iconView) [self.iconView setFrame:CGRectMake((W - 56.0) * 0.5, -28.0, 56.0, 56.0)];

    if (self.titleLabel) {
        CGFloat h = QMTextHeight(self.titleLabel, innerW);
        if (h < 22.0) h = 22.0;
        [self.titleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 5.0;
    }
    if (self.subtitleLabel && [[self.subtitleLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.subtitleLabel, innerW);
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 10.0;
    } else if (self.subtitleLabel) {
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }
    if (self.bodyLabel && [[self.bodyLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.bodyLabel, innerW);
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 16.0;
    } else if (self.bodyLabel) {
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }

    // 主按钮：纵向单列、统一主题色
    NSArray *mainIdx = [self qmMainButtonIndexes];
    for (NSUInteger mi = 0; mi < [mainIdx count]; mi++) {
        NSUInteger bi = [[mainIdx objectAtIndexedSubscript:mi] unsignedIntegerValue];
        if (bi >= [self.actionButtons count]) continue;
        UIButton *b0 = [self.actionButtons objectAtIndexedSubscript:bi];
        [b0 setFrame:CGRectMake(padX, y, innerW, 44.0)];
        y += 44.0 + 10.0;
    }
    if ([mainIdx count] > 0) y -= 10.0;

    // 取消按钮：最下方居中
    NSArray *cancelIdx = [self qmCancelButtonIndexes];
    for (NSUInteger ci = 0; ci < [cancelIdx count]; ci++) {
        NSUInteger bi = [[cancelIdx objectAtIndexedSubscript:ci] unsignedIntegerValue];
        if (bi >= [self.actionButtons count]) continue;
        UIButton *b0 = [self.actionButtons objectAtIndexedSubscript:bi];
        CGFloat cw = innerW * 0.58;
        [b0 setFrame:CGRectMake((W - cw) * 0.5, y + 14.0, cw, 40.0)];
        y += 14.0 + 40.0;
    }

    if (self.footerLabel && [[self.footerLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.footerLabel, innerW);
        [self.footerLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 10.0;
    }
}

// ============================================================================
// 模板 3：底部抽屉（贴底 + 顶部两角圆角 + 通栏海报 + 统一黑底按钮）
// ============================================================================
- (void)buildTpl3BottomSheet {
    UIView *v = [self view];
    NSDictionary *brand = self.config ? [self.config objectForKey:@"brand"] : nil;
    UIImage *custom = QMBase64Image(QMStr(brand, @"icon"));

    [v setBackgroundColor:[UIColor whiteColor]];
    CALayer *vl = [v layer];
    if (vl) {
        [vl setCornerRadius:24.0];
        if ([vl respondsToSelector:@selector(setMaskedCorners:)]) {
            [vl setMaskedCorners:kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner];
        }
    }
    [v setClipsToBounds:YES];

    // 拖动条
    UIView *handle = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 40, 4)];
    [handle setBackgroundColor:QMColorHex(@"#D1D1D6")];
    CALayer *hl = [handle layer];
    if (hl) [hl setCornerRadius:2.0];
    [v addSubview:handle];
    self.dragHandle = handle;

    // 通栏海报
    UIView *banner = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 10, 132)];
    CALayer *bll = [banner layer];
    if (bll) [bll setCornerRadius:12.0];
    [banner setClipsToBounds:YES];
    CAGradientLayer *bg = QMGradient(@[@"#FF9A56", @"#FF6B8A", @"#FF5252"], 12.0);
    [bg setFrame:CGRectMake(0, 0, 10, 132)];
    [bg setStartPoint:CGPointMake(0.0, 0.5)];
    [bg setEndPoint:CGPointMake(1.0, 0.5)];
    [bg setZPosition:0.0];
    if (bll) [bll insertSublayer:bg atIndex:0];
    self.bgGradient = bg;
    if (custom) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:custom];
        [iv setContentMode:UIViewContentModeScaleAspectFill];
        [iv setClipsToBounds:YES];
        [banner addSubview:iv];
        self.bannerImageView = iv;
    }
    NSString *btxt = QMStr(brand, @"banner");
    if ([btxt length] == 0) btxt = QMStr(brand, @"avatar");
    if ([btxt length] == 0) btxt = @"专属活动海报位";
    UILabel *blabel = [self qmLabelWithText:btxt font:[UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold] color:[UIColor whiteColor]];
    CALayer *btl = [blabel layer];
    if (btl) [btl setZPosition:2.0];   // 文字压在海报图之上
    [banner addSubview:blabel];
    [v addSubview:banner];
    self.bannerLabel = (UILabel *)banner;  // 复用属性承载 banner 容器

    NSString *tstr = QMStr(brand, @"title");
    UILabel *title = [self qmLabelWithText:tstr font:[UIFont systemFontOfSize:16.0 weight:UIFontWeightBold] color:QMColorHex(@"#1A1A1A")];
    [v addSubview:title];
    self.titleLabel = title;

    UILabel *sub = [self qmLabelWithText:QMStr(brand, @"subtitle") font:[UIFont systemFontOfSize:11.5] color:QMColorHex(@"#9A9AA0")];
    [v addSubview:sub];
    self.subtitleLabel = sub;

    UILabel *body = [self qmLabelWithText:QMStr(brand, @"message") font:[UIFont systemFontOfSize:11.0] color:QMColorHex(@"#B4B4BA")];
    [v addSubview:body];
    self.bodyLabel = body;

    // 动作按钮：统一黑底白字、全宽、大圆角
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        NSString *bt = QMStr(bd, @"title");
        NSString *act = QMStr(bd, @"action");
        BOOL isClose = ([act isEqualToString:@"close"] || [bt rangeOfString:@"关闭"].location != NSNotFound || [bt rangeOfString:@"取消"].location != NSNotFound);
        UIButton *btn = nil;
        if (isClose) {
            // 关闭：最下方一行纯文字，无底色
            btn = [self qmButtonWithTitle:bt font:[UIFont systemFontOfSize:13.0] titleColor:QMColorHex(@"#8E8E93")
                                       bg:[UIColor clearColor] radius:0.0];
        } else {
            // 主按钮底色改读配置（按钮自带 color → 主题色），不再写死 #111111
            btn = [self qmButtonWithTitle:bt font:[UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold]
                               titleColor:[UIColor whiteColor] bg:[self qmBtnBg:bd fallback:QMColorHex(@"#111111")] radius:14.0];
        }
        [btn setTag:(NSInteger)i];
        [btn addTarget:self action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
        [v addSubview:btn];
        [self.actionButtons addObject:btn];
        [self.buttonURLs addObject:QMStr(bd, @"url")];
    }

    UILabel *footer = [self qmLabelWithText:QMStr(self.config, @"footer") font:[UIFont systemFontOfSize:9.5] color:QMColorHex(@"#C7C7CC")];
    [v addSubview:footer];
    self.footerLabel = footer;
}

- (void)layoutTpl3BottomSheet {
    UIView *v = [self view];
    CGFloat W = [v bounds].size.width;
    CGFloat padX = 16.0;
    CGFloat innerW = W - padX * 2;
    CGFloat y = 10.0;

    if (self.dragHandle) [self.dragHandle setFrame:CGRectMake((W - 40.0) * 0.5, y, 40.0, 4.0)];
    y += 4.0 + 14.0;

    // 海报
    UIView *banner = (UIView *)self.bannerLabel;
    if (banner) {
        [banner setFrame:CGRectMake(padX, y, innerW, 132.0)];
        CALayer *bl = [banner layer];
        if (bl) {
            NSArray *subs = [bl sublayers];
            if ([subs count] > 0) {
                CALayer *g = [subs objectAtIndex:0];
                if (g && [g isKindOfClass:[CAGradientLayer class]]) [g setFrame:[banner bounds]];
            }
        }
        if (self.bannerImageView) [self.bannerImageView setFrame:[banner bounds]];
        // 海报上的文案（压在图片之上）
        for (UIView *sv in [banner subviews]) {
            if ([sv isKindOfClass:[UILabel class]]) {
                UILabel *bl2 = (UILabel *)sv;
                CGFloat th = QMTextHeight(bl2, innerW - 28.0);
                if (th < 18.0) th = 18.0;
                [bl2 setFrame:CGRectMake(14.0, (132.0 - th) * 0.5, innerW - 28.0, th)];
            }
        }
        y += 132.0 + 14.0;
    }

    if (self.titleLabel && [[self.titleLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.titleLabel, innerW);
        [self.titleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 6.0;
    } else if (self.titleLabel) {
        [self.titleLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }
    if (self.subtitleLabel && [[self.subtitleLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.subtitleLabel, innerW);
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 5.0;
    } else if (self.subtitleLabel) {
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }
    if (self.bodyLabel && [[self.bodyLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.bodyLabel, innerW);
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 16.0;
    } else if (self.bodyLabel) {
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }

    // 主按钮：统一黑底白字全宽大圆角
    NSUInteger n = [self.actionButtons count];
    NSUInteger closeCount = 0;
    NSArray *cfgBtns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [cfgBtns objectAtIndexedSubscript:i];
        NSString *act = QMStr(bd, @"action");
        NSString *ttl = QMStr(bd, @"title");
        BOOL isClose = ([act isEqualToString:@"close"] || [ttl rangeOfString:@"关闭"].location != NSNotFound || [ttl rangeOfString:@"取消"].location != NSNotFound);
        if (isClose) { closeCount++; continue; }
        UIButton *b0 = [self.actionButtons objectAtIndexedSubscript:i];
        [b0 setFrame:CGRectMake(padX, y, innerW, 48.0)];
        y += 48.0 + 10.0;
    }
    if (closeCount > 0) y -= 10.0;   // 关闭行前不留多余空隙

    // 关闭：最下方一行纯文字
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [cfgBtns objectAtIndexedSubscript:i];
        NSString *act = QMStr(bd, @"action");
        NSString *ttl = QMStr(bd, @"title");
        BOOL isClose = ([act isEqualToString:@"close"] || [ttl rangeOfString:@"关闭"].location != NSNotFound || [ttl rangeOfString:@"取消"].location != NSNotFound);
        if (!isClose) continue;
        UIButton *b0 = [self.actionButtons objectAtIndexedSubscript:i];
        [b0 setFrame:CGRectMake(padX, y + 2.0, innerW, 24.0)];
        y += 2.0 + 24.0;
    }

    if (self.footerLabel && [[self.footerLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.footerLabel, innerW);
        [self.footerLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 10.0;
    }
}

// ============================================================================
// 模板 4：应用信息卡（深色卡 + App 图标 + 绿红双按钮 + 纯文字「我知道了」）
// ============================================================================
- (void)buildTpl4AppInfo {
    UIView *v = [self view];
    NSDictionary *brand = self.config ? [self.config objectForKey:@"brand"] : nil;
    UIImage *custom = QMBase64Image(QMStr(brand, @"icon"));

    [v setBackgroundColor:QMColorHex(@"#111114")];
    CALayer *vl = [v layer];
    if (vl) {
        [vl setCornerRadius:20.0];
        [vl setBorderWidth:1.0];
        [vl setBorderColor:[[UIColor colorWithWhite:1.0 alpha:0.08] CGColor]];
    }
    [v setClipsToBounds:YES];

    // App 图标（圆角方形）
    UIView *icon = nil;
    if (custom) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:custom];
        [iv setContentMode:UIViewContentModeScaleAspectFill];
        [iv setClipsToBounds:YES];
        CALayer *il = [iv layer];
        if (il) [il setCornerRadius:14.0];
        icon = iv;
    } else {
        UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 64, 64)];
        CALayer *bl = [box layer];
        if (bl) {
            [bl setCornerRadius:14.0];
            CAGradientLayer *g = QMGradient(@[@"#5AC8FA", @"#0A84FF"], 14.0);
            [g setFrame:CGRectMake(0, 0, 64.0, 64.0)];
            [g setZPosition:0.0];
            [bl insertSublayer:g atIndex:0];
        }
        UILabel *gl = [self qmLabelWithText:@"📱" font:[UIFont systemFontOfSize:28.0] color:[UIColor whiteColor]];
        [gl setFrame:CGRectMake(0, 0, 64, 64)];
        [box addSubview:gl];
        icon = box;
    }
    [v addSubview:icon];
    self.iconView = icon;

    NSString *tstr = QMStr(brand, @"title");
    if ([tstr length] == 0) tstr = @"App 名称（自动获取）";
    UILabel *title = [self qmLabelWithText:tstr font:[UIFont systemFontOfSize:19.0 weight:UIFontWeightBold] color:[UIColor whiteColor]];
    [v addSubview:title];
    self.titleLabel = title;

    UILabel *sub = [self qmLabelWithText:QMStr(brand, @"subtitle") font:[UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold] color:QMColorHex(@"#E5E5EA")];
    [v addSubview:sub];
    self.subtitleLabel = sub;

    UILabel *body = [self qmLabelWithText:QMStr(brand, @"message") font:[UIFont systemFontOfSize:11.5] color:QMColorHex(@"#8E8E93")];
    [v addSubview:body];
    self.bodyLabel = body;

    // 动作按钮：底色改读配置（按钮自带 color → 主题色），不再写死绿/红/深灰
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    NSUInteger n = (btns && [btns respondsToSelector:@selector(count)]) ? [btns count] : 0;
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *bd = [btns objectAtIndexedSubscript:i];
        NSString *bt = QMStr(bd, @"title");
        UIButton *btn = [self qmButtonWithTitle:bt font:[UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold]
                                   titleColor:[UIColor whiteColor] bg:[self qmBtnBg:bd fallback:QMColorHex(@"#2C2C2E")] radius:10.0];
        [btn setTag:(NSInteger)i];
        [btn addTarget:self action:@selector(open:) forControlEvents:UIControlEventTouchUpInside];
        [v addSubview:btn];
        [self.actionButtons addObject:btn];
        [self.buttonURLs addObject:QMStr(bd, @"url")];
    }

    // 「我知道了」：纯文字，无任何背景
    UIButton *cb = [self qmButtonWithTitle:@"我知道了" font:[UIFont systemFontOfSize:14.0] titleColor:QMColorHex(@"#E5E5EA")
                                       bg:[UIColor clearColor] radius:0.0];
    [cb addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [v addSubview:cb];
    self.closeButton = cb;

    UILabel *footer = [self qmLabelWithText:QMStr(self.config, @"footer") font:[UIFont systemFontOfSize:8.5] color:QMColorHex(@"#636366")];
    [v addSubview:footer];
    self.footerLabel = footer;
}

- (void)layoutTpl4AppInfo {
    UIView *v = [self view];
    CGFloat W = [v bounds].size.width;
    CGFloat padX = 18.0;
    CGFloat innerW = W - padX * 2;
    CGFloat y = 22.0;

    if (self.iconView) {
        [self.iconView setFrame:CGRectMake((W - 64.0) * 0.5, y, 64.0, 64.0)];
        y += 64.0 + 14.0;
    }
    if (self.titleLabel) {
        CGFloat h = QMTextHeight(self.titleLabel, innerW);
        if (h < 24.0) h = 24.0;
        [self.titleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 6.0;
    }
    if (self.subtitleLabel && [[self.subtitleLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.subtitleLabel, innerW);
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 7.0;
    } else if (self.subtitleLabel) {
        [self.subtitleLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }
    if (self.bodyLabel && [[self.bodyLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.bodyLabel, innerW);
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 16.0;
    } else if (self.bodyLabel) {
        [self.bodyLabel setFrame:CGRectMake(padX, y, innerW, 0)];
    }

    // 绿红双按钮并排等宽
    CGFloat gap = 10.0;
    if ([self.actionButtons count] == 1) {
        UIButton *b0 = [self.actionButtons objectAtIndex:0];
        [b0 setFrame:CGRectMake(padX, y, innerW, 44.0)];
        y += 44.0 + 10.0;
    } else if ([self.actionButtons count] >= 2) {
        CGFloat bw = (innerW - gap) * 0.5;
        UIButton *b0 = [self.actionButtons objectAtIndex:0];
        UIButton *b1 = [self.actionButtons objectAtIndex:1];
        [b0 setFrame:CGRectMake(padX, y, bw, 44.0)];
        [b1 setFrame:CGRectMake(padX + bw + gap, y, bw, 44.0)];
        y += 44.0 + 10.0;
    }

    // 第 3 个起的按钮
    for (NSUInteger i = 2; i < [self.actionButtons count]; i++) {
        UIButton *b0 = [self.actionButtons objectAtIndexedSubscript:i];
        [b0 setFrame:CGRectMake(padX, y, innerW, 40.0)];
        y += 40.0 + 8.0;
    }

    // 「我知道了」：纯文字，无背景
    if (self.closeButton) {
        [self.closeButton setFrame:CGRectMake(padX, y + 4.0, innerW, 24.0)];
        y += 4.0 + 24.0;
    }

    if (self.footerLabel && [[self.footerLabel text] length] > 0) {
        CGFloat h = QMTextHeight(self.footerLabel, innerW);
        [self.footerLabel setFrame:CGRectMake(padX, y, innerW, h)];
        y += h + 10.0;
    }
}

// ------------------------------------------------------------------------
// 分发：每套模板一套独立排版
// ------------------------------------------------------------------------
- (void)layoutCard {
    UIView *v = [self view];
    if (!v) return;
    CGRect b = [v bounds];
    CGFloat W = b.size.width;
    if (W < 60.0) { qm_log("POPUP layoutCard 跳过：宽度未就绪 %.1f", W); return; }
    NSInteger tpl = QMTpl(self.config);

    switch (tpl) {
        case 1: [self layoutTpl1RedPacket]; break;
        case 2: [self layoutTpl2Announce]; break;
        case 3: [self layoutTpl3BottomSheet]; break;
        case 4: [self layoutTpl4AppInfo]; break;
        default: [self layoutTpl0IOSAlert]; break;
    }
    qm_log("POPUP layoutCard tpl=%d (卡片宽=%.1f)", (int)tpl, W);
}

// 原包 -open: 的调用逻辑：tag -> buttons[tag] -> url -> 校验 scheme -> openURL -> 视 dismiss 关闭
- (void)open:(id)sender {
    NSInteger tag = 0;
    if ([sender respondsToSelector:@selector(tag)]) tag = [sender tag];
    NSArray *btns = self.config ? [self.config objectForKey:@"buttons"] : nil;
    if (!btns || tag < 0 || (NSUInteger)tag >= [btns count]) {
        qm_log("OPEN tag=%d 越界", (int)tag);
        return;
    }
    NSDictionary *bd = [btns objectAtIndexedSubscript:(NSUInteger)tag];
    NSString *action = bd ? [bd objectForKey:@"action"] : nil;
    if (!action || [action length] == 0) action = @"url";
    NSString *us = bd ? [bd objectForKey:@"url"] : nil;

    // ---- 复制动作：只写剪贴板，不跳转、不关闭，按钮临时改「已复制」 ----
    if ([action isEqualToString:@"copy"]) {
        if (!us || [us length] == 0) {
            qm_log("OPEN tag=%d copy 内容为空，忽略", (int)tag);
            return;
        }
        [[UIPasteboard generalPasteboard] setString:us];
        qm_log("OPEN tag=%d 已复制 %s", (int)tag, [us UTF8String]);

        if ([sender isKindOfClass:[UIButton class]]) {
            UIButton *btn = (UIButton *)sender;
            NSString *origin = [[btn titleForState:UIControlStateNormal] copy];
            [btn setTitle:@"已复制" forState:UIControlStateNormal];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [btn setTitle:origin forState:UIControlStateNormal];
            });
        }
        return;
    }

    // ---- close 动作：只关闭 ----
    if ([action isEqualToString:@"close"]) {
        qm_log("OPEN tag=%d close 动作，直接关闭", (int)tag);
        [self close];
        return;
    }

    // ---- url 动作：校验 scheme 后跳转 ----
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

// 原包 -close：只调用 closed block，自己不负责销毁
- (void)close {
    void (^cb)(void) = self.closed;
    qm_log("POPUP close，closed block=%p", cb);
    if (cb) cb();
}

@end

// ============================================================================
// 七、QMDeviceOverlay  == 原包 RPDeviceOverlay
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
    // 原包：colorWithWhite:0 alpha:0.16（很轻，几乎只做压暗）
    [v setBackgroundColor:[UIColor colorWithWhite:0.0 alpha:0.16]];
    [v setUserInteractionEnabled:YES];

    QMPopup *card = self.card ? self.card : [[QMPopup alloc] init];
    self.card = card;

    [self addChildViewController:card];
    [v addSubview:[card view]];
    [card didMoveToParentViewController:self];

    UIView *cv = [card view];
    // 2026-12-14：圆角/裁剪由 QMPopup 按模板自设（0:12 / 2:14 不裁剪 / 3:16 顶两角 / 其余:16）
    // 此处不再强制 clipsToBounds，否则模板 2 的半悬浮图标会被裁掉。

    // 模板 3（底部抽屉）：点遮罩关闭 + 下滑卡片关闭
    if (QMTpl([card config]) == 3) {
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(maskTapped:)];
        [v addGestureRecognizer:tap];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(sheetPanned:)];
        [cv addGestureRecognizer:pan];
    }

    UIDevice *dev = [UIDevice currentDevice];
    self.physical = dev ? [dev orientation] : 1;

#if QM_ENABLE_MOTION
    CMMotionManager *mm = [[CMMotionManager alloc] init];
    self.motion = mm;
    [mm setAccelerometerUpdateInterval:0.12];
    if ([mm isAccelerometerAvailable]) {
        // 真 SDK 关键点：这里的参数类型是 NSOperationQueue *，
        // 绝不是 dispatch_queue_t（传 dispatch queue 会让 CoreMotion 在
        // MotionThread 上发 addOperation* 时抛 doesNotRecognizeSelector → SIGABRT）
        __weak QMDeviceOverlay *weakSelf = self;
        [mm startAccelerometerUpdatesToQueue:[NSOperationQueue mainQueue]
                                withHandler:^(CMAccelerometerData *d, NSError *err) {
            QMDeviceOverlay *ss = weakSelf;
            if (!ss || !d) return;
            CMAcceleration a = [d acceleration];
            ss.tiltX = a.x;
            ss.tiltY = a.y;
            UIView *pv = [ss view];
            if (pv) [pv setNeedsLayout];   // 只标脏，不在传感器回调里强制同步布局
        }];
    }
    qm_log("OVERLAY 加速度计=%d", (int)[mm isAccelerometerAvailable]);
#endif
    [dev beginGeneratingDeviceOrientationNotifications];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(deviceChanged:)
                                                 name:QM_ORIENT_KEY
                                               object:nil];

    // window 刚建好时 bounds 可能还是 0，这里主动量一次；系统随后还会再布局一次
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
    // bounds 未就绪时直接返回，否则下面会把高度算成负数，卡片变成 0 高度而看不见
    if (W < 60.0 || b.size.height < 80.0) return;

    QMPopup *card = self.card;
    UIView *cv = card ? [card view] : nil;
    if (!cv) return;

    NSInteger tpl3 = QMTpl([card config]);

    // 高度与 presentationController 共用同一套算法，避免两层各算一遍对不上
    CGFloat w, h, x, y;
    if (tpl3 == 3) {
        // 模板 3：底部抽屉 —— 全宽贴底，只有顶部两角圆角
        w = W;
        h = QMConfigHeight([card config], w);
        if (h > b.size.height - 40.0) h = b.size.height - 40.0;
        x = 0;
        y = b.size.height - h;
    } else {
        // 其余模板：居中 min(bounds-32, 380)
        w = W - 32.0;
        if (w > 380.0) w = 380.0;
        if (w < 200.0) w = 200.0;
        h = QMConfigHeight([card config], w);
        if (h > b.size.height - 40.0) h = b.size.height - 40.0;
        x = (W - w) * 0.5;
        y = (b.size.height - h) * 0.5;
    }

    [cv setFrame:CGRectMake(x, y, w, h)];
    [card layoutCard];

    // 轻微 3D 倾斜：角度限制在 ±6°，避免晕眩也避免露出背面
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

// 模板 3：点遮罩关闭（点在卡片上不关）
- (void)maskTapped:(UITapGestureRecognizer *)g {
    UIView *cv = self.card ? [self.card view] : nil;
    if (cv && g) {
        CGPoint p = [g locationInView:[self view]];
        if (CGRectContainsPoint([cv frame], p)) return;
    }
    qm_log("OVERLAY 模板3 点遮罩关闭");
    [self.card close];
}

// 模板 3：下滑卡片关闭（下拉超过 60pt 或快速下滑）
- (void)sheetPanned:(UIPanGestureRecognizer *)g {
    UIView *cv = self.card ? [self.card view] : nil;
    if (!cv || !g) return;
    UIView *sv = [self view];
    CGPoint t = [g translationInView:sv];
    if ([g state] == UIGestureRecognizerStateChanged) {
        if (t.y > 0.0) {
            CGRect f = [cv frame];
            f.origin.y += t.y * 0.5;   // 跟手减速
            [cv setFrame:f];
        }
        [g setTranslation:CGPointZero inView:sv];
    } else if ([g state] == UIGestureRecognizerStateEnded || [g state] == UIGestureRecognizerStateCancelled) {
        CGFloat vy = [g velocityInView:sv].y;
        CGRect f = [cv frame];
        CGRect bb = [sv bounds];
        if (vy > 500.0 || f.origin.y > bb.size.height * 0.55) {
            qm_log("OVERLAY 模板3 下滑关闭 vy=%.0f", vy);
            [self.card close];
        } else {
            [UIView animateWithDuration:0.22 animations:^{ [self viewDidLayoutSubviews]; }];
        }
    }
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
// 八、QMManager  == 原包 RPManager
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
// 进程级一次性闸门：本次启动是否已调度过弹窗（didFinishLaunching / 3s 兜底共享）
static BOOL g_popupScheduled = NO;

@implementation QMManager

+ (instancetype)shared {
    if (!g_manager) g_manager = [[QMManager alloc] init];
    return g_manager;
}

// 找一个处于前台 active 的 UIWindowScene。
// 构造函数在 dyld 阶段跑，此时 App 往往还没进前台，所以要允许重试。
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
    // 2026-12-14：title/message 任一有文本即有效（正文可空）
    NSString *ttl = QMStr(brand, @"title");
    NSString *msg = QMStr(brand, @"message");
    if ([ttl length] == 0 && [msg length] == 0) return NO;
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

// 原包 -show: 的真实顺序（从其调用序列还原，全程没有 presentViewController）：
//   拆旧 -> 找前台 scene -> 建 window -> setFrame/bounds -> clearColor
//         -> windowLevel -> 建 card(config/closed) -> 建 overlay(card)
//         -> window.rootViewController = overlay -> hidden=NO -> layoutIfNeeded
//         -> 写「已弹过」标记
- (void)show:(NSDictionary *)cfg {
    if (![self valid:cfg]) {
        qm_log("MANAGER show 配置无效，跳过");
        [[UIPasteboard generalPasteboard] setString:@"QM15-E1 内置配置校验未通过"];
        return;
    }

    [self teardown];

    id scene = [self activeScene];
    if (!scene) {
        // 冷启动：构造函数比 App 进前台更早，scene 还没 active。重试而不是放弃。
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

    // 原包就是这么挂的：window 的 rootViewController 是 overlay，
    // overlay 在 viewDidLoad 里把 card 作为 childViewController 挂上去。
    [win setRootViewController:ov];
    // 关键：只用 setHidden:NO 在部分 iOS 版本上不足以让自建 window 可见，
    // 可用版 NoticeGuard.dylib 用的是 makeKeyAndVisible，这里对齐。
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
        // 把窗口的真实可见状态写进剪贴板：不打开日志也能一眼判断卡在哪
        char _pb[192];
        UIView *cv1 = [popup view];
        snprintf(_pb, sizeof(_pb), "QM15-OK win h=%d key=%d %.0fx%.0f card=%.0fx%.0f",
                 (int)[win isHidden], (int)[win isKeyWindow],
                 win.frame.size.width, win.frame.size.height,
                 cv1 ? cv1.frame.size.width : 0.0, cv1 ? cv1.frame.size.height : 0.0);
        [[UIPasteboard generalPasteboard] setString:[NSString stringWithUTF8String:_pb]];
    }

    // 写「已弹过」标记：只有真的挂上窗口才写
    self.shownThisLaunch = YES;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:YES forKey:QM_SHOWN_KEY];
    [d synchronize];
}

// 原包 -poll：后台拉远程配置；失败不影响已经弹出/将要弹出的内置配置
- (void)poll {
    // 配置拉取已统一在 qm_try_url 中完成，这里保留接口不再重复请求
    if (self.loading) return;
    self.loading = YES;
    qm_log("MANAGER poll 跳过（配置由启动流程统一拉取）");
    self.loading = NO;
}

@end

// ============================================================================
// 九、构造：dylib 被 dyld 加载后立即执行
// ============================================================================
static void qm_show_with_cfg(NSDictionary *cfg) {
    if (!cfg) {
        qm_log("POPUP 无可用配置，放弃弹出");
        [[UIPasteboard generalPasteboard] setString:@"QM15-E8 无可用配置，未弹窗"];
        return;
    }
    QMManager *m = [QMManager shared];
    m.config = cfg;

    // ---- 防重复弹出：didFinishLaunching 与 3s 兜底两条路径可能先后到达，
    //      用一次性闸门保证本次启动只调度一次弹窗 ----
    if (g_popupScheduled) {
        qm_log("POPUP 本次启动已调度过弹窗，忽略重复触发");
        return;
    }
    g_popupScheduled = YES;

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
        // once 及未知取值：按「已弹过就不再弹」处理
        shouldShow = ([d boolForKey:QM_SHOWN_KEY] == NO);
    }

    qm_log("POPUP 频率 interval=%s everyN=%d launch=%d shown=%d -> %s",
           [interval UTF8String], (int)everyN, (int)launchCount,
           (int)[d boolForKey:QM_SHOWN_KEY], shouldShow ? "弹" : "跳过");

    if (!shouldShow) {
        [[UIPasteboard generalPasteboard] setString:@"QM15-SKIP 按频率策略跳过（本次不弹）"];
        return;
    }

    // ---- 启动延迟：读配置的 delay 秒数（0-30），用 dispatch_after 延迟弹窗 ----
    NSInteger delaySec = 0;
    id delayObj = [cfg objectForKey:@"delay"];
    if (delayObj && [delayObj respondsToSelector:@selector(integerValue)]) {
        delaySec = [delayObj integerValue];
    }
    if (delaySec < 0) delaySec = 0;
    if (delaySec > 30) delaySec = 30;

    id rev = [cfg objectForKey:@"revision"];
    qm_log("POPUP 准备弹出 rev=%s delay=%ds", rev ? [[rev description] UTF8String] : "-", (int)delaySec);

    if (delaySec <= 0) {
        // 无延迟：立即弹
        [m show:cfg];
    } else {
        // 有延迟：主队列延迟弹（与用户端 delay 字段语义一致）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            QMManager *sm = [QMManager shared];
            // 延迟期间窗口可能已被关闭/重弹，这里只做一次校验
            [sm show:cfg];
        });
    }
}

// 配置地址：新站 API（唯一来源）。appKey = 宿主 bundleIdentifier（禁止写死）。
static NSString *qm_app_key(void) {
    NSString *bid = nil;
    @try {
        NSBundle *b = [NSBundle mainBundle];
        if (b) bid = [b bundleIdentifier];
    } @catch (__unused NSException *e) { bid = nil; }
    if (!bid || [bid length] == 0) bid = @"unknown";
    return bid;
}

static NSArray *qm_cfg_urls(void) {
    static NSArray *a = nil;
    if (!a) {
        NSString *key = qm_app_key();
        // bundle id 一般为字母/数字/点/连字符，做最小转义防止 URL 被截断
        NSString *enc = [key stringByAddingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
        if (!enc || [enc length] == 0) enc = key;
        NSString *u = [NSString stringWithFormat:@"%@%@?appKey=%@",
                       QM_API_BASE, QM_API_PATH, enc];
        qm_log("CFG 目标地址 %s (bundleId)", [u UTF8String]);
        a = [[NSArray alloc] initWithObjects:u, nil];
    }
    return a;
}

// 把远端 JSON 归一化成 QMPopup 内部 schema（brand/buttons/frequency/delay/footer）。
// 兼容三种来源：
//   1) 新站 API {code:0,data:{title,msg,subtitle,buttons[{t,c,a,v}],policy,everyN,delay,...}}
//   2) NoticeGuard 风格 {title,msg,btns[{t,v}],...}
//   3) 内部 schema（已含 brand/buttons/frequency）→ 原样返回
// 布尔值解析：兼容 true/1/"true"/"1"
static BOOL QMBoolVal(id v) {
    if (!v) return NO;
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v lowercaseString];
        return ([s isEqualToString:@"true"] || [s isEqualToString:@"1"] || [s isEqualToString:@"yes"]);
    }
    if ([v respondsToSelector:@selector(boolValue)]) return [v boolValue];
    return NO;
}

static NSDictionary *qm_normalize(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *d = (NSDictionary *)obj;
    id inner = [d objectForKey:@"data"];
    if (inner && [inner isKindOfClass:[NSDictionary class]]) d = (NSDictionary *)inner;

    // 已是内部 schema
    if ([d objectForKey:@"brand"]) return d;

    // ---- 识别按钮来源：新站 API 用 "buttons"，NoticeGuard 用 "btns" ----
    id btnsObj = [d objectForKey:@"buttons"];
    if (![btnsObj isKindOfClass:[NSArray class]]) btnsObj = nil;
    id legacyBtns = [d objectForKey:@"btns"];
    if (!btnsObj && [legacyBtns isKindOfClass:[NSArray class]]) btnsObj = legacyBtns;

    // 新站 API 结构判定：存在 buttons 数组，或存在 policy/delay 字段
    id policyObj = [d objectForKey:@"policy"];
    id delayObj = [d objectForKey:@"delay"];
    BOOL isApiShape = (btnsObj != nil) || (policyObj != nil) || (delayObj != nil);

    if (!isApiShape && !legacyBtns) return nil;

    NSMutableDictionary *brand = [NSMutableDictionary dictionary];
    id t = [d objectForKey:@"title"];
    [brand setObject:(t ? t : @"") forKey:@"title"];
    // 新站 API 的 msg 是正文（notice），NoticeGuard 的 msg 是 message——都放进 brand.message
    id msgObj = [d objectForKey:@"msg"];
    if (!msgObj) msgObj = [d objectForKey:@"message"];
    [brand setObject:(msgObj ? msgObj : @"") forKey:@"message"];
    id subObj = [d objectForKey:@"subtitle"];
    [brand setObject:(subObj ? subObj : @"") forKey:@"subtitle"];
    id c = [d objectForKey:@"color"];
    [brand setObject:(c ? c : @"") forKey:@"color"];
    id bannerObj = [d objectForKey:@"banner"];
    if (bannerObj) [brand setObject:bannerObj forKey:@"banner"];
    // 自定义图标（后台上传的 Base64）
    id iconObj = [d objectForKey:@"icon_base64"];
    if (!iconObj) iconObj = [d objectForKey:@"icon"];
    if (iconObj) [brand setObject:iconObj forKey:@"icon"];

    NSMutableArray *bs = [NSMutableArray array];
    if (btnsObj) {
        NSArray *arr = (NSArray *)btnsObj;
        for (NSUInteger i = 0; i < [arr count]; i++) {
            id b = [arr objectAtIndexedSubscript:i];
            if (![b isKindOfClass:[NSDictionary class]]) continue;
            NSString *bt = [b objectForKey:@"t"];
            if (!bt) bt = [b objectForKey:@"title"];
            NSString *bv = [b objectForKey:@"v"];
            if (!bv) bv = [b objectForKey:@"url"];
            NSString *ba = [b objectForKey:@"a"];
            if (!ba) ba = [b objectForKey:@"action"];
            if (!bt && !bv) continue;
            NSMutableDictionary *nb = [NSMutableDictionary dictionary];
            [nb setObject:(bt ? bt : @"") forKey:@"title"];
            // 颜色：优先用 API 的 c；未给时按品牌双色分配（前橙后蓝）
            id bcObj = [b objectForKey:@"c"];
            if (!bcObj) bcObj = [b objectForKey:@"color"];
            NSString *bc = [bcObj isKindOfClass:[NSString class]] ? (NSString *)bcObj : nil;
            if (!bc || [bc length] == 0) {
                bc = (i >= 2) ? @"#2F86D9" : @"#D66920";
            }
            [nb setObject:bc forKey:@"color"];
            // a: url / copy / close —— 原样透传到内部 action 字段
            NSString *act = ba ? ba : @"url";
            if (![act isEqualToString:@"url"] &&
                ![act isEqualToString:@"copy"] &&
                ![act isEqualToString:@"close"]) {
                act = @"close";
            }
            [nb setObject:act forKey:@"action"];
            // copy 动作的 v 是待复制文本，也可能是 url，统一放 url 字段
            [nb setObject:(bv ? bv : @"") forKey:@"url"];
            [nb setObject:[NSNumber numberWithBool:YES] forKey:@"dismiss"];
            [bs addObject:nb];
        }
    }

    // ---- 频率策略：新站 API 的 policy(0/1/2) → 内部 frequency.interval ----
    //   0=always / 1=once / 2=everyN；everyN 数字存 frequency.everyN
    NSMutableDictionary *freq = [NSMutableDictionary dictionary];
    if (policyObj && [policyObj respondsToSelector:@selector(integerValue)]) {
        NSInteger pol = [policyObj integerValue];
        if (pol == 0) [freq setObject:@"always" forKey:@"interval"];
        else if (pol == 2) [freq setObject:@"everyN" forKey:@"interval"];
        else [freq setObject:@"once" forKey:@"interval"];
    } else {
        // 无 policy 字段：兜底 always（保证 API 结构缺失时不误伤）
        [freq setObject:@"always" forKey:@"interval"];
    }
    id everyNObj = [d objectForKey:@"everyN"];
    if (!everyNObj) everyNObj = [d objectForKey:@"every_n"];
    NSInteger everyN = 1;
    if (everyNObj && [everyNObj respondsToSelector:@selector(integerValue)]) everyN = [everyNObj integerValue];
    if (everyN < 1) everyN = 1;
    [freq setObject:[NSNumber numberWithInteger:everyN] forKey:@"everyN"];

    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    [out setObject:brand forKey:@"brand"];
    [out setObject:bs forKey:@"buttons"];
    [out setObject:freq forKey:@"frequency"];
    id f = [d objectForKey:@"footer"];
    [out setObject:(f ? f : @"") forKey:@"footer"];
    [out setObject:[NSNumber numberWithBool:YES] forKey:@"enabled"];
    id rv = [d objectForKey:@"revision"];
    if (!rv) rv = [d objectForKey:@"version"];
    if (!rv) rv = [d objectForKey:@"contentHash"];
    if (rv) [out setObject:rv forKey:@"revision"];

    // ---- 启动延迟（秒 0-30）：透传给 show 流程做 dispatch_after ----
    if (delayObj && [delayObj respondsToSelector:@selector(integerValue)]) {
        [out setObject:[NSNumber numberWithInteger:[delayObj integerValue]] forKey:@"delay"];
    } else {
        [out setObject:[NSNumber numberWithInteger:0] forKey:@"delay"];
    }
    // ---- 模板专属开关：模板 2 取消按钮 / 模板 4 自动读取 App 图标 ----
    id scObj = [d objectForKey:@"show_cancel"];
    [out setObject:[NSNumber numberWithBool:QMBoolVal(scObj)] forKey:@"show_cancel"];
    id aiObj = [d objectForKey:@"auto_app_icon"];
    [out setObject:[NSNumber numberWithBool:QMBoolVal(aiObj)] forKey:@"auto_app_icon"];

    // ---- 模板号 tpl（0-4）：透传给渲染层按模板出样式 ----
    id tplObj = [d objectForKey:@"tpl"];
    if (tplObj && [tplObj respondsToSelector:@selector(integerValue)]) {
        [out setObject:[NSNumber numberWithInteger:[tplObj integerValue]] forKey:@"tpl"];
    }
    return out;
}

// ---- 本地缓存：API 成功后落盘，失败时优先使用，最后才极简兜底 ----
static NSString *qm_cache_path(void) {
    const char *h = qm_home();
    if (!h) return nil;
    char p[640];
    snprintf(p, sizeof(p), "%s/Documents/qm_popup_cache.json", h);
    return [NSString stringWithUTF8String:p];
}

static void qm_cache_write(NSData *d) {
    if (!d || [d length] == 0) return;
    NSString *p = qm_cache_path();
    if (!p) return;
    BOOL ok = [d writeToFile:p atomically:YES];
    qm_log("CFG 缓存写入%s", ok ? "成功" : "失败");
}

static NSDictionary *qm_cache_read(void) {
    NSString *p = qm_cache_path();
    if (!p) return nil;
    NSData *d = [NSData dataWithContentsOfFile:p];
    if (!d || [d length] == 0) return nil;
    NSError *e = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:&e];
    NSDictionary *cfg = qm_normalize(obj);
    qm_log("CFG 缓存读取%s", cfg ? "命中" : "不可用");
    return cfg;
}

static void qm_try_url(NSUInteger idx) {
    NSArray *urls = qm_cfg_urls();
    if (idx >= [urls count]) {
        // 关键：NSURLSession 回调可能在后台队列，UI 必须回主队列创建
        qm_log("CFG 全部地址均失败，准备回退");
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDictionary *cached = qm_cache_read();
            if (cached) {
                [[UIPasteboard generalPasteboard] setString:@"QM16-CACHE 远程失败，用本地缓存"];
                qm_show_with_cfg(cached);
            } else {
                [[UIPasteboard generalPasteboard] setString:@"QM16-FBK 远程失败，极简兜底"];
                qm_show_with_cfg(QMFallbackConfig());
            }
        });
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
            qm_cache_write(data);
            dispatch_async(dispatch_get_main_queue(), ^{
                qm_show_with_cfg(cfg);
            });
        } else {
            qm_try_url(idx + 1);
        }
    }];
    [task resume];
}

static void qm_show_now(void) {
    // 始终走远程配置；拉不到会自动回退到极简兜底
    qm_try_url(0);
}

__attribute__((constructor))
static void qm_popup_init(void) {
    qm_log_open();
    qm_log("=== POPUP MODULE v15 STARTED pid=%d ===", getpid());

    // 剪贴板自证（诊断通道）
    dispatch_async(dispatch_get_main_queue(), ^{
        [[UIPasteboard generalPasteboard] setString:@"QM15-1 插件已被dyld加载"];
    });

    // 主路径：等 App 完成启动再弹。构造阶段 App 还没进前台，
    // 此时建 window 往往拿不到 active scene（可用版 NoticeGuard 也是等这个通知）。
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

    // 兜底：万一通知这条路没走通（例如已被提前错过），3 秒后再试一次
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        QMManager *m = [QMManager shared];
        // 已调度过（含 delay 延迟中）则不再重复触发，避免重复拉取/重复弹
        if (!m.displayWindow && !g_popupScheduled) {
            qm_log("POPUP 兜底触发（3s 后仍无窗口）");
            qm_show_now();
        }
    });
}
