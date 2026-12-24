#pragma once
#import <Foundation/Foundation.h>
#include <dlfcn.h>

@interface CPDistributedMessagingCenter : NSObject
+ (instancetype)centerNamed:(NSString *)name;
- (void)runServerOnCurrentThread;
- (void)registerForMessageName:(NSString *)name target:(id)target selector:(SEL)selector;
- (NSDictionary *)sendMessageAndReceiveReplyName:(NSString *)name userInfo:(NSDictionary *)info;
- (BOOL)sendMessageName:(NSString *)name userInfo:(NSDictionary *)info;
@end

#ifdef __cplusplus
extern "C" {
#endif
void rocketbootstrap_distributedmessagingcenter_apply(CPDistributedMessagingCenter *center);
#ifdef __cplusplus
}
#endif

// Load the system framework on-device, without linking its absent SDK stub.
static inline CPDistributedMessagingCenter *VCCreateMessagingCenter(NSString *name) {
    void *handle = dlopen("/System/Library/PrivateFrameworks/AppSupport.framework/AppSupport", RTLD_NOW | RTLD_GLOBAL);
    if (!handle) {
        const char *error = dlerror();
        NSLog(@"[VCAM_IOS] AppSupport load failed: %s", error ? error : "unknown");
        return nil;
    }
    Class cls = NSClassFromString(@"CPDistributedMessagingCenter");
    if (!cls || ![cls respondsToSelector:@selector(centerNamed:)]) {
        NSLog(@"[VCAM_IOS] CPDistributedMessagingCenter unavailable");
        return nil;
    }
    // Keep the framework loaded for the lifetime of its messaging objects.
    return [cls centerNamed:name];
}
