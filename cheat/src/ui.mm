#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#include "game.h"
#include "settings.h"

using bench::Game;
using bench::PlayerSnapshot;
using bench::Settings;
using bench::Vec2;

static UIColor* colorForDistance(float distance) {
    float t = distance / 120.0f;
    if (t < 0.0f) t = 0.0f;
    if (t > 1.0f) t = 1.0f;
    return [UIColor colorWithRed:0.25f + 0.75f * t
                           green:1.0f - 0.75f * t
                            blue:0.35f
                           alpha:1.0f];
}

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
    const Settings& settings = bench::gSettings;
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
                CGContextSetLineWidth(context, 2.0f);
                CGContextStrokeRect(context, CGRectMake(box.origin.x - 1, box.origin.y - 1, 4, 4));
                CGContextSetLineWidth(context, 1.0f);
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

@interface BenchMenuButton : UIView
@property(nonatomic, strong) UILabel* label;
@end

@implementation BenchMenuButton

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55f];
        self.layer.cornerRadius = frame.size.width * 0.5f;
        self.layer.borderWidth = 1.0f;
        self.layer.borderColor = [[UIColor colorWithRed:0.25f green:1.0f blue:0.35f alpha:1.0f] CGColor];
        _label = [[UILabel alloc] initWithFrame:self.bounds];
        _label.text = @"B";
        _label.textAlignment = NSTextAlignmentCenter;
        _label.textColor = [UIColor colorWithRed:0.25f green:1.0f blue:0.35f alpha:1.0f];
        _label.font = [UIFont boldSystemFontOfSize:20.0f];
        [self addSubview:_label];
    }
    return self;
}

@end

@interface BenchRootView : UIView
@property(nonatomic, weak) UIView* passthroughView;
@end

@implementation BenchRootView

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.passthroughView) return nil;
    return hit;
}

@end

@interface BenchUI : NSObject
@property(nonatomic, strong) UIWindow* window;
@property(nonatomic, strong) BenchESPView* espView;
@property(nonatomic, strong) BenchMenuButton* menuButton;
@property(nonatomic, strong) UIView* panel;
@property(nonatomic, strong) CADisplayLink* link;
@property(nonatomic, assign) CGPoint dragStart;
@property(nonatomic, assign) CGPoint buttonOrigin;
@end

@implementation BenchUI

+ (instancetype)shared {
    static BenchUI* instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[BenchUI alloc] init]; });
    return instance;
}

- (void)start {
    if (self.window) return;
    CGRect bounds = [UIScreen mainScreen].bounds;
    self.window = [[UIWindow alloc] initWithFrame:bounds];
    self.window.windowLevel = UIWindowLevelAlert + 50.0f;
    self.window.backgroundColor = [UIColor clearColor];
    self.window.rootViewController = [[UIViewController alloc] init];
    self.window.rootViewController.view.backgroundColor = [UIColor clearColor];

    BenchRootView* root = [[BenchRootView alloc] initWithFrame:bounds];
    root.backgroundColor = [UIColor clearColor];
    self.window.rootViewController.view = root;

    self.espView = [[BenchESPView alloc] initWithFrame:bounds];
    [root addSubview:self.espView];
    root.passthroughView = self.espView;

    CGFloat buttonSize = 44.0f;
    self.menuButton = [[BenchMenuButton alloc] initWithFrame:CGRectMake(18.0f, 120.0f, buttonSize, buttonSize)];
    [root addSubview:self.menuButton];

    UIPanGestureRecognizer* pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self.menuButton addGestureRecognizer:pan];
    UITapGestureRecognizer* tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(togglePanel)];
    [self.menuButton addGestureRecognizer:tap];

    [self buildPanelInView:root];

    self.window.hidden = NO;
    [self.window makeKeyAndVisible];

    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
    [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];

    CGFloat scale = [UIScreen mainScreen].scale;
    Game::shared().setScreenSize(bounds.size.width * scale, bounds.size.height * scale);
}

- (void)handlePan:(UIPanGestureRecognizer*)pan {
    CGPoint translation = [pan translationInView:self.window];
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.buttonOrigin = self.menuButton.frame.origin;
    }
    CGRect frame = self.menuButton.frame;
    frame.origin.x = self.buttonOrigin.x + translation.x;
    frame.origin.y = self.buttonOrigin.y + translation.y;
    self.menuButton.frame = frame;
}

- (void)togglePanel {
    self.panel.hidden = !self.panel.hidden;
}

- (UIView*)rowWithTitle:(NSString*)title control:(UIView*)control y:(CGFloat)y {
    UIView* row = [[UIView alloc] initWithFrame:CGRectMake(12.0f, y, 256.0f, 34.0f)];
    UILabel* label = [[UILabel alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 170.0f, 34.0f)];
    label.text = title;
    label.textColor = [UIColor whiteColor];
    label.font = [UIFont systemFontOfSize:13.0f];
    [row addSubview:label];
    control.frame = CGRectMake(190.0f, 2.0f, control.frame.size.width, control.frame.size.height);
    [row addSubview:control];
    return row;
}

