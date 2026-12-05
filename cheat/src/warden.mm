#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

#include "log.h"

// Warden reports through UADQ* ObjC providers. Two of them enumerate loaded
// images, which is the only finding this build can actually produce: the hook
// lives in its own dylib. Those two answer "nothing" and nothing else is
// touched — the App Attest / DeviceCheck / jailbreak providers run unmodified
// so the report the server receives is the one an honest device would build.
//
// Everything that used to live here (NSFileManager and NSBundle swizzles,
// blanket check*/detect* neutralisation) is gone: global Foundation overrides
// break the game's own file IO and a report with every signal suppressed is a
// louder anomaly than a single library finding.

namespace {

BOOL benchNo(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return NO;
}

void overrideBooleanMethod(Class cls, const char* selectorName) {
    if (!cls) return;
    Method method = class_getInstanceMethod(cls, sel_registerName(selectorName));
    if (!method) return;
    const char* encoding = method_getTypeEncoding(method);
    if (!encoding || encoding[0] != 'B') {
        bench::trace("warden: %s unexpected encoding %s", selectorName, encoding ? encoding : "?");
        return;
    }
    method_setImplementation(method, reinterpret_cast<IMP>(&benchNo));
    bench::trace("warden: masked %s", selectorName);
}

void maskLibraryScans() {
    Class instrument = objc_lookUpClass("UADQInstrumentationDetector");
    if (instrument) {
        overrideBooleanMethod(instrument, "checkSuspiciousLibraries");
        overrideBooleanMethod(instrument, "checkFridaLoadedLibraries");
        overrideBooleanMethod(instrument, "checkSubstrateLibraries");
    }

    Class environment = objc_lookUpClass("UADQEnvironmentScannerProvider");
    if (environment) {
        overrideBooleanMethod(environment, "checkCheatTools");
        overrideBooleanMethod(environment, "checkSubstrateCheat");
    }
}

}  // namespace

__attribute__((constructor)) static void benchWardenInit(void) {
    @autoreleasepool {
        maskLibraryScans();
    }
}
