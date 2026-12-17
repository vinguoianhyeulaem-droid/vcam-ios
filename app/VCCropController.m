#import "VCCropController.h"
#import <math.h>

static CGFloat VCClamp(CGFloat v, CGFloat lo, CGFloat hi) { return MAX(lo, MIN(hi,v)); }

typedef NS_OPTIONS(NSUInteger, VCCropEdge) {
    VCCropLeft=1, VCCropRight=2, VCCropTop=4, VCCropBottom=8, VCCropMove=16
};

@interface VCCropOverlay : UIView
@property(nonatomic) CGRect cropRect;
@property(nonatomic) CGRect imageRect;
@end
@implementation VCCropOverlay
- (void)drawRect:(CGRect)rect {
    CGContextRef c=UIGraphicsGetCurrentContext();
    CGRect r=self.cropRect;
    if(CGRectIsEmpty(r)) return;
    CGContextSaveGState(c);
    CGContextAddRect(c,self.bounds); CGContextAddRect(c,r);
    CGContextSetFillColorWithColor(c,[UIColor colorWithWhite:0 alpha:.65].CGColor);
    CGContextEOFillPath(c);
    CGContextSetStrokeColorWithColor(c,[UIColor colorWithWhite:1 alpha:.55].CGColor);
    CGContextSetLineWidth(c,.7);
    for(int i=1;i<3;i++) {
        CGFloat x=CGRectGetMinX(r)+r.size.width*i/3.0, y=CGRectGetMinY(r)+r.size.height*i/3.0;
        CGContextMoveToPoint(c,x,CGRectGetMinY(r)); CGContextAddLineToPoint(c,x,CGRectGetMaxY(r));
        CGContextMoveToPoint(c,CGRectGetMinX(r),y); CGContextAddLineToPoint(c,CGRectGetMaxX(r),y);
    }
    CGContextStrokePath(c);
    CGContextSetStrokeColorWithColor(c,UIColor.whiteColor.CGColor);
    CGContextSetLineWidth(c,1); CGContextStrokeRect(c,r);
    CGContextSetLineWidth(c,4); CGContextSetLineCap(c,kCGLineCapSquare);
    CGFloat len=MIN(18,MIN(r.size.width,r.size.height)/3);
    for(int x=0;x<2;x++) for(int y=0;y<2;y++) {
        CGFloat px=x?CGRectGetMaxX(r):CGRectGetMinX(r), py=y?CGRectGetMaxY(r):CGRectGetMinY(r);
        CGContextMoveToPoint(c,px+(x?-len:len),py); CGContextAddLineToPoint(c,px,py);
        CGContextAddLineToPoint(c,px,py+(y?-len:len));
    }
    CGContextStrokePath(c); CGContextRestoreGState(c);
}
@end

@interface VCCropController ()
@property(nonatomic,strong) UIImageView *preview;
@property(nonatomic,strong) VCCropOverlay *overlay;
@property(nonatomic,strong) UIImage *uprightImage;
@property(nonatomic) CGRect normalizedCrop;
@property(nonatomic) CGRect imageRect;
@property(nonatomic) CGRect dragStart;
@property(nonatomic) VCCropEdge dragEdge;
@end

