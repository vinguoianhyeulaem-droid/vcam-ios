#import <UIKit/UIKit.h>
#import <Photos/Photos.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import "../shared/VCPreviewSignal.h"
#import "../shared/VCFrameCapture.h"
#import <substrate.h>
#import "../shared/VCMessaging.h"
#import "VCCameraNotice.h"

static char VCDataKey;
static char VCImageKey;
static char VCPixelKey;
static char VCPhotoHookedKey;
static char VCVideoHookedKey;

static NSMutableDictionary *active;
static NSMutableDictionary *VCPhotoOrigMap;
static NSMutableDictionary *VCVideoOrigMap;
static dispatch_queue_t VCVideoCacheQueue;
static dispatch_queue_t VCSaveQueue;

static CVPixelBufferRef VCCachedVideoPixel = NULL;
static CMVideoFormatDescriptionRef VCCachedVideoDescription = NULL;
static size_t VCCachedVideoW = 0;
static size_t VCCachedVideoH = 0;
static OSType VCCachedVideoFmt = 0;
static NSData *VCCachedVideoJPEG = nil; // VCVideoCacheQueue only
static NSString *VCCachedVideoToken = nil; // VCVideoCacheQueue only
static NSString *VCRenderedVideoToken = nil; // VCVideoCacheQueue only
static os_unfair_lock VCPreviewLock = OS_UNFAIR_LOCK_INIT;
static size_t VCPreviewDesiredW, VCPreviewDesiredH;
static OSType VCPreviewDesiredFmt;
static uint64_t VCPreviewGeneration;
static uint64_t VCSaveSequence;
static BOOL VCRequestFullPreview;
static BOOL VCPreviewRefreshQueued;
static BOOL VCPreviewWasAvailable;
static BOOL VCCaptureOnlyPreview;
static BOOL VCReportedLiveFrame;
static const NSTimeInterval VCPreviewActivePoll = 0.20;
static const NSTimeInterval VCPreviewIdlePoll = 1.0;
static NSTimeInterval VCPreviewLastFrame, VCPreviewNextPoll;
static NSTimeInterval VCLastStillRequest, VCLastDeliveredFrame;
static NSString *VCLastDeliveredToken;
static NSString *VCPendingStillToken;
static NSData *VCPendingStillJPEG;
static __weak UIImage *VCPendingStillImage;
static void VCInstallPhotoSaveHooks(void);
static void VCEnsurePhotoSaveHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ VCInstallPhotoSaveHooks(); });
}
static int VCPreviewNotifyToken;

static NSString *bundle;
static CPDistributedMessagingCenter *center;
static CFStringRef const VCLegacyJPEGKey = CFSTR("com.example.vcamios.legacyJPEG");

@interface VCPixels : NSObject
@property(nonatomic, assign) CVPixelBufferRef buffer;
@end

@implementation VCPixels
- (void)dealloc {
    if (_buffer) {
        CVPixelBufferRelease(_buffer);
    }
}
@end

static CIContext *VCSharedCIContext(void) {
    static CIContext *ctx = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ctx = [CIContext contextWithOptions:@{
            kCIContextUseSoftwareRenderer: @NO
        }];
    });
    return ctx;
}

// Never wait on diagnostic IPC in a camera callback. The daemon filters targets.
static void VCTrace(NSString *event) {
    if (!center || !bundle.length) return;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.example.vcamios.trace", DISPATCH_QUEUE_SERIAL); });
    NSString *line = [NSString stringWithFormat:@"t=%.3f %@",NSProcessInfo.processInfo.systemUptime,event];
    dispatch_async(queue, ^{
        @try {
            @synchronized (center) {
                NSDictionary *info = @{@"bundle":bundle, @"event":line};
                BOOL sent = [center respondsToSelector:@selector(sendMessageName:userInfo:)]
                    ? [center sendMessageName:@"transition" userInfo:info]
                    : [center sendMessageAndReceiveReplyName:@"transition" userInfo:info] != nil;
                if (!sent) NSLog(@"[VCAM_IOS] trace IPC unavailable: %@",line);
            }
        } @catch (NSException *e) { NSLog(@"[VCAM_IOS] trace IPC exception: %@",line); }
    });
}

static BOOL VCEnabled(void) {
    if (!center || !bundle.length) return NO;
    @try {
        @synchronized (center) {
            NSDictionary *r = [center sendMessageAndReceiveReplyName:@"status" userInfo:@{@"bundle": bundle}];
            if (![r isKindOfClass:NSDictionary.class]) return NO;
            return [r[@"selected"] boolValue] && [r[@"enabled"] boolValue] && [r[@"count"] unsignedIntegerValue] > 0;
        }
    } @catch (NSException *e) {
        NSLog(@"[VCAM_IOS] status error %@", e.reason);
        return NO;
    }
}

static NSData *VCNext(void) {
    if (!center || !bundle.length) return nil;
    // A still-photo callback already consumes its image. Do not count its
    // subsequent Photos transaction as a separate video snapshot.
    os_unfair_lock_lock(&VCPreviewLock);
    VCLastStillRequest = NSProcessInfo.processInfo.systemUptime;
    VCPendingStillToken = nil;
    VCPendingStillJPEG = nil;
    VCPendingStillImage = nil;
    os_unfair_lock_unlock(&VCPreviewLock);
    @try {
        @synchronized (center) {
            NSDictionary *r = [center sendMessageAndReceiveReplyName:@"next" userInfo:@{@"bundle": bundle}];
            NSData *data = r[@"jpeg"];
            if ([r[@"token"] isKindOfClass:NSString.class] && [r[@"token"] length] &&
                [data isKindOfClass:NSData.class] && data.length && data.length <= 8 * 1024 * 1024) {
                VCEnsurePhotoSaveHooks();
                os_unfair_lock_lock(&VCPreviewLock);
                VCPendingStillToken = r[@"token"];
                VCPendingStillJPEG = data;
                NSTimeInterval request = VCLastStillRequest;
                os_unfair_lock_unlock(&VCPreviewLock);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), VCSaveQueue, ^{
                    os_unfair_lock_lock(&VCPreviewLock);
                    if (VCLastStillRequest == request) {
                        VCPendingStillToken = nil;
                        VCPendingStillJPEG = nil;
                        VCPendingStillImage = nil;
                    }
                    os_unfair_lock_unlock(&VCPreviewLock);
                });
            }
            VCTrace([NSString stringWithFormat:@"next reply=%@ bytes=%lu",r[@"error"] ?: (r ? @"OK" : @"no IPC"),(unsigned long)data.length]);
            return ([data isKindOfClass:NSData.class] && data.length > 0 && data.length <= 8 * 1024 * 1024) ? data : nil;
        }
    } @catch (NSException *e) {
        VCTrace(@"next IPC exception");
        NSLog(@"[VCAM_IOS] IPC error %@", e.reason);
        return nil;
    }
}

