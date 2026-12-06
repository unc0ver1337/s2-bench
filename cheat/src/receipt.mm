#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>
#import <Security/Security.h>

#include "log.h"
#include "receipt_data.h"

// Declared here rather than through <Security/SecTask.h>: the header is not
// part of the public iOS SDK surface, the symbols are. Both link from
// Security.framework.
extern "C" {
CFTypeRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
CFTypeRef SecTaskCopyValueForEntitlement(CFTypeRef task, CFTypeRef entitlement,
                                         CFErrorRef* error);
}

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
NSURL* (*gOriginalReceiptURL)(id, SEL) = nullptr;

NSDictionary* gPatchedInfo = nil;
NSURL* gReceiptURL = nil;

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

// The installed copy lives under a development profile, so StoreKit resolves
// appStoreReceiptURL to …/StoreKit/sandboxReceipt — a container directory the
// app itself may not create, and one Apple never fills outside TestFlight.
// Point it at Documents instead: writable, real file, real 4 862 bytes of
// Apple's receipt, readable by StoreKit and by anything that opens the URL.
NSURL* benchReceiptURL(NSBundle* self, SEL _cmd) {
    if (isMainBundle(self) && gReceiptURL) return gReceiptURL;
    return gOriginalReceiptURL(self, _cmd);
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
    swizzleInstance(bundleClass, "appStoreReceiptURL", (IMP)&benchReceiptURL,
                    (IMP*)&gOriginalReceiptURL);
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
    NSData* data = [NSData dataWithBytes:kReceiptBytes length:kReceiptSize];
    NSFileManager* manager = [NSFileManager defaultManager];

    NSString* documents = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString* ownedPath = [documents stringByAppendingPathComponent:@"bench_receipt"];
    NSError* ownedError = nil;
    BOOL owned = [data writeToFile:ownedPath
                           options:NSDataWritingAtomic
                             error:&ownedError];
    if (owned) {
        gReceiptURL = [NSURL fileURLWithPath:ownedPath];
        [manager setAttributes:@{NSFilePosixPermissions: @0644}
                  ofItemAtPath:ownedPath
                         error:nil];
    }
    bench::trace("receipt: owned write=%d bytes=%lu path=%s error=%s",
                 owned ? 1 : 0, (unsigned long)data.length, ownedPath.UTF8String,
                 ownedError ? ownedError.localizedDescription.UTF8String : "none");

    NSURL* systemURL = gOriginalReceiptURL
        ? gOriginalReceiptURL([NSBundle mainBundle], sel_registerName("appStoreReceiptURL"))
        : nil;
    bench::trace("receipt: system url=%s existingBytes=%lu",
                 systemURL ? systemURL.path.UTF8String : "nil",
                 (unsigned long)(systemURL ? [NSData dataWithContentsOfURL:systemURL].length : 0));

    // Best effort on the system path as well: on a TestFlight install the
    // directory exists and this is the copy StoreKit itself reads.
    if (systemURL) {
        NSString* directory = [systemURL.path stringByDeletingLastPathComponent];
        if (![manager fileExistsAtPath:directory]) {
            [manager createDirectoryAtPath:directory
               withIntermediateDirectories:YES
                                attributes:nil
                                     error:nil];
        }
        NSError* error = nil;
        BOOL written = [data writeToURL:systemURL options:NSDataWritingAtomic error:&error];
        bench::trace("receipt: system write=%d bytes=%lu error=%s",
                     written ? 1 : 0, (unsigned long)data.length,
                     error ? error.localizedDescription.UTF8String : "none");
    }

    NSData* verify = gReceiptURL ? [NSData dataWithContentsOfURL:gReceiptURL] : nil;
    bench::trace("receipt: verify bytes=%lu first=%02x%02x",
                 (unsigned long)verify.length,
                 verify.length > 0 ? ((const unsigned char*)verify.bytes)[0] : 0,
                 verify.length > 1 ? ((const unsigned char*)verify.bytes)[1] : 0);
}

// What the kernel and the profile say about this process. A store copy carries
// get-task-allow=false and application-identifier
// <TEAMID>.com.axlebolt.standoff2; a development copy carries true and the
// signer's own team. These are the values any native check reads.
void logEntitlements() {
    CFTypeRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
    if (!task) {
        bench::trace("identity: SecTaskCreateFromSelf null");
        return;
    }

    const char* keys[] = {
        "application-identifier",
        "com.apple.developer.team-identifier",
        "get-task-allow",
        "beta-reports-active",
        "com.apple.developer.devicecheck.appattest-environment",
        "aps-environment",
    };

    for (const char* key : keys) {
        CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, key,
                                                     kCFStringEncodingUTF8);
        CFTypeRef value = SecTaskCopyValueForEntitlement(task, name, nullptr);
        bench::trace("identity: entitlement %s=%s", key, value ? "present" : "absent");
        if (value) {
            CFStringRef text = CFCopyDescription(value);
            if (text) {
                char buffer[192];
                if (CFStringGetCString(text, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
                    bench::trace("identity:   value %s", buffer);
                }
                CFRelease(text);
            }
            CFRelease(value);
        }
        CFRelease(name);
    }
    CFRelease(task);
}

}  // namespace

__attribute__((constructor(101))) static void benchIdentityInit(void) {
    @autoreleasepool {
        logRawIdentity();
        installIdentityOverrides();
        logEntitlements();
        installReceipt();
        bench::trace("identity: reported id=%s",
                     [[[NSBundle mainBundle] bundleIdentifier] UTF8String]);
    }
}