@implementation VCCropController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"Cắt ảnh"; self.view.backgroundColor=UIColor.blackColor;
    self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    self.normalizedCrop=CGRectMake(0,0,1,1);
    // Normalize EXIF orientation before mapping the visible crop to source pixels.
    self.uprightImage=self.image;
    if(self.image && (self.image.imageOrientation!=UIImageOrientationUp || !self.image.CGImage)) {
        UIGraphicsImageRendererFormat *format=[UIGraphicsImageRendererFormat defaultFormat];
        format.scale=self.image.scale; format.opaque=NO;
        UIGraphicsImageRenderer *renderer=[[UIGraphicsImageRenderer alloc] initWithSize:self.image.size format:format];
        self.uprightImage=[renderer imageWithActions:^(UIGraphicsImageRendererContext *context){
            [self.image drawInRect:(CGRect){CGPointZero,self.image.size}];
        }];
    }
    self.preview=[UIImageView new]; self.preview.image=self.uprightImage;
    self.preview.contentMode=UIViewContentModeScaleAspectFit;
    self.preview.translatesAutoresizingMaskIntoConstraints=NO;
    self.preview.userInteractionEnabled=YES;
    [self.view addSubview:self.preview];
    self.overlay=[VCCropOverlay new]; self.overlay.backgroundColor=UIColor.clearColor;
    self.overlay.opaque=NO; self.overlay.userInteractionEnabled=NO;
    [self.preview addSubview:self.overlay];
    [self.preview addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    UIButton *reset=[UIButton buttonWithType:UIButtonTypeSystem];
    [reset setTitle:@"Đặt lại" forState:UIControlStateNormal];
    [reset setTitleColor:UIColor.systemYellowColor forState:UIControlStateNormal];
    [reset addTarget:self action:@selector(resetCrop) forControlEvents:UIControlEventTouchUpInside];
    reset.translatesAutoresizingMaskIntoConstraints=NO; [self.view addSubview:reset];
    UILabel *help=[UILabel new]; help.text=@"Kéo góc, cạnh hoặc bên trong khung để cắt ảnh";
    help.textColor=UIColor.lightGrayColor; help.font=[UIFont systemFontOfSize:13];
    help.textAlignment=NSTextAlignmentCenter; help.numberOfLines=0;
    help.translatesAutoresizingMaskIntoConstraints=NO; [self.view addSubview:help];
    UILayoutGuide *safe=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.preview.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [self.preview.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:22],
        [self.preview.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-22],
        [self.preview.bottomAnchor constraintEqualToAnchor:help.topAnchor constant:-12],
        [help.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [help.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [help.bottomAnchor constraintEqualToAnchor:reset.topAnchor constant:-8],
        [reset.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [reset.heightAnchor constraintEqualToConstant:44],
        [reset.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8]
    ]];
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Hủy" style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Xong" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    self.navigationItem.rightBarButtonItem.tintColor=UIColor.systemYellowColor;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.overlay.frame=self.preview.bounds;
    CGSize b=self.preview.bounds.size,i=self.uprightImage.size;
    if(b.width<=0 || b.height<=0 || i.width<=0 || i.height<=0) return;
    CGFloat s=MIN(b.width/i.width,b.height/i.height);
    self.imageRect=CGRectMake((b.width-i.width*s)/2,(b.height-i.height*s)/2,i.width*s,i.height*s);
    [self updateOverlay];
}
- (void)updateOverlay {
    CGRect i=self.imageRect,n=self.normalizedCrop;
    self.overlay.imageRect=i;
    self.overlay.cropRect=CGRectMake(i.origin.x+n.origin.x*i.size.width,i.origin.y+n.origin.y*i.size.height,n.size.width*i.size.width,n.size.height*i.size.height);
    [self.overlay setNeedsDisplay];
}
- (void)resetCrop { self.normalizedCrop=CGRectMake(0,0,1,1); [self updateOverlay]; }
- (void)pan:(UIPanGestureRecognizer *)g {
    CGRect i=self.imageRect,r=self.overlay.cropRect;
    if(CGRectIsEmpty(i))return;
    if(g.state==UIGestureRecognizerStateBegan) {
        CGPoint p=[g locationInView:self.preview]; self.dragStart=r; self.dragEdge=0;
        CGFloat tx=MIN(28,r.size.width/3),ty=MIN(28,r.size.height/3);
        if(CGRectContainsPoint(CGRectInset(r,-28,-28),p)) {
            if(fabs(p.x-CGRectGetMinX(r))<=tx) self.dragEdge|=VCCropLeft;
            else if(fabs(p.x-CGRectGetMaxX(r))<=tx) self.dragEdge|=VCCropRight;
            if(fabs(p.y-CGRectGetMinY(r))<=ty) self.dragEdge|=VCCropTop;
            else if(fabs(p.y-CGRectGetMaxY(r))<=ty) self.dragEdge|=VCCropBottom;
            if(!self.dragEdge && CGRectContainsPoint(r,p)) self.dragEdge=VCCropMove;
        }
    }
    if(g.state==UIGestureRecognizerStateCancelled || g.state==UIGestureRecognizerStateFailed) {self.dragEdge=0;return;}
    if(!self.dragEdge)return;
    CGPoint d=[g translationInView:self.preview]; r=self.dragStart;
    CGFloat l=CGRectGetMinX(r),t=CGRectGetMinY(r),rr=CGRectGetMaxX(r),bb=CGRectGetMaxY(r);
    CGFloat minW=MIN(44,i.size.width),minH=MIN(44,i.size.height);
    if(self.dragEdge==VCCropMove) {
        l=VCClamp(l+d.x,CGRectGetMinX(i),CGRectGetMaxX(i)-r.size.width);
        t=VCClamp(t+d.y,CGRectGetMinY(i),CGRectGetMaxY(i)-r.size.height);
        rr=l+r.size.width; bb=t+r.size.height;
    } else {
        if(self.dragEdge&VCCropLeft) l=VCClamp(l+d.x,CGRectGetMinX(i),rr-minW);
        if(self.dragEdge&VCCropRight) rr=VCClamp(rr+d.x,l+minW,CGRectGetMaxX(i));
        if(self.dragEdge&VCCropTop) t=VCClamp(t+d.y,CGRectGetMinY(i),bb-minH);
        if(self.dragEdge&VCCropBottom) bb=VCClamp(bb+d.y,t+minH,CGRectGetMaxY(i));
    }
    self.normalizedCrop=CGRectMake((l-i.origin.x)/i.size.width,(t-i.origin.y)/i.size.height,(rr-l)/i.size.width,(bb-t)/i.size.height);
    [self updateOverlay];
    if(g.state==UIGestureRecognizerStateEnded)self.dragEdge=0;
}
- (void)save {
    CGImageRef source=self.uprightImage.CGImage; if(!source)return;
    CGFloat w=CGImageGetWidth(source),h=CGImageGetHeight(source); CGRect n=self.normalizedCrop;
    CGRect pixels=CGRectIntersection(CGRectMake(0,0,w,h),CGRectIntegral(CGRectMake(n.origin.x*w,n.origin.y*h,n.size.width*w,n.size.height*h)));
    if(CGRectIsEmpty(pixels))return;
    CGImageRef cropped=CGImageCreateWithImageInRect(source,pixels); if(!cropped)return;
    UIImage *result=[UIImage imageWithCGImage:cropped scale:self.uprightImage.scale orientation:UIImageOrientationUp]; CGImageRelease(cropped);
    void (^done)(UIImage *)=self.completion;
    [self dismissViewControllerAnimated:YES completion:^{if(done)done(result);}];
}
- (void)cancel { [self dismissViewControllerAnimated:YES completion:nil]; }
@end