- (UISwitch*)addSwitchTo:(UIView*)container title:(NSString*)title y:(CGFloat)y value:(BOOL)value action:(SEL)action {
    UISwitch* toggle = [[UISwitch alloc] initWithFrame:CGRectMake(0, 0, 51, 31)];
    toggle.on = value;
    toggle.transform = CGAffineTransformMakeScale(0.8f, 0.8f);
    [toggle addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [container addSubview:[self rowWithTitle:title control:toggle y:y]];
    return toggle;
}

- (UISlider*)addSliderTo:(UIView*)container title:(NSString*)title y:(CGFloat)y min:(float)mn max:(float)mx value:(float)value action:(SEL)action {
    UISlider* slider = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 96, 31)];
    slider.minimumValue = mn;
    slider.maximumValue = mx;
    slider.value = value;
    [slider addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    [container addSubview:[self rowWithTitle:title control:slider y:y]];
    return slider;
}

- (void)buildPanelInView:(UIView*)root {
    CGFloat height = 340.0f;
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(18.0f, 176.0f, 280.0f, height)];
    self.panel.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.78f];
    self.panel.layer.cornerRadius = 12.0f;
    self.panel.layer.borderWidth = 1.0f;
    self.panel.layer.borderColor = [[UIColor colorWithRed:0.25f green:1.0f blue:0.35f alpha:0.6f] CGColor];
    self.panel.hidden = YES;

    UILabel* title = [[UILabel alloc] initWithFrame:CGRectMake(12.0f, 8.0f, 256.0f, 26.0f)];
    title.text = @"BENCH";
    title.textColor = [UIColor colorWithRed:0.25f green:1.0f blue:0.35f alpha:1.0f];
    title.font = [UIFont boldSystemFontOfSize:16.0f];
    [self.panel addSubview:title];

    CGFloat y = 40.0f;
    [self addSwitchTo:self.panel title:@"ESP" y:y value:bench::gSettings.espEnabled action:@selector(espChanged:)]; y += 38.0f;
    [self addSwitchTo:self.panel title:@"Boxes" y:y value:bench::gSettings.espBox action:@selector(boxChanged:)]; y += 38.0f;
    [self addSwitchTo:self.panel title:@"Skeleton" y:y value:bench::gSettings.espSkeleton action:@selector(skeletonChanged:)]; y += 38.0f;
    [self addSwitchTo:self.panel title:@"Distance" y:y value:bench::gSettings.espDistance action:@selector(distanceChanged:)]; y += 38.0f;
    [self addSwitchTo:self.panel title:@"Aimbot" y:y value:bench::gSettings.aimEnabled action:@selector(aimChanged:)]; y += 38.0f;
    [self addSliderTo:self.panel title:@"FOV" y:y min:20.0f max:600.0f value:bench::gSettings.aimFov action:@selector(fovChanged:)]; y += 38.0f;
    [self addSliderTo:self.panel title:@"Smooth" y:y min:0.05f max:1.0f value:bench::gSettings.aimStrength action:@selector(strengthChanged:)]; y += 38.0f;
    [self addSliderTo:self.panel title:@"Range" y:y min:20.0f max:600.0f value:bench::gSettings.espMaxDistance action:@selector(rangeChanged:)];

    [root addSubview:self.panel];
}

- (void)tick {
    CGFloat scale = [UIScreen mainScreen].scale;
    CGRect bounds = self.window.bounds;
    Game::shared().setScreenSize(bounds.size.width * scale, bounds.size.height * scale);

    Game& game = Game::shared();
    game.refresh();
    game.updateAim();
    [self.espView setNeedsDisplay];
}

- (void)espChanged:(UISwitch*)sender { bench::gSettings.espEnabled = sender.isOn; }
- (void)boxChanged:(UISwitch*)sender { bench::gSettings.espBox = sender.isOn; }
- (void)skeletonChanged:(UISwitch*)sender { bench::gSettings.espSkeleton = sender.isOn; }
- (void)distanceChanged:(UISwitch*)sender { bench::gSettings.espDistance = sender.isOn; }
- (void)aimChanged:(UISwitch*)sender { bench::gSettings.aimEnabled = sender.isOn; }
- (void)fovChanged:(UISlider*)sender { bench::gSettings.aimFov = sender.value; }
- (void)strengthChanged:(UISlider*)sender { bench::gSettings.aimStrength = sender.value; }
- (void)rangeChanged:(UISlider*)sender { bench::gSettings.espMaxDistance = sender.value; }

@end

void benchStartUI(void) {
    [[BenchUI shared] start];
}
