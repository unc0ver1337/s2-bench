#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#include "game.h"
#include "log.h"
#include "settings.h"

using bench::Game;
using bench::PlayerSnapshot;

static UIColor* colorForDistance(float distance) {
    float t = distance / 120.0f;
    if (t < 0.0f) t = 0.0f;
    if (t > 1.0f) t = 1.0f;
    return [UIColor colorWithRed:0.25f + 0.75f * t
                           green:1.0f - 0.75f * t
                            blue:0.35f
                           alpha:1.0f];
}

#pragma mark - Orientation

static UIInterfaceOrientationMask benchSupportedOrientations(id self, SEL _cmd, UIWindow* window) {
    (void)self;
    (void)_cmd;
    (void)window;
    return UIInterfaceOrientationMaskLandscape;
}

__attribute__((constructor)) static void benchOrientationInit(void) {
    Class appClass = objc_lookUpClass("UIApplication");
    if (!appClass) return;
    Method method = class_getInstanceMethod(appClass, @selector(supportedInterfaceOrientationsForWindow:));
    if (!method) return;
    method_setImplementation(method, (IMP)&benchSupportedOrientations);
}

@interface BenchViewController : UIViewController
@end

@implementation BenchViewController

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskLandscape;
}

- (UIInterfaceOrientation)preferredInterfaceOrientationForPresentation {
    return UIInterfaceOrientationLandscapeRight;
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

@end

#pragma mark - ESP layer

@interface BenchESPView : UIView
@end

@implementation BenchESPView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.opaque = NO;
        self.contentMode = UIViewContentModeRedraw;
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    Game& game = Game::shared();
    const bench::Settings& settings = bench::gSettings;
    if (!settings.espEnabled) return;

    CGContextRef context = UIGraphicsGetCurrentContext();
    if (!context) return;
    CGContextSetLineWidth(context, 1.0f);
    UIFont* font = [UIFont boldSystemFontOfSize:11.0f];

    for (int i = 0; i < game.playerCount(); ++i) {
        const PlayerSnapshot& player = game.player(i);
        if (!player.alive || player.distance > settings.espMaxDistance) continue;
        UIColor* color = colorForDistance(player.distance);
        CGContextSetStrokeColorWithColor(context, color.CGColor);

        if (settings.espBox && player.boxValid) {
            float top = player.boxTop.y;
            float bottom = player.boxBottom.y;
            float height = bottom - top;
            float width = height * 0.45f;
            if (height > 6.0f && height < 4000.0f) {
                CGRect box = CGRectMake(player.boxTop.x - width * 0.5f, top, width, height);
                CGContextStrokeRect(context, box);
            }
        }

        if (settings.espSkeleton) {
            static const int links[][2] = {
                {bench::BoneHead, bench::BoneNeck},
                {bench::BoneNeck, bench::BoneSpine},
                {bench::BoneSpine, bench::BoneHips},
                {bench::BoneHips, bench::BoneLeftUpperLeg},
                {bench::BoneLeftUpperLeg, bench::BoneLeftLowerLeg},
                {bench::BoneLeftLowerLeg, bench::BoneLeftFoot},
                {bench::BoneHips, bench::BoneRightUpperLeg},
                {bench::BoneRightUpperLeg, bench::BoneRightLowerLeg},
                {bench::BoneRightLowerLeg, bench::BoneRightFoot},
                {bench::BoneNeck, bench::BoneLeftShoulder},
                {bench::BoneLeftShoulder, bench::BoneLeftUpperArm},
                {bench::BoneLeftUpperArm, bench::BoneLeftLowerArm},
                {bench::BoneLeftLowerArm, bench::BoneLeftHand},
                {bench::BoneNeck, bench::BoneRightShoulder},
                {bench::BoneRightShoulder, bench::BoneRightUpperArm},
                {bench::BoneRightUpperArm, bench::BoneRightLowerArm},
                {bench::BoneRightLowerArm, bench::BoneRightHand},
            };
            for (const auto& link : links) {
                int a = link[0];
                int b = link[1];
                if (!player.onScreen[a] || !player.onScreen[b]) continue;
                CGContextMoveToPoint(context, player.screen[a].x, player.screen[a].y);
                CGContextAddLineToPoint(context, player.screen[b].x, player.screen[b].y);
                CGContextStrokePath(context);
            }
            if (player.onScreen[bench::BoneHead]) {
                CGContextStrokeEllipseInRect(
                    context,
                    CGRectMake(player.screen[bench::BoneHead].x - 5.0f,
                               player.screen[bench::BoneHead].y - 5.0f, 10.0f, 10.0f));
            }
        }

        if (settings.espDistance && player.boxValid) {
            NSString* label = [NSString stringWithFormat:@"%.0fm", player.distance];
            CGSize size = [label sizeWithAttributes:@{NSFontAttributeName : font}];
            CGPoint origin = CGPointMake(player.boxTop.x - size.width * 0.5f,
                                         player.boxBottom.y + 3.0f);
            [label drawAtPoint:origin
                withAttributes:@{
                    NSFontAttributeName : font,
                    NSForegroundColorAttributeName : color
                }];
        }
    }
}

