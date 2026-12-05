#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

#include "log.h"
#include "pointer_patch.h"
#include "runtime.h"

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
void (*gOriginalTimedAssess)(id, SEL, double, id) = nullptr;
unsigned long long (*gOriginalFlags)(id, SEL, double) = nullptr;
void (*gOriginalStore)(id, SEL, id) = nullptr;

void benchTimedAssess(id self, SEL _cmd, double timeout, id completion) {
    if (!gOriginalTimedAssess) return;
    id copied = [completion copy];
    void (^wrapped)(id) = ^(id report) {
        logReport(report);
        if (copied) ((void (^)(id))copied)(report);
    };
    gOriginalTimedAssess(self, _cmd, timeout, wrapped);
}

unsigned long long benchFlags(id self, SEL _cmd, double timeout) {
    unsigned long long value = gOriginalFlags ? gOriginalFlags(self, _cmd, timeout) : 0;
    bench::trace("warden: getFlagsWithTimeout=0x%llx", value);
    return value;
}

void benchStoreSession(id self, SEL _cmd, id session) {
    id requestId = [session respondsToSelector:sel_registerName("requestId")]
                       ? [session valueForKey:@"requestId"] : nil;
    bench::trace("warden: storeSession requestId=%s",
                 requestId ? [[requestId description] UTF8String] : "?");
    if (gOriginalStore) gOriginalStore(self, _cmd, session);
}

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

        Method timed = class_getInstanceMethod(assessor, sel_registerName("assessWithTimeout:completion:"));
        if (timed) {
            const char* encoding = method_getTypeEncoding(timed);
            bench::trace("warden: timed assess encoding %s", encoding ? encoding : "?");
            if (encoding && encoding[0] == 'v') {
                gOriginalTimedAssess = reinterpret_cast<void (*)(id, SEL, double, id)>(method_getImplementation(timed));
                method_setImplementation(timed, reinterpret_cast<IMP>(&benchTimedAssess));
            }
        }

        Method flags = class_getInstanceMethod(assessor, sel_registerName("getFlagsWithTimeout:"));
        if (flags) {
            const char* encoding = method_getTypeEncoding(flags);
            bench::trace("warden: getFlags encoding %s", encoding ? encoding : "?");
            if (encoding && (encoding[0] == 'Q' || encoding[0] == 'q')) {
                gOriginalFlags = reinterpret_cast<unsigned long long (*)(id, SEL, double)>(method_getImplementation(flags));
                method_setImplementation(flags, reinterpret_cast<IMP>(&benchFlags));
            }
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

void installSessionCapture() {
    Class store = objc_lookUpClass("UADQSessionStore");
    if (!store) {
        bench::trace("warden: no session store");
        return;
    }
    Method storeMethod = class_getInstanceMethod(store, sel_registerName("storeSession:"));
    if (storeMethod) {
        gOriginalStore = reinterpret_cast<void (*)(id, SEL, id)>(method_getImplementation(storeMethod));
        method_setImplementation(storeMethod, reinterpret_cast<IMP>(&benchStoreSession));
        bench::trace("warden: session store capture on");
    }
}

}  // namespace

// ---- managed facade: Axlebolt.Warden.IOS.Instance ----
// Get() and Get(string,string) return Task<byte[]>; they are called by the
// game right before a warden envelope is attached to a request. Logging them
// tells us whether Warden is invoked at all on this account.

extern "C" void* benchWardenGet(void* self, void* methodInfo) {
    static bool logged = false;
    if (!logged) {
        logged = true;
        bench::trace("warden: managed Get() called");
    }
    return bench::gWardenGetOriginal ? bench::gWardenGetOriginal(self, methodInfo) : nullptr;
}

extern "C" void* benchWardenGetWithArgs(void* self, void* arg1, void* arg2, void* methodInfo) {
    static bool logged = false;
    if (!logged) {
        logged = true;
        bench::trace("warden: managed Get(string,string) called");
    }
    return bench::gWardenGetArgsOriginal ? bench::gWardenGetArgsOriginal(self, arg1, arg2, methodInfo) : nullptr;
}

namespace {

void installManagedCapture() {
    if (!bench::gImageBase && !bench::resolveGameSymbols()) {
        bench::trace("warden: image base missing");
        return;
    }
    void* original = nullptr;
    int hits = bench::patchImagePointers("UnityFramework",
                                         bench::gImageBase + bench::RVA_Warden_Get,
                                         reinterpret_cast<void*>(&benchWardenGet),
                                         &original,
                                         4);
    bench::gWardenGetOriginal = reinterpret_cast<bench::FnWardenGet>(original);
    bench::trace("warden: managed Get slot hits=%d", hits);

    void* originalArgs = nullptr;
    int argsHits = bench::patchImagePointers("UnityFramework",
                                             bench::gImageBase + bench::RVA_Warden_GetArgs,
                                             reinterpret_cast<void*>(&benchWardenGetWithArgs),
                                             &originalArgs,
                                             4);
    bench::gWardenGetArgsOriginal = reinterpret_cast<bench::FnWardenGetArgs>(originalArgs);
    bench::trace("warden: managed GetArgs slot hits=%d", argsHits);
}

}  // namespace

namespace {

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
        installSessionCapture();
        installManagedCapture();
        logAvailability();
    }
}
