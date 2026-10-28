#import "VCCropController.h"
@interface VCCropController ()
@property(nonatomic,strong) UIImageView *preview;
@property(nonatomic,strong) UIView *selection;
@property(nonatomic,strong) UISlider *widthSlider;
@property(nonatomic,strong) UISlider *heightSlider;
@property(nonatomic,assign) CGRect imageRect;
@property(nonatomic,assign) CGPoint center;
@end
@implementation VCCropController
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"Cắt ảnh";self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.center=CGPointMake(.5,.5);
    self.preview=[UIImageView new];self.preview.image=self.image;self.preview.contentMode=UIViewContentModeScaleAspectFit;
    self.preview.userInteractionEnabled=YES;
    self.selection=[UIView new];self.selection.layer.borderColor=UIColor.systemBlueColor.CGColor;self.selection.layer.borderWidth=2;
    [self.preview addSubview:self.selection];
    [self.preview addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    self.widthSlider=[UISlider new];self.heightSlider=[UISlider new];
    for(UISlider *s in @[self.widthSlider,self.heightSlider]) {s.minimumValue=.1;s.maximumValue=1;s.value=.85;[s addTarget:self action:@selector(changed) forControlEvents:UIControlEventValueChanged];}
    UILabel *help=[UILabel new];help.text=@"Kéo khung để chọn vùng. Hai thanh chỉnh rộng và cao.";help.numberOfLines=0;
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[self.preview,help,self.widthSlider,self.heightSlider]];
    stack.axis=UILayoutConstraintAxisVertical;stack.spacing=12;stack.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],[stack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-16],[self.preview.heightAnchor constraintGreaterThanOrEqualToConstant:200]]];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Lưu" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Hủy" style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
}
- (void)viewDidLayoutSubviews {[super viewDidLayoutSubviews];[self changed];}
- (void)changed {
    CGSize b=self.preview.bounds.size,i=self.image.size;if(i.width<=0||i.height<=0)return;
    CGFloat scale=MIN(b.width/i.width,b.height/i.height);CGSize d=CGSizeMake(i.width*scale,i.height*scale);
    self.imageRect=CGRectMake((b.width-d.width)/2,(b.height-d.height)/2,d.width,d.height);
    CGFloat w=self.widthSlider.value,h=self.heightSlider.value;
    self.center=CGPointMake(MAX(w/2,MIN(1-w/2,self.center.x)),MAX(h/2,MIN(1-h/2,self.center.y)));
    self.selection.frame=CGRectMake(self.imageRect.origin.x+(self.center.x-w/2)*d.width,
        self.imageRect.origin.y+(self.center.y-h/2)*d.height,w*d.width,h*d.height);
}
- (void)pan:(UIPanGestureRecognizer *)gesture {
    CGPoint delta=[gesture translationInView:self.preview];if(self.imageRect.size.width<=0||self.imageRect.size.height<=0)return;
    self.center=CGPointMake(self.center.x+delta.x/self.imageRect.size.width,self.center.y+delta.y/self.imageRect.size.height);
    [gesture setTranslation:CGPointZero inView:self.preview];[self changed];
}
- (void)save {
    if(self.imageRect.size.width<=0)return;
    CGRect r=self.selection.frame;
    CGFloat w=CGImageGetWidth(self.image.CGImage),h=CGImageGetHeight(self.image.CGImage);
    CGRect pixels=CGRectMake((r.origin.x-self.imageRect.origin.x)/self.imageRect.size.width*w,
        (r.origin.y-self.imageRect.origin.y)/self.imageRect.size.height*h,r.size.width/self.imageRect.size.width*w,r.size.height/self.imageRect.size.height*h);
    pixels=CGRectIntersection(CGRectMake(0,0,w,h),CGRectIntegral(pixels));if(CGRectIsEmpty(pixels))return;
    CGImageRef crop=CGImageCreateWithImageInRect(self.image.CGImage,pixels);
    if(!crop)return;UIImage *image=[UIImage imageWithCGImage:crop];CGImageRelease(crop);
    if(self.completion)self.completion(image);[self dismissViewControllerAnimated:YES completion:nil];
}
- (void)cancel {[self dismissViewControllerAnimated:YES completion:nil];}
@end
