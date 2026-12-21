#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <objc/runtime.h>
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

static CVPixelBufferRef VCCachedVideoPixel = NULL;
static size_t VCCachedVideoW = 0;
static size_t VCCachedVideoH = 0;
static OSType VCCachedVideoFmt = 0;
static NSData *VCCachedVideoJPEG = nil;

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
    @try {
        @synchronized (center) {
            NSDictionary *r = [center sendMessageAndReceiveReplyName:@"next" userInfo:@{@"bundle": bundle}];
            NSData *data = r[@"jpeg"];
            return ([data isKindOfClass:NSData.class] && data.length > 0 && data.length <= 8 * 1024 * 1024) ? data : nil;
        }
    } @catch (NSException *e) {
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
    if (!error && !photo.isRawPhoto) {
        @synchronized (self) {
            if (!self.requested) {
                self.requested = YES;
                self.jpeg = VCNext();
            }
            UIImage *image = self.jpeg ? [UIImage imageWithData:self.jpeg] : nil;
            if (image) {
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
    if ((!modern && !legacy) || !VCEnabled()) {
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
    if (!completion || !VCEnabled()) {
        originalStill(self, cmd, connection, completion);
        return;
    }
    VCNoteCamera(VCDeviceForConnection(connection));
    originalStill(self, cmd, connection, ^(CMSampleBufferRef sample, NSError *error) {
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

// Uses current cached/next image without advancing cursor on every preview frame.
static CVPixelBufferRef VCCopyCachedPreviewBuffer(size_t w, size_t h, OSType fmt) {
    __block CVPixelBufferRef outBuf = NULL;
    dispatch_sync(VCVideoCacheQueue, ^{
        if (!VCEnabled()) return;
        NSData *candidate = VCCachedVideoJPEG ?: VCNext();
        if (!candidate.length) return;

        BOOL specMatch = (VCCachedVideoPixel != NULL && VCCachedVideoW == w && VCCachedVideoH == h && VCCachedVideoFmt == fmt);
        BOOL dataMatch = (VCCachedVideoJPEG != nil && [VCCachedVideoJPEG isEqualToData:candidate]);

        if (!specMatch || !dataMatch) {
            if (VCCachedVideoPixel) {
                CFRelease(VCCachedVideoPixel);
                VCCachedVideoPixel = NULL;
            }
            VCCachedVideoPixel = VCCreateScaledPixelBuffer(candidate, w, h, fmt);
            if (VCCachedVideoPixel) {
                VCCachedVideoW = w;
                VCCachedVideoH = h;
                VCCachedVideoFmt = fmt;
                VCCachedVideoJPEG = candidate;
            }
        }

        if (VCCachedVideoPixel) {
            outBuf = (CVPixelBufferRef)CFRetain(VCCachedVideoPixel);
        }
    });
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

    CVPixelBufferRef repBuf = VCCopyCachedPreviewBuffer(w, h, fmt);
    if (!repBuf) {
        ((void (*)(id, SEL, AVCaptureOutput *, CMSampleBufferRef, AVCaptureConnection *))orig)(self, _cmd, output, sampleBuffer, connection);
        return;
    }

    CMVideoFormatDescriptionRef videoDesc = NULL;
    CMSampleBufferRef repSample = NULL;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, repBuf, &videoDesc) == noErr) {
        CMSampleTimingInfo timing = {kCMTimeInvalid, kCMTimeInvalid, kCMTimeInvalid};
        if (CMSampleBufferGetNumSamples(sampleBuffer) > 0) {
            CMSampleBufferGetSampleTimingInfo(sampleBuffer, 0, &timing);
        }
        CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, repBuf, videoDesc, &timing, &repSample);
        CFRelease(videoDesc);
    }

    @try {
        if (repSample) {
            ((void (*)(id, SEL, AVCaptureOutput *, CMSampleBufferRef, AVCaptureConnection *))orig)(self, _cmd, output, repSample, connection);
        } else {
            ((void (*)(id, SEL, AVCaptureOutput *, CMSampleBufferRef, AVCaptureConnection *))orig)(self, _cmd, output, sampleBuffer, connection);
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

__attribute__((constructor)) static void VCInitialize(void) {
    @autoreleasepool {
        bundle = NSBundle.mainBundle.bundleIdentifier;
        if (!bundle.length || [bundle hasPrefix:@"com.apple."] || [bundle isEqualToString:@"com.example.vcamios.app"]) return;

        active = [NSMutableDictionary dictionary];
        VCPhotoOrigMap = [NSMutableDictionary dictionary];
        VCVideoOrigMap = [NSMutableDictionary dictionary];
        VCVideoCacheQueue = dispatch_queue_create("com.example.vcamios.videocache", DISPATCH_QUEUE_SERIAL);

        center = VCCreateMessagingCenter(@"com.example.vcamios.ipc");
        if (!center) {
            NSLog(@"[VCAM_IOS] messaging unavailable; capture hook not installed");
            return;
        }
        rocketbootstrap_distributedmessagingcenter_apply(center);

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
        NSLog(@"[VCAM_IOS] v0.3.0 photo + video capture hooks installed %@", bundle);
    }
}