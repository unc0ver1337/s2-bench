//
//  BenchOverlay.m
//  bench overlay (loaded inside SpringBoard)
//
//  A transparent, non-interactive window above every app. The injector process
//  writes rectangles into a small binary file and this window redraws them at a
//  fixed tick; nothing here reads game memory and nothing here calls the game.
//
//  Wire format of /var/mobile/Library/Caches/bench.esp:
//      uint32  count            (0 .. 64)
//      uint32  flags            bit0 = draw crosshair
//      float   x, y, w, h       per box, points, screen space
//
//  A heartbeat at /var/mobile/Library/Caches/bench-overlay.ready is rewritten on
//  every tick. The injector reads it from its own sandbox to prove the window is
//  alive, so "the image loaded" and "the window is drawing" are two different
//  facts in the log instead of one guess.
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

#import "BenchStamp.h"

#include <fcntl.h>
#include <string.h>
#include <unistd.h>

#define BENCH_ESP_PATH        "/var/mobile/Library/Caches/bench.esp"
#define BENCH_READY_PATH      "/var/mobile/Library/Caches/bench-overlay.ready"
#define BENCH_READY_PATH_ALT  "/tmp/bench-overlay.ready"
#define BENCH_MAX_BOXES       64
#define BENCH_RELOAD_INTERVAL 0.05

typedef struct {
    float x, y, w, h;
} BenchBox;

typedef struct {
    uint32_t count;
    uint32_t flags;
    BenchBox boxes[BENCH_MAX_BOXES];
} BenchPayload;

@interface BenchOverlayView : UIView
@property (nonatomic, assign) BenchPayload payload;
@end

@implementation BenchOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.opaque = NO;
        self.clearsContextBeforeDrawing = YES;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    return self;
}

- (void)setPayload:(BenchPayload)payload {
    _payload = payload;
    [self setNeedsDisplay];
}

static void BenchStrokeBox(CGContextRef ctx, CGRect rect) {
    CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.92].CGColor);
    CGContextSetLineWidth(ctx, 1.6);
    CGContextStrokeRect(ctx, rect);
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    CGContextSetShouldAntialias(ctx, YES);

    uint32_t count = self.payload.count;
    if (count > BENCH_MAX_BOXES) count = BENCH_MAX_BOXES;

    for (uint32_t index = 0; index < count; index++) {
        BenchBox box = self.payload.boxes[index];
        if (box.w < 1.0f || box.h < 1.0f) continue;
        BenchStrokeBox(ctx, CGRectMake(box.x, box.y, box.w, box.h));
    }

    if (self.payload.flags & 1u) {
        CGPoint centre = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.65].CGColor);
        CGContextSetLineWidth(ctx, 1.2);
        CGContextMoveToPoint(ctx, centre.x - 10, centre.y);
        CGContextAddLineToPoint(ctx, centre.x + 10, centre.y);
        CGContextMoveToPoint(ctx, centre.x, centre.y - 10);
        CGContextAddLineToPoint(ctx, centre.x, centre.y + 10);
        CGContextStrokePath(ctx);
    }
}

@end

static UIWindow* gBenchWindow = nil;
static NSTimer* gBenchTimer = nil;
static BenchPayload gBenchPayload;
static uint64_t gBenchTicks = 0;

static void BenchWriteHeartbeat(void) {
    char line[192];
    int length = snprintf(line, sizeof(line), "ready ticks=%llu pid=%d build=%s\n",
                          (unsigned long long)gBenchTicks, getpid(), BENCH_STAMP);

    int fd = open(BENCH_READY_PATH, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) fd = open(BENCH_READY_PATH_ALT, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) return;
    write(fd, line, (size_t)length);
    close(fd);
}

static BOOL BenchReloadPayload(void) {
    int fd = open(BENCH_ESP_PATH, O_RDONLY);
    if (fd < 0) return NO;

    BenchPayload incoming;
    memset(&incoming, 0, sizeof(incoming));
    ssize_t got = read(fd, &incoming, sizeof(incoming));
    close(fd);

    if (got < (ssize_t)(sizeof(uint32_t) * 2)) return NO;
    if (incoming.count > BENCH_MAX_BOXES) incoming.count = BENCH_MAX_BOXES;

    memcpy(&gBenchPayload, &incoming, sizeof(gBenchPayload));
    return YES;
}

static void BenchAttachWindow(void) {
    if (gBenchWindow) return;

    UIApplication* app = [UIApplication sharedApplication];
    if (!app) return;

    UIWindowScene* scene = nil;
    for (UIScene* candidate in app.connectedScenes) {
        if ([candidate isKindOfClass:[UIWindowScene class]]) {
            scene = (UIWindowScene*)candidate;
            break;
        }
    }
    if (!scene) return;

    CGRect frame = scene.coordinateSpace.bounds;
    if (frame.size.width < 1 || frame.size.height < 1) {
        frame = [UIScreen mainScreen].bounds;
    }

    UIWindow* window = [[UIWindow alloc] initWithWindowScene:scene];
    window.frame = frame;
    window.backgroundColor = [UIColor clearColor];
    window.windowLevel = UIWindowLevelAlert + 10000;
    window.userInteractionEnabled = NO;
    window.hidden = NO;

    UIViewController* root = [[UIViewController alloc] init];
    BenchOverlayView* view = [[BenchOverlayView alloc] initWithFrame:frame];
    root.view = view;
    window.rootViewController = root;
    [window layoutIfNeeded];

    gBenchWindow = window;
}

static void BenchOverlayStart(void) {
    BenchAttachWindow();
    if (!gBenchWindow) return;
    if (gBenchTimer) return;

    gBenchTimer = [NSTimer scheduledTimerWithTimeInterval:BENCH_RELOAD_INTERVAL
                                                  repeats:YES
                                                    block:^(NSTimer* timer) {
        // A window that was created before the scene finished connecting has a
        // zero frame and never grows; re-parenting on each tick costs nothing
        // and covers the case where springboard swapped scenes underneath us.
        if (!gBenchWindow) BenchAttachWindow();

        uint64_t tick = gBenchTicks + 1;
        gBenchTicks = tick;

        if (!BenchReloadPayload()) {
            if (gBenchPayload.count != 0 || gBenchPayload.flags != 0) {
                memset(&gBenchPayload, 0, sizeof(gBenchPayload));
            }
        }
        BenchOverlayView* view = (BenchOverlayView*)gBenchWindow.rootViewController.view;
        if (view) {
            view.payload = gBenchPayload;
        }
        if ((tick % 10) == 0) BenchWriteHeartbeat();
    }];
}

__attribute__((constructor))
static void bench_overlay_entry(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        BenchOverlayStart();
        BenchWriteHeartbeat();
    });
}
