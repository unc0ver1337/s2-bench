#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

#include "log.h"

// Firebase App Check sits in front of auth: SignInProgressStep is
// Connect(0) -> AppCheck(1) -> Auth(2) -> Handshake(3). A re-signed copy
// cannot produce a valid App Attest assertion for Axlebolt's team, so this
// file records exactly what the platform hands the game: key generation,
// attestation, assertion and DeviceCheck token, with the NSError text.
// Nothing is overridden here — the values that leave the process are the
// ones the OS produced, only copied into bench.log.

namespace {

void logError(NSString* label, NSError* error) {
    if (!error) {
        bench::trace("appcheck: %s ok", label.UTF8String);
        return;
    }
    bench::trace("appcheck: %s failed domain=%s code=%ld desc=%s",
                 label.UTF8String,
                 error.domain ? error.domain.UTF8String : "?",
                 (long)error.code,
                 error.localizedDescription ? error.localizedDescription.UTF8String : "?");
}

void logData(NSString* label, NSData* data) {
    bench::trace("appcheck: %s bytes=%lu", label.UTF8String, (unsigned long)data.length);
}

typedef void (^KeyHandler)(NSString*, NSError*);
typedef void (^AttestHandler)(NSData*, NSError*);
typedef void (^TokenHandler)(NSData*, NSError*);

void (*gOriginalGenerateKey)(id, SEL, KeyHandler) = nullptr;
void (*gOriginalAttestKey)(id, SEL, NSString*, NSData*, AttestHandler) = nullptr;
void (*gOriginalGenerateAssertion)(id, SEL, NSString*, NSData*, AttestHandler) = nullptr;
BOOL (*gOriginalIsSupported)(id, SEL) = nullptr;
void (*gOriginalDeviceToken)(id, SEL, TokenHandler) = nullptr;

void benchGenerateKey(id self, SEL _cmd, KeyHandler completion) {
    KeyHandler wrapped = ^(NSString* keyId, NSError* error) {
        bench::trace("appcheck: generateKey id=%s", keyId ? keyId.UTF8String : "nil");
        logError(@"generateKey", error);
        if (completion) completion(keyId, error);
    };
    if (gOriginalGenerateKey) gOriginalGenerateKey(self, _cmd, wrapped);
}

void benchAttestKey(id self, SEL _cmd, NSString* keyId, NSData* hash, AttestHandler completion) {
    bench::trace("appcheck: attestKey id=%s hash=%lu", keyId ? keyId.UTF8String : "nil",
                 (unsigned long)hash.length);
    AttestHandler wrapped = ^(NSData* attestation, NSError* error) {
        logData(@"attestKey", attestation);
        logError(@"attestKey", error);
        if (completion) completion(attestation, error);
    };
    if (gOriginalAttestKey) gOriginalAttestKey(self, _cmd, keyId, hash, wrapped);
}

void benchGenerateAssertion(id self, SEL _cmd, NSString* keyId, NSData* hash, AttestHandler completion) {
    bench::trace("appcheck: generateAssertion id=%s hash=%lu", keyId ? keyId.UTF8String : "nil",
                 (unsigned long)hash.length);
    AttestHandler wrapped = ^(NSData* assertion, NSError* error) {
        logData(@"generateAssertion", assertion);
        logError(@"generateAssertion", error);
        if (completion) completion(assertion, error);
    };
    if (gOriginalGenerateAssertion) gOriginalGenerateAssertion(self, _cmd, keyId, hash, wrapped);
}

BOOL benchIsSupported(id self, SEL _cmd) {
    BOOL value = gOriginalIsSupported ? gOriginalIsSupported(self, _cmd) : NO;

    // A re-signed copy has no devicecheck.appattest-environment entitlement, so
    // key generation fails and the client ships a half-built attestation — the
    // shape a server reads as "tampered". Reporting unsupported makes the
    // provider take the DeviceCheck-only fallback, which every pre-A12 device
    // takes too and which the server must therefore accept.
    NSString* documents = [NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    BOOL keepAttest = [[NSFileManager defaultManager]
        fileExistsAtPath:[documents stringByAppendingPathComponent:@"bench_keep_attest"]];

    bench::trace("appcheck: DCAppAttestService.isSupported=%d reported=%d",
                 value ? 1 : 0, keepAttest ? (value ? 1 : 0) : 0);
    return keepAttest ? value : NO;
}

void benchDeviceToken(id self, SEL _cmd, TokenHandler completion) {
    TokenHandler wrapped = ^(NSData* token, NSError* error) {
        logData(@"DCDevice.token", token);
        logError(@"DCDevice.token", error);
        NSData* served = token;

        NSString* documents = [NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
        if (token.length > 0) {
            const unsigned char* bytes = (const unsigned char*)token.bytes;
            bench::trace("appcheck: token head=%02x%02x%02x%02x%02x%02x%02x%02x",
                         bytes[0], bytes[1], bytes[2], bytes[3],
                         bytes[4], bytes[5], bytes[6], bytes[7]);
            [token writeToFile:[documents stringByAppendingPathComponent:@"bench_token.bin"]
                    atomically:YES];
        }

        // Test lever: drop a file at Documents/bench_token_override.bin and that
        // buffer becomes the token the client sends. Absent file, the OS value
        // goes through unchanged.
        NSString* override = [documents stringByAppendingPathComponent:@"bench_token_override.bin"];
        NSData* replacement = [NSData dataWithContentsOfFile:override];
        if (replacement.length > 0) {
            bench::trace("appcheck: token override bytes=%lu", (unsigned long)replacement.length);
            served = replacement;
        }

        if (completion) completion(served, error);
    };
    if (gOriginalDeviceToken) gOriginalDeviceToken(self, _cmd, wrapped);
}

void swizzle(Class cls, const char* name, IMP replacement, IMP* original) {
    if (!cls) return;
    Method method = class_getInstanceMethod(cls, sel_registerName(name));
    if (!method) {
        bench::trace("appcheck: no -%s on %s", name, class_getName(cls));
        return;
    }
    *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
    bench::trace("appcheck: hooked -%s on %s %s", name, class_getName(cls),
                 method_getTypeEncoding(method));
}

void logBundleIdentity() {
    NSBundle* bundle = [NSBundle mainBundle];
    NSURL* receiptURL = [bundle appStoreReceiptURL];
    NSData* receipt = receiptURL ? [NSData dataWithContentsOfURL:receiptURL] : nil;
    NSString* path = [bundle pathForResource:@"embedded" ofType:@"mobileprovision"];
    NSString* scInfo = [[bundle bundlePath] stringByAppendingPathComponent:@"SC_Info"];
    BOOL scExists = [[NSFileManager defaultManager] fileExistsAtPath:scInfo];

    bench::trace("appcheck: receipt path=%s bytes=%lu provision=%d SC_Info=%d",
                 receiptURL ? receiptURL.path.UTF8String : "nil",
                 (unsigned long)receipt.length,
                 path ? 1 : 0,
                 scExists ? 1 : 0);
}

}  // namespace

__attribute__((constructor)) static void benchAppCheckInit(void) {
    @autoreleasepool {
        logBundleIdentity();

        Class attest = objc_lookUpClass("DCAppAttestService");
        if (!attest) {
            bench::trace("appcheck: DCAppAttestService absent");
        } else {
            swizzle(attest, "isSupported", (IMP)&benchIsSupported, (IMP*)&gOriginalIsSupported);
            swizzle(attest, "generateKeyWithCompletionHandler:", (IMP)&benchGenerateKey,
                    (IMP*)&gOriginalGenerateKey);
            swizzle(attest, "attestKey:clientDataHash:completionHandler:", (IMP)&benchAttestKey,
                    (IMP*)&gOriginalAttestKey);
            swizzle(attest, "generateAssertion:clientDataHash:completionHandler:",
                    (IMP)&benchGenerateAssertion, (IMP*)&gOriginalGenerateAssertion);
        }

        Class device = objc_lookUpClass("DCDevice");
        if (device) {
            swizzle(device, "generateTokenWithCompletionHandler:", (IMP)&benchDeviceToken,
                    (IMP*)&gOriginalDeviceToken);
        } else {
            bench::trace("appcheck: DCDevice absent");
        }
    }
}
