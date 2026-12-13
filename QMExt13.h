// QMExt13.h —— v13「照原包结构」实现所需的补充声明。
// 只声明运行时真实存在的 API，不提供任何实现；目的仅是让编译器生成正确的
// objc_msgSend 调用，符号由系统框架在运行时提供（具名绑定，见 build_v13.sh）。
#pragma once

// Real iOS SDK provides all declarations; skip stub supplements
#ifndef QM_USE_REAL_SDK

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

// ============================================================================
// 一、Foundation 补充
// ============================================================================
@interface NSString (QM13)
+ (instancetype)stringWithUTF8String:(const char *)s;
- (BOOL)isEqualToString:(NSString *)s;
- (BOOL)hasPrefix:(NSString *)s;
- (NSString *)lowercaseString;
- (NSString *)substringFromIndex:(NSUInteger)i;
@property (nonatomic, readonly) double doubleValue;
@end

@interface NSData (QM13)
@property (nonatomic, readonly) NSUInteger length;
@end

@interface NSURL (QM13)
- (NSString *)scheme;
@end

@interface NSDictionary (QM13)
- (id)objectForKey:(id)k;
- (id)objectForKeyedSubscript:(id)k;
@end

@interface NSMutableDictionary : NSDictionary
+ (instancetype)dictionary;
- (void)setObject:(id)o forKey:(id)k;
@end

@interface NSArray (QM13)
@property (nonatomic, readonly) id firstObject;
@property (nonatomic, readonly) id lastObject;
- (BOOL)containsObject:(id)o;
@end

@interface NSMutableArray (QM13)
+ (instancetype)array;
- (void)addObject:(id)o;
@end

@interface NSSet (QM13)
- (NSArray *)allObjects;
@end

@interface NSBundle : NSObject
+ (NSBundle *)mainBundle;
@property (nonatomic, readonly) NSString *bundleIdentifier;
@end

@interface NSNotificationCenter : NSObject
+ (NSNotificationCenter *)defaultCenter;
- (void)addObserver:(id)o selector:(SEL)s name:(NSString *)n object:(id)obj;
- (void)removeObserver:(id)o;
@end

// ============================================================================
// 二、UIKit 补充：呈现控制 / 转场 / 生命周期
// ============================================================================
typedef NSInteger UIModalPresentationStyle;

#ifndef QM_MODAL_STYLE_DEFINED
#define QM_MODAL_STYLE_DEFINED
static const NSInteger UIModalPresentationFullScreen     = 0;
static const NSInteger UIModalPresentationCustom         = 4;
static const NSInteger UIModalPresentationOverFullScreen = 5;
#endif

// 转场委托协议：空壳即可，运行时由 UIKit 按 respondsToSelector 询问
@protocol UIViewControllerTransitioningDelegate
@end

@interface UIViewController (QM13)
@property (nonatomic) UIModalPresentationStyle modalPresentationStyle;
@property (nonatomic) NSInteger modalTransitionStyle;
@property (nonatomic, strong) id<UIViewControllerTransitioningDelegate> transitioningDelegate;
@property (nonatomic) BOOL modalInPresentation;
@property (nonatomic, readonly) UIViewController *presentingViewController;
@property (nonatomic, readonly) UIWindow *window;
- (void)viewWillAppear:(BOOL)animated;
- (void)viewDidAppear:(BOOL)animated;
- (void)viewWillDisappear:(BOOL)animated;
- (void)dismissViewControllerAnimated:(BOOL)a completion:(void (^)(void))c;
@end

// 关键：UIPresentationController —— 原包 RemotePopup.dylib 的 RPCardPresentation 的父类
@interface UIPresentationController : NSObject
- (instancetype)initWithPresentedViewController:(UIViewController *)p
                       presentingViewController:(UIViewController *)pp;
@property (nonatomic, readonly) UIView *containerView;
@property (nonatomic, readonly) UIView *presentedView;
@property (nonatomic, readonly) UIViewController *presentedViewController;
@property (nonatomic, readonly) UIViewController *presentingViewController;
@property (nonatomic, readonly) CGRect frameOfPresentedViewInContainerView;
@property (nonatomic, readonly) BOOL shouldRemovePresentersView;
- (void)presentationTransitionWillBegin;
- (void)containerViewWillLayoutSubviews;
@end

// ============================================================================
// 三、CoreMotion：原包 RPDeviceOverlay 的倾斜效果依赖
// ============================================================================
typedef struct CMAcceleration { double x, y, z; } CMAcceleration;

@interface CMAccelerometerData : NSObject
@property (nonatomic, readonly) CMAcceleration acceleration;
@end

@interface CMMotionManager : NSObject
@property (nonatomic) double accelerometerUpdateInterval;
@property (nonatomic, readonly, getter=isAccelerometerAvailable) BOOL accelerometerAvailable;
- (void)startAccelerometerUpdatesToQueue:(dispatch_queue_t)q
                            withHandler:(void (^)(CMAccelerometerData *d, id err))h;
- (void)stopAccelerometerUpdates;
@end

typedef NSInteger UIDeviceOrientation;
enum {
    UIDeviceOrientationUnknown = 0,
    UIDeviceOrientationPortrait = 1,
    UIDeviceOrientationPortraitUpsideDown = 2,
    UIDeviceOrientationLandscapeLeft = 3,
    UIDeviceOrientationLandscapeRight = 4,
};

@interface UIDevice : NSObject
+ (UIDevice *)currentDevice;
@property (nonatomic, readonly) UIDeviceOrientation orientation;
- (void)beginGeneratingDeviceOrientationNotifications;
- (void)endGeneratingDeviceOrientationNotifications;
@end

// ============================================================================
// 四、QuartzCore：3D 变换
// ============================================================================
#ifndef QM_CATRANSFORM3D_DEFINED
#define QM_CATRANSFORM3D_DEFINED
typedef struct CATransform3D {
    CGFloat m11, m12, m13, m14;
    CGFloat m21, m22, m23, m24;
    CGFloat m31, m32, m33, m34;
    CGFloat m41, m42, m43, m44;
} CATransform3D;
#endif

extern CATransform3D CATransform3DMakeRotation(CGFloat angle, CGFloat x, CGFloat y, CGFloat z);

@interface CALayer (QM13)
@property (nonatomic) CATransform3D transform;
@end

// ============================================================================
// 五、布局计算：真实 UIView 的 sizeThatFits:
// ============================================================================
@interface UIView (QM13)
- (CGSize)sizeThatFits:(CGSize)s;
- (NSArray *)subviews;
@end

#endif // QM_USE_REAL_SDK
