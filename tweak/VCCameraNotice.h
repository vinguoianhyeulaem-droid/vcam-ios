#ifndef VC_CAMERA_NOTICE_H
#define VC_CAMERA_NOTICE_H
// Phát hiện app target đang dùng camera trước hay sau và hiện nhãn thường trực trong app đó.
// Chỉ hoạt động khi app là target đã chọn và VCAM đang bật (VCEnabled() định nghĩa trong Capture.m).
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <substrate.h>

static BOOL VCReadStatus(BOOL *layerEnabled);
static NSDictionary *VCPreviewReply(NSString *knownToken, BOOL layer);
static void VCTrace(NSString *event);

// Camera state is confined to VCCameraWorkQueue; UI state to the main queue.
static __weak AVCaptureSession *VCCurrentSession;
static __weak AVCaptureDevice *VCReportedDevice;
static NSMapTable<AVCaptureSession *,NSString *> *VCPreviewRoutes;
static UIWindow *VCBadgeWindow;
static UILabel *VCBadgeLabel;
static dispatch_queue_t VCCameraWorkQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.example.vcamios.cameranotice", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

#import "VCPreviewLayer.h"

// Camera video mà connection đang dùng (nil nếu không xác định được).
static AVCaptureDevice *VCDeviceForConnection(AVCaptureConnection *connection) {
    if (!connection) return nil;
    for (AVCaptureInputPort *port in connection.inputPorts) {
        AVCaptureInput *input = port.input;
        if (![input isKindOfClass:AVCaptureDeviceInput.class]) continue;
        AVCaptureDevice *device = ((AVCaptureDeviceInput *)input).device;
        if ([device hasMediaType:AVMediaTypeVideo]) return device;
    }
    return nil;
}

static NSString *VCCameraTitle(AVCaptureDevice *device) {
    NSString *side = @"Camera ngoài";
    if (device.position == AVCaptureDevicePositionBack) side = @"Camera sau";
    else if (device.position == AVCaptureDevicePositionFront) side = @"Camera trước";
    NSString *type = device.deviceType ?: @"";
    NSString *lens = @"";
    if ([type containsString:@"UltraWide"]) lens = @"siêu rộng";
    else if ([type containsString:@"Telephoto"]) lens = @"tele";
    else if ([type containsString:@"WideAngle"]) lens = @"góc rộng";
    return lens.length ? [NSString stringWithFormat:@"%@ · %@", side, lens] : side;
}

// Never make this window key: touches and keyboard focus stay with the host.
static void VCSetCameraBadge(NSString *title) {
    UIApplication *app = UIApplication.sharedApplication;
    UIWindowScene *scene = nil;
    for (UIScene *candidate in app.connectedScenes) {
        if ([candidate isKindOfClass:UIWindowScene.class] &&
            candidate.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)candidate;
            break;
        }
    }
    if (!title || app.applicationState != UIApplicationStateActive ||
        (!scene && app.connectedScenes.count) || VCBadgeWindow.windowScene != scene) {
        VCBadgeWindow.hidden = YES;
        VCBadgeWindow = nil;
        VCBadgeLabel = nil;
        if (!title || app.applicationState != UIApplicationStateActive || (!scene && app.connectedScenes.count)) return;
    }
    if (!VCBadgeWindow) {
        UIWindow *window = scene ? [[UIWindow alloc] initWithWindowScene:scene]
                                 : [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        window.windowLevel = UIWindowLevelNormal + 1;
        window.backgroundColor = UIColor.clearColor;
        window.userInteractionEnabled = NO;
        UIViewController *root = [UIViewController new];
        root.view.backgroundColor = UIColor.clearColor;
        root.view.userInteractionEnabled = NO;
        window.rootViewController = root;
        UILabel *label = [UILabel new];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        label.textAlignment = NSTextAlignmentCenter;
        label.adjustsFontSizeToFitWidth = YES;
        label.minimumScaleFactor = 0.8;
        UIView *pill = [UIView new];
        pill.translatesAutoresizingMaskIntoConstraints = NO;
        pill.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.8];
        pill.layer.cornerRadius = 16;
        [root.view addSubview:pill];
        [pill addSubview:label];
        UILayoutGuide *safe = root.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [pill.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
            [pill.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
            [pill.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-16],
            [pill.heightAnchor constraintEqualToConstant:32],
            [label.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:12],
            [label.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-12],
            [label.centerYAnchor constraintEqualToAnchor:pill.centerYAnchor]
        ]];
        VCBadgeWindow = window;
        VCBadgeLabel = label;
        window.hidden = NO;
    }
    VCBadgeLabel.text = [@"VCAM · " stringByAppendingString:title];
}

