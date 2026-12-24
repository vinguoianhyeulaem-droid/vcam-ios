#import <Foundation/Foundation.h>
#import "../shared/VCStore.h"
#import "../shared/VCMessaging.h"

// Do not serialize plist log writes with preview replies on the IPC run loop.
static void VCServerLog(NSString *line, NSString *checkTarget) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.example.vcamios.logs", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue, ^{
        if (!checkTarget || [[VCStore state][@"targets"] containsObject:checkTarget])
            [VCStore logTransition:line];
    });
}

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
            [event rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return @{@"queued":@NO};
        VCServerLog([NSString stringWithFormat:@"[TWEAK] %@ %@",bundle,event],bundle);
        return @{@"queued":@YES};
    }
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
        BOOL layer = [info[@"layer"] isEqual:@YES];
        BOOL afterSave = !layer && [self.awaitingPreview containsObject:bundle];
        if (afterSave) {
            [self.awaitingPreview removeObject:bundle];
            VCServerLog([NSString stringWithFormat:@"[DAEMON] %@ preview request after save",bundle],nil);
        }
        NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
        NSDictionary *reply = [VCStore cachedPreviewForBundle:bundle knownToken:knownToken layer:layer];
        if (reply[@"prepareID"]) {
            reply = @{@"available":@NO, @"retry":@YES, @"error":@"waiting-for-vcam-jpeg", @"index":reply[@"index"]};
        }
        if (!afterSave && !reply[@"jpeg"]) return reply;
        VCServerLog([NSString stringWithFormat:@"[DAEMON] %@ %@ reply %@ · image=%@ bytes=%lu · %.0fms",
            bundle, layer ? @"PreviewLayer" : @"preview", reply[@"error"] ?: ([reply[@"unchanged"] boolValue] ? @"unchanged" : @"JPEG"),
            reply[@"index"] ? @([reply[@"index"] unsignedIntegerValue]+1) : @"-",
            (unsigned long)[reply[@"jpeg"] length],(NSProcessInfo.processInfo.systemUptime-started)*1000],nil);
        return reply;
    }
    NSDictionary *state = [VCStore state];
    NSArray *targets = [state[@"targets"] isKindOfClass:NSArray.class] ? state[@"targets"] : @[];
    NSArray *images = [state[@"images"] isKindOfClass:NSArray.class] ? state[@"images"] : @[];
    BOOL selected = [targets containsObject:bundle];
    return @{
        @"selected": @(selected),
        @"enabled": state[@"enabled"] ?: @NO,
        @"previewLayerEnabled": @(selected && [state[@"previewLayerEnabled"] boolValue]),
        @"count": @([images count])
    };
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        [VCStore logTransition:[NSString stringWithFormat:@"[DAEMON] 0.2.27 start pid=%d",NSProcessInfo.processInfo.processIdentifier]];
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
        [center registerForMessageName:@"frameSaved" target:server selector:@selector(message:userInfo:)];
        [center registerForMessageName:@"preview" target:server selector:@selector(message:userInfo:)];
        [center runServerOnCurrentThread];
        NSLog(@"[VCAM_IOS] daemon ready");
        [[NSRunLoop currentRunLoop] run];
    }
    return 0;
}
