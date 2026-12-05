#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

#include "game.h"
#include "runtime.h"

extern "C" void benchStartUI(void);

namespace {

void benchStartWhenReady(void) {
    static BOOL started = NO;
    if (started) return;
    started = YES;
    benchStartUI();
}

}  // namespace

__attribute__((constructor)) static void benchLoad(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            bool hooks = bench::Game::shared().installHooks();
            NSLog(@"[bench] image=%p hooks=%d", (void*)bench::gImageBase, hooks ? 1 : 0);

            [[NSNotificationCenter defaultCenter]
                addObserverForName:UIApplicationDidBecomeActiveNotification
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification* note) {
                            (void)note;
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                                           dispatch_get_main_queue(), ^{
                                               benchStartWhenReady();
                                           });
                        }];
        }
    });
}
