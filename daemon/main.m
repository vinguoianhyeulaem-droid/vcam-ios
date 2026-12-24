#import <Foundation/Foundation.h>
#import "../shared/VCStore.h"
#import "../shared/VCMessaging.h"

@interface VCServer : NSObject
- (NSDictionary *)message:(NSString *)name userInfo:(NSDictionary *)info;
@end

@implementation VCServer
- (NSDictionary *)message:(NSString *)name userInfo:(NSDictionary *)info {
    NSString *bundle = info[@"bundle"];
    if (![bundle isKindOfClass:NSString.class] || bundle.length > 256) {
        return @{@"error": @"bundle"};
    }
    if ([name isEqualToString:@"transition"]) {
        NSString *event = info[@"event"];
        if (![event isKindOfClass:NSString.class] || !event.length || event.length > 240 ||
            [event rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
            ![[VCStore state][@"targets"] containsObject:bundle]) return @{@"logged":@NO};
        [VCStore logTransition:[NSString stringWithFormat:@"[TWEAK] %@ %@",bundle,event]];
        return @{@"logged":@YES};
    }
    if ([name isEqualToString:@"next"]) {
        return [VCStore nextForBundle:bundle];
    }
    if ([name isEqualToString:@"frameSaved"]) {
        return [VCStore frameSavedForBundle:bundle token:info[@"token"]];
    }
    if ([name isEqualToString:@"preview"]) {
        NSString *knownToken = info[@"token"];
        if (![knownToken isKindOfClass:NSString.class] || knownToken.length > 512) knownToken = nil;
        return [VCStore previewForBundle:bundle knownToken:knownToken];
    }
    NSDictionary *state = [VCStore state];
    NSArray *targets = [state[@"targets"] isKindOfClass:NSArray.class] ? state[@"targets"] : @[];
    NSArray *images = [state[@"images"] isKindOfClass:NSArray.class] ? state[@"images"] : @[];
    BOOL selected = [targets containsObject:bundle];
    return @{
        @"selected": @(selected),
        @"enabled": state[@"enabled"] ?: @NO,
        @"count": @([images count])
    };
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        VCServer *server = [VCServer new];
        CPDistributedMessagingCenter *center = VCCreateMessagingCenter(@"com.example.vcamios.ipc");
        if (!center) {
            NSLog(@"[VCAM_IOS] daemon cannot start messaging");
            return 1;
        }
        rocketbootstrap_distributedmessagingcenter_apply(center);
        [center registerForMessageName:@"status" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"transition" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"next" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"frameSaved" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"preview" target:server selector:@selector(message:userInfo:)];
        [center runServerOnCurrentThread];
        NSLog(@"[VCAM_IOS] daemon ready");
        [[NSRunLoop currentRunLoop] run];
    }
    return 0;
}
