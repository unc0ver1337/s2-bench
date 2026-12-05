#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

#include "log.h"
#include "receipt_data.h"

// Two things the store build has and a sideloaded copy does not:
//
//   1. CFBundleIdentifier equal to com.axlebolt.standoff2. Signing services
//      append their team id (…UWU2B4J96T) so two copies can coexist, and the
//      client then reports an app id no server has ever seen.
//   2. An Apple-signed App Store receipt at appStoreReceiptURL.
//
// Both are reproduced here from real material: the identifier from the
// official Info.plist, the receipt captured on the device that owns the app.
// Nothing is invented, nothing is re-signed — the bytes are Apple's.

namespace {

NSString* const kOfficialIdentifier = @"com.axlebolt.standoff2";

NSString* (*gOriginalBundleIdentifier)(id, SEL) = nullptr;
id (*gOriginalObjectForInfoDictionaryKey)(id, SEL, NSString*) = nullptr;
NSDictionary* (*gOriginalInfoDictionary)(id, SEL) = nullptr;

NSDictionary* gPatchedInfo = nil;

BOOL isMainBundle(id bundle) {
    return bundle == [NSBundle mainBundle];
}

NSDictionary* patchedInfoFor(NSBundle* bundle) {
    const SEL cmd = sel_registerName("infoDictionary");
    if (!isMainBundle(bundle)) return gOriginalInfoDictionary(bundle, cmd);
    if (gPatchedInfo) return gPatchedInfo;

    NSMutableDictionary* copy = [gOriginalInfoDictionary(bundle, cmd) mutableCopy];
    if (copy) {
        copy[@"CFBundleIdentifier"] = kOfficialIdentifier;
        gPatchedInfo = [copy copy];
    }
    return gPatchedInfo;
}

NSString* benchBundleIdentifier(NSBundle* self, SEL _cmd) {
    if (isMainBundle(self)) return kOfficialIdentifier;
    return gOriginalBundleIdentifier(self, _cmd);
}

id benchObjectForInfoDictionaryKey(NSBundle* self, SEL _cmd, NSString* key) {
    if (isMainBundle(self) && [key isEqualToString:@"CFBundleIdentifier"]) {
        return kOfficialIdentifier;
    }
    return gOriginalObjectForInfoDictionaryKey(self, _cmd, key);
}

NSDictionary* benchInfoDictionary(NSBundle* self, SEL _cmd) {
    return patchedInfoFor(self);
}

void swizzleInstance(Class cls, const char* name, IMP replacement, IMP* original) {
    Method method = class_getInstanceMethod(cls, sel_registerName(name));
    if (!method) {
        bench::trace("identity: no -%s on NSBundle", name);
        return;
    }
    *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
}

void installIdentityOverrides() {
    Class bundleClass = [NSBundle class];
    swizzleInstance(bundleClass, "bundleIdentifier", (IMP)&benchBundleIdentifier,
                    (IMP*)&gOriginalBundleIdentifier);
    swizzleInstance(bundleClass, "objectForInfoDictionaryKey:",
                    (IMP)&benchObjectForInfoDictionaryKey,
                    (IMP*)&gOriginalObjectForInfoDictionaryKey);
    swizzleInstance(bundleClass, "infoDictionary", (IMP)&benchInfoDictionary,
                    (IMP*)&gOriginalInfoDictionary);
    bench::trace("identity: bundle id override armed (%s)", kOfficialIdentifier.UTF8String);
}

// Raw identifier as it sits in the installed bundle, read before the
// override above can colour it.
void logRawIdentity() {
    NSString* path = [[[NSBundle mainBundle] bundlePath]
        stringByAppendingPathComponent:@"Info.plist"];
    NSDictionary* plist = [NSDictionary dictionaryWithContentsOfFile:path];
    bench::trace("identity: plist id=%s bundle path=%s",
                 plist[@"CFBundleIdentifier"] ? [plist[@"CFBundleIdentifier"] UTF8String] : "?",
                 [[[NSBundle mainBundle] bundlePath] UTF8String]);
}

void installReceipt() {
    NSURL* url = [[NSBundle mainBundle] appStoreReceiptURL];
    if (!url) {
        bench::trace("receipt: no appStoreReceiptURL");
        return;
    }

    NSData* existing = [NSData dataWithContentsOfURL:url];
    bench::trace("receipt: target=%s existingBytes=%lu",
                 url.path.UTF8String, (unsigned long)existing.length);

    NSFileManager* manager = [NSFileManager defaultManager];
    NSString* directory = [url.path stringByDeletingLastPathComponent];
    if (![manager fileExistsAtPath:directory]) {
        NSError* error = nil;
        [manager createDirectoryAtPath:directory
           withIntermediateDirectories:YES
                            attributes:nil
                                 error:&error];
        if (error) {
            bench::trace("receipt: mkdir failed %s", error.localizedDescription.UTF8String);
        }
    }

    NSData* data = [NSData dataWithBytes:kReceiptBytes length:kReceiptSize];
    NSError* error = nil;
    BOOL written = [data writeToURL:url options:NSDataWritingAtomic error:&error];
    bench::trace("receipt: write %s bytes=%lu error=%s",
                 written ? "ok" : "failed",
                 (unsigned long)data.length,
                 error ? error.localizedDescription.UTF8String : "none");

    NSString* legacyDirectory = [[[NSBundle mainBundle] bundlePath]
        stringByAppendingPathComponent:@"_MASReceipt"];
    NSString* legacyPath = [legacyDirectory stringByAppendingPathComponent:@"receipt"];
    if (![manager fileExistsAtPath:legacyPath]) {
        [manager createDirectoryAtPath:legacyDirectory
           withIntermediateDirectories:YES
                            attributes:nil
                                 error:nil];
        BOOL legacy = [data writeToFile:legacyPath options:NSDataWritingAtomic error:&error];
        bench::trace("receipt: legacy write=%d path=%s", legacy ? 1 : 0,
                     legacyPath.UTF8String);
    }

    NSData* verify = [NSData dataWithContentsOfURL:url];
    bench::trace("receipt: verify bytes=%lu first=%02x%02x",
                 (unsigned long)verify.length,
                 verify.length > 0 ? ((const unsigned char*)verify.bytes)[0] : 0,
                 verify.length > 1 ? ((const unsigned char*)verify.bytes)[1] : 0);
}

}  // namespace

__attribute__((constructor(101))) static void benchIdentityInit(void) {
    @autoreleasepool {
        logRawIdentity();
        installIdentityOverrides();
        installReceipt();
        bench::trace("identity: reported id=%s",
                     [[[NSBundle mainBundle] bundleIdentifier] UTF8String]);
    }
}