// Render JPEG into a CVPixelBuffer matching exact target width, height, and pixel format.
static CVPixelBufferRef VCCreateScaledPixelBuffer(NSData *jpeg, size_t width, size_t height, OSType pixelFormat) {
    if (!jpeg.length || !width || !height || width > 4096 || height > 4096) return NULL;
    UIImage *uiImg = [UIImage imageWithData:jpeg];
    if (!uiImg || !uiImg.CGImage) return NULL;

    CIImage *ciImg = [CIImage imageWithCGImage:uiImg.CGImage];
    if (!ciImg) return NULL;

    // Apply EXIF/UIImage orientation if needed before scaling.
    CGImagePropertyOrientation exifOrient = kCGImagePropertyOrientationUp;
    switch (uiImg.imageOrientation) {
        case UIImageOrientationUp: exifOrient = kCGImagePropertyOrientationUp; break;
        case UIImageOrientationUpMirrored: exifOrient = kCGImagePropertyOrientationUpMirrored; break;
        case UIImageOrientationDown: exifOrient = kCGImagePropertyOrientationDown; break;
        case UIImageOrientationDownMirrored: exifOrient = kCGImagePropertyOrientationDownMirrored; break;
        case UIImageOrientationLeftMirrored: exifOrient = kCGImagePropertyOrientationLeftMirrored; break;
        case UIImageOrientationLeft: exifOrient = kCGImagePropertyOrientationLeft; break;
        case UIImageOrientationRightMirrored: exifOrient = kCGImagePropertyOrientationRightMirrored; break;
        case UIImageOrientationRight: exifOrient = kCGImagePropertyOrientationRight; break;
    }
    if (exifOrient != kCGImagePropertyOrientationUp) {
        ciImg = [ciImg imageByApplyingOrientation:exifOrient];
    }

    CGRect extent = CGRectIntegral(ciImg.extent);
    if (extent.size.width <= 0 || extent.size.height <= 0) return NULL;

    CGFloat scaleX = (CGFloat)width / extent.size.width;
    CGFloat scaleY = (CGFloat)height / extent.size.height;
    ciImg = [ciImg imageByApplyingTransform:CGAffineTransformMakeScale(scaleX, scaleY)];
    ciImg = [ciImg imageByCroppingToRect:CGRectMake(0, 0, width, height)];

    NSDictionary *attrs = @{
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        (id)kCVPixelBufferMetalCompatibilityKey: @YES,
        (id)kCVPixelBufferCGImageCompatibilityKey: @YES,
        (id)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES
    };
    CVPixelBufferRef pixel = NULL;
    if (CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixelFormat, (__bridge CFDictionaryRef)attrs, &pixel) != kCVReturnSuccess) {
        return NULL;
    }

    [VCSharedCIContext() render:ciImg toCVPixelBuffer:pixel bounds:CGRectMake(0, 0, width, height) colorSpace:nil];
    return pixel;
}

static VCPixels *VCPixelsForImage(UIImage *image) {
    CGImageRef cg = image.CGImage;
    if (!cg) return nil;
    size_t width = CGImageGetWidth(cg);
    size_t height = CGImageGetHeight(cg);
    if (!width || !height || width > 4096 || height > 4096) return nil;

    NSData *jpeg = UIImageJPEGRepresentation(image, 0.92);
    CVPixelBufferRef pixel = VCCreateScaledPixelBuffer(jpeg, width, height, kCVPixelFormatType_32BGRA);
    if (!pixel) return nil;

    VCPixels *owner = [VCPixels new];
    owner.buffer = pixel;
    return owner;
}

// Returned sample buffer belongs to the caller; release after use.
static CMSampleBufferRef VCSample(NSData *jpeg, CMSampleBufferRef source) {
    UIImage *uiImg = [UIImage imageWithData:jpeg];
    if (!uiImg || !uiImg.CGImage) return NULL;

    size_t w = CGImageGetWidth(uiImg.CGImage);
    size_t h = CGImageGetHeight(uiImg.CGImage);
    if (source && CMSampleBufferIsValid(source)) {
        CVImageBufferRef srcImg = CMSampleBufferGetImageBuffer(source);
        if (srcImg) {
            size_t sw = CVPixelBufferGetWidth(srcImg);
            size_t sh = CVPixelBufferGetHeight(srcImg);
            if (sw > 0 && sh > 0) { w = sw; h = sh; }
        }
    }

    CVPixelBufferRef pixel = VCCreateScaledPixelBuffer(jpeg, w, h, kCVPixelFormatType_32BGRA);
    if (!pixel) return NULL;

    CMVideoFormatDescriptionRef format = NULL;
    CMSampleBufferRef result = NULL;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixel, &format) == noErr) {
        CMSampleTimingInfo timing = {kCMTimeInvalid, kCMTimeInvalid, kCMTimeInvalid};
        if (source && CMSampleBufferGetNumSamples(source) > 0) {
            CMSampleBufferGetSampleTimingInfo(source, 0, &timing);
        }
        CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixel, format, &timing, &result);
        CFRelease(format);
    }
    CVPixelBufferRelease(pixel);

    if (!result) return NULL;
    CMSetAttachment(result, VCLegacyJPEGKey, (__bridge CFDataRef)jpeg, kCMAttachmentMode_ShouldNotPropagate);
    return result;
}

static IMP VCPhotoOrigIMP(id self, SEL selector) {
    Class c = object_getClass(self);
    while (c) {
        NSDictionary *map = objc_getAssociatedObject(c, &VCPhotoHookedKey);
        NSValue *value = map[NSStringFromSelector(selector)];
        if (value) return (IMP)value.pointerValue;
        c = class_getSuperclass(c);
    }
    return NULL;
}

static NSData *VCFile(id self, SEL cmd) {
    NSData *data = objc_getAssociatedObject(self, &VCDataKey);
    if (data) {
        NSLog(@"[VCAM_IOS] substituted fileDataRepresentation bytes=%lu", (unsigned long)data.length);
        return data;
    }
    IMP imp = VCPhotoOrigIMP(self, cmd);
    return imp ? ((NSData *(*)(id, SEL))imp)(self, cmd) : nil;
}

static CGImageRef VCCGImage(id self, SEL cmd) {
    UIImage *image = objc_getAssociatedObject(self, &VCImageKey);
    if (image && image.CGImage) return image.CGImage;
    IMP imp = VCPhotoOrigIMP(self, cmd);
    return imp ? ((CGImageRef (*)(id, SEL))imp)(self, cmd) : NULL;
}

static CVPixelBufferRef VCPixel(id self, SEL cmd) {
    VCPixels *owner = objc_getAssociatedObject(self, &VCPixelKey);
    if (owner && owner.buffer) return owner.buffer;
    IMP imp = VCPhotoOrigIMP(self, cmd);
    return imp ? ((CVPixelBufferRef (*)(id, SEL))imp)(self, cmd) : NULL;
}

static NSData *VCCustomFile(id self, SEL cmd, id customizer) {
    NSData *data = objc_getAssociatedObject(self, &VCDataKey);
    if (data) return data;
    IMP imp = VCPhotoOrigIMP(self, cmd);
    return imp ? ((NSData *(*)(id, SEL, id))imp)(self, cmd, customizer) : nil;
}

static NSDictionary *VCMetadata(id self, SEL cmd) {
    IMP imp = VCPhotoOrigIMP(self, cmd);
    NSDictionary *original = imp ? ((NSDictionary *(*)(id, SEL))imp)(self, cmd) : @{};
    UIImage *image = objc_getAssociatedObject(self, &VCImageKey);
    if (!image || !image.CGImage) return original;
    return @{
        (NSString *)kCGImagePropertyOrientation: @1,
        (NSString *)kCGImagePropertyPixelWidth: @(CGImageGetWidth(image.CGImage)),
        (NSString *)kCGImagePropertyPixelHeight: @(CGImageGetHeight(image.CGImage))
    };
}

