#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <objc/runtime.h>
#import <substrate.h>
#import "../shared/VCMessaging.h"
static char VCDataKey, VCImageKey, VCOriginalKey;
static NSMutableDictionary *active;
static NSString *bundle;
static CPDistributedMessagingCenter *center;
static NSData *VCNext(void) {
    @try {
        @synchronized (center) {
            NSDictionary *r = [center sendMessageAndReceiveReplyName:@"next" userInfo:@{@"bundle":bundle}];
            NSData *data = r[@"jpeg"];
            return [data isKindOfClass:NSData.class] && data.length <= 8*1024*1024 ? data : nil;
        }
    } @catch (NSException *e) { NSLog(@"[VCAM_IOS] IPC error %@",e.reason); return nil; }
}
// Own CoreVideo memory for the entire lifetime of the tagged AVCapturePhoto.
@interface VCPixels : NSObject
@property(nonatomic,assign) CVPixelBufferRef buffer;
@end
@implementation VCPixels
- (void)dealloc { if (_buffer) CVPixelBufferRelease(_buffer); }
@end
static char VCPixelKey;
static CFStringRef const VCLegacyJPEGKey = CFSTR("com.example.vcamios.legacyJPEG");
static VCPixels *VCPixelsForImage(UIImage *image) {
    CGImageRef cg=image.CGImage;
    if (!cg) return nil;
    size_t width=CGImageGetWidth(cg), height=CGImageGetHeight(cg);
    if (!width || !height || width>4096 || height>4096) return nil;
    CVPixelBufferRef pixel=NULL;
    NSDictionary *attrs=@{(id)kCVPixelBufferCGImageCompatibilityKey:@YES,
                         (id)kCVPixelBufferCGBitmapContextCompatibilityKey:@YES,
                         (id)kCVPixelBufferIOSurfacePropertiesKey:@{}};
    if (CVPixelBufferCreate(kCFAllocatorDefault,width,height,kCVPixelFormatType_32BGRA,
                           (__bridge CFDictionaryRef)attrs,&pixel)!=kCVReturnSuccess) return nil;
    if (CVPixelBufferLockBaseAddress(pixel,0)!=kCVReturnSuccess) { CVPixelBufferRelease(pixel); return nil; }
    CGColorSpaceRef color=CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx=CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pixel),width,height,8,
        CVPixelBufferGetBytesPerRow(pixel),color,kCGBitmapByteOrder32Little|kCGImageAlphaPremultipliedFirst);
    CGColorSpaceRelease(color);
    if (ctx) { CGContextDrawImage(ctx,CGRectMake(0,0,width,height),cg); CGContextRelease(ctx); }
    CVPixelBufferUnlockBaseAddress(pixel,0);
    if (!ctx) { CVPixelBufferRelease(pixel); return nil; }
    VCPixels *owner=[VCPixels new]; owner.buffer=pixel; return owner;
}
static BOOL VCEnabled(void) {
    @try { @synchronized(center) {
        NSDictionary *r=[center sendMessageAndReceiveReplyName:@"status" userInfo:@{@"bundle":bundle}];
        return [r[@"selected"] boolValue] && [r[@"enabled"] boolValue] && [r[@"count"] unsignedIntegerValue]>0;
    }} @catch(NSException *e) { NSLog(@"[VCAM_IOS] status error %@",e.reason); return NO; }
}
// Returned buffer belongs to the caller. Preserve source timing when available.
static CMSampleBufferRef VCSample(NSData *jpeg,CMSampleBufferRef source) {
    VCPixels *owner=VCPixelsForImage([UIImage imageWithData:jpeg]);
    if (!owner) return NULL;
    CMVideoFormatDescriptionRef format=NULL; CMSampleBufferRef result=NULL;
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault,owner.buffer,&format)!=noErr) return NULL;
    CMSampleTimingInfo timing={kCMTimeInvalid,kCMTimeInvalid,kCMTimeInvalid};
    if (source && CMSampleBufferGetNumSamples(source)>0) CMSampleBufferGetSampleTimingInfo(source,0,&timing);
    OSStatus err=CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault,owner.buffer,format,&timing,&result);
    CFRelease(format);
    if(err!=noErr) return NULL;
    CMSetAttachment(result,VCLegacyJPEGKey,(__bridge CFDataRef)jpeg,kCMAttachmentMode_ShouldNotPropagate);
    return result;
}
static IMP VCOriginal(id self, SEL selector) {
    Class c = object_getClass(self);
    while (c) {
        NSDictionary *map = objc_getAssociatedObject(c,&VCOriginalKey);
        NSValue *value = map[NSStringFromSelector(selector)];
        if (value) return (IMP)value.pointerValue;
        c = class_getSuperclass(c);
    }
    return NULL;
}
static NSData *VCFile(id self, SEL cmd) {
    NSData *data = objc_getAssociatedObject(self,&VCDataKey);
    if (data) { NSLog(@"[VCAM_IOS] substituted fileDataRepresentation bytes=%lu",(unsigned long)data.length); return data; }
    IMP imp = VCOriginal(self,cmd); return imp ? ((NSData *(*)(id,SEL))imp)(self,cmd) : nil;
}
static CGImageRef VCCGImage(id self, SEL cmd) {
    UIImage *image = objc_getAssociatedObject(self,&VCImageKey);
    if (image) return image.CGImage;
    IMP imp = VCOriginal(self,cmd); return imp ? ((CGImageRef (*)(id,SEL))imp)(self,cmd) : NULL;
}
static CVPixelBufferRef VCPixel(id self,SEL cmd) {
    VCPixels *owner=objc_getAssociatedObject(self,&VCPixelKey);
    if (owner) return owner.buffer;
    IMP imp=VCOriginal(self,cmd); return imp ? ((CVPixelBufferRef (*)(id,SEL))imp)(self,cmd) : NULL;
}
static NSData *VCCustomFile(id self,SEL cmd,id customizer) {
    NSData *data=objc_getAssociatedObject(self,&VCDataKey);
    if(data) return data;
    IMP imp=VCOriginal(self,cmd); return imp ? ((NSData *(*)(id,SEL,id))imp)(self,cmd,customizer) : nil;
}
static NSDictionary *VCMetadata(id self,SEL cmd) {
    IMP imp = VCOriginal(self,cmd);
    NSDictionary *original = imp ? ((NSDictionary *(*)(id,SEL))imp)(self,cmd) : @{};
    UIImage *image = objc_getAssociatedObject(self,&VCImageKey);
    if (!image) return original;
    // The replacement file is a normalized JPEG, not the camera file. Keep metadata consistent.
    return @{(NSString *)kCGImagePropertyOrientation:@1,
             (NSString *)kCGImagePropertyPixelWidth:@(CGImageGetWidth(image.CGImage)),
             (NSString *)kCGImagePropertyPixelHeight:@(CGImageGetHeight(image.CGImage))};
}
static void VCInstallPhotoHooks(Class cls) {
    @synchronized (AVCapturePhoto.class) {
        if (objc_getAssociatedObject(cls,&VCOriginalKey)) return;
        NSMutableDictionary *map = [NSMutableDictionary dictionary];
        // Retain original IMPs before hooking; class-specific hooks support private photo subclasses.
        SEL selectors[] = {@selector(fileDataRepresentation),@selector(CGImageRepresentation),@selector(metadata), NSSelectorFromString(@"pixelBuffer"), NSSelectorFromString(@"previewPixelBuffer"), NSSelectorFromString(@"previewCGImageRepresentation"), NSSelectorFromString(@"fileDataRepresentationWithCustomizer:")};
        IMP hooks[] = {(IMP)VCFile,(IMP)VCCGImage,(IMP)VCMetadata,(IMP)VCPixel,(IMP)VCPixel,(IMP)VCCGImage,(IMP)VCCustomFile};
        objc_setAssociatedObject(cls,&VCOriginalKey,map,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (NSUInteger i=0;i<sizeof(selectors)/sizeof(selectors[0]);i++) {
            if (!class_getInstanceMethod(cls,selectors[i])) continue;
            IMP original=NULL; MSHookMessageEx(cls,selectors[i],hooks[i],&original);
            if (original == hooks[i]) {
                // A subclass may inherit an already hooked method; unwind its parent mapping.
                for (Class parent=class_getSuperclass(cls);parent;parent=class_getSuperclass(parent)) {
                    NSDictionary *parentMap=objc_getAssociatedObject(parent,&VCOriginalKey);
                    NSValue *entry=parentMap[NSStringFromSelector(selectors[i])];
                    if (entry && entry.pointerValue != (void *)hooks[i]) {original=(IMP)entry.pointerValue;break;}
                }
            }
            if (original && original != hooks[i]) map[NSStringFromSelector(selectors[i])] = [NSValue valueWithPointer:original];
        }
    }
}
@interface VCDelegate : NSObject <AVCapturePhotoCaptureDelegate>
@property(nonatomic,strong) id<AVCapturePhotoCaptureDelegate> original;
@property(nonatomic,copy) NSString *key;
@property(nonatomic,strong) NSData *jpeg;
@property(nonatomic,assign) BOOL requested;
@end
@implementation VCDelegate
- (BOOL)respondsToSelector:(SEL)sel {
    if(sel==@selector(captureOutput:didFinishProcessingPhotoSampleBuffer:previewPhotoSampleBuffer:resolvedSettings:bracketSettings:error:)) return [self.original respondsToSelector:sel];
    if(sel==@selector(captureOutput:didFinishProcessingPhoto:error:)) return [self.original respondsToSelector:sel];
    return sel==@selector(captureOutput:didFinishCaptureForResolvedSettings:error:)
        || [self.original respondsToSelector:sel] || [super respondsToSelector:sel];
}
- (id)forwardingTargetForSelector:(SEL)sel { return [self.original respondsToSelector:sel] ? self.original : [super forwardingTargetForSelector:sel]; }
- (void)captureOutput:(AVCapturePhotoOutput *)output didFinishProcessingPhoto:(AVCapturePhoto *)photo error:(NSError *)error {
    if (!error && !photo.isRawPhoto) {
        @synchronized (self) {
            if (!self.requested) { self.requested=YES; self.jpeg=VCNext(); }
            UIImage *image = self.jpeg ? [UIImage imageWithData:self.jpeg] : nil;
            if (image) {
                VCPixels *pixels=VCPixelsForImage(image);
                VCInstallPhotoHooks(object_getClass(photo));
                if(pixels) objc_setAssociatedObject(photo,&VCPixelKey,pixels,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(photo,&VCDataKey,self.jpeg,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(photo,&VCImageKey,image,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                NSLog(@"[VCAM_IOS] prepared photo bundle=%@",bundle);
            }
        }
    }
    [self.original captureOutput:output didFinishProcessingPhoto:photo error:error];
}
- (void)captureOutput:(AVCapturePhotoOutput *)output didFinishProcessingPhotoSampleBuffer:(CMSampleBufferRef)sample previewPhotoSampleBuffer:(CMSampleBufferRef)preview resolvedSettings:(AVCaptureResolvedPhotoSettings *)settings bracketSettings:(AVCaptureBracketedStillImageSettings *)bracket error:(NSError *)error {
    if (!error && sample) {
        @synchronized(self) { if(!self.requested) {self.requested=YES; self.jpeg=VCNext();} }
    }
    CMSampleBufferRef replacement=self.jpeg ? VCSample(self.jpeg,sample) : NULL;
    if(replacement) NSLog(@"[VCAM_IOS] substituted legacy photo sample %@",bundle);
    @try {
        // This forwarding call intentionally supports pre-iOS 11 capture delegates.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [self.original captureOutput:output didFinishProcessingPhotoSampleBuffer:replacement ?: sample previewPhotoSampleBuffer:replacement ?: preview resolvedSettings:settings bracketSettings:bracket error:error];
#pragma clang diagnostic pop
    } @finally { if(replacement) CFRelease(replacement); }
}
- (void)captureOutput:(AVCapturePhotoOutput *)output didFinishCaptureForResolvedSettings:(AVCaptureResolvedPhotoSettings *)settings error:(NSError *)error {
    @try {
        if ([self.original respondsToSelector:_cmd]) [self.original captureOutput:output didFinishCaptureForResolvedSettings:settings error:error];
    } @finally { @synchronized (active) { [active removeObjectForKey:self.key]; } }
}
@end
static void (*originalCapture)(AVCapturePhotoOutput *,SEL,AVCapturePhotoSettings *,id<AVCapturePhotoCaptureDelegate>);
static void VCCapture(AVCapturePhotoOutput *output,SEL cmd,AVCapturePhotoSettings *settings,id<AVCapturePhotoCaptureDelegate>delegate) {
    BOOL modern=[delegate respondsToSelector:@selector(captureOutput:didFinishProcessingPhoto:error:)];
    BOOL legacy=[delegate respondsToSelector:@selector(captureOutput:didFinishProcessingPhotoSampleBuffer:previewPhotoSampleBuffer:resolvedSettings:bracketSettings:error:)];
    if ((!modern && !legacy) || !VCEnabled()) {originalCapture(output,cmd,settings,delegate);return;}
    VCDelegate *proxy=[VCDelegate new];proxy.original=delegate;
    proxy.key=[NSString stringWithFormat:@"%p:%lld",output,settings.uniqueID];
    @synchronized(active) {active[proxy.key]=proxy;}
    @try {originalCapture(output,cmd,settings,proxy);}
    @catch(NSException *e) {@synchronized(active){[active removeObjectForKey:proxy.key];}@throw;}
}
static NSData *(*originalStillJPEG)(id,SEL,CMSampleBufferRef);
static NSData *VCStillJPEG(id self,SEL cmd,CMSampleBufferRef sample) {
    NSData *jpeg=sample ? (__bridge NSData *)CMGetAttachment(sample,VCLegacyJPEGKey,NULL) : nil;
    return jpeg ?: originalStillJPEG(self,cmd,sample);
}
static NSData *(*originalPhotoJPEG)(id,SEL,CMSampleBufferRef,CMSampleBufferRef);
static NSData *VCPhotoJPEG(id self,SEL cmd,CMSampleBufferRef sample,CMSampleBufferRef preview) {
    NSData *jpeg=sample ? (__bridge NSData *)CMGetAttachment(sample,VCLegacyJPEGKey,NULL) : nil;
    return jpeg ?: originalPhotoJPEG(self,cmd,sample,preview);
}
static void (*originalStill)(id,SEL,AVCaptureConnection *,void (^)(CMSampleBufferRef,NSError *));
static void VCStill(id self,SEL cmd,AVCaptureConnection *connection,void (^completion)(CMSampleBufferRef,NSError *)) {
    if(!completion || !VCEnabled()) {originalStill(self,cmd,connection,completion); return;}
    originalStill(self,cmd,connection,^(CMSampleBufferRef sample,NSError *error){
        NSData *jpeg=(!error && sample) ? VCNext() : nil;
        CMSampleBufferRef replacement=jpeg ? VCSample(jpeg,sample) : NULL;
        if(replacement) NSLog(@"[VCAM_IOS] substituted still image sample %@",bundle);
        @try { completion(replacement ?: sample,error); }
        @finally {if(replacement) CFRelease(replacement);}
    });
}
__attribute__((constructor)) static void VCInitialize(void) {
    @autoreleasepool {
        bundle=NSBundle.mainBundle.bundleIdentifier;
        if (!bundle.length || [bundle hasPrefix:@"com.apple."] || [bundle isEqualToString:@"com.example.vcamios.app"]) return;
        active=[NSMutableDictionary dictionary];
        center=VCCreateMessagingCenter(@"com.example.vcamios.ipc");
        if (!center) { NSLog(@"[VCAM_IOS] messaging unavailable; capture hook not installed"); return; }
        rocketbootstrap_distributedmessagingcenter_apply(center);
        MSHookMessageEx(AVCapturePhotoOutput.class,@selector(capturePhotoWithSettings:delegate:),(IMP)VCCapture,(IMP *)&originalCapture);
        Class still=NSClassFromString(@"AVCaptureStillImageOutput");
        if(still) {
            MSHookMessageEx(still,@selector(captureStillImageAsynchronouslyFromConnection:completionHandler:),(IMP)VCStill,(IMP *)&originalStill);
            MSHookMessageEx(object_getClass(still),@selector(jpegStillImageNSDataRepresentation:),(IMP)VCStillJPEG,(IMP *)&originalStillJPEG);
        }
        SEL jpegSelector=@selector(JPEGPhotoDataRepresentationForJPEGSampleBuffer:previewPhotoSampleBuffer:);
        if(class_getClassMethod(AVCapturePhotoOutput.class,jpegSelector))
            MSHookMessageEx(object_getClass(AVCapturePhotoOutput.class),jpegSelector,(IMP)VCPhotoJPEG,(IMP *)&originalPhotoJPEG);
        NSLog(@"[VCAM_IOS] v0.2.0 modern + legacy capture hooks installed %@",bundle);
    }
}
