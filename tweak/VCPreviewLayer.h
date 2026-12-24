#pragma once
#import <QuartzCore/QuartzCore.h>

// The existing session hook supplies connected preview layers. Never change
// the host's session, delegate, layer contents or capture cursor.
static NSMapTable<AVCaptureVideoPreviewLayer *, CALayer *> *VCOverlays; // main only
static __weak AVCaptureSession *VCLayerSession; // camera queue only
static NSUInteger VCLayerGeneration;
static NSString *VCLayerToken;
static UIImage *VCLayerImage;
static BOOL VCNativeLayerReported;

static void VCClearLayerOverlays(void) {
    for (CALayer *overlay in VCOverlays.objectEnumerator) [overlay removeFromSuperlayer];
    [VCOverlays removeAllObjects];
}

static void VCLayoutOverlay(AVCaptureVideoPreviewLayer *host, CALayer *overlay) {
    overlay.bounds = (CGRect){CGPointZero,host.bounds.size};
    overlay.position = CGPointMake(CGRectGetMidX(host.bounds),CGRectGetMidY(host.bounds));
    overlay.contentsGravity = [host.videoGravity isEqual:AVLayerVideoGravityResizeAspectFill]
        ? kCAGravityResizeAspectFill : [host.videoGravity isEqual:AVLayerVideoGravityResize]
        ? kCAGravityResize : kCAGravityResizeAspect;
    overlay.affineTransform = CGAffineTransformMakeScale(host.connection.videoMirrored ? -1 : 1, 1);
}

// Install lazily for the first opted-in layer. Once disabled the original
// implementation still runs, but there is no overlay to update.
static void (*VCOriginalPreviewLayout)(AVCaptureVideoPreviewLayer *, SEL);
static void VCPreviewLayout(AVCaptureVideoPreviewLayer *host, SEL cmd) {
    VCOriginalPreviewLayout(host, cmd);
    if (!NSThread.isMainThread) return;
    CALayer *overlay = [VCOverlays objectForKey:host];
    if (!overlay || overlay.superlayer != host) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    VCLayoutOverlay(host, overlay);
    [CATransaction commit];
}

static void VCDrawPreviewLayers(NSArray<AVCaptureVideoPreviewLayer *> *layers, UIImage *image) {
    if (!image || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        VCClearLayerOverlays();
        return;
    }
    if (!VCOverlays) {
        VCOverlays = [NSMapTable weakToStrongObjectsMapTable];
        MSHookMessageEx(AVCaptureVideoPreviewLayer.class, @selector(layoutSublayers),
                        (IMP)VCPreviewLayout, (IMP *)&VCOriginalPreviewLayout);
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (AVCaptureVideoPreviewLayer *host in VCOverlays.keyEnumerator.allObjects) {
        if (![layers containsObject:host]) {
            [[VCOverlays objectForKey:host] removeFromSuperlayer];
            [VCOverlays removeObjectForKey:host];
        }
    }
    for (AVCaptureVideoPreviewLayer *host in layers) {
        CALayer *overlay = [VCOverlays objectForKey:host];
        if (!overlay) {
            overlay = [CALayer layer];
            overlay.name = @"VCAM.Preview";
            overlay.backgroundColor = UIColor.blackColor.CGColor;
            overlay.masksToBounds = YES;
            [VCOverlays setObject:overlay forKey:host];
        }
        if (overlay.superlayer != host) [host insertSublayer:overlay atIndex:0];
        VCLayoutOverlay(host,overlay);
        overlay.contents = (__bridge id)image.CGImage;
    }
    [CATransaction commit];
}

// All scheduling and JPEG reads run off the main/video callback threads.
// Only a real PreviewLayer needs a JPEG; data-only sessions do no extra IPC.
static void VCRefreshLayers(NSUInteger generation) {
    if (generation != VCLayerGeneration) return;
    AVCaptureSession *session = VCLayerSession;
    NSMutableArray *hosts = [NSMutableArray array];
    if (session.running && !session.interrupted) {
        for (AVCaptureConnection *connection in session.connections) {
            AVCaptureVideoPreviewLayer *host = connection.videoPreviewLayer;
            if (host && connection.enabled && connection.active) [hosts addObject:host];
        }
    }
    if (hosts.count) {
        NSDictionary *reply = VCPreviewReply(VCLayerToken, YES);
        if ([reply[@"nativeLayer"] boolValue]) {
            // Keep observing the session so switching back works without relaunch.
            VCLayerToken = nil;
            VCLayerImage = nil;
            if (!VCNativeLayerReported) VCTrace(@"PreviewLayer · native preview · capture only");
            VCNativeLayerReported = YES;
        } else if (VCPreviewActionForReply(reply, NO) == VCPreviewClear) {
            VCLayerSession = nil;
            VCLayerToken = nil;
            VCLayerImage = nil;
        } else if ([reply[@"available"] boolValue] && [reply[@"jpeg"] isKindOfClass:NSData.class] &&
                   [reply[@"jpeg"] length] <= 8 * 1024 * 1024 && [reply[@"token"] isKindOfClass:NSString.class]) {
            UIImage *image = [[UIImage imageWithData:reply[@"jpeg"]] imageByPreparingForDisplay];
            if (image.CGImage) {
                VCNativeLayerReported = NO;
                VCLayerImage = image;
                VCLayerToken = reply[@"token"];
                VCTrace([NSString stringWithFormat:@"PreviewLayer ready · image=%lu",
                    (unsigned long)[reply[@"index"] unsignedIntegerValue]+1]);
            }
        }
    }
    UIImage *image = hosts.count ? VCLayerImage : nil;
    dispatch_async(dispatch_get_main_queue(), ^{ VCDrawPreviewLayers(hosts,image); });
    if (!VCLayerSession) {
        VCLayerImage = nil;
        VCLayerToken = nil;
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                   VCCameraWorkQueue(), ^{
        VCRefreshLayers(generation);
    });
}

static void VCSetPreviewLayerSession(AVCaptureSession *session) {
    if (!session && !VCLayerSession && !VCLayerImage) return;
    if (!session || VCLayerSession != session) {
        VCNativeLayerReported = NO;
        VCLayerImage = nil;
        VCLayerToken = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ VCClearLayerOverlays(); });
    }
    VCLayerSession = session;
    ++VCLayerGeneration;
    if (session) VCRefreshLayers(VCLayerGeneration);
}
