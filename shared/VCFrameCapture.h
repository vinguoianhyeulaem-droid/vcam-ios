#pragma once
#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>

#define VC_FRAME_TOKEN_KEY CFSTR("com.example.vcamios.frameToken")
#define VC_FRAME_SAVED @"com.example.vcamios.frameSaved"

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