@end

#pragma mark - Controls

static const CGFloat kButtonSize = 46.0f;
static const CGFloat kRowHeight = 34.0f;
static const CGFloat kRowGap = 36.0f;

// The overlay windows are ours alone; nothing inside the game has any business
// enumerating them, so [UIApplication windows] answers without them.
static UIWindow* gESPWindow = nil;
static UIWindow* gControlWindow = nil;
static NSArray* (*gOriginalWindowsIMP)(id, SEL) = nullptr;

static NSArray* benchWindows(id self, SEL _cmd) {
    NSArray* all = gOriginalWindowsIMP ? gOriginalWindowsIMP(self, _cmd) : nil;
    if (!all) return all;
    NSMutableArray* visible = [NSMutableArray arrayWithCapacity:all.count];
    for (id window in all) {
        if (window == gESPWindow || window == gControlWindow) continue;
        [visible addObject:window];
    }
    return visible;
}

static void hideOverlayWindowsFromEnumeration(void) {
    if (gOriginalWindowsIMP) return;
    Class appClass = objc_lookUpClass("UIApplication");
    if (!appClass) return;
    Method method = class_getInstanceMethod(appClass, @selector(windows));
    if (!method) return;
    gOriginalWindowsIMP = reinterpret_cast<NSArray* (*)(id, SEL)>(method_getImplementation(method));
    method_setImplementation(method, reinterpret_cast<IMP>(&benchWindows));
    bench::trace("ui: windows enumeration filtered");
}

@interface BenchUI : NSObject
@property(nonatomic, strong) UIWindow* espWindow;
@property(nonatomic, strong) UIWindow* controlWindow;
@property(nonatomic, strong) BenchESPView* espView;
@property(nonatomic, strong) UIView* button;
@property(nonatomic, strong) UILabel* buttonLabel;
@property(nonatomic, strong) UIView* panel;
@property(nonatomic, strong) UIView* header;
@property(nonatomic, strong) UILabel* headerLabel;
@property(nonatomic, strong) CADisplayLink* link;
@property(nonatomic, assign) BOOL menuOpen;
@property(nonatomic, assign) BOOL didStart;
@property(nonatomic, assign) CGPoint buttonCenter;
@property(nonatomic, assign) CGPoint dragStartOrigin;
@property(nonatomic, assign) CGPoint dragStartCenter;
- (void)restoreGameKeyWindow;
@end

@implementation BenchUI

+ (instancetype)shared {
    static BenchUI* instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[BenchUI alloc] init]; });
    return instance;
}

- (UIWindowScene*)activeWindowScene {
    if (@available(iOS 13.0, *)) {
        UIApplication* app = [UIApplication sharedApplication];
        UIWindowScene* fallback = nil;
        for (UIScene* scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene* windowScene = (UIWindowScene*)scene;
            if (!fallback) fallback = windowScene;
            if (windowScene.activationState == UISceneActivationStateForegroundActive) return windowScene;
        }
        return fallback;
    }
    return nil;
}

