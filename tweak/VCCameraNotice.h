#ifndef VC_CAMERA_NOTICE_H
#define VC_CAMERA_NOTICE_H
// Phát hiện app target đang dùng camera trước hay sau và hiện thông báo nhỏ trong app đó.
// Chỉ hoạt động khi app là target đã chọn và VCAM đang bật (VCEnabled() định nghĩa trong Capture.m).
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <substrate.h>

static BOOL VCEnabled(void); // định nghĩa trong Capture.m

static __weak AVCaptureDevice *VCReportedDevice;   // camera đã báo gần nhất (chỉ ghi trên hàng đợi riêng)
static BOOL VCCachedEnabled;
static NSTimeInterval VCCachedEnabledAt;
static NSString *VCLastToastKey;
static NSTimeInterval VCLastToastAt;
static UIWindow *VCToastWindow;

static dispatch_queue_t VCCameraWorkQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.example.vcamios.cameranotice", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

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

// Thông báo nhỏ ở đầu màn hình, tự tắt sau ~2 giây, không chặn thao tác.
static void VCShowToast(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (@available(iOS 13.0, *)) {
            UIWindowScene *scene = nil;
            for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
                if (![candidate isKindOfClass:UIWindowScene.class]) continue;
                if (candidate.activationState == UISceneActivationStateForegroundActive) {
                    scene = (UIWindowScene *)candidate;
                    break;
                }
                if (!scene && candidate.activationState == UISceneActivationStateForegroundInactive) {
                    scene = (UIWindowScene *)candidate;
                }
            }
            if (!scene) return;
            if (VCToastWindow) VCToastWindow.hidden = YES;

            UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];
            window.windowLevel = UIWindowLevelAlert + 1000;
            window.backgroundColor = UIColor.clearColor;
            window.userInteractionEnabled = NO;
            UIViewController *root = [UIViewController new];
            root.view.backgroundColor = UIColor.clearColor;
            root.view.userInteractionEnabled = NO;
            window.rootViewController = root;
            window.hidden = NO;
            [root.view layoutIfNeeded];

            UILabel *label = [UILabel new];
            label.text = text;
            label.textColor = UIColor.whiteColor;
            label.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
            label.textAlignment = NSTextAlignmentCenter;
            CGFloat maxWidth = CGRectGetWidth(window.bounds) - 48;
            CGSize fit = [label sizeThatFits:CGSizeMake(maxWidth, CGFLOAT_MAX)];
            CGFloat width = MIN(fit.width + 28, CGRectGetWidth(window.bounds) - 32);
            CGFloat height = fit.height + 16;
            CGFloat top = MAX(window.safeAreaInsets.top, 20) + 8;

            UIView *pill = [UIView new];
            pill.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.78];
            pill.frame = CGRectMake((CGRectGetWidth(window.bounds) - width) / 2, top, width, height);
            pill.layer.cornerRadius = height / 2;
            pill.alpha = 0;
            label.frame = pill.bounds;
            [pill addSubview:label];
            [root.view addSubview:pill];
            VCToastWindow = window;

            [UIView animateWithDuration:0.25 animations:^{
                pill.alpha = 1;
            } completion:^(BOOL finished) {
                [UIView animateWithDuration:0.3 delay:2.0 options:0 animations:^{
                    pill.alpha = 0;
                } completion:^(BOOL done) {
                    window.hidden = YES;
                    if (VCToastWindow == window) VCToastWindow = nil;
                }];
            }];
        }
    });
}

// Gọi mỗi khi thấy một camera. Chỉ báo khi camera đổi (hoặc phiên quay mới bắt đầu).
static void VCNoteCamera(AVCaptureDevice *device) {
    if (!device || ![device hasMediaType:AVMediaTypeVideo]) return;
    if (device == VCReportedDevice) return;
    dispatch_async(VCCameraWorkQueue(), ^{
        if (device == VCReportedDevice) return;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - VCCachedEnabledAt > 1.0) {
            VCCachedEnabled = VCEnabled();
            VCCachedEnabledAt = now;
        }
        if (!VCCachedEnabled) return;
        VCReportedDevice = device;
        NSString *key = device.uniqueID ?: @"";
        // Cùng một camera vừa báo trong 5 giây: không báo lại (tránh nháy khi app dừng/chạy lại phiên quay liên tục).
        if ([key isEqualToString:VCLastToastKey] && now - VCLastToastAt < 5.0) return;
        VCLastToastKey = key;
        VCLastToastAt = now;
        NSString *title = VCCameraTitle(device);
        NSLog(@"[VCAM_IOS] camera in use: %@ (%@)", title, key);
        VCShowToast([@"VCAM · " stringByAppendingString:title]);
    });
}

// Từ luồng khung hình video: chỉ kiểm tra thỉnh thoảng cho nhẹ.
static void VCNoteCameraFromFrame(AVCaptureConnection *connection) {
    static uint32_t counter;
    if ((++counter & 15) != 0) return;
    VCNoteCamera(VCDeviceForConnection(connection));
}

// --- Hook phiên quay: bắt lúc app gắn camera, bật và tắt phiên ---
static void (*VCOrigAddInput)(AVCaptureSession *, SEL, AVCaptureInput *);
static void VCHookAddInput(AVCaptureSession *self, SEL cmd, AVCaptureInput *input) {
    if (VCOrigAddInput) VCOrigAddInput(self, cmd, input);
    if ([input isKindOfClass:AVCaptureDeviceInput.class]) {
        VCNoteCamera(((AVCaptureDeviceInput *)input).device);
    }
}

static void (*VCOrigStartRunning)(AVCaptureSession *, SEL);
static void VCHookStartRunning(AVCaptureSession *self, SEL cmd) {
    if (VCOrigStartRunning) VCOrigStartRunning(self, cmd);
    for (AVCaptureInput *input in self.inputs) {
        if ([input isKindOfClass:AVCaptureDeviceInput.class]) {
            VCNoteCamera(((AVCaptureDeviceInput *)input).device);
        }
    }
}

static void (*VCOrigStopRunning)(AVCaptureSession *, SEL);
static void VCHookStopRunning(AVCaptureSession *self, SEL cmd) {
    if (VCOrigStopRunning) VCOrigStopRunning(self, cmd);
    dispatch_async(VCCameraWorkQueue(), ^{
        VCReportedDevice = nil; // lần mở camera sau sẽ báo lại
    });
}

static void VCCameraNoticeInstall(void) {
    MSHookMessageEx(AVCaptureSession.class, @selector(addInput:), (IMP)VCHookAddInput, (IMP *)&VCOrigAddInput);
    MSHookMessageEx(AVCaptureSession.class, @selector(startRunning), (IMP)VCHookStartRunning, (IMP *)&VCOrigStartRunning);
    MSHookMessageEx(AVCaptureSession.class, @selector(stopRunning), (IMP)VCHookStopRunning, (IMP *)&VCOrigStopRunning);
}
#endif