static void VCInstallPhotoHooks(Class cls) {
    if (!cls) return;
    @synchronized (VCPhotoOrigMap) {
        if (objc_getAssociatedObject(cls, &VCPhotoHookedKey)) return;
        NSMutableDictionary *map = [NSMutableDictionary dictionary];
        SEL selectors[] = {
            @selector(fileDataRepresentation),
            @selector(CGImageRepresentation),
            @selector(metadata),
            NSSelectorFromString(@"pixelBuffer"),
            NSSelectorFromString(@"previewPixelBuffer"),
            NSSelectorFromString(@"previewCGImageRepresentation"),
            NSSelectorFromString(@"fileDataRepresentationWithCustomizer:")
        };
        IMP hooks[] = {
            (IMP)VCFile,
            (IMP)VCCGImage,
            (IMP)VCMetadata,
            (IMP)VCPixel,
            (IMP)VCPixel,
            (IMP)VCCGImage,
            (IMP)VCCustomFile
        };
        for (NSUInteger i = 0; i < sizeof(selectors) / sizeof(selectors[0]); i++) {
            if (!class_getInstanceMethod(cls, selectors[i])) continue;
            IMP original = NULL;
            MSHookMessageEx(cls, selectors[i], hooks[i], &original);
            if (original && original != hooks[i]) {
                map[NSStringFromSelector(selectors[i])] = [NSValue valueWithPointer:original];
            }
        }
        objc_setAssociatedObject(cls, &VCPhotoHookedKey, map, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

@interface VCDelegate : NSObject <AVCapturePhotoCaptureDelegate>
@property(nonatomic, strong) id<AVCapturePhotoCaptureDelegate> original;
@property(nonatomic, copy) NSString *key;
@property(nonatomic, strong) NSData *jpeg;
@property(nonatomic, assign) BOOL requested;
@end

@implementation VCDelegate
- (BOOL)respondsToSelector:(SEL)sel {
    if (sel == @selector(captureOutput:didFinishProcessingPhotoSampleBuffer:previewPhotoSampleBuffer:resolvedSettings:bracketSettings:error:)) {
        return [self.original respondsToSelector:sel];
    }
    if (sel == @selector(captureOutput:didFinishProcessingPhoto:error:)) {
        return [self.original respondsToSelector:sel];
    }
    return sel == @selector(captureOutput:didFinishCaptureForResolvedSettings:error:)
        || [self.original respondsToSelector:sel]
        || [super respondsToSelector:sel];
}

- (id)forwardingTargetForSelector:(SEL)sel {
    return [self.original respondsToSelector:sel] ? self.original : [super forwardingTargetForSelector:sel];
}

- (void)captureOutput:(AVCapturePhotoOutput *)output didFinishProcessingPhoto:(AVCapturePhoto *)photo error:(NSError *)error {
    VCTrace([NSString stringWithFormat:@"photo callback raw=%d error=%ld",photo.isRawPhoto,(long)error.code]);
    if (!error && !photo.isRawPhoto) {
        @synchronized (self) {
            if (!self.requested) {
                self.requested = YES;
                self.jpeg = VCNext();
            }
            UIImage *image = self.jpeg ? [UIImage imageWithData:self.jpeg] : nil;
            if (image) {
                os_unfair_lock_lock(&VCPreviewLock);
                if (VCPendingStillJPEG == self.jpeg) VCPendingStillImage = image;
                os_unfair_lock_unlock(&VCPreviewLock);
                VCPixels *pixels = VCPixelsForImage(image);
                VCInstallPhotoHooks(object_getClass(photo));
                if (pixels) objc_setAssociatedObject(photo, &VCPixelKey, pixels, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(photo, &VCDataKey, self.jpeg, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(photo, &VCImageKey, image, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                NSLog(@"[VCAM_IOS] prepared photo bundle=%@", bundle);
            }
        }
    }
    [self.original captureOutput:output didFinishProcessingPhoto:photo error:error];
}

- (void)captureOutput:(AVCapturePhotoOutput *)output
didFinishProcessingPhotoSampleBuffer:(CMSampleBufferRef)sample
previewPhotoSampleBuffer:(CMSampleBufferRef)preview
resolvedSettings:(AVCaptureResolvedPhotoSettings *)settings
bracketSettings:(AVCaptureBracketedStillImageSettings *)bracket
error:(NSError *)error {
    VCTrace([NSString stringWithFormat:@"legacy callback sample=%d error=%ld",sample!=NULL,(long)error.code]);
    if (!error && sample) {
        @synchronized (self) {
            if (!self.requested) {
                self.requested = YES;
                self.jpeg = VCNext();
            }
        }
    }
    CMSampleBufferRef replacement = self.jpeg ? VCSample(self.jpeg, sample) : NULL;
    if (replacement) NSLog(@"[VCAM_IOS] substituted legacy photo sample %@", bundle);
    @try {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [self.original captureOutput:output
didFinishProcessingPhotoSampleBuffer:replacement ?: sample
previewPhotoSampleBuffer:replacement ?: preview
resolvedSettings:settings
bracketSettings:bracket
error:error];
#pragma clang diagnostic pop
    } @finally {
        if (replacement) CFRelease(replacement);
    }
}

- (void)captureOutput:(AVCapturePhotoOutput *)output didFinishCaptureForResolvedSettings:(AVCaptureResolvedPhotoSettings *)settings error:(NSError *)error {
    @try {
        if ([self.original respondsToSelector:_cmd]) {
            [self.original captureOutput:output didFinishCaptureForResolvedSettings:settings error:error];
        }
    } @finally {
        @synchronized (active) {
            [active removeObjectForKey:self.key];
        }
    }
}
@end

static void (*originalCapture)(AVCapturePhotoOutput *, SEL, AVCapturePhotoSettings *, id<AVCapturePhotoCaptureDelegate>);
static void VCCapture(AVCapturePhotoOutput *output, SEL cmd, AVCapturePhotoSettings *settings, id<AVCapturePhotoCaptureDelegate> delegate) {
    BOOL modern = [delegate respondsToSelector:@selector(captureOutput:didFinishProcessingPhoto:error:)];
    BOOL legacy = [delegate respondsToSelector:@selector(captureOutput:didFinishProcessingPhotoSampleBuffer:previewPhotoSampleBuffer:resolvedSettings:bracketSettings:error:)];
    BOOL enabled = (modern || legacy) && VCEnabled();
    VCTrace([NSString stringWithFormat:@"capture request modern=%d legacy=%d enabled=%d",modern,legacy,enabled]);
    if (!enabled) {
        originalCapture(output, cmd, settings, delegate);
        return;
    }
    VCNoteCamera(VCDeviceForConnection([output connectionWithMediaType:AVMediaTypeVideo]));
    VCDelegate *proxy = [VCDelegate new];
    proxy.original = delegate;
    proxy.key = [NSString stringWithFormat:@"%p:%lld", output, settings.uniqueID];
    @synchronized (active) {
        active[proxy.key] = proxy;
    }
    @try {
        originalCapture(output, cmd, settings, proxy);
    } @catch (NSException *e) {
        @synchronized (active) {
            [active removeObjectForKey:proxy.key];
        }
        @throw;
    }
}

static NSData *(*originalStillJPEG)(id, SEL, CMSampleBufferRef);
static NSData *VCStillJPEG(id self, SEL cmd, CMSampleBufferRef sample) {
    NSData *jpeg = sample ? (__bridge NSData *)CMGetAttachment(sample, VCLegacyJPEGKey, NULL) : nil;
    return jpeg ?: originalStillJPEG(self, cmd, sample);
}

static NSData *(*originalPhotoJPEG)(id, SEL, CMSampleBufferRef, CMSampleBufferRef);
static NSData *VCPhotoJPEG(id self, SEL cmd, CMSampleBufferRef sample, CMSampleBufferRef preview) {
    NSData *jpeg = sample ? (__bridge NSData *)CMGetAttachment(sample, VCLegacyJPEGKey, NULL) : nil;
    return jpeg ?: originalPhotoJPEG(self, cmd, sample, preview);
}

static void (*originalStill)(id, SEL, AVCaptureConnection *, void (^)(CMSampleBufferRef, NSError *));
static void VCStill(id self, SEL cmd, AVCaptureConnection *connection, void (^completion)(CMSampleBufferRef, NSError *)) {
    VCTrace(@"still capture request");
    if (!completion || !VCEnabled()) {
        originalStill(self, cmd, connection, completion);
        return;
    }
    VCNoteCamera(VCDeviceForConnection(connection));
    originalStill(self, cmd, connection, ^(CMSampleBufferRef sample, NSError *error) {
        VCTrace([NSString stringWithFormat:@"still callback sample=%d error=%ld",sample!=NULL,(long)error.code]);
        NSData *jpeg = (!error && sample) ? VCNext() : nil;
        CMSampleBufferRef replacement = jpeg ? VCSample(jpeg, sample) : NULL;
        if (replacement) NSLog(@"[VCAM_IOS] substituted still image sample %@", bundle);
        @try {
            completion(replacement ?: sample, error);
        } @finally {
            if (replacement) CFRelease(replacement);
        }
    });
}

// --- Video / Preview stream hooks ---

static IMP VCVideoOrigIMP(Class cls, SEL sel) {
    NSString *key = [NSString stringWithFormat:@"%@:%@", NSStringFromClass(cls), NSStringFromSelector(sel)];
    NSValue *val = VCVideoOrigMap[key];
    return val ? (IMP)val.pointerValue : NULL;
}

static void VCVideoSetOrigIMP(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) return;
    NSString *key = [NSString stringWithFormat:@"%@:%@", NSStringFromClass(cls), NSStringFromSelector(sel)];
    if (!VCVideoOrigMap[key]) VCVideoOrigMap[key] = [NSValue valueWithPointer:imp];
}

// The video callback never waits on the daemon, disk, or image rendering.
// Queue owns JPEG/token; the short lock protects only shared pixel/spec and scheduling.
static NSDictionary *VCPreviewReply(NSString *knownToken) {
    if (!center || !bundle.length) return nil;
    @try {
        NSMutableDictionary *request = [@{@"bundle": bundle} mutableCopy];
        if (knownToken.length) request[@"token"] = knownToken;
        @synchronized (center) {
            NSDictionary *reply = [center sendMessageAndReceiveReplyName:@"preview" userInfo:request];
            return [reply isKindOfClass:NSDictionary.class] ? reply : nil;
        }
    } @catch (NSException *e) {
        NSLog(@"[VCAM_IOS] preview IPC error %@", e.reason);
        return nil;
    }
}

static void VCQueuePreviewRefreshLocked(NSTimeInterval now);

static void VCRefreshPreview(uint64_t generation, size_t w, size_t h, OSType fmt) {
    @autoreleasepool {
        NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
        os_unfair_lock_lock(&VCPreviewLock);
        BOOL full = VCRequestFullPreview;
        VCRequestFullPreview = NO;
        os_unfair_lock_unlock(&VCPreviewLock);
        NSDictionary *reply = VCPreviewReply(full ? nil : VCCachedVideoToken);
        NSTimeInterval received = NSProcessInfo.processInfo.systemUptime;
        BOOL receivedJPEG = [reply[@"jpeg"] isKindOfClass:NSData.class] && [reply[@"jpeg"] length];
        if (receivedJPEG) {
            VCTrace([NSString stringWithFormat:@"preview JPEG %lu received · %lu bytes · %.0fms%@",
                (unsigned long)[reply[@"index"] unsignedIntegerValue]+1,
                (unsigned long)[reply[@"jpeg"] length],(received-started)*1000, full ? @" · full retry" : @""]);
        }
        if ([reply[@"retry"] boolValue]) {
            BOOL preparing = [reply[@"error"] isEqual:@"preparing"] || [reply[@"error"] isEqual:@"waiting-for-vcam-jpeg"];
            static NSTimeInterval lastRetryLog;
            if (received - lastRetryLog > 2.0) {
                lastRetryLog = received;
                VCTrace([NSString stringWithFormat:@"preview retry: %@",reply[@"error"] ?: @"unknown"]);
            }
            // A new selection raced with a previous decode. Preserve the old
            // frame and issue another asynchronous request, not a black flash.
            os_unfair_lock_lock(&VCPreviewLock);
            VCPreviewRefreshQueued = NO;
            if (VCPreviewNextPoll != 0) VCPreviewNextPoll = received + (preparing ? 0.20 : 0.05);
            if (VCRequestFullPreview) VCQueuePreviewRefreshLocked(received);
            os_unfair_lock_unlock(&VCPreviewLock);
            return;
        }
        BOOL available = [reply[@"available"] boolValue];
        NSString *token = reply[@"token"];
        NSData *jpeg = reply[@"jpeg"];
        if (![token isKindOfClass:NSString.class] || !token.length) available = NO;
        if (available && [reply[@"unchanged"] boolValue]) {
            // A token-only acknowledgement is valid only for the JPEG we own.
            available = VCCachedVideoJPEG.length && [VCCachedVideoToken isEqualToString:token];
        } else if (available) {
            if (![jpeg isKindOfClass:NSData.class] || !jpeg.length || jpeg.length > 8 * 1024 * 1024) {
                available = NO;
            } else {
                VCCachedVideoJPEG = jpeg;
                VCCachedVideoToken = token;
            }
        }
        BOOL disabled = VCPreviewActionForReply(reply, NO) == VCPreviewClear;
        BOOL captureOnly = [reply[@"error"] isEqual:@"capture-only"];
        if (disabled || (!available && [reply[@"unchanged"] boolValue])) {
            VCCachedVideoJPEG = nil;
            VCCachedVideoToken = nil;
        }

        // Snapshot whether the current pixel buffer already represents this exact image and format.
        os_unfair_lock_lock(&VCPreviewLock);
        BOOL wasActive = VCPreviewWasAvailable;
        BOOL matches = VCCachedVideoPixel && VCCachedVideoDescription && VCCachedVideoW == w && VCCachedVideoH == h && VCCachedVideoFmt == fmt;
        BOOL superseded = generation != VCPreviewGeneration;
        os_unfair_lock_unlock(&VCPreviewLock);

        BOOL render = !superseded && available && (!matches || ![VCRenderedVideoToken isEqualToString:VCCachedVideoToken]);
        CVPixelBufferRef replacement = render ? VCCreateScaledPixelBuffer(VCCachedVideoJPEG, w, h, fmt) : NULL;
        CMVideoFormatDescriptionRef replacementDesc = NULL;
        if (replacement && CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, replacement, &replacementDesc) != noErr) {
            if (replacementDesc) CFRelease(replacementDesc);
            replacementDesc = NULL;
            CVPixelBufferRelease(replacement);
            replacement = NULL;
        }
        if (captureOnly || (replacement && replacementDesc)) {
            VCEnsurePhotoSaveHooks();
        }
        CVPixelBufferRef old = NULL;
        CMVideoFormatDescriptionRef oldDesc = NULL;
        BOOL applied = NO;
        VCPreviewAction action = VCPreviewActionForReply(reply, replacement && replacementDesc);
        BOOL failed = !disabled && (!available || (render && !replacement));
        if (render && !replacement) {
            // Force a full JPEG reply on retry, without dropping the displayed pixels.
            VCCachedVideoJPEG = nil;
            VCCachedVideoToken = nil;
        }

        os_unfair_lock_lock(&VCPreviewLock);
        if (generation == VCPreviewGeneration) {
            if (action != VCPreviewKeep) {
                if (VCCaptureOnlyPreview != captureOnly) VCReportedLiveFrame = NO;
                VCCaptureOnlyPreview = captureOnly;
                VCPreviewWasAvailable = action == VCPreviewReplace;
                if (action == VCPreviewClear) {
                    VCRequestFullPreview = NO;
                    ++VCSaveSequence;
                    VCLastDeliveredToken = nil;
                    VCLastDeliveredFrame = 0;
                }
                old = VCCachedVideoPixel;
                oldDesc = VCCachedVideoDescription;
                VCCachedVideoPixel = replacement;
                VCCachedVideoDescription = replacementDesc;
                replacement = NULL;
                replacementDesc = NULL;
                VCCachedVideoW = VCCachedVideoPixel ? w : 0;
                VCCachedVideoH = VCCachedVideoPixel ? h : 0;
                VCCachedVideoFmt = VCCachedVideoPixel ? fmt : 0;
                VCRenderedVideoToken = VCCachedVideoPixel ? VCCachedVideoToken : nil;
                applied = VCCachedVideoPixel != NULL;
            }
        }
        VCPreviewRefreshQueued = NO;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        // Poll after completion, not after request start, so slow requests
        // never create a busy loop. A foreground event or change during the
        // request leaves the deadline at zero and is picked up immediately.
        if (VCPreviewNextPoll != 0)
            VCPreviewNextPoll = now + (VCPreviewWasAvailable ? VCPreviewActivePoll : VCPreviewIdlePoll);
        if (VCRequestFullPreview || ((generation != VCPreviewGeneration || VCPreviewNextPoll == 0) &&
            VCPreviewDesiredW && now - VCPreviewLastFrame < 1.5))
            VCQueuePreviewRefreshLocked(now);
        os_unfair_lock_unlock(&VCPreviewLock);

        // A frame that retained the old buffer is still valid until that frame releases it.
        if (old) CVPixelBufferRelease(old);
        if (oldDesc) CFRelease(oldDesc);
        if (replacement) CVPixelBufferRelease(replacement);
        if (replacementDesc) CFRelease(replacementDesc);
        if (failed && !superseded) {
            static NSTimeInterval lastFailureLog;
            if (now - lastFailureLog > 3.0) {
                lastFailureLog = now;
                if (wasActive || available) VCTrace([NSString stringWithFormat:@"preview retry: %@",reply[@"error"] ?: (render ? @"render" : @"IPC/JPEG")]);
                NSLog(@"[VCAM_IOS] preview retry %@ reason=%@ size=%zux%zu", bundle,
                      reply[@"error"] ?: (render ? @"render" : @"IPC or invalid JPEG"), w, h);
            }
        }
        if (!applied && receivedJPEG && superseded)
            VCTrace(@"preview superseded · refreshing");
        if (applied) VCTrace([NSString stringWithFormat:@"preview ready %@ · %zux%zu",reply[@"index"] ? @([reply[@"index"] unsignedIntegerValue]+1) : @"cached",w,h]);
        if (wasActive && disabled && !superseded) VCTrace(@"preview disabled");
        if (applied) NSLog(@"[VCAM_IOS] preview refreshed %@ %zux%zu ipc=%.1fms render=%.1fms total=%.1fms",
            bundle, w, h, (received-started)*1000, (now-received)*1000, (now-started)*1000);
    }
}

// Call only while holding VCPreviewLock. Never perform work synchronously here.
static void VCQueuePreviewRefreshLocked(NSTimeInterval now) {
    if (VCPreviewRefreshQueued || !VCPreviewDesiredW || !VCPreviewDesiredH) return;
    VCPreviewRefreshQueued = YES;
    VCPreviewNextPoll = now + (VCPreviewWasAvailable ? VCPreviewActivePoll : VCPreviewIdlePoll);
    uint64_t generation = VCPreviewGeneration;
    size_t w = VCPreviewDesiredW, h = VCPreviewDesiredH;
    OSType fmt = VCPreviewDesiredFmt;
    dispatch_async(VCVideoCacheQueue, ^{ VCRefreshPreview(generation, w, h, fmt); });
}

static void VCMarkPreviewDirty(BOOL foreground) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    os_unfair_lock_lock(&VCPreviewLock);
    // A foreground event alone doesn't invalidate a valid image already
    // being rendered. An actual change notification still invalidates it.
    if (!foreground) VCPreviewGeneration++;
    VCPreviewNextPoll = 0;
    // Do not fetch images in every injected app. Only refresh where a camera
    // has already requested preview frames. Foreground can prewarm a prior stream.
    if (VCPreviewDesiredW && (foreground || now - VCPreviewLastFrame < 1.5))
        VCQueuePreviewRefreshLocked(now);
    os_unfair_lock_unlock(&VCPreviewLock);
}

// Compare the image we saved with both stages of the video pipeline. The
// watchdog only reads "preview"; it must never replay "frameSaved" or "next".
static void VCWatchSavedFrame(NSString *savedToken) {
    os_unfair_lock_lock(&VCPreviewLock);
    uint64_t sequence = ++VCSaveSequence;
    os_unfair_lock_unlock(&VCPreviewLock);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        os_unfair_lock_lock(&VCPreviewLock);
        if (sequence != VCSaveSequence || !VCPreviewWasAvailable) {
            os_unfair_lock_unlock(&VCPreviewLock);
            return;
        }
        NSString *rendered = VCRenderedVideoToken;
        NSString *delivered = VCLastDeliveredToken;
        NSTimeInterval frameAge = now - VCPreviewLastFrame;
        NSTimeInterval deliveryAge = now - VCLastDeliveredFrame;
        BOOL pending = VCPreviewRefreshQueued;
        BOOL stillOld = [savedToken isEqualToString:rendered];
        if (stillOld) {
            VCRequestFullPreview = YES;
            VCQueuePreviewRefreshLocked(now);
        }
        os_unfair_lock_unlock(&VCPreviewLock);
        NSString *stage = stillOld ? @"same image · request full preview" :
            [rendered isEqualToString:delivered] ? @"new frame delivered" : @"new frame ready · waiting for delegate";
        VCTrace([NSString stringWithFormat:@"check +1s: %@ · inputAge=%.2fs deliveryAge=%.2fs pending=%d",
            stage, frameAge, deliveryAge, pending]);
    });
}

static CVPixelBufferRef VCCopyCachedPreviewBuffer(size_t w, size_t h, OSType fmt, CMVideoFormatDescriptionRef *description, NSString **frameToken, BOOL *activePreview, BOOL *reportLive) {
    *description = NULL;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    CVPixelBufferRef outBuf = NULL;

    os_unfair_lock_lock(&VCPreviewLock);
    *activePreview = VCPreviewWasAvailable;
    *reportLive = VCCaptureOnlyPreview && (!VCReportedLiveFrame || now - VCPreviewLastFrame > 1.5);
    if (*reportLive) VCReportedLiveFrame = YES;
    if (!w || !h || w > 4096 || h > 4096) {
        // Keep polling the previous valid spec so disabling VCAM still works.
        VCPreviewLastFrame = now;
        if (now >= VCPreviewNextPoll) VCQueuePreviewRefreshLocked(now);
        os_unfair_lock_unlock(&VCPreviewLock);
        return NULL;
    }
    if (VCPreviewDesiredW != w || VCPreviewDesiredH != h || VCPreviewDesiredFmt != fmt) {
        VCPreviewDesiredW = w;
        VCPreviewDesiredH = h;
        VCPreviewDesiredFmt = fmt;
        VCPreviewGeneration++;
        VCPreviewNextPoll = 0;
    } else if (now - VCPreviewLastFrame > 1.5) {
        // Camera resumed after being idle/suspended; ask again before the usual poll.
        VCPreviewNextPoll = 0;
    }
    VCPreviewLastFrame = now;
    if (now >= VCPreviewNextPoll) VCQueuePreviewRefreshLocked(now);
    if (VCCachedVideoPixel && VCCachedVideoDescription && VCCachedVideoW == w && VCCachedVideoH == h && VCCachedVideoFmt == fmt) {
        outBuf = (CVPixelBufferRef)CFRetain(VCCachedVideoPixel);
        *description = (CMVideoFormatDescriptionRef)CFRetain(VCCachedVideoDescription);
        *frameToken = VCRenderedVideoToken;
    }
    os_unfair_lock_unlock(&VCPreviewLock);
    return outBuf;
}

static void VCDidOutputSampleBuffer(id self, SEL _cmd, AVCaptureOutput *output, CMSampleBufferRef sampleBuffer, AVCaptureConnection *connection) {
    IMP orig = VCVideoOrigIMP([self class], _cmd);
    VCNoteCameraFromFrame(connection);
    if (!orig || !sampleBuffer || !CMSampleBufferIsValid(sampleBuffer)) {
        if (orig) ((void (*)(id, SEL, AVCaptureOutput *, CMSampleBufferRef, AVCaptureConnection *))orig)(self, _cmd, output, sampleBuffer, connection);
        return;
    }

    CVImageBufferRef imgBuf = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!imgBuf) {
        ((void (*)(id, SEL, AVCaptureOutput *, CMSampleBufferRef, AVCaptureConnection *))orig)(self, _cmd, output, sampleBuffer, connection);
        return;
    }

    size_t w = CVPixelBufferGetWidth(imgBuf);
    size_t h = CVPixelBufferGetHeight(imgBuf);
    OSType fmt = CVPixelBufferGetPixelFormatType(imgBuf);

    CMVideoFormatDescriptionRef videoDesc = NULL;
    NSString *frameToken = nil;
    BOOL activePreview = NO;
    BOOL reportLive = NO;
    CVPixelBufferRef repBuf = VCCopyCachedPreviewBuffer(w, h, fmt, &videoDesc, &frameToken, &activePreview, &reportLive);
    if (!repBuf) {
        // During format changes, skip incompatible frames until the new render
        // is ready. Never substitute the live camera for a previously active preview.
        if (activePreview) return;
        if (reportLive) VCTrace(@"capture-only · live video → delegate · waiting for shutter");
        ((void (*)(id, SEL, AVCaptureOutput *, CMSampleBufferRef, AVCaptureConnection *))orig)(self, _cmd, output, sampleBuffer, connection);
        return;
    }

    CMSampleBufferRef repSample = NULL;
    if (videoDesc) {
        CMSampleTimingInfo timing = {kCMTimeInvalid, kCMTimeInvalid, kCMTimeInvalid};
        if (CMSampleBufferGetNumSamples(sampleBuffer) > 0) {
            CMSampleBufferGetSampleTimingInfo(sampleBuffer, 0, &timing);
        }
        CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, repBuf, videoDesc, &timing, &repSample);
        CFRelease(videoDesc);
    }

    @try {
        if (repSample) {
            if (frameToken.length)
                CMSetAttachment(repSample, VC_FRAME_TOKEN_KEY, (__bridge CFStringRef)frameToken, kCMAttachmentMode_ShouldNotPropagate);
            NSTimeInterval delivered = NSProcessInfo.processInfo.systemUptime;
            os_unfair_lock_lock(&VCPreviewLock);
            BOOL firstFrame = VCLastDeliveredToken != frameToken || delivered - VCLastDeliveredFrame > 1.5;
            VCLastDeliveredToken = frameToken;
            VCLastDeliveredFrame = delivered;
            os_unfair_lock_unlock(&VCPreviewLock);
            if (firstFrame) VCTrace(@"preview → video delegate");
            ((void (*)(id, SEL, AVCaptureOutput *, CMSampleBufferRef, AVCaptureConnection *))orig)(self, _cmd, output, repSample, connection);
        }
    } @finally {
        if (repSample) CFRelease(repSample);
        CFRelease(repBuf);
    }
}