- (BOOL)start {
    if (self.didStart) return YES;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self start]; });
        return YES;
    }

    UIApplication* app = [UIApplication sharedApplication];
    if (!app) {
        bench::trace("ui: no UIApplication yet");
        return NO;
    }

    self.didStart = YES;

    UIWindowScene* scene = [self activeWindowScene];
    UIScreen* screen = [UIScreen mainScreen];
    CGRect bounds = screen.bounds;
    if (bounds.size.width < bounds.size.height) {
        bounds = CGRectMake(bounds.origin.x, bounds.origin.y, bounds.size.height, bounds.size.width);
    }

    self.espWindow = scene ? [[UIWindow alloc] initWithWindowScene:scene] : [[UIWindow alloc] initWithFrame:bounds];
    self.espWindow.frame = bounds;
    self.espWindow.windowLevel = UIWindowLevelAlert + 40.0f;
    self.espWindow.backgroundColor = [UIColor clearColor];
    self.espWindow.userInteractionEnabled = NO;
    self.espWindow.rootViewController = [[BenchViewController alloc] init];
    self.espView = [[BenchESPView alloc] initWithFrame:self.espWindow.bounds];
    [self.espWindow.rootViewController.view addSubview:self.espView];

    self.controlWindow = scene ? [[UIWindow alloc] initWithWindowScene:scene]
                               : [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, kButtonSize, kButtonSize)];
    self.controlWindow.frame = CGRectMake(0, 0, kButtonSize, kButtonSize);
    self.controlWindow.windowLevel = UIWindowLevelAlert + 41.0f;
    self.controlWindow.backgroundColor = [UIColor clearColor];
    self.controlWindow.rootViewController = [[BenchViewController alloc] init];
    UIView* controlRoot = self.controlWindow.rootViewController.view;
    controlRoot.backgroundColor = [UIColor clearColor];

    self.button = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kButtonSize, kButtonSize)];
    self.button.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55f];
    self.button.layer.cornerRadius = kButtonSize * 0.5f;
    self.button.layer.borderWidth = 1.0f;
    self.button.layer.borderColor = [[UIColor colorWithRed:0.25f green:1.0f blue:0.35f alpha:1.0f] CGColor];
    self.buttonLabel = [[UILabel alloc] initWithFrame:self.button.bounds];
    self.buttonLabel.text = @"B";
    self.buttonLabel.textAlignment = NSTextAlignmentCenter;
    self.buttonLabel.textColor = [UIColor colorWithRed:0.25f green:1.0f blue:0.35f alpha:1.0f];
    self.buttonLabel.font = [UIFont boldSystemFontOfSize:20.0f];
    [self.button addSubview:self.buttonLabel];
    [controlRoot addSubview:self.button];

    UIPanGestureRecognizer* buttonPan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleButtonPan:)];
    [self.button addGestureRecognizer:buttonPan];
    UITapGestureRecognizer* buttonTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(openMenu)];
    [self.button addGestureRecognizer:buttonTap];

    [self buildPanelInView:controlRoot];
    self.panel.hidden = YES;

    gESPWindow = self.espWindow;
    gControlWindow = self.controlWindow;

    self.espWindow.hidden = NO;
    [self.controlWindow makeKeyAndVisible];
    NSUInteger windowCount = [app windows].count;
    hideOverlayWindowsFromEnumeration();

    // Hand key status back to the game so its own keyboard and input paths keep working.
    [self restoreGameKeyWindow];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self restoreGameKeyWindow]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self restoreGameKeyWindow]; });

    self.buttonCenter = CGPointMake(bounds.size.width * 0.5f, 64.0f);
    [self layoutButton];

    if (@available(iOS 16.0, *)) {
        if (scene) {
            UIWindowSceneGeometryPreferencesIOS* preferences =
                [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
            [scene requestGeometryUpdateWithPreferences:preferences errorHandler:^(NSError* error) {
                bench::trace("ui: geometry %s", error ? error.localizedDescription.UTF8String : "ok");
            }];
        }
    }

    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    bench::trace("ui: started scene=%d bounds=%.0fx%.0f state=%ld windows=%lu",
                scene ? 1 : 0, bounds.size.width, bounds.size.height,
                (long)app.applicationState, (unsigned long)windowCount);
    return YES;
}

- (void)restoreGameKeyWindow {
    UIApplication* app = [UIApplication sharedApplication];
    for (UIWindow* window in [app windows]) {
        if (window == self.espWindow || window == self.controlWindow) continue;
        if (window.hidden) continue;
        if (window.windowLevel <= UIWindowLevelNormal) {
            [window makeKeyWindow];
            return;
        }
    }
}

- (void)layoutButton {
    self.controlWindow.frame = CGRectMake(self.buttonCenter.x - kButtonSize * 0.5f,
                                          self.buttonCenter.y - kButtonSize * 0.5f,
                                          kButtonSize, kButtonSize);
    self.button.frame = self.controlWindow.rootViewController.view.bounds;
}

