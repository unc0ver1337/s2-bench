#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <string.h>

// Warden lives in this image as UADQ* ObjC classes plus a managed facade.
// The managed side has no exported il2cpp entry points, so the clean seam is ObjC:
// every provider reports through these classes, and every finding funnels through them.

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
    "/jb",
    "frida-server",
    "frida-agent",
    "Substrate",
    "libcycript",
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

BOOL impIsAvailable(id self, SEL _cmd) {
    (void)self;
    (void)_cmd;
    return NO;
}

void impAssess(id self, SEL _cmd, id completion) {
    (void)self;
    (void)_cmd;
    // Warden expects a report object. nil means "nothing to report", which every
    // consumer in the chain treats as a clean assessment rather than an error.
    if (completion) {
        void (^block)(id) = (void (^)(id))completion;
        block(nil);
    }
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
    if (!path) return NO;
    if ([path hasPrefix:@"/private/"] || [path hasPrefix:@"/etc/"] || [path hasPrefix:@"/var/"] ||
        [path hasPrefix:@"/usr/"]) {
        return NO;
    }
    return ((BOOL (*)(id, SEL, NSString*))objc_msgSend)(
        self, NSSelectorFromString(@"bench_isWritableFileAtPath:"), path);
}

void replaceClassMethod(Class cls, const char* selectorName, IMP implementation) {
    if (!cls) return;
    Method method = class_getInstanceMethod(cls, sel_registerName(selectorName));
    if (method) method_setImplementation(method, implementation);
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
        "UADQIntegrityReport",
    };

    for (const char* className : providerClasses) {
        Class cls = objc_getClass(className);
        if (!cls) continue;

        replaceClassMethod(cls, "isAvailable", (IMP)&impIsAvailable);
        replaceClassMethod(cls, "assessWithCompletion:", (IMP)&impAssess);

        unsigned int count = 0;
        Method* methods = class_copyMethodList(cls, &count);
        if (!methods) continue;
        for (unsigned int i = 0; i < count; ++i) {
            const char* name = sel_getName(method_getName(methods[i]));
            if (strncmp(name, "check", 5) == 0 || strncmp(name, "detect", 6) == 0) {
                Method method = methods[i];
                const char* encoding = method_getTypeEncoding(method);
                // Pointer-returning checks get nil; scalar-returning checks get zero/false.
                if (encoding && (encoding[0] == '@' || encoding[0] == '^')) {
                    method_setImplementation(method, (IMP)&impNilObject);
                } else if (encoding && encoding[0] == 'B') {
                    method_setImplementation(method, (IMP)&impNo);
                } else if (encoding && (encoding[0] == 'q' || encoding[0] == 'Q' || encoding[0] == 'i')) {
                    method_setImplementation(method, (IMP)&impZero);
                } else {
                    method_setImplementation(method, (IMP)&impNilObject);
                }
            }
        }
        free(methods);
    }
}

void defeatBundleEvidence() {
    Class bundleClass = objc_getClass("NSBundle");
    if (bundleClass) {
        swizzleSelectorPair(bundleClass, "pathForResource:ofType:", "bench_pathForResource:ofType:", (IMP)&impNilPath);
    }

    Class fileManagerClass = objc_getClass("NSFileManager");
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
