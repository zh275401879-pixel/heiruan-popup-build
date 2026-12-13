// UIKitExt.h —— 仅用于诊断/测试版的补充声明。
// 不改变任何既有文件；只补齐 stub/UIKit.h 未声明、但运行时真实存在的 API，
// 使编译器能生成正确的 objc_msgSend 调用（属性/方法本身由系统 UIKit 提供）。
#pragma once

// Real iOS SDK provides all declarations; skip stub supplements
#ifndef QM_USE_REAL_SDK

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

// UIScene.activationState：0=ForegroundActive 1=ForegroundInactive 2=Background -1=Unattached
@interface UIWindowScene (QMExt)
- (NSInteger)activationState;
@end

// UIView 上真实存在但 stub 未声明的访问器
@interface UIView (QMExt)
- (UIView *)superview;
- (UIWindow *)window;
- (BOOL)isHidden;
- (void)setHidden:(BOOL)h;
- (void)bringSubviewToFront:(UIView *)v;
@end

@interface NSString (QMExt)
+ (id)stringWithUTF8String:(const char *)s;
@end

// UIApplication.delegate：UIKit 真实属性，stub 未声明；仅取宿主已有的 delegate（不新建）
@interface UIApplication (QMExt)
- (id)delegate;
@end

// UIWindow 的 scene 绑定初始化（iOS 13+）。只用来给「诊断浮窗」兜底，
// 不用于抽屉；没有 scene 时该初始化会失败，调用方必须判空。
@interface UIWindow (QMExt)
- (instancetype)initWithWindowScene:(UIWindowScene *)scene;
@end

// UITextView：只要 text/font/textColor/editable/scrollEnabled 五个访问器，
// 真实类继承自 UIScrollView（也就继承 UIView），这里按 UIView 声明即可正确派发。
@interface UITextView : UIView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, strong) UIFont *font;
@property (nonatomic, strong) UIColor *textColor;
@property (nonatomic) BOOL editable;
@property (nonatomic) BOOL scrollEnabled;
@end

// 三指双击呼出诊断面板
@interface UITapGestureRecognizer (QMExt)
@property (nonatomic) NSUInteger numberOfTapsRequired;
@property (nonatomic) NSUInteger numberOfTouchesRequired;
@end

extern void dispatch_async(dispatch_queue_t q, dispatch_block_t b);

// ============================================================================
// v9 追加：独立窗口承载的卡片弹窗所需的全部声明
// 说明：全部按「运行时真实存在」的 API 声明，不新增任何实现；
//       只让编译器生成正确的 objc_msgSend 调用。
// ============================================================================

// ---- UIEdgeInsets（真实布局：4 × CGFloat）----
#ifndef QM_EDGE_INSETS_DEFINED
#define QM_EDGE_INSETS_DEFINED
typedef struct UIEdgeInsets {
    CGFloat top, left, bottom, right;
} UIEdgeInsets;
static inline UIEdgeInsets UIEdgeInsetsMake(CGFloat t, CGFloat l, CGFloat b, CGFloat r) {
    UIEdgeInsets e; e.top = t; e.left = l; e.bottom = b; e.right = r; return e;
}
#endif

// ---- 场景激活状态 ----
typedef NSInteger UISceneActivationState;
enum {
    UISceneActivationStateUnattached         = -1,
    UISceneActivationStateForegroundActive   = 0,
    UISceneActivationStateForegroundInactive = 1,
    UISceneActivationStateBackground         = 2,
};

@interface UIWindowScene (QMExt9)
- (UISceneActivationState)activationState;
@end

// ---- UIView：safe area 与布局同步 ----
@interface UIView (QMExt9)
@property (nonatomic) CGPoint center;
- (UIEdgeInsets)safeAreaInsets;
- (void)layoutIfNeeded;
- (void)setNeedsLayout;
- (void)setTag:(NSInteger)t;
- (NSInteger)tag;
- (BOOL)isUserInteractionEnabled;
- (void)setUserInteractionEnabled:(BOOL)v;
@end

// ---- UIViewController：容器与生命周期 ----
@interface UIViewController (QMExt9)
@property (nonatomic, strong) UIView *view;
- (void)viewDidLoad;
- (void)viewWillLayoutSubviews;
- (void)viewDidLayoutSubviews;
- (void)addChildViewController:(UIViewController *)c;
- (void)didMoveToParentViewController:(UIViewController *)p;
- (void)willMoveToParentViewController:(UIViewController *)p;
- (void)removeFromParentViewController;
- (UIViewController *)presentedViewController;
@end

// ---- 手势：平移（下滑关闭）----
typedef NSInteger UIGestureRecognizerState;
enum {
    UIGestureRecognizerStatePossible   = 0,
    UIGestureRecognizerStateBegan      = 1,
    UIGestureRecognizerStateChanged    = 2,
    UIGestureRecognizerStateEnded      = 3,
    UIGestureRecognizerStateCancelled  = 4,
    UIGestureRecognizerStateFailed     = 5,
};

@interface UIGestureRecognizer (QMExt9)
- (void)setDelegate:(id)d;
- (UIGestureRecognizerState)state;
- (void)setCancelsTouchesInView:(BOOL)v;
@end

@interface UIPanGestureRecognizer : UIGestureRecognizer
- (CGPoint)translationInView:(UIView *)v;
- (void)setTranslation:(CGPoint)t inView:(UIView *)v;
- (CGPoint)velocityInView:(UIView *)v;
@end

// ---- UILabel 多行 ----
@interface UILabel (QMExt9)
- (void)setNumberOfLines:(NSInteger)n;
- (void)setTextAlignment:(NSTextAlignment)a;
@end

#endif // QM_USE_REAL_SDK
