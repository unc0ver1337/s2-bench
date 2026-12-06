#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

#include "log.h"

// The store build carries an App Store distribution profile: get-task-allow
// is false and there is no ProvisionedDevices list. Anything signed by a
// development certificate carries the opposite, and the game reads that file
// itself — "get-task-allow" is a live string inside UnityFramework, next to
// "mobileprovision".
//
// This file keeps the real profile, rewrites only that boolean, and serves the
// result whenever the game asks for embedded.mobileprovision. Every read is
// logged, so a build where the profile is never touched rules the whole
// avenue out instead of guessing at it.

namespace {

NSString* const kProfileName = @"embedded.mobileprovision";

NSData* gServedProfile = nil;
NSString* gServedPath = nil;

BOOL isProfileName(NSString* name) {
    return [name isEqualToString:kProfileName] || [name isEqualToString:@"embedded"];
}

BOOL isProfilePath(NSString* path) {
    return [path isKindOfClass:[NSString class]] && [path hasSuffix:kProfileName];
}

NSString* (*gOriginalPathForResource)(id, SEL, NSString*, NSString*) = nullptr;
NSURL* (*gOriginalURLForResource)(id, SEL, NSString*, NSString*) = nullptr;
NSData* (*gOriginalDataFromFile)(id, SEL, NSString*) = nullptr;
NSData* (*gOriginalDataFromURL)(id, SEL, NSURL*) = nullptr;

NSData* (*gOriginalManagerContents)(id, SEL, NSString*) = nullptr;

NSString* benchPathForResource(NSBundle* self, SEL _cmd, NSString* name, NSString* type) {
    if ([type isEqualToString:@"mobileprovision"] && [name isEqualToString:@"embedded"] && gServedPath) {
        bench::trace("profile: pathForResource served synthetic");
        return gServedPath;
    }
    return gOriginalPathForResource ? gOriginalPathForResource(self, _cmd, name, type) : nil;
}

NSURL* benchURLForResource(NSBundle* self, SEL _cmd, NSString* name, NSString* ext) {
    if ([ext isEqualToString:@"mobileprovision"] && [name isEqualToString:@"embedded"] && gServedPath) {
        bench::trace("profile: URLForResource served synthetic");
        return [NSURL fileURLWithPath:gServedPath];
    }
    return gOriginalURLForResource ? gOriginalURLForResource(self, _cmd, name, ext) : nil;
}

NSData* benchDataFromFile(id self, SEL _cmd, NSString* path) {
    if (isProfilePath(path) && gServedProfile) {
        bench::trace("profile: dataWithContentsOfFile served synthetic (%s)",
                     path.lastPathComponent.UTF8String);
        return gServedProfile;
    }
    return gOriginalDataFromFile ? gOriginalDataFromFile(self, _cmd, path) : nil;
}

NSData* benchDataFromURL(id self, SEL _cmd, NSURL* url) {
    if (isProfilePath(url.path) && gServedProfile) {
        bench::trace("profile: dataWithContentsOfURL served synthetic");
        return gServedProfile;
    }
    return gOriginalDataFromURL ? gOriginalDataFromURL(self, _cmd, url) : nil;
}

NSData* benchManagerContents(id self, SEL _cmd, NSString* path) {
    if (isProfilePath(path) && gServedProfile) {
        bench::trace("profile: contentsAtPath served synthetic");
        return gServedProfile;
    }
    return gOriginalManagerContents ? gOriginalManagerContents(self, _cmd, path) : nil;
}

void swizzleInstance(Class cls, const char* name, IMP replacement, IMP* original) {
    Method method = class_getInstanceMethod(cls, sel_registerName(name));
    if (!method) {
        bench::trace("profile: no -%s", name);
        return;
    }
    *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
}

void swizzleClass(Class cls, const char* name, IMP replacement, IMP* original) {
    Method method = class_getClassMethod(cls, sel_registerName(name));
    if (!method) {
        bench::trace("profile: no +%s", name);
        return;
    }
    *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
}

// Rewrites only the boolean behind get-task-allow, shifting the tail by one
// byte. The CMS signature over the blob is invalid afterwards on purpose:
// distribution profiles carry false, development profiles carry true.
NSData* makeDistributionProfile(NSData* source, BOOL* replaced, BOOL* found) {
    const char* key = "<key>get-task-allow</key>";
    const char* truth = "<true/>";
    const char* lie = "<false/>";

    NSData* keyData = [NSData dataWithBytes:key length:strlen(key)];
    NSRange keyRange = [source rangeOfData:keyData options:0 range:NSMakeRange(0, source.length)];
    *found = keyRange.location != NSNotFound;

    if (!*found) {
        *replaced = NO;
        return source;
    }

    NSData* truthData = [NSData dataWithBytes:truth length:strlen(truth)];
    NSRange searchRange = NSMakeRange(NSMaxRange(keyRange), source.length - NSMaxRange(keyRange));
    NSRange truthRange = [source rangeOfData:truthData options:0 range:searchRange];
    if (truthRange.location == NSNotFound) {
        *replaced = NO;
        return source;
    }

    NSMutableData* out = [source mutableCopy];
    [out replaceBytesInRange:truthRange withBytes:lie length:strlen(lie)];
    *replaced = YES;
    return out;
}

void prepareProfile() {
    NSString* raw = [[[NSBundle mainBundle] bundlePath]
        stringByAppendingPathComponent:kProfileName];
    NSData* source = [NSData dataWithContentsOfFile:raw];
    bench::trace("profile: raw path=%s bytes=%lu", raw.UTF8String, (unsigned long)source.length);
    if (source.length == 0) return;

    BOOL replaced = NO;
    BOOL found = NO;
    NSData* mutated = makeDistributionProfile(source, &replaced, &found);
    bench::trace("profile: key=%d replaced=%d out=%lu", found ? 1 : 0, replaced ? 1 : 0,
                 (unsigned long)mutated.length);

    NSString* path = [NSTemporaryDirectory() stringByAppendingPathComponent:kProfileName];
    if (![mutated writeToFile:path atomically:YES]) {
        bench::trace("profile: write failed %s", path.UTF8String);
        return;
    }
    gServedProfile = mutated;
    gServedPath = path;
    bench::trace("profile: serving %s", path.UTF8String);
}

}  // namespace

__attribute__((constructor(102))) static void benchProfileInit(void) {
    @autoreleasepool {
        prepareProfile();
        if (!gServedProfile) return;

        Class bundle = [NSBundle class];
        swizzleInstance(bundle, "pathForResource:ofType:", (IMP)&benchPathForResource,
                        (IMP*)&gOriginalPathForResource);
        swizzleInstance(bundle, "URLForResource:withExtension:", (IMP)&benchURLForResource,
                        (IMP*)&gOriginalURLForResource);

        Class data = [NSData class];
        swizzleClass(data, "dataWithContentsOfFile:", (IMP)&benchDataFromFile,
                     (IMP*)&gOriginalDataFromFile);
        swizzleClass(data, "dataWithContentsOfURL:", (IMP)&benchDataFromURL,
                     (IMP*)&gOriginalDataFromURL);

        Class manager = [NSFileManager class];
        swizzleInstance(manager, "contentsAtPath:", (IMP)&benchManagerContents,
                        (IMP*)&gOriginalManagerContents);

        bench::trace("profile: hooks armed");
    }
}
