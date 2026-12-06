#import <Foundation/Foundation.h>
#import <objc/runtime.h>

#include <string.h>

#include "log.h"

// The client is banned between AppCheck and Auth, which means the verdict is
// made from a request body we never see: the AppVerification protobuf that
// carries the DeviceCheck token, the environment envelope and the app
// integrity fields. This file records every request the process makes and
// writes each body to Documents as base64, so the payload can be decoded
// offline instead of guessed at.
//
// Nothing is modified in flight. Request and response pass through untouched.

namespace {

constexpr NSUInteger kMaxBody = 4u * 1024u * 1024u;  // no single body above 4 MB
constexpr NSUInteger kMaxFiles = 120;

NSURLSessionDataTask* (*gOriginalDataTask)(id, SEL, NSURLRequest*) = nullptr;
NSURLSessionDataTask* (*gOriginalDataTaskWithHandler)(
    id, SEL, NSURLRequest*, void (^)(NSData*, NSURLResponse*, NSError*)) = nullptr;

NSString* gDirectory = nil;
NSUInteger gIndex = 0;

NSString* documentsDirectory() {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES)
        firstObject];
}

void capture(NSURLRequest* request) {
    if (!request) return;

    NSURL* url = request.URL;
    NSString* method = request.HTTPMethod ?: @"GET";
    NSData* body = request.HTTPBody;

    NSMutableString* line = [NSMutableString string];
    [line appendFormat:@"wire: %s %s", method.UTF8String,
                       url.absoluteString ? url.absoluteString.UTF8String : "?"];

    NSString* contentType = [request valueForHTTPHeaderField:@"Content-Type"];
    if (contentType) [line appendFormat:@" ct=%s", contentType.UTF8String];
    if (body) [line appendFormat:@" body=%lu", (unsigned long)body.length];

    if (body.length == 0 || !gDirectory || body.length > kMaxBody || gIndex >= kMaxFiles) {
        bench::trace("%s", line.UTF8String);
        return;
    }

    gIndex += 1;
    NSString* name = [NSString stringWithFormat:@"bench_wire_%03lu.b64",
                                                (unsigned long)gIndex];
    NSString* path = [gDirectory stringByAppendingPathComponent:name];
    NSString* encoded = [body base64EncodedStringWithOptions:0];
    NSError* error = nil;
    BOOL written = [encoded writeToFile:path
                             atomically:YES
                               encoding:NSUTF8StringEncoding
                                  error:&error];
    [line appendFormat:@" saved=%s %s", name.UTF8String,
                       written ? "ok" : (error.localizedDescription.UTF8String ?: "failed")];
    bench::trace("%s", line.UTF8String);
}

NSURLSessionDataTask* benchDataTask(id self, SEL _cmd, NSURLRequest* request) {
    capture(request);
    return gOriginalDataTask ? gOriginalDataTask(self, _cmd, request) : nil;
}

NSURLSessionDataTask* benchDataTaskWithHandler(
    id self, SEL _cmd, NSURLRequest* request,
    void (^handler)(NSData*, NSURLResponse*, NSError*)) {
    capture(request);

    if (!gOriginalDataTaskWithHandler) return nil;
    if (!handler) return gOriginalDataTaskWithHandler(self, _cmd, request, handler);

    void (^wrapped)(NSData*, NSURLResponse*, NSError*) =
        ^(NSData* data, NSURLResponse* response, NSError* error) {
            if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
                NSHTTPURLResponse* http = (NSHTTPURLResponse*)response;
                bench::trace("wire: response %ld bytes=%lu for %s",
                             (long)http.statusCode, (unsigned long)data.length,
                             request.URL.absoluteString.UTF8String);
            } else if (error) {
                bench::trace("wire: error %s for %s",
                             error.localizedDescription.UTF8String,
                             request.URL.absoluteString.UTF8String);
            }
            handler(data, response, error);
        };
    return gOriginalDataTaskWithHandler(self, _cmd, request, wrapped);
}

void swizzle(Class cls, const char* name, IMP replacement, IMP* original) {
    if (!cls) return;
    Method method = class_getInstanceMethod(cls, sel_registerName(name));
    if (!method) {
        bench::trace("wire: no -%s on %s", name, class_getName(cls));
        return;
    }
    *original = method_getImplementation(method);
    method_setImplementation(method, replacement);
    bench::trace("wire: hooked -%s %s", name, method_getTypeEncoding(method));
}

}  // namespace

__attribute__((constructor(103))) static void benchWireInit(void) {
    @autoreleasepool {
        gDirectory = documentsDirectory();
        Class session = [NSURLSession class];
        swizzle(session, "dataTaskWithRequest:", (IMP)&benchDataTask,
                (IMP*)&gOriginalDataTask);
        swizzle(session, "dataTaskWithRequest:completionHandler:",
                (IMP)&benchDataTaskWithHandler, (IMP*)&gOriginalDataTaskWithHandler);
        bench::trace("wire: capture armed dir=%s", gDirectory.UTF8String);
    }
}
