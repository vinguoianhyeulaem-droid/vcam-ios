#import "VCController.h"
#import "VCCropController.h"
#import "../shared/VCStore.h"
#import <PhotosUI/PhotosUI.h>
#import <ImageIO/ImageIO.h>
#import <objc/message.h>
@interface VCTargets : UITableViewController
@property(nonatomic,strong) NSArray<NSDictionary *> *apps;
@property(nonatomic,strong) NSMutableSet<NSString *> *selected;
@property(nonatomic,copy) void (^completion)(NSArray *targets);
@end
@implementation VCTargets
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"Chọn app target";
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Lưu" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Hủy" style:UIBarButtonItemStylePlain target:self action:@selector(cancel)];
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section{return self.apps.count;}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];NSDictionary *app=self.apps[path.row];
    cell.textLabel.text=app[@"name"];cell.detailTextLabel.text=app[@"bundle"];
    cell.accessoryType=[self.selected containsObject:app[@"bundle"]]?UITableViewCellAccessoryCheckmark:UITableViewCellAccessoryNone;return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    NSString *identifier=self.apps[path.row][@"bundle"];
    if([self.selected containsObject:identifier])[self.selected removeObject:identifier];else[self.selected addObject:identifier];
    [tableView reloadRowsAtIndexPaths:@[path] withRowAnimation:UITableViewRowAnimationNone];
}
- (void)save {if(self.completion)self.completion([self.selected.allObjects sortedArrayUsingSelector:@selector(compare:)]);[self cancel];}
- (void)cancel {[self dismissViewControllerAnimated:YES completion:nil];}
@end
@interface VCController () <PHPickerViewControllerDelegate>
@property(nonatomic,strong) UISwitch *enabled;
@property(nonatomic,strong) UISwitch *multiple;
@property(nonatomic,strong) UIButton *target;
@property(nonatomic,strong) UIImageView *preview;
@property(nonatomic,strong) UIScrollView *thumbScroll;
@property(nonatomic,strong) UIStackView *thumbs;
@property(nonatomic,strong) UILabel *status;
@property(nonatomic,copy) NSString *activeID;
@property(nonatomic,assign) BOOL busy;
@property(nonatomic,assign) BOOL append;
@property(nonatomic,strong) dispatch_queue_t worker;
@end
@implementation VCController
- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:title forState:UIControlStateNormal];[b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];return b;
}
- (UIStackView *)row:(NSString *)text control:(UIView *)control {
    UILabel *label=[UILabel new];label.text=text;UIStackView *row=[[UIStackView alloc] initWithArrangedSubviews:@[label,control]];
    row.axis=UILayoutConstraintAxisHorizontal;row.alignment=UIStackViewAlignmentCenter;[label setContentHuggingPriority:100 forAxis:UILayoutConstraintAxisHorizontal];
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:48].active=YES;return row;
}
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"VCAM iOS 0.2.0";self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.worker=dispatch_queue_create("com.example.vcamios.images",DISPATCH_QUEUE_SERIAL);
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Chọn ảnh" style:UIBarButtonItemStylePlain target:self action:@selector(choose)];
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal"] style:UIBarButtonItemStylePlain target:self action:@selector(menu)];
    self.enabled=[UISwitch new];self.multiple=[UISwitch new];
    [self.enabled addTarget:self action:@selector(switches) forControlEvents:UIControlEventValueChanged];
    [self.multiple addTarget:self action:@selector(switches) forControlEvents:UIControlEventValueChanged];
    self.target=[self button:@"Chọn app target" action:@selector(targets)];
    self.preview=[UIImageView new];self.preview.contentMode=UIViewContentModeScaleAspectFit;
    [self.preview.heightAnchor constraintEqualToConstant:280].active=YES;
    self.status=[UILabel new];self.status.numberOfLines=0;self.status.font=[UIFont systemFontOfSize:13];self.status.textColor=UIColor.secondaryLabelColor;
    self.thumbScroll=[UIScrollView new];self.thumbs=[UIStackView new];self.thumbs.axis=UILayoutConstraintAxisHorizontal;self.thumbs.spacing=8;
    self.thumbs.translatesAutoresizingMaskIntoConstraints=NO;[self.thumbScroll addSubview:self.thumbs];
    [NSLayoutConstraint activateConstraints:@[[self.thumbScroll.heightAnchor constraintEqualToConstant:100],
        [self.thumbs.topAnchor constraintEqualToAnchor:self.thumbScroll.contentLayoutGuide.topAnchor],
        [self.thumbs.bottomAnchor constraintEqualToAnchor:self.thumbScroll.contentLayoutGuide.bottomAnchor],
        [self.thumbs.leadingAnchor constraintEqualToAnchor:self.thumbScroll.contentLayoutGuide.leadingAnchor],
        [self.thumbs.trailingAnchor constraintEqualToAnchor:self.thumbScroll.contentLayoutGuide.trailingAnchor],
        [self.thumbs.heightAnchor constraintEqualToAnchor:self.thumbScroll.frameLayoutGuide.heightAnchor]]];
    UIStackView *edits=[[UIStackView alloc] initWithArrangedSubviews:@[[self button:@"Xoay" action:@selector(rotate)],
        [self button:@"Lật" action:@selector(mirror)],[self button:@"Cắt" action:@selector(crop)]]];edits.distribution=UIStackViewDistributionFillEqually;
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[[self row:@"Bật ứng dụng" control:self.enabled],
        [self row:@"Chọn nhiều ảnh" control:self.multiple],self.target,self.status,self.preview,self.thumbScroll,edits]];
    stack.axis=UILayoutConstraintAxisVertical;stack.spacing=12;stack.translatesAutoresizingMaskIntoConstraints=NO;
    UIScrollView *scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;[self.view addSubview:scroll];[scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],[stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],[stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],[stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32]]];
    [self refresh];
}
- (void)viewWillAppear:(BOOL)animated {[super viewWillAppear:animated];if(!self.busy)[self refresh];}
- (void)message:(NSString *)text {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"VCAM" message:text preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:alert animated:YES completion:nil];
}
- (void)switches {
    if(self.busy)return;
    BOOL ok=[VCStore update:^(NSMutableDictionary *s){s[@"enabled"]=@(self.enabled.on);s[@"multiple"]=@(self.multiple.on);}];
    if(!ok)[self message:@"Không lưu được cấu hình. Kiểm tra quyền thư mục VCAMIOS."];[self refresh];
}
- (void)refresh {
    NSDictionary *state=[VCStore state];NSArray *ids=state[@"images"] ?: @[];
    self.enabled.on=[state[@"enabled"] boolValue];self.multiple.on=[state[@"multiple"] boolValue];
    self.enabled.enabled=!self.busy;self.multiple.enabled=!self.busy;self.target.enabled=!self.busy;
    self.navigationItem.rightBarButtonItem.enabled=!self.busy;
    [self.target setTitle:[NSString stringWithFormat:@"Chọn app target · %lu app",(unsigned long)[state[@"targets"] count]] forState:UIControlStateNormal];
    if(![ids containsObject:self.activeID])self.activeID=ids.firstObject;
    UIImage *chosen=[UIImage imageWithData:[VCStore dataForID:self.activeID]];self.preview.image=chosen;
    self.status.text=self.busy?@"Đang lưu ảnh…":ids.count?[NSString stringWithFormat:@"%lu ảnh · %@ · %.0f × %.0f\nChạm ảnh để bắt đầu từ ảnh đó; giữ để sắp xếp.",(unsigned long)ids.count,
        chosen.size.width>chosen.size.height?@"Ngang":chosen.size.width<chosen.size.height?@"Dọc":@"Vuông",chosen.size.width,chosen.size.height]:@"Chọn ảnh để xem trước";
    for(UIView *v in self.thumbs.arrangedSubviews){[self.thumbs removeArrangedSubview:v];[v removeFromSuperview];}
    [ids enumerateObjectsUsingBlock:^(NSString *identifier,NSUInteger index,BOOL *stop){
        UIButton *b=[UIButton buttonWithType:UIButtonTypeCustom];b.tag=index;
        UIImage *image=[UIImage imageWithData:[VCStore dataForID:identifier]];
        [b setImage:image forState:UIControlStateNormal];b.imageView.contentMode=UIViewContentModeScaleAspectFit;
        b.layer.borderColor=[identifier isEqualToString:self.activeID]?UIColor.systemBlueColor.CGColor:UIColor.separatorColor.CGColor;b.layer.borderWidth=2;
        b.accessibilityLabel=[NSString stringWithFormat:@"Ảnh %lu",(unsigned long)index+1];
        [b addTarget:self action:@selector(select:) forControlEvents:UIControlEventTouchUpInside];
        [b addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(order:)]];
        [b.widthAnchor constraintEqualToConstant:88].active=YES;[self.thumbs addArrangedSubview:b];
    }];
}
- (void)select:(UIButton *)button {
    if(self.busy)return;NSArray *ids=[VCStore state][@"images"];if(button.tag>=ids.count)return;
    self.activeID=ids[button.tag];[VCStore update:^(NSMutableDictionary *s){s[@"start"]=@(button.tag);s[@"cursors"]=@{};}];[self refresh];
}
- (void)choose {
    if(self.busy)return;
    if(self.multiple.on && [[VCStore state][@"images"] count]) {
        UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Chọn ảnh" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Thêm vào cuối" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[self picker:YES];}]];
        [a addAction:[UIAlertAction actionWithTitle:@"Thay toàn bộ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[self picker:NO];}]];
        [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
    } else [self picker:NO];
}
- (void)picker:(BOOL)append {
    self.append=append;PHPickerConfiguration *config=[[PHPickerConfiguration alloc] initWithPhotoLibrary:PHPhotoLibrary.sharedPhotoLibrary];
    config.filter=PHPickerFilter.imagesFilter;config.selectionLimit=self.multiple.on?0:1;config.selection=PHPickerConfigurationSelectionOrdered;
    PHPickerViewController *picker=[[PHPickerViewController alloc] initWithConfiguration:config];picker.delegate=self;[self presentViewController:picker animated:YES completion:nil];
}
- (NSData *)normalizedData:(NSData *)data {
    if(!data.length||data.length>64*1024*1024)return nil;
    CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL);if(!source)return nil;
    CGImageRef thumb=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)@{
        (NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (NSString *)kCGImageSourceThumbnailMaxPixelSize:@1600});CFRelease(source);if(!thumb)return nil;
    UIImage *image=[UIImage imageWithCGImage:thumb];CGImageRelease(thumb);return UIImageJPEGRepresentation(image,.9);
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];if(!results.count)return;
    self.busy=YES;[self refresh];BOOL append=self.append;
    NSMutableArray *slots=[NSMutableArray array];for(NSUInteger i=0;i<results.count;i++)[slots addObject:NSNull.null];
    dispatch_group_t group=dispatch_group_create();
    for(NSUInteger i=0;i<results.count;i++) {
        dispatch_group_enter(group);
        [results[i].itemProvider loadDataRepresentationForTypeIdentifier:@"public.image" completionHandler:^(NSData *data,NSError *error){
            dispatch_async(self.worker,^{@autoreleasepool{
                NSData *jpeg=error?nil:[self normalizedData:data];NSString *identifier=NSUUID.UUID.UUIDString;
                if(jpeg && [VCStore saveImage:jpeg identifier:identifier])slots[i]=identifier;
                dispatch_group_leave(group);
            }});
        }];
    }
    dispatch_group_notify(group,self.worker,^{
        NSMutableArray *added=[NSMutableArray array];for(id value in slots)if([value isKindOfClass:NSString.class])[added addObject:value];
        BOOL saved=NO;
        if(added.count)saved=[VCStore update:^(NSMutableDictionary *s){NSMutableArray *list=append?[s[@"images"] mutableCopy]:[NSMutableArray array];[list addObjectsFromArray:added];s[@"images"]=list;s[@"start"]=@0;s[@"cursors"]=@{};}];
        dispatch_async(dispatch_get_main_queue(),^{self.busy=NO;if(saved)self.activeID=added.firstObject;[self refresh];
            [self message:[NSString stringWithFormat:@"Nhận %lu ảnh · Lưu %lu ảnh",(unsigned long)results.count,(unsigned long)(saved?added.count:0)]];});
    });
}
- (void)targets {
    if(self.busy)return;
    Class workspace=NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSelector=NSSelectorFromString(@"defaultWorkspace"),allSelector=NSSelectorFromString(@"allApplications");
    NSMutableArray *list=[NSMutableArray array];
    if([workspace respondsToSelector:defaultSelector]) {
        id instance=((id(*)(id,SEL))objc_msgSend)(workspace,defaultSelector);
        NSArray *apps=[instance respondsToSelector:allSelector]?((id(*)(id,SEL))objc_msgSend)(instance,allSelector):@[];
        for(id proxy in apps) {
            SEL bid=NSSelectorFromString(@"bundleIdentifier"),label=NSSelectorFromString(@"localizedName");
            if(![proxy respondsToSelector:bid])continue;NSString *identifier=((id(*)(id,SEL))objc_msgSend)(proxy,bid);
            if(!identifier.length||[identifier hasPrefix:@"com.apple."]||[identifier isEqualToString:@"com.example.vcamios.app"])continue;
            NSString *name=[proxy respondsToSelector:label]?((id(*)(id,SEL))objc_msgSend)(proxy,label):identifier;
            [list addObject:@{@"bundle":identifier,@"name":name ?: identifier}];
        }
    }
    if(!list.count){[self manualTarget];return;}
    [list sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];}];
    VCTargets *controller=[VCTargets new];controller.apps=list;controller.selected=[NSMutableSet setWithArray:[VCStore state][@"targets"] ?: @[]];
    controller.completion=^(NSArray *selected){[VCStore update:^(NSMutableDictionary *s){s[@"targets"]=selected;s[@"cursors"]=@{};}];[self refresh];};
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:controller] animated:YES completion:nil];
}
- (void)manualTarget {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Bundle ID app target" message:@"Danh sách app chưa đọc được. Nhập bundle ID đúng của bản đã cài, không nhập App Store ID." preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *field){field.placeholder=@"com.company.application";field.autocapitalizationType=UITextAutocapitalizationTypeNone;field.autocorrectionType=UITextAutocorrectionTypeNo;}];
    [a addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){NSString *identifier=[a.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(identifier.length && ![identifier hasPrefix:@"com.apple."])[VCStore update:^(NSMutableDictionary *s){s[@"targets"]=@[identifier];s[@"cursors"]=@{};}];[self refresh];}]];
    [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
- (void)persist:(UIImage *)image identifier:(NSString *)identifier {
    if(self.busy||!image||!identifier)return;self.busy=YES;[self refresh];
    dispatch_async(self.worker,^{BOOL ok=[VCStore saveImage:UIImageJPEGRepresentation(image,.9) identifier:identifier];
        dispatch_async(dispatch_get_main_queue(),^{self.busy=NO;[self refresh];if(!ok)[self message:@"Không lưu được ảnh chỉnh sửa."];});});
}
- (UIImage *)current {return [UIImage imageWithData:[VCStore dataForID:self.activeID]];}
- (void)rotate {
    if(self.busy)return;UIImage *image=[self current];if(!image)return;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(image.size.height,image.size.width),YES,1);
    CGContextRef ctx=UIGraphicsGetCurrentContext();CGContextTranslateCTM(ctx,image.size.height,0);CGContextRotateCTM(ctx,M_PI_2);
    [image drawInRect:CGRectMake(0,0,image.size.width,image.size.height)];UIImage *result=UIGraphicsGetImageFromCurrentImageContext();UIGraphicsEndImageContext();[self persist:result identifier:self.activeID];
}
- (void)mirror {
    if(self.busy)return;UIImage *image=[self current];if(!image)return;
    UIGraphicsBeginImageContextWithOptions(image.size,YES,1);CGContextRef ctx=UIGraphicsGetCurrentContext();
    CGContextTranslateCTM(ctx,image.size.width,0);CGContextScaleCTM(ctx,-1,1);[image drawInRect:CGRectMake(0,0,image.size.width,image.size.height)];
    UIImage *result=UIGraphicsGetImageFromCurrentImageContext();UIGraphicsEndImageContext();[self persist:result identifier:self.activeID];
}
- (void)crop {
    if(self.busy)return;UIImage *image=[self current];if(!image)return;NSString *identifier=self.activeID;
    VCCropController *c=[VCCropController new];c.image=image;c.completion=^(UIImage *result){[self persist:result identifier:identifier];};
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:c] animated:YES completion:nil];
}
- (void)order:(UILongPressGestureRecognizer *)gesture {
    if(self.busy||gesture.state!=UIGestureRecognizerStateBegan)return;
    NSInteger index=gesture.view.tag;NSArray *ids=[VCStore state][@"images"];if(index>=ids.count)return;NSString *identifier=ids[index];
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Sắp xếp ảnh" message:nil preferredStyle:UIAlertControllerStyleAlert];
    NSArray *titles=@[@"Đưa lên trước",@"Đưa xuống sau",@"Xóa ảnh"];
    for(NSUInteger action=0;action<titles.count;action++)[a addAction:[UIAlertAction actionWithTitle:titles[action] style:action==2?UIAlertActionStyleDestructive:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
        [VCStore update:^(NSMutableDictionary *s){NSMutableArray *list=[s[@"images"] mutableCopy];NSUInteger i=[list indexOfObject:identifier];if(i==NSNotFound)return;
            if(action==0&&i>0)[list exchangeObjectAtIndex:i withObjectAtIndex:i-1];else if(action==1&&i+1<list.count)[list exchangeObjectAtIndex:i withObjectAtIndex:i+1];else if(action==2)[list removeObjectAtIndex:i];s[@"images"]=list;s[@"start"]=@0;s[@"cursors"]=@{};}];[self refresh];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
- (void)menu {
    if(self.busy)return;UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Tùy chọn" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Bắt đầu lại từ ảnh 1" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[VCStore update:^(NSMutableDictionary *s){s[@"start"]=@0;s[@"cursors"]=@{};}];}]];
    [a addAction:[UIAlertAction actionWithTitle:@"Xóa toàn bộ ảnh" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){
        [VCStore update:^(NSMutableDictionary *s){s[@"images"]=@[];s[@"start"]=@0;s[@"cursors"]=@{};}];[self refresh];}]];
    [a addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
@end
