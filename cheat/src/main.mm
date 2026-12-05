#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <unistd.h>

#include "game.h"
#include "log.h"
#include "runtime.h"

extern "C" void benchStartUI(void);
extern "C" int benchUIStarted(void);

namespace {

constexpr int kMaxAttempts = 240;  // 0.25 s apart, one minute of patience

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
}

}  // namespace

@interface BenchBootstrap : NSObject
@property(nonatomic, strong) NSTimer* timer;
@property(nonatomic, assign) int attempts;
@end

@implementation BenchBootstrap

+ (instancetype)shared {
    static BenchBootstrap* instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[BenchBootstrap alloc] init]; });
    return instance;
}

- (void)schedule {
    if (self.timer) return;
    bench::trace("boot: scheduling ui start");
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                  target:self
                                                selector:@selector(attempt:)
                                                userInfo:nil
                                                 repeats:YES];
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
    bench::trace("bench b19 loaded image=%p hooks=%d", reinterpret_cast<void*>(bench::gImageBase), hooks ? 1 : 0);
    logInstallFacts();

    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            [[BenchBootstrap shared] schedule];
            [[NSNotificationCenter defaultCenter]
                addObserverForName:UIApplicationDidBecomeActiveNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification* note) {
                            (void)note;
                            [[BenchBootstrap shared] schedule];
                            benchStartUI();
                        }];
        }
    });
}
