#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <unistd.h>
#import <fcntl.h>
#import <signal.h>
#import <string.h>
#import <stdlib.h>

#include "game.h"
#include "log.h"
#include "runtime.h"

extern "C" void benchStartUI(void);
extern "C" int benchUIStarted(void);

namespace {

constexpr int kMaxAttempts = 240;  // 0.25 s apart, one minute of patience
constexpr int kMaxBeats = 60;      // 10 s apart, ten minutes of heartbeat
constexpr int kMaxHookAttempts = 600;  // 50 ms apart, thirty seconds of hook retries

int gCrashFd = -1;

void installCrashHandler() {
    const char* home = getenv("HOME");
    if (!home || !home[0]) return;
    char path[512];
    snprintf(path, sizeof(path), "%s/Documents/bench.log", home);
    gCrashFd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0644);
    if (gCrashFd < 0) return;

    struct sigaction action;
    memset(&action, 0, sizeof(action));
    action.sa_handler = [](int sig) {
        const char prefix[] = "crash: signal 00\n";
        char buffer[sizeof(prefix)];
        memcpy(buffer, prefix, sizeof(prefix));
        buffer[sizeof(prefix) - 4] = static_cast<char>('0' + (sig / 10) % 10);
        buffer[sizeof(prefix) - 3] = static_cast<char>('0' + sig % 10);
        if (gCrashFd >= 0) {
            ssize_t ignored = write(gCrashFd, buffer, sizeof(buffer) - 1);
            (void)ignored;
        }
        signal(sig, SIG_DFL);
        raise(sig);
    };
    sigemptyset(&action.sa_mask);
    action.sa_flags = SA_RESETHAND;

    const int signals[] = {SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP};
    for (int sig : signals) sigaction(sig, &action, nullptr);
}

}  // namespace

@interface BenchHooks : NSObject
@property(nonatomic, strong) NSTimer* timer;
@property(nonatomic, assign) int attempts;
@end

@implementation BenchHooks

+ (instancetype)shared {
    static BenchHooks* instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[BenchHooks alloc] init]; });
    return instance;
}

// The dylib can land before UnityFramework is mapped, in which case the image
// base does not resolve and the method-pointer slots are not there yet. Retry
// on a short timer instead of giving up on the single most important step.
- (void)schedule {
    if (self.timer) return;
    if ([self attemptOnce]) return;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.05
                                                  target:self
                                                selector:@selector(attempt:)
                                                userInfo:nil
                                                 repeats:YES];
}

- (bool)attemptOnce {
    bool installed = bench::Game::shared().installHooks();
    if (installed) {
        bench::trace("hooks: landed after %d attempt(s)", self.attempts + 1);
    }
    return installed;
}

- (void)attempt:(NSTimer*)timer {
    (void)timer;
    if ([self attemptOnce]) {
        [self.timer invalidate];
        self.timer = nil;
        return;
    }
    if (++self.attempts > kMaxHookAttempts) {
        bench::trace("hooks: never landed after %d attempts", self.attempts);
        [self.timer invalidate];
        self.timer = nil;
    }
}

@end

@interface BenchBootstrap : NSObject
@property(nonatomic, strong) NSTimer* timer;
@property(nonatomic, strong) NSTimer* heartbeat;
@property(nonatomic, assign) int attempts;
@property(nonatomic, assign) int beats;
@end

@implementation BenchBootstrap

+ (instancetype)shared {
    static BenchBootstrap* instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[BenchBootstrap alloc] init]; });
    return instance;
}

- (void)schedule {
    [self startHeartbeat];
    if (self.timer) return;
    bench::trace("boot: scheduling ui start");
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                  target:self
                                                selector:@selector(attempt:)
                                                userInfo:nil
                                                 repeats:YES];
}

- (void)startHeartbeat {
    if (self.heartbeat) return;
    self.heartbeat = [NSTimer scheduledTimerWithTimeInterval:10.0
                                                      target:self
                                                    selector:@selector(beat:)
                                                    userInfo:nil
                                                     repeats:YES];
}

- (void)beat:(NSTimer*)timer {
    (void)timer;
    if (++self.beats > kMaxBeats) {
        [self.heartbeat invalidate];
        self.heartbeat = nil;
        return;
    }
    UIApplication* app = [UIApplication sharedApplication];
    bench::trace("beat %d state=%ld", self.beats, app ? (long)app.applicationState : -1L);
}

- (void)attempt:(NSTimer*)timer {
    (void)timer;
    if (benchUIStarted()) {
        [self.timer invalidate];
        self.timer = nil;
        return;
    }
    if (++self.attempts > kMaxAttempts) {
        bench::trace("boot: giving up after %d attempts", self.attempts);
        [self.timer invalidate];
        self.timer = nil;
        return;
    }
    UIApplication* app = [UIApplication sharedApplication];
    if (!app) return;
    bench::trace("boot: attempt %d state=%ld", self.attempts, (long)app.applicationState);
    benchStartUI();
    if (benchUIStarted()) {
        [self.timer invalidate];
        self.timer = nil;
    }
}

@end

__attribute__((constructor)) static void benchLoad(void) {
    // Runs as early as the loader gets control, which is usually before il2cpp
    // initialises. The hook install retries until UnityFramework appears.
    installCrashHandler();

    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            bench::trace("bench loaded image=%p", reinterpret_cast<void*>(bench::gImageBase));
            [[BenchHooks shared] schedule];
            [[BenchBootstrap shared] schedule];
            NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
            [center addObserverForName:UIApplicationDidBecomeActiveNotification
                                object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(NSNotification* note) {
                                (void)note;
                                bench::trace("life: became active");
                                [[BenchBootstrap shared] schedule];
                                benchStartUI();
                            }];
            [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                                object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(NSNotification* note) {
                                (void)note;
                                bench::trace("life: entered background");
                            }];
            [center addObserverForName:UIApplicationWillTerminateNotification
                                object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(NSNotification* note) {
                                (void)note;
                                bench::trace("life: terminating");
                            }];
        }
    });
}