static void VCInstallVideoDelegateHook(id<AVCaptureVideoDataOutputSampleBufferDelegate> delegate) {
    if (!delegate) return;
    Class cls = [delegate class];
    SEL cbSel = @selector(captureOutput:didOutputSampleBuffer:fromConnection:);
    if (![delegate respondsToSelector:cbSel]) return;

    @synchronized (VCVideoOrigMap) {
        if (objc_getAssociatedObject(cls, &VCVideoHookedKey)) return;
        IMP origIMP = NULL;
        MSHookMessageEx(cls, cbSel, (IMP)VCDidOutputSampleBuffer, &origIMP);
        if (origIMP && origIMP != (IMP)VCDidOutputSampleBuffer) {
            VCVideoSetOrigIMP(cls, cbSel, origIMP);
        }
        objc_setAssociatedObject(cls, &VCVideoHookedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void (*origSetSampleBufferDelegate)(AVCaptureVideoDataOutput *, SEL, id<AVCaptureVideoDataOutputSampleBufferDelegate>, dispatch_queue_t);
static void VCSetSampleBufferDelegate(AVCaptureVideoDataOutput *self, SEL _cmd, id<AVCaptureVideoDataOutputSampleBufferDelegate> delegate, dispatch_queue_t queue) {
    VCInstallVideoDelegateHook(delegate);
    origSetSampleBufferDelegate(self, _cmd, delegate, queue);
}

// Video snapshot clients may stamp a frame and save it via PhotoKit without
// invoking AVCapturePhotoOutput. Pin the preview at transaction submission,
// not at completion, when the user may have picked another image.
static NSString *VCPhotoSaveCandidate(NSData **stillJPEG, BOOL *observeOnly) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    os_unfair_lock_lock(&VCPreviewLock);
    double age = now - VCLastDeliveredFrame;
    BOOL recentStill = VCLastStillRequest && now - VCLastStillRequest <= 5.0;
    BOOL activePreview = VCPreviewWasAvailable;
    NSString *token = activePreview && age < 1.5 && !recentStill ? VCLastDeliveredToken : nil;
    if (!activePreview && VCPendingStillToken && now - VCLastStillRequest < 60.0) {
        token = VCPendingStillToken;
        *stillJPEG = VCPendingStillJPEG;
    }
    *observeOnly = VCCaptureOnlyPreview && !token;
    os_unfair_lock_unlock(&VCPreviewLock);
    VCTrace([NSString stringWithFormat:@"PhotoKit begin: %@ · frameAge=%.3fs",
        token ? @"candidate" : !activePreview ? @"no preview" : recentStill ? @"still <5s" : age>=1.5 ? @"frame >=1.5s" : @"no token",age]);
    return token;
}

// PhotoKit runs the change block on its own queue. Mark only photo creation
// in that block; album changes, deletions and video writes are not captures.
static __thread BOOL *VCPhotoCreated;
static __thread void *VCExpectedJPEG;
static BOOL VCMatchesPhoto(id source) {
    if (!VCExpectedJPEG) return YES;
    NSData *expected = (__bridge NSData *)VCExpectedJPEG;
    if ([source isKindOfClass:UIImage.class]) {
        os_unfair_lock_lock(&VCPreviewLock);
        UIImage *image = VCPendingStillJPEG == expected ? VCPendingStillImage : nil;
        os_unfair_lock_unlock(&VCPreviewLock);
        return image && image.CGImage && image.CGImage == [(UIImage *)source CGImage];
    }
    if ([source isKindOfClass:NSURL.class] && [source isFileURL]) {
        NSNumber *size = nil;
        if (![source getResourceValue:&size forKey:NSURLFileSizeKey error:nil] ||
            size.unsignedLongLongValue != expected.length) return NO;
        source = [NSData dataWithContentsOfURL:source options:NSDataReadingMappedIfSafe error:nil];
    }
    return [source isKindOfClass:NSData.class] && [expected isEqualToData:source];
}
static BOOL VCTrackChanges(dispatch_block_t changes, NSData *expected) {
    BOOL created = NO;
    BOOL *previous = VCPhotoCreated;
    void *previousJPEG = VCExpectedJPEG;
    VCExpectedJPEG = (__bridge void *)expected;
    VCPhotoCreated = &created;
    @try { changes(); }
    @finally { VCPhotoCreated = previous; VCExpectedJPEG = previousJPEG; }
    return created;
}

static void VCConfirmPhoto(NSString *token, NSData *expected) {
    if (expected) {
        os_unfair_lock_lock(&VCPreviewLock);
        if (VCPendingStillJPEG == expected) {
            VCPendingStillJPEG = nil;
            VCPendingStillToken = nil;
            VCPendingStillImage = nil;
        }
        os_unfair_lock_unlock(&VCPreviewLock);
    }
    VCFrameSaved(token);
}

typedef void (^VCPhotosCompletion)(BOOL, NSError *);
static void (*VCOrigChanges)(id, SEL, dispatch_block_t, VCPhotosCompletion);
static void VCChanges(id library, SEL cmd, dispatch_block_t changes, VCPhotosCompletion completion) {
    NSData *expected = nil;
    BOOL observeOnly = NO;
    NSString *token = changes ? VCPhotoSaveCandidate(&expected, &observeOnly) : nil;
    if (!token && !observeOnly) { VCOrigChanges(library, cmd, changes, completion); return; }
    __block BOOL created = NO;
    VCOrigChanges(library, cmd, ^{ created = VCTrackChanges(changes, expected); }, ^(BOOL success, NSError *error) {
        VCTrace([NSString stringWithFormat:@"PhotoKit async success=%d photo=%d error=%ld",success,created,(long)error.code]);
        if (success && created && token) VCConfirmPhoto(token, expected);
        if (success && created && observeOnly) VCTrace(@"capture-only · PhotoKit saved without still token · check shutter snapshot / frameSaved");
        if (completion) completion(success, error);
    });
}

static BOOL (*VCOrigChangesWait)(id, SEL, dispatch_block_t, NSError **);
static BOOL VCChangesWait(id library, SEL cmd, dispatch_block_t changes, NSError **error) {
    NSData *expected = nil;
    BOOL observeOnly = NO;
    NSString *token = changes ? VCPhotoSaveCandidate(&expected, &observeOnly) : nil;
    if (!token && !observeOnly) return VCOrigChangesWait(library, cmd, changes, error);
    __block BOOL created = NO;
    BOOL success = VCOrigChangesWait(library, cmd, ^{ created = VCTrackChanges(changes, expected); }, error);
    VCTrace([NSString stringWithFormat:@"PhotoKit sync success=%d photo=%d",success,created]);
    if (success && created && token) VCConfirmPhoto(token, expected);
    if (success && created && observeOnly) VCTrace(@"capture-only · PhotoKit saved without still token · check shutter snapshot / frameSaved");
    return success;
}

static id (*VCOrigImageRequest)(id, SEL, UIImage *);
static id VCImageRequest(id cls, SEL cmd, UIImage *image) {
    id request = VCOrigImageRequest(cls, cmd, image);
    if (request && VCPhotoCreated && VCMatchesPhoto(image)) *VCPhotoCreated = YES;
    return request;
}
static id (*VCOrigURLRequest)(id, SEL, NSURL *);
static id VCURLRequest(id cls, SEL cmd, NSURL *url) {
    id request = VCOrigURLRequest(cls, cmd, url);
    if (request && VCPhotoCreated && VCMatchesPhoto(url)) *VCPhotoCreated = YES;
    return request;
}
typedef void (*VCResourceIMP)(id, SEL, PHAssetResourceType, id, PHAssetResourceCreationOptions *);
static VCResourceIMP VCOrigDataResource, VCOrigFileResource;
static void VCAddResource(id request, SEL cmd, PHAssetResourceType type, id source, PHAssetResourceCreationOptions *options) {
    VCResourceIMP original = cmd == @selector(addResourceWithType:data:options:) ? VCOrigDataResource : VCOrigFileResource;
    original(request, cmd, type, source, options);
    if (type == PHAssetResourceTypePhoto && VCPhotoCreated && VCMatchesPhoto(source)) *VCPhotoCreated = YES;
}

static void VCInstallPhotoSaveHooks(void) {
    Class asset = object_getClass(PHAssetChangeRequest.class);
    MSHookMessageEx(asset, @selector(creationRequestForAssetFromImage:), (IMP)VCImageRequest, (IMP *)&VCOrigImageRequest);
    MSHookMessageEx(asset, @selector(creationRequestForAssetFromImageAtFileURL:), (IMP)VCURLRequest, (IMP *)&VCOrigURLRequest);
    MSHookMessageEx(PHAssetCreationRequest.class, @selector(addResourceWithType:data:options:), (IMP)VCAddResource, (IMP *)&VCOrigDataResource);
    MSHookMessageEx(PHAssetCreationRequest.class, @selector(addResourceWithType:fileURL:options:), (IMP)VCAddResource, (IMP *)&VCOrigFileResource);
    MSHookMessageEx(PHPhotoLibrary.class, @selector(performChanges:completionHandler:), (IMP)VCChanges, (IMP *)&VCOrigChanges);
    MSHookMessageEx(PHPhotoLibrary.class, @selector(performChangesAndWait:error:), (IMP)VCChangesWait, (IMP *)&VCOrigChangesWait);
}

__attribute__((constructor)) static void VCInitialize(void) {
    @autoreleasepool {
        bundle = NSBundle.mainBundle.bundleIdentifier;
        if (!bundle.length || [bundle hasPrefix:@"com.apple."] || [bundle isEqualToString:@"com.example.vcamios.app"]) return;

        active = [NSMutableDictionary dictionary];
        VCSaveQueue = dispatch_queue_create("com.example.vcamios.saved", DISPATCH_QUEUE_SERIAL);
        VCPhotoOrigMap = [NSMutableDictionary dictionary];
        VCVideoOrigMap = [NSMutableDictionary dictionary];
        VCVideoCacheQueue = dispatch_queue_create("com.example.vcamios.videocache",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));

        center = VCCreateMessagingCenter(@"com.example.vcamios.ipc");
        if (!center) {
            NSLog(@"[VCAM_IOS] messaging unavailable; capture hook not installed");
            return;
        }
        rocketbootstrap_distributedmessagingcenter_apply(center);

        [NSNotificationCenter.defaultCenter addObserverForName:VC_SHUTTER_REQUEST object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (![note.object isKindOfClass:NSMutableDictionary.class]) return;
            NSMutableDictionary *response = note.object;
            @try {
                // The bridge posts from a background thread. Serialize behind
                // any previous save so a quick second tap reads the new cursor.
                __block NSDictionary *reply;
                dispatch_sync(VCSaveQueue, ^{
                    @try {
                        @synchronized (center) {
                            reply = [center sendMessageAndReceiveReplyName:@"snapshot" userInfo:@{@"bundle":bundle}];
                        }
                    } @catch (NSException *e) { reply = @{@"error":@"snapshot-ipc"}; }
                });
                if ([reply[@"jpeg"] isKindOfClass:NSData.class] && [reply[@"jpeg"] length] &&
                    [reply[@"jpeg"] length] <= 8 * 1024 * 1024 && [reply[@"token"] isKindOfClass:NSString.class] && [reply[@"token"] length]) {
                    response[@"jpeg"] = reply[@"jpeg"];
                    response[@"token"] = reply[@"token"];
                } else response[@"error"] = reply[@"error"] ?: @"snapshot-unavailable";
            } @catch (NSException *e) { response[@"error"] = @"snapshot-ipc"; }
            VCTrace([NSString stringWithFormat:@"shutter snapshot: %@",response[@"error"] ?: @"ready"]);
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:VC_FRAME_SAVED object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (![note.object isKindOfClass:NSString.class]) return;
            NSString *token = [note.object copy];
            if (!token.length || token.length > 512) return;
            VCTrace(@"frameSaved event → daemon");
            VCWatchSavedFrame(token);
            dispatch_async(VCSaveQueue, ^{
                @try {
                    NSDictionary *info = @{@"bundle": bundle, @"token": token};
                    BOOL sent;
                    @synchronized (center) {
                        // The store posts a Darwin notification after commit. No
                        // reply is needed to start loading the next preview.
                        if ([center respondsToSelector:@selector(sendMessageName:userInfo:)]) {
                            sent = [center sendMessageName:@"frameSaved" userInfo:info];
                        } else {
                            sent = [center sendMessageAndReceiveReplyName:@"frameSaved" userInfo:info] != nil;
                        }
                    }
                    VCTrace(sent ? @"frameSaved sent · check STORE" : @"frameSaved send failed");
                    // Also poll if notifications are unavailable or frames pause
                    // while the app reviews the saved image. Never consume twice.
                    VCMarkPreviewDirty(YES);
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), VCSaveQueue, ^{
                        VCMarkPreviewDirty(YES);
                    });
                } @catch (NSException *e) {
                    VCTrace(@"frameSaved IPC exception");
                    NSLog(@"[VCAM_IOS] frameSaved IPC error %@", e.reason);
                }
            });
        }];

        uint32_t notifyStatus = notify_register_dispatch(VC_PREVIEW_CHANGED_NOTIFICATION,
            &VCPreviewNotifyToken, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(int token) {
                VCMarkPreviewDirty(NO);
            });
        if (notifyStatus != NOTIFY_STATUS_OK)
            NSLog(@"[VCAM_IOS] preview notification unavailable status=%u; polling remains active", notifyStatus);
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:nil usingBlock:^(NSNotification *note) {
                VCMarkPreviewDirty(YES);
                os_unfair_lock_lock(&VCPreviewLock);
                BOOL hasPreview = VCPreviewWasAvailable;
                VCReportedLiveFrame = NO;
                os_unfair_lock_unlock(&VCPreviewLock);
                VCTrace(hasPreview ? @"target active · preview cached" : @"target active · no cached preview");
            }];

        MSHookMessageEx(AVCapturePhotoOutput.class,
                        @selector(capturePhotoWithSettings:delegate:),
                        (IMP)VCCapture,
                        (IMP *)&originalCapture);

        MSHookMessageEx(AVCaptureVideoDataOutput.class,
                        @selector(setSampleBufferDelegate:queue:),
                        (IMP)VCSetSampleBufferDelegate,
                        (IMP *)&origSetSampleBufferDelegate);

        Class still = NSClassFromString(@"AVCaptureStillImageOutput");
        if (still) {
            MSHookMessageEx(still,
                            @selector(captureStillImageAsynchronouslyFromConnection:completionHandler:),
                            (IMP)VCStill,
                            (IMP *)&originalStill);
            MSHookMessageEx(object_getClass(still),
                            @selector(jpegStillImageNSDataRepresentation:),
                            (IMP)VCStillJPEG,
                            (IMP *)&originalStillJPEG);
        }

        SEL jpegSelector = @selector(JPEGPhotoDataRepresentationForJPEGSampleBuffer:previewPhotoSampleBuffer:);
        if (class_getClassMethod(AVCapturePhotoOutput.class, jpegSelector)) {
            MSHookMessageEx(AVCapturePhotoOutput.class,
                            jpegSelector,
                            (IMP)VCPhotoJPEG,
                            (IMP *)&originalPhotoJPEG);
        }

        VCCameraNoticeInstall();
        VCTrace(@"0.2.19 · hooks installed");
        NSLog(@"[VCAM_IOS] v0.2.19 photo + live preview hooks installed %@", bundle);
    }
}
