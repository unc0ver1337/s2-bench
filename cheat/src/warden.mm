#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

// Warden lives in this image as UADQ* ObjC classes plus a managed facade.
// The managed side has no exported il2cpp entry points, so the clean seam is ObjC:
// every provider reports its findings through these classes. We leave the report
// pipeline intact and make each detector answer "nothing found", which is exactly
// the shape a clean device produces.

namespace {

const char* const kJailbreakPaths[] = {
    "/Applications/Cydia.app",
    "/Library/MobileSubstrate",
    "/var/lib/cydia",
    "/var/jb",
    "/private/var/jb",
    "/etc/apt",
    "/bin/bash",
    "/bin/sh",
    "/usr/sbin/sshd",
    "/usr/bin/ssh",
    "/usr/lib/libjailbreak.dylib",
    "/usr/lib/libsubstrate.dylib",
    "/usr/lib/libhooker.dylib",
    "/usr/lib/frida",
    "/.installed_unc0ver",
    "/.installed_checkra1n",
    "/.bootstrapped_electra",
    "frida-server",
    "frida-agent",
    "Substrate",
    "libcycript",
};

const char* const kUnwritablePrefixes[] = {
    "/var/lib",
    "/var/jb",
    "/private/var/jb",
    "/etc/apt",
    "/usr/lib",
    "/usr/bin",
    "/usr/sbin",
    "/bin/",
    "/Applications",
};

bool pathIsSuspicious(NSString* path) {
    if (!path || ![path isKindOfClass:[NSString class]]) return false;
    const char* raw = path.UTF8String;
    if (!raw) return false;
    for (const char* needle : kJailbreakPaths) {
        if (strstr(raw, needle)) return true;
    }
    return false;
}

id impNilObject(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return nil;
}

BOOL impNo(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return NO;
}

NSInteger impZero(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return 0;
}

NSString* impNilPath(id self, SEL _cmd, NSString* name, NSString* extension) {
    if (name && extension && [name isEqualToString:@"embedded"] &&
        [extension isEqualToString:@"mobileprovision"]) {
        return nil;
    }
    return ((NSString* (*)(id, SEL, NSString*, NSString*))objc_msgSend)(
        self, NSSelectorFromString(@"bench_pathForResource:ofType:"), name, extension);
}

BOOL impFileExists(id self, SEL _cmd, NSString* path) {
    if (pathIsSuspicious(path)) return NO;
    return ((BOOL (*)(id, SEL, NSString*))objc_msgSend)(
        self, NSSelectorFromString(@"bench_fileExistsAtPath:"), path);
}

BOOL impFileExistsDir(id self, SEL _cmd, NSString* path, BOOL* isDirectory) {
    if (pathIsSuspicious(path)) {
        if (isDirectory) *isDirectory = NO;
        return NO;
    }
    return ((BOOL (*)(id, SEL, NSString*, BOOL*))objc_msgSend)(
        self, NSSelectorFromString(@"bench_fileExistsAtPath:isDirectory:"), path, isDirectory);
}

NSDictionary* impAttributes(id self, SEL _cmd, NSString* path, NSError** error) {
    if (pathIsSuspicious(path)) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
        return nil;
    }
    return ((NSDictionary* (*)(id, SEL, NSString*, NSError**))objc_msgSend)(
        self, NSSelectorFromString(@"bench_attributesOfItemAtPath:error:"), path, error);
}

NSArray* impContentsOfDirectory(id self, SEL _cmd, NSString* path, NSError** error) {
    if (pathIsSuspicious(path)) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
        return nil;
    }
    return ((NSArray* (*)(id, SEL, NSString*, NSError**))objc_msgSend)(
        self, NSSelectorFromString(@"bench_contentsOfDirectoryAtPath:error:"), path, error);
}

BOOL impIsWritable(id self, SEL _cmd, NSString* path) {
    const char* raw = path.UTF8String;
    if (raw) {
        for (const char* prefix : kUnwritablePrefixes) {
            if (strncmp(raw, prefix, strlen(prefix)) == 0) return NO;
        }
    }
    return ((BOOL (*)(id, SEL, NSString*))objc_msgSend)(
        self, NSSelectorFromString(@"bench_isWritableFileAtPath:"), path);
}

void swizzleSelectorPair(Class cls, const char* original, const char* alias, IMP replacement) {
    if (!cls) return;
    Method method = class_getInstanceMethod(cls, sel_registerName(original));
    if (!method) return;
    // Keep the original reachable under the alias, then point the public selector at ours.
    class_addMethod(cls, sel_registerName(alias), method_getImplementation(method),
                    method_getTypeEncoding(method));
    method_setImplementation(method, replacement);
}

void defeatWardenProviders() {
    static const char* const providerClasses[] = {
        "UADQJailbreakHeuristics",
        "UADQInstrumentationDetector",
        "UADQIntegrityAssessor",
        "UADQEnvironmentScannerProvider",
        "UADQHardwareAuthenticityProvider",
        "UADQAppAttestProvider",
        "UADQDeviceCheckProvider",
        "UADQCoreAPI",
    };

    for (const char* className : providerClasses) {
        Class cls = objc_lookUpClass(className);
        if (!cls) continue;

        unsigned int count = 0;
        Method* methods = class_copyMethodList(cls, &count);
        if (!methods) continue;
        for (unsigned int i = 0; i < count; ++i) {
            const char* name = sel_getName(method_getName(methods[i]));
            if (strncmp(name, "check", 5) != 0 && strncmp(name, "detect", 6) != 0) continue;

            const char* encoding = method_getTypeEncoding(methods[i]);
            if (encoding && encoding[0] == 'B') {
                method_setImplementation(methods[i], (IMP)&impNo);
            } else if (encoding && (encoding[0] == 'q' || encoding[0] == 'Q' || encoding[0] == 'i' || encoding[0] == 'I')) {
                method_setImplementation(methods[i], (IMP)&impZero);
            } else {
                method_setImplementation(methods[i], (IMP)&impNilObject);
            }
        }
        free(methods);
    }
}

void defeatBundleEvidence() {
    Class bundleClass = objc_lookUpClass("NSBundle");
    if (bundleClass) {
        swizzleSelectorPair(bundleClass, "pathForResource:ofType:", "bench_pathForResource:ofType:", (IMP)&impNilPath);
    }

    Class fileManagerClass = objc_lookUpClass("NSFileManager");
    if (fileManagerClass) {
        swizzleSelectorPair(fileManagerClass, "fileExistsAtPath:", "bench_fileExistsAtPath:", (IMP)&impFileExists);
        swizzleSelectorPair(fileManagerClass, "fileExistsAtPath:isDirectory:", "bench_fileExistsAtPath:isDirectory:", (IMP)&impFileExistsDir);
        swizzleSelectorPair(fileManagerClass, "attributesOfItemAtPath:error:", "bench_attributesOfItemAtPath:error:", (IMP)&impAttributes);
        swizzleSelectorPair(fileManagerClass, "contentsOfDirectoryAtPath:error:", "bench_contentsOfDirectoryAtPath:error:", (IMP)&impContentsOfDirectory);
        swizzleSelectorPair(fileManagerClass, "isWritableFileAtPath:", "bench_isWritableFileAtPath:", (IMP)&impIsWritable);
    }
}

__attribute__((constructor)) void benchWardenInit(void) {
    @autoreleasepool {
        defeatBundleEvidence();
        defeatWardenProviders();
    }
}

}  // namespace
