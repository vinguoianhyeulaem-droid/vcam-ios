#import <Foundation/Foundation.h>
#import "../shared/VCStore.h"
#import "../shared/VCMessaging.h"

@interface VCServer : NSObject
@property(nonatomic,strong) NSMutableSet<NSString *> *awaitingPreview;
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
    if ([name isEqualToString:@"snapshot"]) return [VCStore snapshotForBundle:bundle];
    if ([name isEqualToString:@"next"]) {
        return [VCStore nextForBundle:bundle];
    }
    if ([name isEqualToString:@"frameSaved"]) {
        NSDictionary *result = [VCStore frameSavedForBundle:bundle token:info[@"token"]];
        if ([result[@"advanced"] boolValue]) {
            [self.awaitingPreview addObject:bundle];
        } else if (result[@"error"] && ![result[@"error"] isEqual:@"disabled-or-unselected"] &&
                   ![result[@"error"] isEqual:@"stale-frame"] && [[VCStore state][@"targets"] containsObject:bundle]) {
            [VCStore logTransition:[NSString stringWithFormat:@"[DAEMON] %@ frameSaved error=%@",bundle,result[@"error"]]];
        }
        return result;
    }
    if ([name isEqualToString:@"preview"]) {
        NSString *knownToken = info[@"token"];
        if (![knownToken isKindOfClass:NSString.class] || knownToken.length > 512) knownToken = nil;
        BOOL afterSave = [self.awaitingPreview containsObject:bundle];
        if (afterSave) {
            [self.awaitingPreview removeObject:bundle];
            [VCStore logTransition:[NSString stringWithFormat:@"[DAEMON] %@ preview request after save",bundle]];
        }
        NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
        NSDictionary *reply = [VCStore cachedPreviewForBundle:bundle knownToken:knownToken];
        if (reply[@"prepareID"]) {
            reply = @{@"available":@NO, @"retry":@YES, @"error":@"waiting-for-vcam-jpeg", @"index":reply[@"index"]};
        }
        if (!afterSave && !reply[@"jpeg"]) return reply;
        [VCStore logTransition:[NSString stringWithFormat:@"[DAEMON] %@ preview reply %@ · image=%@ bytes=%lu · %.0fms",
            bundle, reply[@"error"] ?: ([reply[@"unchanged"] boolValue] ? @"unchanged" : @"JPEG"),
            reply[@"index"] ? @([reply[@"index"] unsignedIntegerValue]+1) : @"-",
            (unsigned long)[reply[@"jpeg"] length],(NSProcessInfo.processInfo.systemUptime-started)*1000]];
        return reply;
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
        [VCStore logTransition:[NSString stringWithFormat:@"[DAEMON] 0.2.19 start pid=%d",NSProcessInfo.processInfo.processIdentifier]];
        VCServer *server = [VCServer new];
        server.awaitingPreview = [NSMutableSet set];
        CPDistributedMessagingCenter *center = VCCreateMessagingCenter(@"com.example.vcamios.ipc");
        if (!center) {
            NSLog(@"[VCAM_IOS] daemon cannot start messaging");
            return 1;
        }
        rocketbootstrap_distributedmessagingcenter_apply(center);
        [center registerForMessageName:@"status" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"transition" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"next" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"snapshot" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"frameSaved" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"preview" target:server selector:@selector(message:userInfo:)];
        [center runServerOnCurrentThread];
        NSLog(@"[VCAM_IOS] daemon ready");
        [[NSRunLoop currentRunLoop] run];
    }
    return 0;
}
