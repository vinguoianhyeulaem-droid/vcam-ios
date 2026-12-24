#pragma once
#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>

#define VC_FRAME_TOKEN_KEY CFSTR("com.example.vcamios.frameToken")
#define VC_FRAME_SAVED @"com.example.vcamios.frameSaved"
#define VC_SHUTTER_REQUEST @"com.example.vcamios.shutterRequest"

// Call once at shutter time, before stamping. Completion runs on the main
// queue. No tweak or live-preview mode: use the app's normal frame instead.
static inline void VCRequestShutterImage(void (^completion)(NSData *, NSString *, NSString *)) {
    if (!completion) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary *reply = [NSMutableDictionary dictionary];
        [NSNotificationCenter.defaultCenter postNotificationName:VC_SHUTTER_REQUEST object:reply];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(reply[@"jpeg"], reply[@"token"], reply[@"error"] ?: (reply[@"jpeg"] ? nil : @"no-provider"));
        });
    });
}

// Keep the token, not the camera buffer, across asynchronous stamping/saving.
static inline NSString *VCFrameToken(CMSampleBufferRef sample) {
    if (!sample) return nil;
    id value = (__bridge id)CMGetAttachment(sample, VC_FRAME_TOKEN_KEY, NULL);
    return [value isKindOfClass:NSString.class] ? [value copy] : nil;
}

static inline void VCFrameSaved(NSString *token) {
    if (token.length)
        [NSNotificationCenter.defaultCenter postNotificationName:VC_FRAME_SAVED object:token];
}