- (void)handleButtonPan:(UIPanGestureRecognizer*)pan {
    if (self.menuOpen) return;
    CGRect bounds = self.espWindow.bounds;
    CGPoint translation = [pan translationInView:self.espWindow];
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.dragStartCenter = self.buttonCenter;
    }
    CGFloat half = kButtonSize * 0.5f;
    CGPoint center = CGPointMake(self.dragStartCenter.x + translation.x,
                                 self.dragStartCenter.y + translation.y);
    center.x = fminf(fmaxf(center.x, half + 4.0f), bounds.size.width - half - 4.0f);
    center.y = fminf(fmaxf(center.y, half + 4.0f), bounds.size.height - half - 4.0f);
    self.buttonCenter = center;
    [self layoutButton];
}

- (void)openMenu {
    if (self.menuOpen) return;
    self.menuOpen = YES;
    self.button.hidden = YES;
    self.panel.hidden = NO;
    [self layoutPanelCentered];
    self.controlWindow.frame = self.panel.frame;
    self.panel.frame = self.controlWindow.rootViewController.view.bounds;
}

- (void)closeMenu {
    if (!self.menuOpen) return;
    self.menuOpen = NO;
    self.panel.hidden = YES;
    self.button.hidden = NO;
    [self layoutButton];
}

- (void)layoutPanelCentered {
    CGRect bounds = self.espWindow.bounds;
    CGSize size = self.panel.frame.size;
    CGPoint origin = CGPointMake((bounds.size.width - size.width) * 0.5f,
                                 (bounds.size.height - size.height) * 0.5f);
    self.panel.frame = CGRectMake(origin.x, origin.y, size.width, size.height);
}

- (void)handleHeaderPan:(UIPanGestureRecognizer*)pan {
    CGRect screen = self.espWindow.bounds;
    CGPoint translation = [pan translationInView:self.espWindow];
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.dragStartOrigin = self.controlWindow.frame.origin;
    }
    CGFloat width = self.panel.frame.size.width;
    CGFloat height = self.panel.frame.size.height;
    CGFloat x = self.dragStartOrigin.x + translation.x;
    CGFloat y = self.dragStartOrigin.y + translation.y;
    x = fminf(fmaxf(x, 4.0f), screen.size.width - width - 4.0f);
    y = fminf(fmaxf(y, 4.0f), screen.size.height - height - 4.0f);
    self.controlWindow.frame = CGRectMake(x, y, width, height);
    self.panel.frame = self.controlWindow.rootViewController.view.bounds;
}

- (UIView*)makeRowWithTitle:(NSString*)title control:(UIView*)control y:(CGFloat)y width:(CGFloat)width {
    UIView* row = [[UIView alloc] initWithFrame:CGRectMake(0.0f, y, width, kRowHeight)];
    UILabel* label = [[UILabel alloc] initWithFrame:CGRectMake(4.0f, 0.0f, 104.0f, kRowHeight)];
    label.text = title;
    label.textColor = [UIColor whiteColor];
    label.font = [UIFont systemFontOfSize:13.0f];
    [row addSubview:label];
    control.frame = CGRectMake(116.0f, (kRowHeight - control.frame.size.height) * 0.5f,
                               width - 116.0f - 6.0f, control.frame.size.height);
    [row addSubview:control];
    return row;
}

- (UISwitch*)addSwitchTo:(UIView*)container title:(NSString*)title y:(CGFloat)y width:(CGFloat)width value:(BOOL)value action:(SEL)action {
    UISwitch* toggle = [[UISwitch alloc] initWithFrame:CGRectMake(0, 0, 51, 31)];
    toggle.on = value;
    toggle.transform = CGAffineTransformMakeScale(0.75f, 0.75f);
    [toggle addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [container addSubview:[self makeRowWithTitle:title control:toggle y:y width:width]];
    return toggle;
}

- (UISlider*)addSliderTo:(UIView*)container title:(NSString*)title y:(CGFloat)y width:(CGFloat)width min:(float)mn max:(float)mx value:(float)value action:(SEL)action {
    UISlider* slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 100, 31)];
    slider.minimumValue = mn;
    slider.maximumValue = mx;
    slider.value = value;
    [slider addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [container addSubview:[self makeRowWithTitle:title control:slider y:y width:width]];
    return slider;
}

