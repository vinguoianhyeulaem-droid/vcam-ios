#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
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
        SEL selectors[] = {@selector(fileDataRepresentation),@selector(CGImageRepresentation),@selector(metadata)};
        IMP hooks[] = {(IMP)VCFile,(IMP)VCCGImage,(IMP)VCMetadata};
        objc_setAssociatedObject(cls,&VCOriginalKey,map,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (NSUInteger i=0;i<3;i++) {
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
@end
@implementation VCDelegate
- (BOOL)respondsToSelector:(SEL)sel {
    return sel==@selector(captureOutput:didFinishProcessingPhoto:error:)
        || sel==@selector(captureOutput:didFinishCaptureForResolvedSettings:error:)
        || [self.original respondsToSelector:sel] || [super respondsToSelector:sel];
}
- (id)forwardingTargetForSelector:(SEL)sel { return [self.original respondsToSelector:sel] ? self.original : [super forwardingTargetForSelector:sel]; }
- (void)captureOutput:(AVCapturePhotoOutput *)output didFinishProcessingPhoto:(AVCapturePhoto *)photo error:(NSError *)error {
    if (!error && !photo.isRawPhoto) {
        @synchronized (self) {
            if (!self.jpeg) self.jpeg=VCNext();
            UIImage *image = self.jpeg ? [UIImage imageWithData:self.jpeg] : nil;
            if (image) {
                VCInstallPhotoHooks(object_getClass(photo));
                objc_setAssociatedObject(photo,&VCDataKey,self.jpeg,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(photo,&VCImageKey,image,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                NSLog(@"[VCAM_IOS] prepared photo bundle=%@",bundle);
            }
        }
    }
    [self.original captureOutput:output didFinishProcessingPhoto:photo error:error];
}
- (void)captureOutput:(AVCapturePhotoOutput *)output didFinishCaptureForResolvedSettings:(AVCaptureResolvedPhotoSettings *)settings error:(NSError *)error {
    @try {
        if ([self.original respondsToSelector:_cmd]) [self.original captureOutput:output didFinishCaptureForResolvedSettings:settings error:error];
    } @finally { @synchronized (active) { [active removeObjectForKey:self.key]; } }
}
@end
static void (*originalCapture)(AVCapturePhotoOutput *,SEL,AVCapturePhotoSettings *,id<AVCapturePhotoCaptureDelegate>);
static void VCCapture(AVCapturePhotoOutput *output,SEL cmd,AVCapturePhotoSettings *settings,id<AVCapturePhotoCaptureDelegate>delegate) {
    if (![delegate respondsToSelector:@selector(captureOutput:didFinishProcessingPhoto:error:)]) {
        NSLog(@"[VCAM_IOS] legacy photo delegate skipped"); originalCapture(output,cmd,settings,delegate); return;
    }
    NSDictionary *status=nil;
    @try { @synchronized (center) { status=[center sendMessageAndReceiveReplyName:@"status" userInfo:@{@"bundle":bundle}]; } }
    @catch (NSException *e) { NSLog(@"[VCAM_IOS] status IPC failed %@",e.reason); }
    if (![status[@"selected"] boolValue] || ![status[@"enabled"] boolValue] || [status[@"count"] unsignedIntegerValue]==0) {
        originalCapture(output,cmd,settings,delegate);return;
    }
    VCDelegate *proxy=[VCDelegate new];proxy.original=delegate;
    proxy.key=[NSString stringWithFormat:@"%p:%lld",output,settings.uniqueID];
    @synchronized(active) {active[proxy.key]=proxy;}
    @try {originalCapture(output,cmd,settings,proxy);}
    @catch(NSException *e) {@synchronized(active){[active removeObjectForKey:proxy.key];}@throw;}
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
        NSLog(@"[VCAM_IOS] capture hook installed %@",bundle);
    }
}
