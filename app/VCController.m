#import "VCController.h"
#import "VCCropController.h"
#import "../shared/VCStore.h"
#import "../shared/VCImageIO.h"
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
@interface VCController () <PHPickerViewControllerDelegate,UIScrollViewDelegate>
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
@property(nonatomic,strong) dispatch_queue_t worker; // small state transactions and edits
@property(nonatomic,strong) NSOperationQueue *importQueue;
@property(nonatomic,strong) NSOperationQueue *displayQueue;
@property(nonatomic,strong) NSOperationQueue *prepareQueue;
@property(nonatomic,strong) NSCache<NSString *,UIImage *> *imageCache;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSNumber *> *imageVersions;
@property(nonatomic,strong) NSDictionary *stateSnapshot;
@property(nonatomic,copy) NSArray<NSString *> *displayedIDs;
@property(nonatomic,assign) NSUInteger refreshGeneration;
@property(nonatomic,assign) NSUInteger renderGeneration;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSNumber *> *pendingThumbs;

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
    [super viewDidLoad];self.title=@"VCAM iOS 0.2.1";self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.worker=dispatch_queue_create("com.example.vcamios.state-edits",DISPATCH_QUEUE_SERIAL);
    self.importQueue=[NSOperationQueue new];self.importQueue.maxConcurrentOperationCount=2;
    self.importQueue.qualityOfService=NSQualityOfServiceUserInitiated;
    self.displayQueue=[NSOperationQueue new];self.displayQueue.maxConcurrentOperationCount=2;
    self.displayQueue.qualityOfService=NSQualityOfServiceUserInitiated;
    self.prepareQueue=[NSOperationQueue new];self.prepareQueue.maxConcurrentOperationCount=2;
    self.prepareQueue.qualityOfService=NSQualityOfServiceUtility;
    self.imageCache=[NSCache new];self.imageCache.totalCostLimit=20*1024*1024;
    self.imageVersions=[NSMutableDictionary dictionary];self.stateSnapshot=@{};
    self.pendingThumbs=[NSMutableDictionary dictionary];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Chọn ảnh" style:UIBarButtonItemStylePlain target:self action:@selector(choose)];
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal"] style:UIBarButtonItemStylePlain target:self action:@selector(menu)];
    self.enabled=[UISwitch new];self.multiple=[UISwitch new];
    [self.enabled addTarget:self action:@selector(switches) forControlEvents:UIControlEventValueChanged];
    [self.multiple addTarget:self action:@selector(switches) forControlEvents:UIControlEventValueChanged];
    self.target=[self button:@"Chọn app target" action:@selector(targets)];
    self.preview=[UIImageView new];self.preview.contentMode=UIViewContentModeScaleAspectFit;
    [self.preview.heightAnchor constraintEqualToConstant:280].active=YES;
    self.status=[UILabel new];self.status.numberOfLines=0;self.status.font=[UIFont systemFontOfSize:13];self.status.textColor=UIColor.secondaryLabelColor;
    self.thumbScroll=[UIScrollView new];self.thumbScroll.delegate=self;self.thumbs=[UIStackView new];self.thumbs.axis=UILayoutConstraintAxisHorizontal;self.thumbs.spacing=8;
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
- (void)updateBusyUI {
    self.enabled.enabled=!self.busy;self.multiple.enabled=!self.busy;self.target.enabled=!self.busy;
    self.navigationItem.rightBarButtonItem.enabled=!self.busy;
    if(self.busy)self.status.text=@"Đang xử lý ảnh…";
}
- (void)updateState:(void (^)(NSMutableDictionary *))block {
    dispatch_async(self.worker,^{
        BOOL ok=[VCStore update:block];
        dispatch_async(dispatch_get_main_queue(),^{
            if(!ok)[self message:@"Không lưu được cấu hình. Kiểm tra quyền thư mục VCAMIOS."];
            [self refresh];
        });
    });
}
- (void)switches {
    if(self.busy)return;
    BOOL enabled=self.enabled.on,multiple=self.multiple.on;
    [self updateState:^(NSMutableDictionary *state){state[@"enabled"]=@(enabled);state[@"multiple"]=@(multiple);}];
}
- (NSString *)cacheKey:(NSString *)identifier limit:(NSUInteger)limit {
    return [NSString stringWithFormat:@"%@:%@:%lu",identifier,self.imageVersions[identifier] ?: @0,(unsigned long)limit];
}
- (void)showDimensions:(NSDictionary *)dimensions count:(NSUInteger)count {
    if(self.busy)return;
    if(!count){self.status.text=@"Chọn ảnh để xem trước";return;}
    if(!dimensions){self.status.text=[NSString stringWithFormat:@"%lu ảnh · Đang tải xem trước…",(unsigned long)count];return;}
    double w=[dimensions[@"width"] doubleValue],h=[dimensions[@"height"] doubleValue];
    self.status.text=[NSString stringWithFormat:@"%lu ảnh · %@ · %.0f × %.0f\nChạm ảnh để bắt đầu từ ảnh đó; giữ để sắp xếp.",
        (unsigned long)count,w>h?@"Ngang":w<h?@"Dọc":@"Vuông",w,h];
}
- (void)refresh {
    // A refresh never reads image files, decodes pixels or waits for the store lock on main.
    [self updateBusyUI];NSUInteger request=++self.refreshGeneration;
    dispatch_async(self.worker,^{
        NSDictionary *state=[VCStore state];
        dispatch_async(dispatch_get_main_queue(),^{
            if(request!=self.refreshGeneration)return;
            [self renderState:state];
        });
    });
}
- (void)renderState:(NSDictionary *)state {
    self.stateSnapshot=state;NSArray<NSString *> *ids=state[@"images"] ?: @[];
    self.enabled.on=[state[@"enabled"] boolValue];self.multiple.on=[state[@"multiple"] boolValue];
    [self updateBusyUI];
    [self.target setTitle:[NSString stringWithFormat:@"Chọn app target · %lu app",(unsigned long)[state[@"targets"] count]] forState:UIControlStateNormal];
    if(!self.activeID || ![ids containsObject:self.activeID])self.activeID=ids.firstObject;
    [self.displayQueue cancelAllOperations];[self.pendingThumbs removeAllObjects];NSUInteger generation=++self.renderGeneration;
    BOOL changed=![self.displayedIDs isEqualToArray:ids];
    if(changed) {
        self.displayedIDs=nil;
        for(UIView *v in self.thumbs.arrangedSubviews){[self.thumbs removeArrangedSubview:v];[v removeFromSuperview];}
        for(NSUInteger index=0;index<ids.count;index++) {
            UIButton *button=[UIButton buttonWithType:UIButtonTypeCustom];button.tag=index;
            button.imageView.contentMode=UIViewContentModeScaleAspectFit;button.layer.borderWidth=2;
            button.accessibilityLabel=[NSString stringWithFormat:@"Ảnh %lu",(unsigned long)index+1];
            [button addTarget:self action:@selector(select:) forControlEvents:UIControlEventTouchUpInside];
            [button addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(order:)]];
            [button.widthAnchor constraintEqualToConstant:88].active=YES;[self.thumbs addArrangedSubview:button];
        }
        self.displayedIDs=[ids copy];
    }
    // Queue the active preview first. Thumbnails never use the 1600px output image.
    NSString *active=[self.activeID copy];
    self.preview.image=active?[self.imageCache objectForKey:[self cacheKey:active limit:1000]]:nil;
    [self showDimensions:nil count:ids.count];
    if(active) {
        NSString *key=[self cacheKey:active limit:1000];
        [self.displayQueue addOperationWithBlock:^{@autoreleasepool {
            NSURL *url=[VCStore imageURLForID:active];NSDictionary *dimensions=VCImageDimensions(url);
            UIImage *image=[self.imageCache objectForKey:key];
            if(!image){CGImageRef cg=VCCreateThumbnail(url,1000);if(cg){image=[UIImage imageWithCGImage:cg];CGImageRelease(cg);
                [self.imageCache setObject:image forKey:key cost:(NSUInteger)(image.size.width*image.size.height*4)];}}
            dispatch_async(dispatch_get_main_queue(),^{
                if(generation!=self.renderGeneration || ![active isEqualToString:self.activeID])return;
                self.preview.image=image;[self showDimensions:dimensions count:ids.count];
            });
        }}];
    }
    [ids enumerateObjectsUsingBlock:^(NSString *identifier,NSUInteger index,BOOL *stop){
        UIButton *button=(UIButton *)self.thumbs.arrangedSubviews[index];
        button.layer.borderColor=[identifier isEqualToString:active]?UIColor.systemBlueColor.CGColor:UIColor.separatorColor.CGColor;
    }];
    [self loadVisibleThumbnails];
}
- (BOOL)thumbnailIsVisible:(NSUInteger)index {
    CGFloat width=MAX(self.thumbScroll.bounds.size.width,self.view.bounds.size.width-32);
    CGFloat left=MAX(0,self.thumbScroll.contentOffset.x-192),right=self.thumbScroll.contentOffset.x+width+192;
    return (index+1)*96>=left && index*96<=right;
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if(scrollView==self.thumbScroll)[self loadVisibleThumbnails];
}
- (void)loadVisibleThumbnails {
    if(self.displayedIDs.count!=self.thumbs.arrangedSubviews.count)return;
    NSUInteger generation=self.renderGeneration;
    [self.displayedIDs enumerateObjectsUsingBlock:^(NSString *identifier,NSUInteger index,BOOL *stop){
        UIButton *button=(UIButton *)self.thumbs.arrangedSubviews[index];
        if(![self thumbnailIsVisible:index]){[button setImage:nil forState:UIControlStateNormal];return;}
        NSString *key=[self cacheKey:identifier limit:256];
        UIImage *cached=[self.imageCache objectForKey:key];[button setImage:cached forState:UIControlStateNormal];
        if(cached || self.pendingThumbs[key])return;
        self.pendingThumbs[key]=@(generation);
        [self.displayQueue addOperationWithBlock:^{@autoreleasepool {
            CGImageRef cg=VCCreateThumbnail([VCStore imageURLForID:identifier],256);
            UIImage *image=cg?[UIImage imageWithCGImage:cg]:nil;if(cg)CGImageRelease(cg);
            if(image)[self.imageCache setObject:image forKey:key cost:(NSUInteger)(image.size.width*image.size.height*4)];
            dispatch_async(dispatch_get_main_queue(),^{
                if(generation!=self.renderGeneration)return;
                [self.pendingThumbs removeObjectForKey:key];
                if([self thumbnailIsVisible:index])[button setImage:image forState:UIControlStateNormal];
            });
        }}];
    }];
}
- (void)select:(UIButton *)button {
    if(self.busy)return;NSArray *ids=self.stateSnapshot[@"images"];
    NSInteger index=button.tag;if(index<0 || (NSUInteger)index>=ids.count)return;
    NSString *identifier=ids[index];self.activeID=identifier;
    [self updateState:^(NSMutableDictionary *state){
        NSUInteger current=[state[@"images"] indexOfObject:identifier];
        if(current==NSNotFound)return;
        state[@"start"]=@(current);state[@"cursors"]=@{};
    }];
}
- (void)choose {
    if(self.busy)return;
    if(self.multiple.on && [self.stateSnapshot[@"images"] count]) {
        UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Chọn ảnh" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"Thêm vào cuối" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[self picker:YES];}]];
        [a addAction:[UIAlertAction actionWithTitle:@"Thay toàn bộ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[self picker:NO];}]];
        [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
    } else [self picker:NO];
}
- (void)picker:(BOOL)append {
    self.append=append;PHPickerConfiguration *config=[[PHPickerConfiguration alloc] initWithPhotoLibrary:PHPhotoLibrary.sharedPhotoLibrary];
    config.preferredAssetRepresentationMode=PHPickerConfigurationAssetRepresentationModeCurrent;
    config.filter=PHPickerFilter.imagesFilter;config.selectionLimit=self.multiple.on?0:1;config.selection=PHPickerConfigurationSelectionOrdered;
    PHPickerViewController *picker=[[PHPickerViewController alloc] initWithConfiguration:config];picker.delegate=self;[self presentViewController:picker animated:YES completion:nil];
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    if(!results.count){[picker dismissViewControllerAnimated:YES completion:nil];return;}
    self.busy=YES;[self updateBusyUI];[self.prepareQueue cancelAllOperations];
    [picker dismissViewControllerAnimated:YES completion:nil];
    BOOL append=self.append;CFAbsoluteTime started=CFAbsoluteTimeGetCurrent();
    // Create a private staging directory on the store volume before requesting files.
    dispatch_async(self.worker,^{
        NSString *staging=[[[VCStore directory] stringByAppendingPathComponent:@".incoming"]
            stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        BOOL ready=[[NSFileManager defaultManager] createDirectoryAtPath:staging withIntermediateDirectories:YES
            attributes:@{NSFilePosixPermissions:@0700} error:nil];
        if(!ready){dispatch_async(dispatch_get_main_queue(),^{self.busy=NO;[self refresh];[self message:@"Không tạo được thư mục nhập ảnh."];});return;}
        NSMutableArray *slots=[NSMutableArray array];
        for(NSUInteger i=0;i<results.count;i++)[slots addObject:NSNull.null];
        dispatch_group_t group=dispatch_group_create();
        for(NSUInteger index=0;index<results.count;index++) {
            NSItemProvider *provider=results[index].itemProvider;
            dispatch_group_enter(group);
            // Two requests/copies at a time. This dedicated queue never serves provider callbacks.
            [self.importQueue addOperationWithBlock:^{@autoreleasepool {
                dispatch_semaphore_t done=dispatch_semaphore_create(0);
                [provider loadFileRepresentationForTypeIdentifier:@"public.image" completionHandler:^(NSURL *url,NSError *error){@autoreleasepool {
                    @try {
                        if(error || !url)return;
                        NSDictionary *attrs=[[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
                        unsigned long long bytes=[attrs[NSFileSize] unsignedLongLongValue];
                        if(![attrs[NSFileType] isEqual:NSFileTypeRegular] || !bytes || bytes>64ULL*1024*1024)return;
                        NSString *identifier=NSUUID.UUID.UUIDString;
                        NSString *path=[staging stringByAppendingPathComponent:identifier];
                        // Apple's temporary URL expires when this callback returns: copy HERE, not later.
                        if(![[NSFileManager defaultManager] copyItemAtURL:url toURL:[NSURL fileURLWithPath:path] error:nil])return;
                        if(!VCImageDimensions([NSURL fileURLWithPath:path])) {
                            [[NSFileManager defaultManager] removeItemAtPath:path error:nil];return;
                        }
                        @synchronized(slots){slots[index]=@{@"id":identifier,@"path":path};}
                    } @finally {dispatch_semaphore_signal(done);}
                }}];
                dispatch_semaphore_wait(done,DISPATCH_TIME_FOREVER);
                dispatch_group_leave(group);
            }}];
        }
        dispatch_group_notify(group,self.worker,^{
            NSMutableArray<NSDictionary *> *entries=[NSMutableArray array];
            @synchronized(slots){for(id slot in slots)if([slot isKindOfClass:NSDictionary.class])[entries addObject:slot];}
            BOOL saved=entries.count && [VCStore commitImportedFiles:entries append:append];
            [[NSFileManager defaultManager] removeItemAtPath:staging error:nil];
            NSArray *allIDs=saved?([VCStore state][@"images"] ?: @[]):@[];
            NSArray *warmIDs=[allIDs subarrayWithRange:NSMakeRange(0,MIN((NSUInteger)2,allIDs.count))];
            NSLog(@"[VCAM_IOS] import files=%lu saved=%lu seconds=%.3f (no JPEG conversion)",
                (unsigned long)results.count,(unsigned long)(saved?entries.count:0),CFAbsoluteTimeGetCurrent()-started);
            dispatch_async(dispatch_get_main_queue(),^{
                self.busy=NO;if(saved)self.activeID=entries.firstObject[@"id"];
                [self refresh];
                [self message:[NSString stringWithFormat:@"Nhận %lu ảnh · Lưu %lu ảnh",(unsigned long)results.count,(unsigned long)(saved?entries.count:0)]];
                // Prefetch at most the first two sequence images, never recompress the whole batch.
                // Other images are normalized lazily on first use. Failure keeps the source for retry.
                for(NSString *identifier in warmIDs) {
                    [self.prepareQueue addOperationWithBlock:^{@autoreleasepool {
                        CFAbsoluteTime begin=CFAbsoluteTimeGetCurrent();BOOL ready=[VCStore dataForID:identifier].length>0;
                        NSLog(@"[VCAM_IOS] JPEG prepare ready=%d seconds=%.3f",ready,CFAbsoluteTimeGetCurrent()-begin);
                    }}];
                }
            });
        });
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
    VCTargets *controller=[VCTargets new];controller.apps=list;controller.selected=[NSMutableSet setWithArray:self.stateSnapshot[@"targets"] ?: @[]];
    controller.completion=^(NSArray *selected){[self updateState:^(NSMutableDictionary *s){s[@"targets"]=selected;s[@"cursors"]=@{};}];};
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:controller] animated:YES completion:nil];
}
- (void)manualTarget {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Bundle ID app target" message:@"Danh sách app chưa đọc được. Nhập bundle ID đúng của bản đã cài, không nhập App Store ID." preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *field){field.placeholder=@"com.company.application";field.autocapitalizationType=UITextAutocapitalizationTypeNone;field.autocorrectionType=UITextAutocorrectionTypeNo;}];
    [a addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){NSString *identifier=[a.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(identifier.length && ![identifier hasPrefix:@"com.apple."])[self updateState:^(NSMutableDictionary *s){s[@"targets"]=@[identifier];s[@"cursors"]=@{};}];}]];
    [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
- (void)finishEdit:(BOOL)ok identifier:(NSString *)identifier {
    self.busy=NO;
    if(ok)self.imageVersions[identifier]=@([self.imageVersions[identifier] unsignedIntegerValue]+1);
    [self refresh];if(!ok)[self message:@"Không lưu được ảnh chỉnh sửa."];
}
- (void)persist:(UIImage *)image identifier:(NSString *)identifier {
    if(self.busy||!image||!identifier)return;self.busy=YES;[self updateBusyUI];
    dispatch_async(self.worker,^{@autoreleasepool {
        BOOL ok=[VCStore saveImage:UIImageJPEGRepresentation(image,.9) identifier:identifier];
        dispatch_async(dispatch_get_main_queue(),^{[self finishEdit:ok identifier:identifier];});
    }});
}
- (void)transform:(UIImage *(^)(UIImage *image))block {
    if(self.busy || !self.activeID)return;
    NSString *identifier=[self.activeID copy];self.busy=YES;[self updateBusyUI];
    dispatch_async(self.worker,^{@autoreleasepool {
        UIImage *image=[UIImage imageWithData:[VCStore dataForID:identifier]];
        UIImage *result=image?block(image):nil;
        BOOL ok=result && [VCStore saveImage:UIImageJPEGRepresentation(result,.9) identifier:identifier];
        dispatch_async(dispatch_get_main_queue(),^{[self finishEdit:ok identifier:identifier];});
    }});
}
- (void)rotate {
    [self transform:^UIImage *(UIImage *image){
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(image.size.height,image.size.width),YES,1);
        CGContextRef ctx=UIGraphicsGetCurrentContext();CGContextTranslateCTM(ctx,image.size.height,0);CGContextRotateCTM(ctx,M_PI_2);
        [image drawInRect:CGRectMake(0,0,image.size.width,image.size.height)];
        UIImage *result=UIGraphicsGetImageFromCurrentImageContext();UIGraphicsEndImageContext();return result;
    }];
}
- (void)mirror {
    [self transform:^UIImage *(UIImage *image){
        UIGraphicsBeginImageContextWithOptions(image.size,YES,1);CGContextRef ctx=UIGraphicsGetCurrentContext();
        CGContextTranslateCTM(ctx,image.size.width,0);CGContextScaleCTM(ctx,-1,1);
        [image drawInRect:CGRectMake(0,0,image.size.width,image.size.height)];
        UIImage *result=UIGraphicsGetImageFromCurrentImageContext();UIGraphicsEndImageContext();return result;
    }];
}
- (void)crop {
    if(self.busy || !self.activeID)return;
    NSString *identifier=[self.activeID copy];self.busy=YES;[self updateBusyUI];
    dispatch_async(self.worker,^{@autoreleasepool {
        UIImage *image=[UIImage imageWithData:[VCStore dataForID:identifier]];
        dispatch_async(dispatch_get_main_queue(),^{
            self.busy=NO;[self refresh];if(!image){[self message:@"Không đọc được ảnh để cắt."];return;}
            VCCropController *controller=[VCCropController new];controller.image=image;
            controller.completion=^(UIImage *result){[self persist:result identifier:identifier];};
            [self presentViewController:[[UINavigationController alloc] initWithRootViewController:controller] animated:YES completion:nil];
        });
    }});
}
- (void)order:(UILongPressGestureRecognizer *)gesture {
    if(self.busy||gesture.state!=UIGestureRecognizerStateBegan)return;
    NSInteger index=gesture.view.tag;NSArray *ids=self.stateSnapshot[@"images"];if(index<0 || (NSUInteger)index>=ids.count)return;NSString *identifier=ids[index];
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Sắp xếp ảnh" message:nil preferredStyle:UIAlertControllerStyleAlert];
    NSArray *titles=@[@"Đưa lên trước",@"Đưa xuống sau",@"Xóa ảnh"];
    for(NSUInteger action=0;action<titles.count;action++)[a addAction:[UIAlertAction actionWithTitle:titles[action] style:action==2?UIAlertActionStyleDestructive:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
        [self updateState:^(NSMutableDictionary *s){NSMutableArray *list=[s[@"images"] mutableCopy];NSUInteger i=[list indexOfObject:identifier];if(i==NSNotFound)return;
            if(action==0&&i>0)[list exchangeObjectAtIndex:i withObjectAtIndex:i-1];else if(action==1&&i+1<list.count)[list exchangeObjectAtIndex:i withObjectAtIndex:i+1];else if(action==2)[list removeObjectAtIndex:i];s[@"images"]=list;s[@"start"]=@0;s[@"cursors"]=@{};}];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
- (void)menu {
    if(self.busy)return;UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Tùy chọn" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Bắt đầu lại từ ảnh 1" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[self updateState:^(NSMutableDictionary *s){s[@"start"]=@0;s[@"cursors"]=@{};}];}]];
    [a addAction:[UIAlertAction actionWithTitle:@"Xóa toàn bộ ảnh" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){
        [self updateState:^(NSMutableDictionary *s){s[@"images"]=@[];s[@"start"]=@0;s[@"cursors"]=@{};}];}]];
    [a addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
@end
