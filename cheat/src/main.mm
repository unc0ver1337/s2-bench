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

int gCrashFd = -1;

void logInstallFacts() {
    NSBundle* bundle = [NSBundle mainBundle];
    NSString* identifier = [bundle bundleIdentifier];
    NSString* version = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSString* build = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    BOOL provision = [[NSFileManager defaultManager]
        fileExistsAtPath:[bundle pathForResource:@"embedded" ofType:@"mobileprovision"]];
    const char* dyldInsert = getenv("DYLD_INSERT_LIBRARIES");

    typedef int (*CsopsFn)(pid_t, unsigned int, void*, size_t);
    CsopsFn csops = reinterpret_cast<CsopsFn>(dlsym(RTLD_DEFAULT, "csops"));
    uint32_t status = 0;
    int rc = csops ? csops(getpid(), 0 /* CS_OPS_STATUS */, &status, sizeof(status)) : -1;

    bench::trace("install: id=%s version=%s build=%s provision=%d dyld_insert=%s csops_rc=%d status=0x%x",
                 identifier ? identifier.UTF8String : "?",
                 version ? version.UTF8String : "?",
                 build ? build.UTF8String : "?",
                 provision ? 1 : 0,
                 dyldInsert ? dyldInsert : "none",
                 rc,
                 status);

    // CS_OPS_TEAMID: the team id the kernel has for this code signature. A
    // store copy answers AXLEBOLT's, a re-signed copy answers the signer's.
    char team[64] = {0};
    int teamRc = csops ? csops(getpid(), 10 /* CS_OPS_TEAMID */, team, sizeof(team) - 1) : -1;
    bench::trace("install: teamid rc=%d value=%s", teamRc, teamRc == 0 ? team : "?");
}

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
    // Runs before il2cpp initializes, which is exactly when the codegen pointer
    // table has to be replaced: class init copies the entry into its vtable.
    bool hooks = bench::Game::shared().installHooks();
    bench::trace("bench b24 loaded image=%p hooks=%d", reinterpret_cast<void*>(bench::gImageBase), hooks ? 1 : 0);
    logInstallFacts();
    installCrashHandler();

    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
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