// Read-only diagnostics on the camera queue. Connections describe routing,
// not whether a layer is visible or which pixels the host ultimately displays.
static void VCReportPreviewRoutes(AVCaptureSession *session) {
    if (!session.running || session.interrupted) return;
    NSUInteger layers=0, liveLayers=0, video=0, liveVideo=0;
    for (AVCaptureConnection *connection in session.connections) {
        if (connection.videoPreviewLayer) {
            ++layers;
            if (connection.enabled && connection.active) ++liveLayers;
        }
        if ([connection.output isKindOfClass:AVCaptureVideoDataOutput.class]) {
            ++video;
            if (connection.enabled && connection.active) ++liveVideo;
        }
    }
    NSString *summary=[NSString stringWithFormat:
        @"preview routes · AVCaptureVideoPreviewLayer=%lu · AVCaptureVideoDataOutput=%lu · active layer=%lu data=%lu",
        (unsigned long)layers,(unsigned long)video,(unsigned long)liveLayers,(unsigned long)liveVideo];
    if (!VCPreviewRoutes) VCPreviewRoutes=[NSMapTable weakToStrongObjectsMapTable];
    if ([summary isEqualToString:[VCPreviewRoutes objectForKey:session]]) return;
    [VCPreviewRoutes setObject:summary forKey:session];
    VCTrace(summary);
}

// Reuse the badge across image changes and front/back switches.
static void VCUpdateBadge(AVCaptureDevice *device, BOOL refresh) {
    if (!refresh && device == VCReportedDevice) return;
    VCReportedDevice = device;
    BOOL layerEnabled = NO;
    BOOL enabled = device && VCReadStatus(&layerEnabled);
    NSString *title = enabled ? VCCameraTitle(device) : nil;
    AVCaptureSession *session = VCCurrentSession;
    if (session && enabled) VCReportPreviewRoutes(session);
    else if (session) [VCPreviewRoutes removeObjectForKey:session];
    dispatch_async(dispatch_get_main_queue(), ^{ VCSetCameraBadge(title); });
    VCSetPreviewLayerSession(enabled && layerEnabled ? session : nil);
}

static void VCRefreshCameraBadge(void) {
    dispatch_async(VCCameraWorkQueue(), ^{
        if (VCCurrentSession) VCUpdateBadge(VCReportedDevice, YES);
    });
}

static void VCNoteCamera(AVCaptureDevice *device) {
    if (!device || ![device hasMediaType:AVMediaTypeVideo]) return;
    dispatch_async(VCCameraWorkQueue(), ^{
        if (VCCurrentSession) VCUpdateBadge(device, NO);
    });
}

static void VCNoteCameraFromFrame(AVCaptureConnection *connection) {
    static unsigned counter;
    if ((__atomic_fetch_add(&counter, 1, __ATOMIC_RELAXED) & 15) == 0)
        VCNoteCamera(VCDeviceForConnection(connection));
}

// Read inputs only after a session starts or commits its camera switch.
static void VCObserveSession(AVCaptureSession *session) {
    dispatch_async(VCCameraWorkQueue(), ^{
        if (!session.running || session.interrupted) return;
        for (AVCaptureInput *input in session.inputs) {
            if (![input isKindOfClass:AVCaptureDeviceInput.class]) continue;
            AVCaptureDevice *device = ((AVCaptureDeviceInput *)input).device;
            if (![device hasMediaType:AVMediaTypeVideo]) continue;
            BOOL changed = VCCurrentSession != session;
            VCCurrentSession = session;
            if (!changed && device == VCReportedDevice && [VCPreviewRoutes objectForKey:session])
                VCReportPreviewRoutes(session);
            VCUpdateBadge(device, changed);
            // A layer may attach after startRunning or after reconfiguration.
            // Coalesce bursts of commits; never inspect layers per frame.
            static NSUInteger generation;
            NSUInteger request = ++generation;
            __weak AVCaptureSession *weakSession = session;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), VCCameraWorkQueue(), ^{
                AVCaptureSession *current = weakSession;
                if (request == generation && current && current == VCCurrentSession &&
                    [VCPreviewRoutes objectForKey:current]) VCReportPreviewRoutes(current);
            });
            return;
        }
        if (VCCurrentSession == session) VCUpdateBadge(nil, YES);
    });
}

static void (*VCOrigCommitConfiguration)(AVCaptureSession *, SEL);
static void VCCommitConfiguration(AVCaptureSession *session, SEL cmd) {
    VCOrigCommitConfiguration(session, cmd);
    VCObserveSession(session);
}

static void VCCameraNoticeInstall(void) {
    MSHookMessageEx(AVCaptureSession.class, @selector(commitConfiguration), (IMP)VCCommitConfiguration, (IMP *)&VCOrigCommitConfiguration);
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSString *name in @[AVCaptureSessionDidStartRunningNotification, AVCaptureSessionInterruptionEndedNotification]) {
        [nc addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            VCObserveSession(note.object);
        }];
    }
    for (NSString *name in @[AVCaptureSessionDidStopRunningNotification, AVCaptureSessionWasInterruptedNotification]) {
        [nc addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_async(VCCameraWorkQueue(), ^{
                [VCPreviewRoutes removeObjectForKey:note.object];
                if (VCCurrentSession != note.object) return;
                VCCurrentSession = nil;
                VCUpdateBadge(nil, YES);
            });
        }];
    }
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    VCSetCameraBadge(nil);
                    VCClearLayerOverlays();
                    dispatch_async(VCCameraWorkQueue(), ^{ VCSetPreviewLayerSession(nil); });
                }];
}
#endif
