#import <Foundation/Foundation.h>
#import "../shared/VCStore.h"
#import "../shared/VCMessaging.h"
@interface VCServer : NSObject
- (NSDictionary *)message:(NSString *)name userInfo:(NSDictionary *)info;
@end
@implementation VCServer
- (NSDictionary *)message:(NSString *)name userInfo:(NSDictionary *)info {
    NSString *bundle = info[@"bundle"];
    if (![bundle isKindOfClass:NSString.class] || bundle.length > 256) return @{@"error":@"bundle"};
    if ([name isEqualToString:@"next"]) return [VCStore nextForBundle:bundle];
    NSDictionary *state = [VCStore state];
    BOOL selected = [state[@"targets"] containsObject:bundle];
    return @{@"selected":@(selected),@"enabled":state[@"enabled"] ?: @NO,@"count":@([state[@"images"] count])};
}
@end
int main(int argc,char **argv) {
    @autoreleasepool {
        VCServer *server = [VCServer new];
        CPDistributedMessagingCenter *center = VCCreateMessagingCenter(@"com.example.vcamios.ipc");
        if (!center) { NSLog(@"[VCAM_IOS] daemon cannot start messaging"); return 1; }
        rocketbootstrap_distributedmessagingcenter_apply(center);
        [center runServerOnCurrentThread];
        [center registerForMessageName:@"status" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"next" target:server selector:@selector(message:userInfo:)];
        NSLog(@"[VCAM_IOS] daemon ready");
        [[NSRunLoop currentRunLoop] run];
    }
    return 0;
}
