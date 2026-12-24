#ifndef VC_CAMERA_NOTICE_H
#define VC_CAMERA_NOTICE_H
// Phát hiện app target đang dùng camera trước hay sau và hiện nhãn thường trực trong app đó.
// Chỉ hoạt động khi app là target đã chọn và VCAM đang bật (VCEnabled() định nghĩa trong Capture.m).
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <substrate.h>
#import "VCBadgePosition.h"

static BOOL VCReadStatus(BOOL *layerEnabled);
static NSDictionary *VCPreviewReply(NSString *knownToken, BOOL layer);
static void VCTrace(NSString *event);

// Camera state is confined to VCCameraWorkQueue; UI state to the main queue.
static __weak AVCaptureSession *VCCurrentSession;
static __weak AVCaptureDevice *VCReportedDevice;
static NSMapTable<AVCaptureSession *,NSString *> *VCPreviewRoutes;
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

static NSString *const VCBadgePositionKey = @"com.example.vcamios.cameraBadgePosition";

@interface VCAMCameraBadgeController : UIViewController
@property(nonatomic,strong) UILabel *badge;
@property(nonatomic) CGPoint fraction;
@property(nonatomic) CGSize travel;
@property(nonatomic) CGPoint dragStart;
@end

@implementation VCAMCameraBadgeController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:VCBadgePositionKey];
    self.fraction = saved ? CGPointMake(VCBadgeFraction([saved[@"x"] doubleValue]),
                                        VCBadgeFraction([saved[@"y"] doubleValue])) : CGPointMake(0.5, 0);
    UILabel *badge = [UILabel new];
    badge.textColor = UIColor.whiteColor;
    badge.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    badge.textAlignment = NSTextAlignmentCenter;
    badge.adjustsFontSizeToFitWidth = YES;
    badge.minimumScaleFactor = 0.8;
    badge.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.8];
    badge.layer.cornerRadius = 18;
    badge.clipsToBounds = YES;
    badge.userInteractionEnabled = YES;
    badge.accessibilityHint = @"Kéo để di chuyển, chạm hai lần để về vị trí ban đầu.";
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
    pan.maximumNumberOfTouches = 1;
    [badge addGestureRecognizer:pan];
    UITapGestureRecognizer *reset = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(resetPosition)];
    reset.numberOfTapsRequired = 2;
    [badge addGestureRecognizer:reset];
    self.badge = badge;
    [self.view addSubview:badge];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect safe = self.view.safeAreaLayoutGuide.layoutFrame;
    if (CGRectIsEmpty(safe)) return;
    CGFloat padding = MIN(8, MIN(safe.size.width,safe.size.height)/4);
    CGRect area = CGRectInset(safe,padding,padding);
    CGFloat width = MIN(area.size.width,ceil(self.badge.intrinsicContentSize.width)+24);
    CGFloat height = MIN(area.size.height,36);
    self.travel = CGSizeMake(area.size.width-width,area.size.height-height);
    self.badge.frame = CGRectMake(area.origin.x+self.fraction.x*self.travel.width,
                                  area.origin.y+self.fraction.y*self.travel.height,width,height);
}
- (void)drag:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) self.dragStart = self.fraction;
    if (pan.state == UIGestureRecognizerStateCancelled || pan.state == UIGestureRecognizerStateFailed) {
        self.fraction = self.dragStart;
    } else {
        CGPoint delta = [pan translationInView:self.view];
        [pan setTranslation:CGPointZero inView:self.view];
        self.fraction = CGPointMake(VCBadgeMove(self.fraction.x,delta.x,self.travel.width),
                                    VCBadgeMove(self.fraction.y,delta.y,self.travel.height));
        if (pan.state == UIGestureRecognizerStateEnded) {
            [NSUserDefaults.standardUserDefaults setObject:@{@"x":@(self.fraction.x),@"y":@(self.fraction.y)}
                                                   forKey:VCBadgePositionKey];
        }
    }
    [self.view setNeedsLayout];
}
- (void)resetPosition {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:VCBadgePositionKey];
    self.fraction = CGPointMake(0.5,0);
    [self.view setNeedsLayout];
}
@end

@interface VCAMCameraBadgeWindow : UIWindow
@end
@implementation VCAMCameraBadgeWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    VCAMCameraBadgeController *root = (VCAMCameraBadgeController *)self.rootViewController;
    return hit == root.badge ? hit : nil;
}
@end

static VCAMCameraBadgeWindow *VCBadgeWindow;

// Never make this window key. Only the badge itself intercepts touches.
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
        if (!title || app.applicationState != UIApplicationStateActive || (!scene && app.connectedScenes.count)) return;
    }
    if (!VCBadgeWindow) {
        VCAMCameraBadgeWindow *window = scene ? [[VCAMCameraBadgeWindow alloc] initWithWindowScene:scene]
                                 : [[VCAMCameraBadgeWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        window.windowLevel = UIWindowLevelNormal + 1;
        window.backgroundColor = UIColor.clearColor;
        VCAMCameraBadgeController *root = [VCAMCameraBadgeController new];
        window.rootViewController = root;
        [root loadViewIfNeeded];
        VCBadgeWindow = window;
        window.hidden = NO;
    }
    VCAMCameraBadgeController *root = (VCAMCameraBadgeController *)VCBadgeWindow.rootViewController;
    root.badge.text = [@"VCAM · " stringByAppendingString:title];
    [root.view setNeedsLayout];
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
