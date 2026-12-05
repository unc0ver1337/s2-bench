#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

#include "log.h"

// Warden reports through UADQ* ObjC providers. This file does two jobs:
//
// 1. Masks the library/cheat-tool scans, because the hook lives in its own
//    dylib and those scans are the one finding this build actually creates.
// 2. Dumps every integrity report the client builds into bench.log, so the
//    verdict the server acts on is visible without guessing.

namespace {

BOOL benchNo(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return NO;
}

id benchEmptyArray(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return @[];
}

void maskMethod(Class cls, const char* selectorName, IMP replacement, const char* expectedEncoding) {
    if (!cls) return;
    Method method = class_getInstanceMethod(cls, sel_registerName(selectorName));
    if (!method) return;
    const char* encoding = method_getTypeEncoding(method);
    if (!encoding || !expectedEncoding || encoding[0] != expectedEncoding[0]) {
        bench::trace("warden: %s encoding %s, not masked", selectorName, encoding ? encoding : "?");
        return;
    }
    method_setImplementation(method, replacement);
    bench::trace("warden: masked %s (%s)", selectorName, encoding);
}

void maskLibraryScans() {
    Class instrument = objc_lookUpClass("UADQInstrumentationDetector");
    if (instrument) {
        maskMethod(instrument, "checkSuspiciousLibraries", (IMP)&benchNo, "B");
        maskMethod(instrument, "checkFridaLoadedLibraries", (IMP)&benchNo, "B");
        maskMethod(instrument, "checkSubstrateLibraries", (IMP)&benchNo, "B");
    }

    Class environment = objc_lookUpClass("UADQEnvironmentScannerProvider");
    if (environment) {
        maskMethod(environment, "checkCheatTools", (IMP)&benchEmptyArray, "@");
        maskMethod(environment, "checkSubstrateCheat", (IMP)&benchNo, "B");
    }
}

// ---- integrity report capture ----

void logSignal(id signal) {
    if (!signal) return;
    id provider = [signal valueForKey:@"provider"];
    id success = [signal valueForKey:@"success"];
    id error = [signal valueForKey:@"error"];
    id threats = [signal valueForKey:@"threatCodes"];
    id token = [signal valueForKey:@"token"];

    NSUInteger tokenLength = 0;
    if ([token respondsToSelector:@selector(length)]) {
        tokenLength = (NSUInteger)[token length];
    } else if ([token isKindOfClass:[NSString class]]) {
        tokenLength = [(NSString*)token length];
    }

    bench::trace("warden:   signal %s success=%d tokenLen=%lu threats=%s error=%s",
                 provider ? [[provider description] UTF8String] : "?",
                 success ? [success boolValue] : -1,
                 (unsigned long)tokenLength,
                 threats ? [[threats description] UTF8String] : "[]",
                 error ? [[error description] UTF8String] : "nil");
}

void logReport(id report) {
    if (!report) {
        bench::trace("warden: report nil");
        return;
    }
    id score = [report valueForKey:@"score"];
    id flags = [report valueForKey:@"flags"];
    id signals = [report valueForKey:@"signals"];
    bench::trace("warden: report score=%ld flags=0x%lx signals=%lu",
                 score ? (long)[score longValue] : -1L,
                 flags ? (unsigned long)[flags unsignedLongValue] : 0UL,
                 (unsigned long)(signals ? [signals count] : 0));
    if ([signals isKindOfClass:[NSArray class]]) {
        for (id signal in signals) logSignal(signal);
    }
}

void (*gOriginalAssess)(id, SEL, id) = nullptr;
id (*gOriginalJSON)(id, SEL, NSError**) = nullptr;

void benchAssess(id self, SEL _cmd, id completion) {
    if (!gOriginalAssess) return;
    id copied = [completion copy];
    void (^wrapped)(id) = ^(id report) {
        logReport(report);
        if (copied) ((void (^)(id))copied)(report);
    };
    gOriginalAssess(self, _cmd, wrapped);
}

id benchJSON(id self, SEL _cmd, NSError** error) {
    if (!gOriginalJSON) return nil;
    id data = gOriginalJSON(self, _cmd, error);
    if ([data isKindOfClass:[NSData class]]) {
        NSString* text = [[NSString alloc] initWithData:(NSData*)data encoding:NSUTF8StringEncoding];
        if (text.length > 3800) text = [[text substringToIndex:3800] stringByAppendingString:@"..."];
        bench::trace("warden: json %s", text ? text.UTF8String : "(binary)");
    }
    return data;
}

void installReportCapture() {
    Class assessor = objc_lookUpClass("UADQIntegrityAssessor");
    if (assessor) {
        Method method = class_getInstanceMethod(assessor, sel_registerName("assessWithCompletion:"));
        if (method) {
            const char* encoding = method_getTypeEncoding(method);
            bench::trace("warden: assess encoding %s", encoding ? encoding : "?");
            gOriginalAssess = reinterpret_cast<void (*)(id, SEL, id)>(method_getImplementation(method));
            method_setImplementation(method, reinterpret_cast<IMP>(&benchAssess));
        }
    }

    Class report = objc_lookUpClass("UADQIntegrityReport");
    if (report) {
        Method method = class_getInstanceMethod(report, sel_registerName("toJSONAndReturnError:"));
        if (method) {
            gOriginalJSON = reinterpret_cast<id (*)(id, SEL, NSError**)>(method_getImplementation(method));
            method_setImplementation(method, reinterpret_cast<IMP>(&benchJSON));
            bench::trace("warden: report json capture on");
        }
    }
}

void logAvailability() {
    const char* providers[] = {
        "UADQAppAttestProvider",
        "UADQDeviceCheckProvider",
        "UADQJailbreakHeuristics",
        "UADQInstrumentationDetector",
        "UADQEnvironmentScannerProvider",
        "UADQHardwareAuthenticityProvider",
    };
    for (const char* name : providers) {
        Class cls = objc_lookUpClass(name);
        if (!cls) {
            bench::trace("warden: %s absent", name);
            continue;
        }
        id instance = [[cls alloc] init];
        BOOL available = NO;
        if ([instance respondsToSelector:sel_registerName("isAvailable")]) {
            available = ((BOOL (*)(id, SEL))objc_msgSend)(instance, sel_registerName("isAvailable"));
        }
        bench::trace("warden: %s available=%d", name, available ? 1 : 0);
    }
}

}  // namespace

__attribute__((constructor)) static void benchWardenInit(void) {
    @autoreleasepool {
        maskLibraryScans();
        installReportCapture();
        logAvailability();
    }
}