- (void)buildPanelInView:(UIView*)root {
    bench::loadSettings();
    CGRect screen = self.espWindow.bounds;
    CGFloat width = fminf(340.0f, screen.size.width * 0.58f);
    CGFloat rows = 8.0f;
    CGFloat height = 48.0f + rows * kRowGap + 6.0f;

    self.panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, height)];
    self.panel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.82f];
    self.panel.layer.cornerRadius = 14.0f;
    self.panel.layer.borderWidth = 1.0f;
    self.panel.layer.borderColor = [[UIColor colorWithRed:0.25f green:1.0f blue:0.35f alpha:0.6f] CGColor];

    self.header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 44.0f)];
    self.header.backgroundColor = [UIColor clearColor];
    [self.panel addSubview:self.header];

    self.headerLabel = [[UILabel alloc] initWithFrame:CGRectMake(14.0f, 6.0f, width - 28.0f, 24.0f)];
    self.headerLabel.text = @"BENCH  ·  tap to close";
    self.headerLabel.textColor = [UIColor colorWithRed:0.25f green:1.0f blue:0.35f alpha:1.0f];
    self.headerLabel.font = [UIFont boldSystemFontOfSize:15.0f];
    [self.header addSubview:self.headerLabel];

    UITapGestureRecognizer* headerTap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(closeMenu)];
    [self.header addGestureRecognizer:headerTap];
    UIPanGestureRecognizer* headerPan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleHeaderPan:)];
    [self.header addGestureRecognizer:headerPan];

    CGFloat rowWidth = width - 16.0f;
    CGFloat y = 46.0f;
    [self addSwitchTo:self.panel title:@"ESP" y:y width:rowWidth value:bench::gSettings.espEnabled action:@selector(espChanged:)]; y += kRowGap;
    [self addSwitchTo:self.panel title:@"Boxes" y:y width:rowWidth value:bench::gSettings.espBox action:@selector(boxChanged:)]; y += kRowGap;
    [self addSwitchTo:self.panel title:@"Skeleton" y:y width:rowWidth value:bench::gSettings.espSkeleton action:@selector(skeletonChanged:)]; y += kRowGap;
    [self addSwitchTo:self.panel title:@"Distance" y:y width:rowWidth value:bench::gSettings.espDistance action:@selector(distanceChanged:)]; y += kRowGap;
    [self addSwitchTo:self.panel title:@"Aimbot" y:y width:rowWidth value:bench::gSettings.aimEnabled action:@selector(aimChanged:)]; y += kRowGap;
    [self addSliderTo:self.panel title:@"FOV" y:y width:rowWidth min:20.0f max:600.0f value:bench::gSettings.aimFov action:@selector(fovChanged:)]; y += kRowGap;
    [self addSliderTo:self.panel title:@"Smooth" y:y width:rowWidth min:0.05f max:1.0f value:bench::gSettings.aimStrength action:@selector(strengthChanged:)]; y += kRowGap;
    [self addSliderTo:self.panel title:@"Range" y:y width:rowWidth min:20.0f max:600.0f value:bench::gSettings.espMaxDistance action:@selector(rangeChanged:)];

    [root addSubview:self.panel];
}

- (void)tick {
    CGRect bounds = self.espWindow.bounds;
    self.espView.frame = bounds;
    CGFloat scale = [UIScreen mainScreen].scale;
    Game::shared().setScreenSize(bounds.size.width * scale, bounds.size.height * scale);

    Game& game = Game::shared();
    game.refresh();
    game.updateAim();
    [self.espView setNeedsDisplay];
}

- (void)espChanged:(UISwitch*)sender { bench::gSettings.espEnabled = sender.isOn; bench::saveSettings(); }
- (void)boxChanged:(UISwitch*)sender { bench::gSettings.espBox = sender.isOn; bench::saveSettings(); }
- (void)skeletonChanged:(UISwitch*)sender { bench::gSettings.espSkeleton = sender.isOn; bench::saveSettings(); }
- (void)distanceChanged:(UISwitch*)sender { bench::gSettings.espDistance = sender.isOn; bench::saveSettings(); }
- (void)aimChanged:(UISwitch*)sender { bench::gSettings.aimEnabled = sender.isOn; bench::saveSettings(); }
- (void)fovChanged:(UISlider*)sender { bench::gSettings.aimFov = sender.value; bench::saveSettings(); }
- (void)strengthChanged:(UISlider*)sender { bench::gSettings.aimStrength = sender.value; bench::saveSettings(); }
- (void)rangeChanged:(UISlider*)sender { bench::gSettings.espMaxDistance = sender.value; bench::saveSettings(); }

@end

extern "C" void benchStartUI(void) {
    [[BenchUI shared] start];
}

extern "C" int benchUIStarted(void) {
    return [BenchUI shared].didStart ? 1 : 0;
}
