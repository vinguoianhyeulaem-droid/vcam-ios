#import "VCController.h"
#import "VCCropController.h"
#import "VCGridGeometry.h"
#import "../shared/VCStore.h"
#import "../shared/VCPreviewSignal.h"
#import "../shared/VCImageIO.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <ImageIO/ImageIO.h>
#import <objc/message.h>
// Kích thước tối đa (px) của thumbnail: lưới nhỏ (chọn nhiều ảnh) và ảnh lớn (chế độ 1 ảnh).
static const NSUInteger VCThumbLimit=320;
static const NSUInteger VCSingleLimit=1280;
// Giải mã thumbnail NGAY (không lazy). Trả về +1 retained.
static CGImageRef VCThumbnailFromSource(CGImageSourceRef source,NSUInteger limit) {
    if(!source)return NULL;
    NSDictionary *options=@{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
        (id)kCGImageSourceCreateThumbnailWithTransform:@YES,
        (id)kCGImageSourceShouldCacheImmediately:@YES,
        (id)kCGImageSourceThumbnailMaxPixelSize:@(limit)};
    CGImageRef image=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
    CFRelease(source);
    return image;
}
static CGImageRef VCThumbnailFromURL(NSURL *url,NSUInteger limit) {
    if(!url)return NULL;
    return VCThumbnailFromSource(CGImageSourceCreateWithURL((__bridge CFURLRef)url,(__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCache:@NO}),limit);
}
static CGImageRef VCThumbnailFromData(NSData *data,NSUInteger limit) {
    if(!data.length)return NULL;
    return VCThumbnailFromSource(CGImageSourceCreateWithData((__bridge CFDataRef)data,NULL),limit);
}
// Dự phòng cuối: giải mã bằng UIImage (cùng cách trình chỉnh sửa đọc ảnh) rồi thu nhỏ.
static UIImage *VCScaledImage(UIImage *image,NSUInteger limit) {
    if(!image || image.size.width<=0 || image.size.height<=0)return nil;
    CGFloat w=image.size.width*image.scale,h=image.size.height*image.scale;
    CGFloat ratio=MIN(1.0,(CGFloat)limit/MAX(w,h));
    CGSize size=CGSizeMake(MAX(1,round(w*ratio)),MAX(1,round(h*ratio)));
    UIGraphicsImageRendererFormat *format=[UIGraphicsImageRendererFormat defaultFormat];
    format.scale=1;format.opaque=NO;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *context){
        [image drawInRect:(CGRect){CGPointZero,size}];
    }];
}
// One immutable identity per import; all UI callbacks must match it.
@interface VCImportSession : NSObject
@property(nonatomic,assign) NSTimeInterval started;
@property(nonatomic,assign) NSUInteger total;
@property(nonatomic,assign) NSUInteger completed;
@property(nonatomic,assign) NSUInteger ready;
@property(nonatomic,assign) BOOL finished; // main thread only
@property(nonatomic,strong) NSMutableString *trace;
- (void)record:(NSString *)message;
- (NSString *)report;
@end
@implementation VCImportSession
- (instancetype)init {
    if((self=[super init])){_started=NSProcessInfo.processInfo.systemUptime;_trace=[NSMutableString string];}
    return self;
}
- (void)record:(NSString *)message {
    NSString *line=[NSString stringWithFormat:@"%8.1f ms  %@\n",(NSProcessInfo.processInfo.systemUptime-self.started)*1000,message];
    @synchronized(self){
        [self.trace appendString:line];
        if(self.trace.length>64000)[self.trace deleteCharactersInRange:NSMakeRange(0,16000)];
    }
    NSLog(@"[VCAM_IMPORT] %@",line);
}
- (NSString *)report {@synchronized(self){return [self.trace copy];}}
@end
// Each attempt owns its result before UIKit/Photos releases the callback payload.
// Timeout closes the gate first: late or duplicate callbacks cannot write into staging.
typedef void (^VCImportComplete)(NSDictionary *(^producer)(void));
typedef dispatch_block_t (^VCImportStart)(VCImportComplete complete);
static NSDictionary *VCImportAwait(VCImportSession *session,NSString *label,NSTimeInterval timeout,VCImportStart start) {
    NSObject *gate=[NSObject new];
    dispatch_semaphore_t done=dispatch_semaphore_create(0);
    __block BOOL closed=NO;
    __block NSDictionary *entry=nil;
    NSTimeInterval began=NSProcessInfo.processInfo.systemUptime;
    dispatch_block_t cancel=start(^(NSDictionary *(^producer)(void)){
        @synchronized(gate){
            if(closed)return;
            closed=YES;
            @try { if(producer)entry=producer(); }
            @finally { dispatch_semaphore_signal(done); }
        }
    });
    if(dispatch_semaphore_wait(done,dispatch_time(DISPATCH_TIME_NOW,(int64_t)(timeout*NSEC_PER_SEC)))!=0){
        BOOL timedOut=NO;
        @synchronized(gate){if(!closed){closed=YES;timedOut=YES;}}
        if(timedOut){
            if(cancel)cancel();
            [session record:[label stringByAppendingString:@" timeout; bỏ qua callback đến muộn"]];
            return nil;
        }
    }
    [session record:[NSString stringWithFormat:@"%@ %.1f ms ok=%d",label,
        (NSProcessInfo.processInfo.systemUptime-began)*1000,entry!=nil]];
    return entry;
}

static const unsigned long long VCImportMaxBytes=64ULL*1024*1024;
static NSDictionary *VCStageImage(NSString *staging,NSURL *url,NSData *data,VCImportSession *session,NSString *label) {
    NSFileManager *fm=[NSFileManager defaultManager];
    NSString *identifier=NSUUID.UUID.UUIDString;
    NSString *path=[staging stringByAppendingPathComponent:identifier];
    NSError *error=nil;
    BOOL written=NO;
    if(url){
        NSDictionary *attrs=[fm attributesOfItemAtPath:url.path error:&error];
        unsigned long long bytes=[attrs[NSFileSize] unsignedLongLongValue];
        if(![attrs[NSFileType] isEqual:NSFileTypeRegular] || !bytes || bytes>VCImportMaxBytes){
            [session record:[NSString stringWithFormat:@"%@ file bị từ chối: %llu bytes, %@",label,bytes,error.localizedDescription?:@"sai loại/kích thước"]];
            return nil;
        }
        // The provider file is temporary; copy before exiting its completion handler.
        written=[fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:path] error:&error];
    } else if(data.length && data.length<=VCImportMaxBytes){
        written=[data writeToFile:path options:0 error:&error];
    } else {
        [session record:[NSString stringWithFormat:@"%@ dữ liệu rỗng hoặc quá 64 MiB",label]];
        return nil;
    }
    NSDictionary *attrs=written?[fm attributesOfItemAtPath:path error:nil]:nil;
    unsigned long long bytes=[attrs[NSFileSize] unsignedLongLongValue];
    BOOL valid=written && bytes && bytes<=VCImportMaxBytes && VCImageDimensions([NSURL fileURLWithPath:path])!=nil;
    if(!valid){
        [fm removeItemAtPath:path error:nil];
        [session record:[NSString stringWithFormat:@"%@ staging thất bại: %@",label,error.localizedDescription?:@"metadata hoặc kích thước không hợp lệ"]];
        return nil;
    }
    [session record:[NSString stringWithFormat:@"%@ staging %llu bytes",label,bytes]];
    return @{@"id":identifier,@"path":path};
}
static NSArray<NSString *> *VCProviderImageTypes(NSItemProvider *provider) {
    NSMutableArray<NSString *> *types=[NSMutableArray array];
    // Concrete advertised types first, including third-party image UTIs.
    for(NSString *identifier in provider.registeredTypeIdentifiers){
        UTType *type=[UTType typeWithIdentifier:identifier];
        if(![identifier isEqualToString:@"public.image"] && [type conformsToType:UTTypeImage] && ![types containsObject:identifier])
            [types addObject:identifier];
    }
    if([provider hasItemConformingToTypeIdentifier:@"public.image"])[types addObject:@"public.image"];
    return types;
}
static NSDictionary *VCLoadPickerImage(PHPickerResult *result,NSString *staging,VCImportSession *session,
                                       NSUInteger index,dispatch_semaphore_t fallbackGate) {
    NSItemProvider *provider=result.itemProvider;
    NSArray<NSString *> *types=VCProviderImageTypes(provider);
    NSString *item=[NSString stringWithFormat:@"item %lu",(unsigned long)index+1];
    [session record:[NSString stringWithFormat:@"%@ registered types: %@",item,[provider.registeredTypeIdentifiers componentsJoinedByString:@", "]]];
    for(NSString *type in types){
        NSString *label=[NSString stringWithFormat:@"%@ provider file(%@)",item,type];
        NSDictionary *entry=VCImportAwait(session,label,30,^dispatch_block_t(VCImportComplete complete){
            NSProgress *progress=[provider loadFileRepresentationForTypeIdentifier:type completionHandler:^(NSURL *url,NSError *error){
                @autoreleasepool {
                    complete(^NSDictionary *{
                        if(error || !url){[session record:[NSString stringWithFormat:@"%@ lỗi %@ code=%ld · %@",label,error.domain?:@"-", (long)error.code,error.localizedDescription?:@"không có URL"]];return nil;}
                        return VCStageImage(staging,url,nil,session,label);
                    });
                }
            }];
            return ^{[progress cancel];};
        });
        if(entry)return entry;
    }
    // Only two memory-heavy fallback requests at once, not six full-resolution NSData/UIImage objects.
    dispatch_semaphore_wait(fallbackGate,DISPATCH_TIME_FOREVER);
    @try {
        PHAuthorizationStatus auth=[PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
        NSString *assetID=result.assetIdentifier;
        [session record:[NSString stringWithFormat:@"%@ PhotoKit assetID=%@ quyền=%ld",item,assetID.length?@"có":@"không",(long)auth]];
        if(assetID.length && (auth==PHAuthorizationStatusAuthorized || auth==PHAuthorizationStatusLimited)){
            PHAsset *asset=[PHAsset fetchAssetsWithLocalIdentifiers:@[assetID] options:nil].firstObject;
            if(asset && asset.mediaType==PHAssetMediaTypeImage){
                NSString *label=[item stringByAppendingString:@" PhotoKit data"];
                NSDictionary *entry=VCImportAwait(session,label,90,^dispatch_block_t(VCImportComplete complete){
                    PHImageRequestOptions *options=[PHImageRequestOptions new];
                    options.networkAccessAllowed=YES;
                    options.synchronous=NO;
                    options.deliveryMode=PHImageRequestOptionsDeliveryModeHighQualityFormat;
                    options.version=PHImageRequestOptionsVersionCurrent;
                    PHImageManager *manager=PHImageManager.defaultManager;
                    PHImageRequestID requestID=[manager requestImageDataAndOrientationForAsset:asset options:options resultHandler:^(NSData *imageData,NSString *dataUTI,CGImagePropertyOrientation orientation,NSDictionary *info){
                        @autoreleasepool {
                            if([info[PHImageResultIsDegradedKey] boolValue] && !info[PHImageErrorKey] && ![info[PHImageCancelledKey] boolValue])return;
                            complete(^NSDictionary *{
                                [session record:[NSString stringWithFormat:@"%@ %lu bytes uti=%@ orientation=%u cloud=%@ error=%@",label,(unsigned long)imageData.length,dataUTI?:@"-",(unsigned int)orientation,info[PHImageResultIsInCloudKey]?:@"-",info[PHImageErrorKey]?:@"-"]];
                                if(info[PHImageErrorKey] || [info[PHImageCancelledKey] boolValue])return nil;
                                return VCStageImage(staging,nil,imageData,session,label);
                            });
                        }
                    }];
                    return ^{[manager cancelImageRequest:requestID];};
                });
                if(entry)return entry;
                // Photos may have a rendered version even when original/current data cannot be exported.
                label=[item stringByAppendingString:@" PhotoKit rendered image"];
                entry=VCImportAwait(session,label,90,^dispatch_block_t(VCImportComplete complete){
                    PHImageRequestOptions *options=[PHImageRequestOptions new];
                    options.networkAccessAllowed=YES;
                    options.synchronous=NO;
                    options.deliveryMode=PHImageRequestOptionsDeliveryModeHighQualityFormat;
                    options.resizeMode=PHImageRequestOptionsResizeModeExact;
                    options.version=PHImageRequestOptionsVersionCurrent;
                    PHImageManager *manager=PHImageManager.defaultManager;
                    PHImageRequestID requestID=[manager requestImageForAsset:asset targetSize:CGSizeMake(1600,1600)
                        contentMode:PHImageContentModeAspectFit options:options resultHandler:^(UIImage *image,NSDictionary *info){
                        @autoreleasepool {
                            if([info[PHImageResultIsDegradedKey] boolValue] && !info[PHImageErrorKey] && ![info[PHImageCancelledKey] boolValue])return;
                            complete(^NSDictionary *{
                                if(info[PHImageErrorKey] || [info[PHImageCancelledKey] boolValue] || !image){
                                    [session record:[NSString stringWithFormat:@"%@ lỗi=%@",label,info[PHImageErrorKey]?:@"không có ảnh"]];
                                    return nil;
                                }
                                UIImage *scaled=VCScaledImage(image,1600);
                                return VCStageImage(staging,nil,scaled?UIImagePNGRepresentation(scaled):nil,session,label);
                            });
                        }
                    }];
                    return ^{[manager cancelImageRequest:requestID];};
                });
                if(entry)return entry;
            } else [session record:[item stringByAppendingString:@" PhotoKit không tìm thấy ảnh trong phạm vi đã cấp"]];
        }
        // PHPicker works without broad Photos access; try its independent data representation as well.
        for(NSString *type in types){
            NSString *label=[NSString stringWithFormat:@"%@ provider data(%@)",item,type];
            NSDictionary *entry=VCImportAwait(session,label,30,^dispatch_block_t(VCImportComplete complete){
                NSProgress *progress=[provider loadDataRepresentationForTypeIdentifier:type completionHandler:^(NSData *data,NSError *error){
                    @autoreleasepool {
                        complete(^NSDictionary *{
                            if(error){[session record:[NSString stringWithFormat:@"%@ lỗi %@ code=%ld · %@",label,error.domain,(long)error.code,error.localizedDescription]];return nil;}
                            return VCStageImage(staging,nil,data,session,label);
                        });
                    }
                }];
                return ^{[progress cancel];};
            });
            if(entry)return entry;
        }
        // Last resort: a UIKit image, normalized to the existing store output limit.
        if([provider canLoadObjectOfClass:UIImage.class]){
            NSString *label=[item stringByAppendingString:@" provider UIImage"];
            NSDictionary *entry=VCImportAwait(session,label,30,^dispatch_block_t(VCImportComplete complete){
                NSProgress *progress=[provider loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> object,NSError *error){
                    @autoreleasepool {
                        complete(^NSDictionary *{
                            if(error || ![(id)object isKindOfClass:UIImage.class]){
                                [session record:[NSString stringWithFormat:@"%@ lỗi %@ code=%ld · %@",label,error.domain?:@"-",(long)error.code,error.localizedDescription?:@"không có UIImage"]];
                                return nil;
                            }
                            UIImage *scaled=VCScaledImage((UIImage *)object,1600);
                            return VCStageImage(staging,nil,scaled?UIImagePNGRepresentation(scaled):nil,session,label);
                        });
                    }
                }];
                return ^{[progress cancel];};
            });
            if(entry)return entry;
        }
        [session record:[item stringByAppendingString:@" tất cả đường nhập ảnh đều thất bại"]];
        return nil;
    } @finally {dispatch_semaphore_signal(fallbackGate);}
}

@interface VCStore (VCDebug)
+ (NSString *)decodeNoteForID:(NSString *)identifier;
@end
// Rút gọn ghi chú chuẩn hóa ảnh thành vài dòng ngắn để hiện trên ô.
static void VCCompactNote(NSString *note, NSString **head, NSString **marks, NSString **extra) {
    NSArray<NSString *> *parts=[note componentsSeparatedByString:@" | "];
    NSArray<NSString *> *tokens=[parts.firstObject componentsSeparatedByString:@" "];
    NSString *type=tokens.count>0?[tokens[0] stringByReplacingOccurrencesOfString:@"public." withString:@""]:@"?";
    NSString *dims=tokens.count>1?tokens[1]:@"";
    NSString *orient=@"";
    for(NSString *token in tokens)if([token hasPrefix:@"o="])orient=[@" " stringByAppendingString:token];
    if(head)*head=[NSString stringWithFormat:@"%@ %@%@",type,dims,orient];
    NSMutableString *m=[NSMutableString string],*e=[NSMutableString string];
    for(NSUInteger i=1;i<parts.count;i++){
        NSString *p=parts[i];
        unichar c1=p.length>1?[p characterAtIndex:1]:0;
        BOOL stage=p.length>=3 && [p characterAtIndex:0]=='S' && c1>='0' && c1<='9';
        if(stage)[m appendFormat:@"%@%@ ",[p substringToIndex:2],[p hasSuffix:@" ok"]?@"✓":@"✗"];
        else [e appendFormat:@"%@ ",p];
    }
    if(marks)*marks=[m stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if(extra)*extra=[e stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
}
@interface VCImageCell : UICollectionViewCell
@property(nonatomic,strong) UIImageView *picture;
@property(nonatomic,strong) UILabel *number;
@property(nonatomic,copy) NSString *identifier;
@property(nonatomic,strong) UIButton *debugButton;
@property(nonatomic,strong) UIButton *deleteButton;
@property(nonatomic,strong) UILabel *addLabel;
@property(nonatomic,strong) UIColor *outlineColor;
@property(nonatomic,copy) void (^onDeleteTap)(void);
@property(nonatomic,strong) UILabel *debugLabel;
@property(nonatomic,copy) void (^onDebugTap)(void);
@end
@implementation VCImageCell
- (void)setOutlineColor:(UIColor *)color {
    _outlineColor=color;
    self.contentView.layer.borderColor=[color resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if([self.traitCollection hasDifferentColorAppearanceComparedToTraitCollection:previous])
        self.contentView.layer.borderColor=[self.outlineColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if((self=[super initWithFrame:frame])) {
        self.contentView.backgroundColor=UIColor.secondarySystemBackgroundColor;
        self.contentView.layer.borderWidth=2;self.contentView.layer.cornerRadius=10;self.contentView.clipsToBounds=YES;
        self.picture=[UIImageView new];self.picture.contentMode=UIViewContentModeScaleAspectFit;
        self.picture.translatesAutoresizingMaskIntoConstraints=NO;[self.contentView addSubview:self.picture];
        self.number=[UILabel new];self.number.textColor=UIColor.whiteColor;
        self.number.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:.65];
        self.number.font=[UIFont boldSystemFontOfSize:12];self.number.textAlignment=NSTextAlignmentCenter;
        self.number.translatesAutoresizingMaskIntoConstraints=NO;[self.contentView addSubview:self.number];
        self.addLabel=[UILabel new];
        self.addLabel.text=@"+ Thêm ảnh";
        self.addLabel.textColor=UIColor.systemBlueColor;
        self.addLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        self.addLabel.translatesAutoresizingMaskIntoConstraints=NO;
        [self.contentView addSubview:self.addLabel];
        // Lớp log chẩn đoán ở đáy ô: chạm vào để xem đầy đủ.
        self.debugButton=[UIButton buttonWithType:UIButtonTypeCustom];
        self.debugButton.backgroundColor=[UIColor.blackColor colorWithAlphaComponent:.72];
        self.debugButton.hidden=YES;self.debugButton.translatesAutoresizingMaskIntoConstraints=NO;
        [self.debugButton addTarget:self action:@selector(debugTapped) forControlEvents:UIControlEventTouchUpInside];
        self.debugLabel=[UILabel new];self.debugLabel.numberOfLines=0;self.debugLabel.textColor=UIColor.whiteColor;
        self.debugLabel.font=[UIFont monospacedSystemFontOfSize:8 weight:UIFontWeightRegular];
        self.debugLabel.userInteractionEnabled=NO;self.debugLabel.translatesAutoresizingMaskIntoConstraints=NO;
        [self.debugButton addSubview:self.debugLabel];[self.contentView addSubview:self.debugButton];
        self.deleteButton=[UIButton buttonWithType:UIButtonTypeSystem];
        [self.deleteButton setTitle:@"×" forState:UIControlStateNormal];
        self.deleteButton.titleLabel.font=[UIFont boldSystemFontOfSize:23];
        [self.deleteButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        self.deleteButton.backgroundColor=UIColor.systemRedColor;
        self.deleteButton.layer.cornerRadius=15;
        self.deleteButton.accessibilityLabel=@"Xóa ảnh";
        self.deleteButton.translatesAutoresizingMaskIntoConstraints=NO;
        [self.deleteButton addTarget:self action:@selector(deleteTapped) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:self.deleteButton];
        [NSLayoutConstraint activateConstraints:@[
            [self.addLabel.centerXAnchor constraintEqualToAnchor:self.contentView.centerXAnchor],
            [self.addLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [self.deleteButton.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [self.deleteButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-5],
            [self.deleteButton.widthAnchor constraintEqualToConstant:30],
            [self.deleteButton.heightAnchor constraintEqualToConstant:30]]];
        [NSLayoutConstraint activateConstraints:@[
            [self.debugLabel.topAnchor constraintEqualToAnchor:self.debugButton.topAnchor constant:2],
            [self.debugLabel.bottomAnchor constraintEqualToAnchor:self.debugButton.bottomAnchor constant:-2],
            [self.debugLabel.leadingAnchor constraintEqualToAnchor:self.debugButton.leadingAnchor constant:3],
            [self.debugLabel.trailingAnchor constraintEqualToAnchor:self.debugButton.trailingAnchor constant:-3],
            [self.debugButton.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor],
            [self.debugButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor],
            [self.debugButton.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor],
            [self.debugButton.heightAnchor constraintLessThanOrEqualToAnchor:self.contentView.heightAnchor]]];
        [NSLayoutConstraint activateConstraints:@[
            [self.picture.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:3],
            [self.picture.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-3],
            [self.picture.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:3],
            [self.picture.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-3],
            [self.number.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:4],
            [self.number.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4],
            [self.number.widthAnchor constraintGreaterThanOrEqualToConstant:28],
            [self.number.heightAnchor constraintEqualToConstant:20]]];
    }
    return self;
}
- (void)prepareForReuse {[super prepareForReuse];self.picture.image=nil;self.identifier=nil;self.number.text=nil;self.debugLabel.text=nil;self.debugButton.hidden=YES;self.onDebugTap=nil;self.onDeleteTap=nil;}
- (void)debugTapped {if(self.onDebugTap)self.onDebugTap();}
- (void)deleteTapped {if(self.onDeleteTap)self.onDeleteTap();}
@end
@interface VCPhotoEditor : UIViewController
@property(nonatomic,strong) UIImage *original;
@property(nonatomic,strong) UIImageView *picture;
@property(nonatomic,copy) void (^completion)(UIImage *);
@end
@implementation VCPhotoEditor
- (void)viewDidLoad {
    [super viewDidLoad];self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.picture=[UIImageView new];self.picture.image=self.original;self.picture.contentMode=UIViewContentModeScaleAspectFit;
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[self.picture]];
    stack.axis=UILayoutConstraintAxisVertical;stack.spacing=12;stack.translatesAutoresizingMaskIntoConstraints=NO;
    NSArray *titles=@[@"Xoay trái",@"Xoay phải",@"Lật ngang",@"Lật dọc",@"Cắt",@"Khôi phục"];
    for(NSUInteger i=0;i<titles.count;i+=2){
        UIStackView *row=[UIStackView new];row.distribution=UIStackViewDistributionFillEqually;
        for(NSUInteger j=i;j<i+2;j++){UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];[button setTitle:titles[j] forState:UIControlStateNormal];button.tag=j;[button addTarget:self action:@selector(edit:) forControlEvents:UIControlEventTouchUpInside];[row addArrangedSubview:button];}
        [row.heightAnchor constraintEqualToConstant:44].active=YES;[stack addArrangedSubview:row];
    }
    [self.view addSubview:stack];UILayoutGuide *g=self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[stack.topAnchor constraintEqualToAnchor:g.topAnchor constant:12],[stack.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-12],[stack.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:16],[stack.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-16]]];
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Đóng" style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    self.navigationItem.rightBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:@"Lưu" style:UIBarButtonItemStyleDone target:self action:@selector(save)];
}
- (void)close {[self dismissViewControllerAnimated:YES completion:nil];}
- (void)save {UIImage *image=self.picture.image;void (^done)(UIImage *)=self.completion;[self dismissViewControllerAnimated:YES completion:^{if(done && image!=self.original)done(image);}];}
- (void)edit:(UIButton *)sender {
    UIImage *image=self.picture.image;if(!image)return;
    if(sender.tag==5){self.picture.image=self.original;return;}
    if(sender.tag==4){VCCropController *crop=[VCCropController new];crop.image=image;__weak typeof(self) weakSelf=self;crop.completion=^(UIImage *result){weakSelf.picture.image=result;};[self presentViewController:[[UINavigationController alloc] initWithRootViewController:crop] animated:YES completion:nil];return;}
    CGSize size=image.size;BOOL rotate=sender.tag<2;CGSize out=rotate?CGSizeMake(size.height,size.width):size;
    UIGraphicsBeginImageContextWithOptions(out,NO,image.scale);CGContextRef ctx=UIGraphicsGetCurrentContext();
    if(sender.tag==0){CGContextTranslateCTM(ctx,0,out.height);CGContextRotateCTM(ctx,-M_PI_2);}
    else if(sender.tag==1){CGContextTranslateCTM(ctx,out.width,0);CGContextRotateCTM(ctx,M_PI_2);}
    else if(sender.tag==2){CGContextTranslateCTM(ctx,size.width,0);CGContextScaleCTM(ctx,-1,1);}
    else {CGContextTranslateCTM(ctx,0,size.height);CGContextScaleCTM(ctx,1,-1);}
    [image drawInRect:(CGRect){CGPointZero,size}];UIImage *result=UIGraphicsGetImageFromCurrentImageContext();UIGraphicsEndImageContext();if(result)self.picture.image=result;
}
@end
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
@interface VCController () <PHPickerViewControllerDelegate,UICollectionViewDataSource,UICollectionViewDelegateFlowLayout,UIGestureRecognizerDelegate>
@property(nonatomic) BOOL movingImage;
@property(nonatomic,strong) UILongPressGestureRecognizer *imagePress;
@property(nonatomic,strong) UISwitch *enabled;
@property(nonatomic,strong) UISwitch *multiple;
@property(nonatomic,strong) UISwitch *advanceAfterCapture;
@property(nonatomic,strong) UIStackView *multipleRow;
@property(nonatomic,strong) UIStackView *advanceRow;
@property(nonatomic,strong) UIButton *target;

@property(nonatomic,strong) UICollectionView *thumbs;
@property(nonatomic,strong) NSLayoutConstraint *gridHeight;
@property(nonatomic,assign) BOOL showingImportGrid;
@property(nonatomic,strong) UILabel *status;
@property(nonatomic,copy) NSString *activeID;
@property(nonatomic,weak) UIScrollView *gridScroll;
@property(nonatomic,assign) int previewNotifyToken;
@property(nonatomic,assign) BOOL observingPreview;
@property(nonatomic,assign) BOOL busy;
@property(nonatomic,assign) BOOL append;
@property(nonatomic,strong) dispatch_queue_t worker; // small state transactions and edits
@property(nonatomic,strong) NSOperationQueue *importQueue;
@property(nonatomic,strong) NSOperationQueue *displayQueue;
@property(nonatomic,strong) NSCache<NSString *,UIImage *> *imageCache;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSNumber *> *imageVersions;
@property(nonatomic,strong) NSDictionary *stateSnapshot;
@property(nonatomic,copy) NSArray<NSString *> *displayedIDs;
@property(nonatomic,assign) NSUInteger refreshGeneration;
@property(nonatomic,assign) NSUInteger renderGeneration;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSNumber *> *pendingThumbs;
@property(nonatomic,strong) NSMutableSet<NSString *> *thumbFailures;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSArray<NSString *> *> *thumbLogs;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSDictionary *> *thumbStatus;
@property(nonatomic,strong) NSMutableDictionary<NSString *,NSString *> *thumbEvents;
@property(nonatomic) NSTimeInterval logEpoch;
@property(nonatomic) BOOL debugOverlay;
@property(nonatomic,strong) VCImportSession *importSession;
@property(nonatomic,strong) NSMutableDictionary<NSNumber *,NSDictionary *> *importItems;
@property(nonatomic,strong) NSMutableSet<NSNumber *> *importFailures;

@end
@interface VCTransitionViewer : UIViewController
@property(nonatomic,strong) UITextView *report;
@property(nonatomic,strong) dispatch_queue_t worker;
@end

@implementation VCTransitionViewer
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title=@"Nhật ký chuyển ảnh";
    self.report=[UITextView new];
    self.report.editable=NO;
    self.report.font=[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.report.backgroundColor=UIColor.systemBackgroundColor;
    self.report.textContainerInset=UIEdgeInsetsMake(12,10,12,10);
    self.view=self.report;
    self.navigationItem.rightBarButtonItems=@[
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(reloadLog)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemTrash target:self action:@selector(clearLog)]];
    self.navigationItem.titleView=[UIButton buttonWithType:UIButtonTypeSystem];
    UIButton *copyButton=(UIButton *)self.navigationItem.titleView;
    [copyButton setTitle:@"Sao chép log" forState:UIControlStateNormal];
    [copyButton addTarget:self action:@selector(copyLog) forControlEvents:UIControlEventTouchUpInside];
    [copyButton sizeToFit];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(onResume:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [self reloadLog];
}
- (void)onResume:(NSNotification *)note { [self reloadLog]; }
- (void)reloadLog {
    dispatch_async(self.worker,^{
        NSString *text=[@"VCAM 0.2.27 · Nhật ký chuyển ảnh\n" stringByAppendingString:[VCStore transitionReport]];
        dispatch_async(dispatch_get_main_queue(),^{
            self.report.text=text;
            [self.report scrollRangeToVisible:NSMakeRange(text.length-1,1)];
        });
    });
}
- (void)copyLog {
    if(!self.report.text.length)return;
    UIPasteboard.generalPasteboard.string=self.report.text;
    UIButton *button=(UIButton *)self.navigationItem.titleView;
    [button setTitle:@"Đã chép" forState:UIControlStateNormal];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{
        [button setTitle:@"Sao chép log" forState:UIControlStateNormal];
    });
}
- (void)clearLog {
    dispatch_async(self.worker,^{
        BOOL ok=[VCStore clearTransitions];
        dispatch_async(dispatch_get_main_queue(),^{
            if(ok)[self reloadLog];
            else self.report.text=@"Không xóa được nhật ký.";
        });
    });
}
@end

static NSString *const VCAppearanceKey=@"VCAppearance";
static NSString *VCAppearanceName(UIUserInterfaceStyle style) {
    if(style==UIUserInterfaceStyleLight)return @"Sáng";
    if(style==UIUserInterfaceStyleDark)return @"Tối";
    return @"Theo điện thoại";
}

@implementation VCController
+ (UIUserInterfaceStyle)savedAppearance {
    NSInteger style=[NSUserDefaults.standardUserDefaults integerForKey:VCAppearanceKey];
    return style==UIUserInterfaceStyleLight || style==UIUserInterfaceStyleDark ? style : UIUserInterfaceStyleUnspecified;
}
- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:title forState:UIControlStateNormal];[b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];return b;
}
- (UIStackView *)row:(NSString *)text control:(UIView *)control {
    UILabel *label=[UILabel new];label.text=text;UIStackView *row=[[UIStackView alloc] initWithArrangedSubviews:@[label,control]];
    row.axis=UILayoutConstraintAxisHorizontal;row.alignment=UIStackViewAlignmentCenter;[label setContentHuggingPriority:100 forAxis:UILayoutConstraintAxisHorizontal];
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:48].active=YES;return row;
}
- (void)viewDidLoad {
    [super viewDidLoad];self.title=@"VCAM iOS 0.2.27";self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.worker=dispatch_queue_create("com.example.vcamios.state-edits",DISPATCH_QUEUE_SERIAL);
    self.importQueue=[NSOperationQueue new];self.importQueue.maxConcurrentOperationCount=6;
    self.importQueue.qualityOfService=NSQualityOfServiceUserInitiated;
    self.displayQueue=[NSOperationQueue new];self.displayQueue.maxConcurrentOperationCount=2;
    self.displayQueue.qualityOfService=NSQualityOfServiceUserInitiated;
    self.imageCache=[NSCache new];self.imageCache.totalCostLimit=20*1024*1024;
    self.imageVersions=[NSMutableDictionary dictionary];self.stateSnapshot=@{};
    self.pendingThumbs=[NSMutableDictionary dictionary];self.thumbFailures=[NSMutableSet set];
    self.thumbLogs=[NSMutableDictionary dictionary];self.thumbStatus=[NSMutableDictionary dictionary];self.thumbEvents=[NSMutableDictionary dictionary];
    self.logEpoch=NSProcessInfo.processInfo.systemUptime;
    {id flag=[NSUserDefaults.standardUserDefaults objectForKey:@"VCDebugOverlay"];self.debugOverlay=flag?[flag boolValue]:YES;}
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"line.3.horizontal"] style:UIBarButtonItemStylePlain target:self action:@selector(menu)];
    self.enabled=[UISwitch new];self.multiple=[UISwitch new];
    self.advanceAfterCapture=[UISwitch new];
    [self.advanceAfterCapture addTarget:self action:@selector(advanceAfterCaptureChanged) forControlEvents:UIControlEventValueChanged];
    [self.enabled addTarget:self action:@selector(switches) forControlEvents:UIControlEventValueChanged];
    [self.multiple addTarget:self action:@selector(multipleChanged) forControlEvents:UIControlEventValueChanged];
    self.target=[self button:@"Chọn app target" action:@selector(targets)];
    self.status=[UILabel new];self.status.numberOfLines=0;self.status.font=[UIFont systemFontOfSize:13];self.status.textColor=UIColor.secondaryLabelColor;
    UICollectionViewFlowLayout *grid=[UICollectionViewFlowLayout new];
    grid.minimumInteritemSpacing=8;grid.minimumLineSpacing=8;grid.itemSize=CGSizeMake(88,88);
    self.thumbs=[[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:grid];
    self.thumbs.backgroundColor=UIColor.clearColor;self.thumbs.dataSource=self;self.thumbs.delegate=self;
    self.thumbs.alwaysBounceVertical=NO;self.thumbs.contentInsetAdjustmentBehavior=UIScrollViewContentInsetAdjustmentNever;self.thumbs.accessibilityLabel=@"Danh sách ảnh";
    [self.thumbs registerClass:VCImageCell.class forCellWithReuseIdentifier:@"image"];
    self.imagePress=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(imagePressed:)];
    self.imagePress.minimumPressDuration=.35;
    self.imagePress.delegate=self;
    [self.thumbs addGestureRecognizer:self.imagePress];
    self.gridHeight=[self.thumbs.heightAnchor constraintEqualToConstant:0];self.gridHeight.active=YES;
    self.multipleRow=[self row:@"Chọn nhiều ảnh" control:self.multiple];
    self.advanceRow=[self row:@"Tự chuyển ảnh sau khi chụp" control:self.advanceAfterCapture];
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[[self row:@"Bật ứng dụng" control:self.enabled],
        self.multipleRow,self.advanceRow,self.target,self.status,self.thumbs]];
    stack.axis=UILayoutConstraintAxisVertical;stack.spacing=12;stack.translatesAutoresizingMaskIntoConstraints=NO;
    UIScrollView *scroll=[UIScrollView new];scroll.translatesAutoresizingMaskIntoConstraints=NO;[self.view addSubview:scroll];[scroll addSubview:stack];
    self.gridScroll=scroll;
    [NSLayoutConstraint activateConstraints:@[[scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],[stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],[stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],[stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32]]];
    // Returning from another app doesn't necessarily call viewWillAppear.
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resumeSelection:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    __weak typeof(self) weakController=self;
    self.observingPreview=notify_register_dispatch(VC_PREVIEW_CHANGED_NOTIFICATION,
        &_previewNotifyToken,dispatch_get_main_queue(),^(int token){
            VCController *controller=weakController;
            if(UIApplication.sharedApplication.applicationState==UIApplicationStateActive &&
               controller.viewIfLoaded.window && !controller.busy && !controller.movingImage)
                [controller refresh];
        })==NOTIFY_STATUS_OK;
    [self prepareExistingImages];
}
- (void)prepareExistingImages {
    // Older releases published .source files before their JPEG was ready.
    // Migrate in order without changing any UUID, cursor or edit.
    self.busy=YES;[self updateBusyUI];
    dispatch_async(self.worker,^{
        NSArray *ids=[VCStore state][@"images"];
        NSMutableArray *failed=[NSMutableArray array];
        BOOL updated=NO;
        for(NSUInteger i=0;i<ids.count;i++){@autoreleasepool {
            NSString *identifier=ids[i];
            if([[VCStore imageURLForID:identifier].pathExtension isEqual:@"jpg"])continue;
            dispatch_async(dispatch_get_main_queue(),^{
                self.status.text=[NSString stringWithFormat:@"Chuẩn bị ảnh cũ %lu/%lu…",(unsigned long)i+1,(unsigned long)ids.count];
            });
            [VCStore logTransition:[NSString stringWithFormat:@"[VCAM JPEG] migrate %lu start",(unsigned long)i+1]];
            BOOL ready=NO;
            @try { ready=[VCStore dataForID:identifier].length>0; }
            @catch(NSException *e){ [VCStore logTransition:e.name]; }
            if(ready)updated=YES;
            else [failed addObject:[@(i+1) stringValue]];
            [VCStore logTransition:[NSString stringWithFormat:@"[VCAM JPEG] migrate %lu %@",(unsigned long)i+1,ready?@"ready":@"failed"]];
        }}
        if(updated)VCPostPreviewChanged();
        dispatch_async(dispatch_get_main_queue(),^{
            self.busy=NO;[self refresh];
            if(failed.count)[self message:[NSString stringWithFormat:@"Không chuẩn bị được ảnh số %@. Ảnh gốc vẫn được giữ.",[failed componentsJoinedByString:@", "]]];
        });
    });
}
- (void)dealloc {
    if(_observingPreview)notify_cancel(_previewNotifyToken);
    [NSNotificationCenter.defaultCenter removeObserver:self];
}
- (void)resumeSelection:(NSNotification *)notification {
    dispatch_async(self.worker,^{[VCStore logTransition:@"[VCAM] Trở lại ứng dụng"];});
    if(!self.busy && !self.movingImage)[self refresh];
}
- (void)viewWillAppear:(BOOL)animated {[super viewWillAppear:animated];if(!self.busy)[self refresh];}
- (void)message:(NSString *)text {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"VCAM" message:text preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:alert animated:YES completion:nil];
}
- (void)updateBusyUI {
    self.enabled.enabled=!self.busy;
    self.multiple.enabled=self.enabled.enabled;self.target.enabled=self.enabled.enabled;
    self.advanceAfterCapture.enabled=!self.busy && self.multiple.on;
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
    BOOL enabled=self.enabled.on;
    [self updateState:^(NSMutableDictionary *state){state[@"enabled"]=@(enabled);}];
}
- (void)multipleChanged {
    if(self.busy)return;
    BOOL multiple=self.multiple.on;NSString *current=[self.activeID copy];
    self.busy=YES;++self.refreshGeneration;++self.renderGeneration;
    [self.displayQueue cancelAllOperations];
    [self.pendingThumbs removeAllObjects];[self updateBusyUI];
    dispatch_async(self.worker,^{
        BOOL ok=[VCStore setMultiple:multiple currentIdentifier:current];
        dispatch_async(dispatch_get_main_queue(),^{
            self.busy=NO;
            if(ok && !multiple){self.activeID=nil;[self.imageCache removeAllObjects];[self.imageVersions removeAllObjects];}
            [self refresh];if(!ok)[self message:@"Không đổi được chế độ chọn ảnh. Ảnh cũ vẫn được giữ."];
        });
    });
}
- (void)advanceAfterCaptureChanged {
    if(self.busy || !self.multiple.on)return;
    BOOL advance=self.advanceAfterCapture.on;
    [self updateState:^(NSMutableDictionary *state){state[@"advanceAfterCapture"]=@(advance);}];
}
- (BOOL)importing {return self.importSession && !self.importSession.finished;}
- (BOOL)hasAddTile {return !self.showingImportGrid;}
- (NSUInteger)gridCount {return self.displayedIDs.count+(self.showingImportGrid?self.importSession.total:[self hasAddTile]);}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];[self layoutImageGrid];
}
- (NSUInteger)thumbLimit {return self.multiple.on?VCThumbLimit:VCSingleLimit;}
- (void)layoutImageGrid {
    CGFloat width=self.thumbs.bounds.size.width;if(width<=0)return;
    NSUInteger count=[self gridCount];
    CGSize item;CGFloat height;
    if(self.multiple.on) {
        // Chọn nhiều ảnh: lưới 3 cột.
        VCGridGeometry geometry=VCGridGeometryForWidth(width,count);
        item=CGSizeMake(geometry.side,geometry.side);height=geometry.height;
    } else {
        // Chế độ 1 ảnh: hiện ảnh to, rộng hết chiều ngang.
        item=CGSizeMake(width,floor(width*1.2));
        height=self.showingImportGrid?(count?item.height:0):(self.displayedIDs.count?item.height+8:0)+64;
    }
    UICollectionViewFlowLayout *layout=(UICollectionViewFlowLayout *)self.thumbs.collectionViewLayout;
    if(fabs(layout.itemSize.width-item.width)>.5 || fabs(layout.itemSize.height-item.height)>.5){layout.itemSize=item;[layout invalidateLayout];}
    if(fabs(self.gridHeight.constant-height)>.5)self.gridHeight.constant=height;
}
- (NSInteger)collectionView:(UICollectionView *)view numberOfItemsInSection:(NSInteger)section {return (NSInteger)[self gridCount];}
- (CGSize)collectionView:(UICollectionView *)view layout:(UICollectionViewLayout *)layout sizeForItemAtIndexPath:(NSIndexPath *)path {
    CGSize size=((UICollectionViewFlowLayout *)layout).itemSize;
    if(!self.multiple.on && [self hasAddTile] && path.item==self.displayedIDs.count)
        size.height=64;
    return size;
}
- (UICollectionViewCell *)collectionView:(UICollectionView *)view cellForItemAtIndexPath:(NSIndexPath *)path {
    VCImageCell *cell=[view dequeueReusableCellWithReuseIdentifier:@"image" forIndexPath:path];
    NSUInteger index=path.item;BOOL importing=self.showingImportGrid && index>=self.displayedIDs.count;
    BOOL addTile=[self hasAddTile] && index==self.displayedIDs.count;
    cell.addLabel.hidden=!addTile;
    NSUInteger imageCount=self.displayedIDs.count;
    cell.deleteButton.hidden=addTile || index>=imageCount;
    cell.deleteButton.enabled=!self.showingImportGrid;
    [cell.contentView bringSubviewToFront:cell.deleteButton];
    cell.onDeleteTap=nil;
    if(addTile){
        cell.identifier=nil;
        cell.picture.image=nil;
        cell.number.hidden=YES;
        cell.outlineColor=UIColor.separatorColor;
        cell.addLabel.text=(!self.multiple.on && imageCount)?@"Thay ảnh":@"+ Thêm ảnh";
        cell.accessibilityLabel=(!self.multiple.on && imageCount)?@"Thay ảnh":@"Thêm ảnh";
        [self applyDebug:cell identifier:nil];
        return cell;
    }
    [self.importSession record:[NSString stringWithFormat:@"cellForItem #%lu importing=%d",(unsigned long)index+1,importing]];
    NSDictionary *entry=importing?self.importItems[@(index)]:nil;
    NSString *identifier=importing?entry[@"id"]:self.displayedIDs[index];
    NSString *thumbKey=identifier?[self cacheKey:identifier limit:[self thumbLimit]]:nil;BOOL thumbFailed=thumbKey && [self.thumbFailures containsObject:thumbKey];
    cell.identifier=identifier;cell.picture.image=thumbKey?[self.imageCache objectForKey:thumbKey]:nil;
    NSString *suffix=importing?([self.importFailures containsObject:@(index)]?@" ×":entry?@"":@"…"):(thumbFailed?@" ✗":@"");
    cell.number.text=[NSString stringWithFormat:@"%lu%@",(unsigned long)index+1,suffix];
    cell.number.hidden=!importing && !self.multiple.on && !thumbFailed; // chế độ 1 ảnh: ẩn số thứ tự
    BOOL selected=!importing && [identifier isEqualToString:self.activeID];
    cell.outlineColor=selected?UIColor.systemBlueColor:UIColor.separatorColor;
    cell.accessibilityLabel=[NSString stringWithFormat:@"Ảnh %lu%@",(unsigned long)index+1,selected?@", đang chọn":@""];
    if(!cell.deleteButton.hidden){
        __weak typeof(self) weakSelf=self;
        cell.onDeleteTap=^{[weakSelf confirmDelete:identifier];};
    }
    if(identifier && cell.picture.image)[self appendThumbLog:identifier lines:nil event:@"lấy từ cache"];
    if(identifier && !cell.picture.image && thumbFailed)[self appendThumbLog:identifier lines:nil event:@"đã thất bại trước đó (✗)"];
    if(identifier && !cell.picture.image && !thumbFailed)[self requestThumbnail:identifier fallback:entry[@"path"] index:index];
    [self applyDebug:cell identifier:identifier];
    return cell;
}
- (void)collectionView:(UICollectionView *)view willDisplayCell:(UICollectionViewCell *)item forItemAtIndexPath:(NSIndexPath *)path {
    // UIKit may prepare a cell before it is visible to cellForItemAtIndexPath:.
    VCImageCell *cell=(VCImageCell *)item;
    NSString *identifier=cell.identifier;
    if(!identifier || cell.picture.image || path.item>=self.displayedIDs.count ||
       ![identifier isEqualToString:self.displayedIDs[path.item]])return;
    NSString *key=[self cacheKey:identifier limit:[self thumbLimit]];
    cell.picture.image=[self.imageCache objectForKey:key];
    if(!cell.picture.image && ![self.thumbFailures containsObject:key])
        [self requestThumbnail:identifier fallback:nil index:path.item];
}
- (void)collectionView:(UICollectionView *)view didSelectItemAtIndexPath:(NSIndexPath *)path {
    if(self.busy || self.showingImportGrid || self.movingImage)return;
    NSUInteger index=path.item;
    if(index==self.displayedIDs.count && [self hasAddTile]){
        [self picker:self.multiple.on];
        return;
    }
    if(index>=self.displayedIDs.count)return;
    NSString *identifier=self.displayedIDs[index];
    [self showImageActions:identifier];
}
// ---- Log xử lý ảnh gắn lên từng ô ----
- (void)appendThumbLog:(NSString *)identifier lines:(NSArray<NSString *> *)lines event:(NSString *)event {
    if(!identifier)return;
    if(event && !lines.count && [event isEqualToString:self.thumbEvents[identifier]])return;
    NSMutableArray<NSString *> *all=[(self.thumbLogs[identifier]?:@[]) mutableCopy];
    for(NSString *line in lines)[all addObject:line];
    if(event){
        [all addObject:[NSString stringWithFormat:@"[%.2fs] » %@",NSProcessInfo.processInfo.systemUptime-self.logEpoch,event]];
        self.thumbEvents[identifier]=event;
    }
    while(all.count>60)[all removeObjectAtIndex:0];
    self.thumbLogs[identifier]=all;
}
- (NSString *)debugSummary:(NSString *)identifier {
    NSDictionary *st=self.thumbStatus[identifier];
    NSString *event=self.thumbEvents[identifier];
    if(!st)return event?:@"…";
    NSMutableString *text=[NSMutableString stringWithFormat:@"S%@ D%@ U%@ I%@ F%@ B%@ %@ms",st[@"S"],st[@"D"],st[@"U"],st[@"I"],st[@"F"],st[@"B"],st[@"ms"]];
    NSString *note=st[@"N"];
    if(note.length){
        NSString *head=nil,*marks=nil,*extra=nil;VCCompactNote(note,&head,&marks,&extra);
        if(head.length)[text appendFormat:@"\n%@",head];
        if(marks.length)[text appendFormat:@"\n%@",marks];
        if(extra.length)[text appendFormat:@"\n%@",extra];
    }
    if(event.length)[text appendFormat:@"\n» %@",event];
    return text;
}
- (void)applyDebug:(VCImageCell *)cell identifier:(NSString *)identifier {
    BOOL show=self.debugOverlay && identifier.length;
    cell.debugButton.hidden=!show;
    if(!show){cell.onDebugTap=nil;return;}
    cell.debugLabel.text=[self debugSummary:identifier];
    __weak typeof(self) weakSelf=self;
    cell.onDebugTap=^{[weakSelf showThumbLog:identifier];};
}
- (void)refreshDebugOverlays {
    for(UICollectionViewCell *cell in self.thumbs.visibleCells)
        if([cell isKindOfClass:VCImageCell.class])[self applyDebug:(VCImageCell *)cell identifier:((VCImageCell *)cell).identifier];
}
- (NSString *)thumbLogText:(NSString *)identifier {
    NSMutableString *text=[NSMutableString string];
    NSUInteger idx=[self.displayedIDs indexOfObject:identifier];
    [text appendFormat:@"Ảnh %@ | id %@\nmultiple=%d limit=%lu\n",idx==NSNotFound?@"?":[NSString stringWithFormat:@"%lu",(unsigned long)idx+1],
        [identifier substringToIndex:MIN((NSUInteger)8,identifier.length)],self.multiple.on,(unsigned long)[self thumbLimit]];
    NSURL *file=[VCStore imageURLForID:identifier];
    if(file){unsigned long long size=[[NSFileManager.defaultManager attributesOfItemAtPath:file.path error:nil] fileSize];[text appendFormat:@"file store: .%@ %llu KB\n",file.pathExtension,size/1024];}
    else [text appendString:@"file store: chưa có\n"];
    [text appendFormat:@"NORM: %@\n--- log ---\n",[VCStore decodeNoteForID:identifier]?:@"(chưa có)"];
    for(NSString *line in self.thumbLogs[identifier])[text appendFormat:@"%@\n",line];
    return text;
}
- (void)showThumbLog:(NSString *)identifier {
    NSString *text=[self thumbLogText:identifier];
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Log xử lý ảnh" message:text preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Sao chép" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){UIPasteboard.generalPasteboard.string=text;}]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (NSString *)allThumbLogs {
    if(!self.thumbLogs.count)return @"";
    NSMutableString *out=[NSMutableString stringWithString:@"\n\n=== LOG XỬ LÝ ẢNH ===\n"];
    NSArray<NSString *> *ids=self.displayedIDs.count?self.displayedIDs:self.thumbLogs.allKeys;
    for(NSString *identifier in ids){
        if(!self.thumbLogs[identifier])continue;
        [out appendFormat:@"\n%@\n",[self thumbLogText:identifier]];
    }
    return out;
}

- (void)requestThumbnail:(NSString *)identifier fallback:(NSString *)fallback index:(NSUInteger)index {
    NSUInteger limit=[self thumbLimit];NSString *key=[self cacheKey:identifier limit:limit];if(self.pendingThumbs[key])return;
    NSUInteger generation=self.renderGeneration;self.pendingThumbs[key]=@(generation);
    [self appendThumbLog:identifier lines:@[[NSString stringWithFormat:@"[%.2fs] REQ ô %lu gen=%lu limit=%lu staging=%@",NSProcessInfo.processInfo.systemUptime-self.logEpoch,(unsigned long)index+1,(unsigned long)generation,(unsigned long)limit,fallback?@"có":@"không"]] event:@"đang tạo thumbnail…"];
    [self.displayQueue addOperationWithBlock:^{@autoreleasepool {
        NSMutableArray<NSString *> *lines=[NSMutableArray array];
        NSMutableDictionary<NSString *,NSString *> *st=[@{@"S":@"-",@"D":@"-",@"U":@"-",@"I":@"-",@"F":@"-",@"B":@"-",@"N":@"",@"ms":@"0"} mutableCopy];
        NSTimeInterval t0=NSProcessInfo.processInfo.systemUptime;
        void (^L)(NSString *)=^(NSString *s){[lines addObject:[NSString stringWithFormat:@"+%.0fms %@",(NSProcessInfo.processInfo.systemUptime-t0)*1000,s]];};
        UIImage *image=nil;BOOL fromStaging=NO,stagingBlank=NO;
        NSURL *stored=[VCStore imageURLForID:identifier];
        L([NSString stringWithFormat:@"store=%@ staging=%@",stored?stored.pathExtension:@"chưa có",fallback?@"có":@"không"]);
        // Fast path for every cell: ImageIO reads the URL and downsamples
        // directly to cell size. Never normalize every visible image merely
        // because the collection view requests its thumbnail.
        NSURL *input=stored ?: (fallback?[NSURL fileURLWithPath:fallback]:nil);
        if(input){
            CGImageRef cg=VCThumbnailFromURL(input,limit);
            if(cg){image=[UIImage imageWithCGImage:cg];CGImageRelease(cg);}
            BOOL blank=image && VCImageLooksBlack(image.CGImage);
            L([NSString stringWithFormat:@"IIO URL %@ blank=%d",image?@"ok":@"nil",blank]);
            st[@"I"]=image&&!blank?@"✓":@"✗";
            if(blank){image=nil;stagingBlank=!stored;}
            fromStaging=!stored && image!=nil;
            st[@"S"]=fromStaging?@"✓":(stagingBlank?@"B":@"-");
        }
        // Commit may have renamed the staging path while this operation ran.
        if(!image && !stored){
            stored=[VCStore imageURLForID:identifier];
            if(stored)stagingBlank=NO;
        }
        // Keep the hard-won normalizer/black-image fallback, but only for
        // an actual failed/blank thumbnail that is already in the store.
        NSData *data=nil;
        if(!image && stored && !stagingBlank){
            data=[VCStore dataForID:identifier];
            st[@"D"]=data.length?@"✓":@"✗";
            NSString *note=[VCStore decodeNoteForID:identifier];
            st[@"N"]=note?:@"";L([NSString stringWithFormat:@"fallback NORM %@",note?:@"-"]);
            if(data.length){
                CGImageRef cg=VCThumbnailFromData(data,limit);
                if(cg){image=[UIImage imageWithCGImage:cg];CGImageRelease(cg);}
                if(!image || VCImageLooksBlack(image.CGImage)){
                    UIImage *fallbackImage=VCScaledImage([UIImage imageWithData:data],limit);
                    if(fallbackImage)image=fallbackImage;
                    st[@"U"]=fallbackImage?@"✓":@"✗";
                }
            }
        }
        if((!image || VCImageLooksBlack(image.CGImage)) && stored && !stagingBlank){
            // Retry with the normalized renderer, not the same failed URL decoder.
            CGImageRef cg=VCCreateThumbnail([VCStore imageURLForID:identifier],limit);
            if(cg){image=[UIImage imageWithCGImage:cg];CGImageRelease(cg);}
            st[@"F"]=image?@"✓":@"✗";
        }
        BOOL finalBlank=image && VCImageLooksBlack(image.CGImage);
        st[@"B"]=image?(finalBlank?@"1":@"0"):@"-";
        st[@"ms"]=[NSString stringWithFormat:@"%.0f",(NSProcessInfo.processInfo.systemUptime-t0)*1000];
        L([NSString stringWithFormat:@"KẾT QUẢ: %@ blank=%@",image?@"có ảnh":(stagingBlank?@"bỏ (staging trống)":@"KHÔNG có ảnh"),st[@"B"]]);
        // A nonblank, correctly oriented staged thumbnail belongs to the
        // same immutable UUID after commit; keep it under the existing budget.
        if(image && !finalBlank)[self.imageCache setObject:image forKey:key cost:(NSUInteger)(image.size.width*image.size.height*4)];
        NSDictionary *status=[st copy];NSArray<NSString *> *log=[lines copy];
        dispatch_async(dispatch_get_main_queue(),^{
            if(generation!=self.renderGeneration)return;
            [self.pendingThumbs removeObjectForKey:key];
            NSString *current=index<self.displayedIDs.count?self.displayedIDs[index]:self.importItems[@(index)][@"id"];
            NSString *event=nil;
            if(stagingBlank)event=@"bỏ thumbnail tạm (ảnh trống)";
            else if(![current isEqualToString:identifier])event=@"ô đã đổi sang ảnh khác";
            if(!event || !self.thumbStatus[identifier])self.thumbStatus[identifier]=status;
            if(event){[self appendThumbLog:identifier lines:log event:event];[self refreshDebugOverlays];return;}
            NSIndexPath *path=[NSIndexPath indexPathForItem:index inSection:0];
            VCImageCell *cell=(VCImageCell *)[self.thumbs cellForItemAtIndexPath:path];
            if(image){
                if([cell.identifier isEqualToString:identifier]){cell.picture.image=image;event=@"đã gán vào ô";}
                else if(!cell && !self.movingImage){[self.thumbs reloadItemsAtIndexPaths:@[path]];event=@"ô chưa hiện → reload";}
                else event=@"ô đang hiện ảnh khác";
            } else {
                [self.thumbFailures addObject:key];
                if(!self.movingImage)[self.thumbs reloadItemsAtIndexPaths:@[path]];
                event=@"THẤT BẠI (✗)";
            }
            [self appendThumbLog:identifier lines:log event:event];[self refreshDebugOverlays];
        });
    }}];
}
- (NSString *)cacheKey:(NSString *)identifier limit:(NSUInteger)limit {
    return [NSString stringWithFormat:@"%@:%@:%lu",identifier,self.imageVersions[identifier] ?: @0,(unsigned long)limit];
}
- (void)refresh {
    if(self.importSession && !self.importSession.finished){[self.importSession record:@"refresh bị bỏ qua: lượt nhập chưa finished"];return;}
    // A refresh never reads image files, decodes pixels or waits for the store lock on main.
    [self updateBusyUI];NSUInteger request=++self.refreshGeneration;
    dispatch_async(self.worker,^{
        NSDictionary *state=[VCStore state];
        dispatch_async(dispatch_get_main_queue(),^{
            if(request!=self.refreshGeneration){[self.importSession record:@"refresh bị thay bằng lượt mới hơn"];return;}
            [self renderState:state];
        });
    });
}
- (void)renderState:(NSDictionary *)state {
    self.showingImportGrid=NO;self.importItems=nil;self.importFailures=nil;
    self.stateSnapshot=state;NSArray<NSString *> *ids=state[@"images"] ?: @[];
    BOOL layerEnabled=[state[@"previewLayerEnabled"] boolValue];
    self.multipleRow.hidden=layerEnabled;
    self.advanceRow.hidden=layerEnabled;
    self.enabled.on=[state[@"enabled"] boolValue];self.multiple.on=[state[@"multiple"] boolValue];
    self.advanceAfterCapture.on=state[@"advanceAfterCapture"] ? [state[@"advanceAfterCapture"] boolValue] : YES;
    [self.target setTitle:[NSString stringWithFormat:@"Chọn app target · %lu app",(unsigned long)[state[@"targets"] count]] forState:UIControlStateNormal];
    NSString *selected=[VCStore selectedImageInState:state];
    NSString *selection=[NSString stringWithFormat:@"[VCAM] Viền chọn %lu/%lu · target gần nhất: %@ · tự chuyển: %@",
        selected?(unsigned long)[ids indexOfObject:selected]+1:0UL,(unsigned long)ids.count,
        state[@"lastAdvancedBundle"] ?: @"-",self.advanceAfterCapture.on?@"bật":@"tắt"];
    dispatch_async(self.worker,^{[VCStore logTransition:selection];});
    BOOL changed=selected && ![selected isEqualToString:self.activeID];
    self.activeID=selected;
    [self.displayQueue cancelAllOperations];[self.pendingThumbs removeAllObjects];[self.thumbFailures removeAllObjects];++self.renderGeneration;
    self.displayedIDs=[ids copy];
    [self updateBusyUI];
    self.status.text=selected?[NSString stringWithFormat:@"Đang chọn ảnh %lu/%lu · Chạm để mở menu",
        (unsigned long)[ids indexOfObject:selected]+1,(unsigned long)ids.count]:@"Chọn ảnh để bắt đầu";
    if(layerEnabled && [state[@"beforePreviewLayer"][@"images"] count])
        self.status.text=@"PreviewLayer · Một ảnh. Tắt để trở về bộ ảnh cũ.";
    if(layerEnabled && [state[@"layerCaptureOnly"] boolValue])
        self.status.text=selected ? @"Chỉ thay ảnh khi chụp · Xem trước bằng camera thật. App lưu từ khung video có thể lưu ảnh thật." : @"PreviewLayer · Chọn một ảnh để chụp";
    [self.thumbs reloadData];[self layoutImageGrid];
    if(changed && self.multiple.on){
        [self.view layoutIfNeeded];
        [self.thumbs layoutIfNeeded];
        NSIndexPath *path=[NSIndexPath indexPathForItem:[ids indexOfObject:selected] inSection:0];
        UICollectionViewLayoutAttributes *attributes=[self.thumbs layoutAttributesForItemAtIndexPath:path];
        if(attributes)[self.gridScroll scrollRectToVisible:[self.thumbs convertRect:attributes.frame toView:self.gridScroll] animated:NO];
    }
    [self.importSession record:[NSString stringWithFormat:@"renderState gen=%lu ids=%lu multiple=%d",(unsigned long)self.renderGeneration,(unsigned long)ids.count,self.multiple.on]];
    // Chủ động yêu cầu thumbnail cho các ô nhìn thấy, không phụ thuộc vào lúc UIKit gọi cellForItem.
    NSUInteger prefetch=MIN(ids.count,self.multiple.on?(NSUInteger)9:(NSUInteger)1);
    for(NSUInteger i=0;i<prefetch;i++)
        if(![self.imageCache objectForKey:[self cacheKey:ids[i] limit:[self thumbLimit]]])[self requestThumbnail:ids[i] fallback:nil index:i];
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
    // PHPicker itself needs no library permission. Request it once to enable the
    // PhotoKit fallback; refusal must never prevent access to the system picker.
    if([PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite]==PHAuthorizationStatusNotDetermined){
        self.busy=YES;[self updateBusyUI];
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus status){
            dispatch_async(dispatch_get_main_queue(),^{
                self.busy=NO;[self updateBusyUI];
                NSLog(@"[VCAM_IMPORT] PhotoKit quyền sau yêu cầu=%ld",(long)status);
                [self presentPhotoPicker:append];
            });
        }];
        return;
    }
    [self presentPhotoPicker:append];
}
- (void)presentPhotoPicker:(BOOL)append {
    self.append=append;PHPickerConfiguration *config=[[PHPickerConfiguration alloc] initWithPhotoLibrary:PHPhotoLibrary.sharedPhotoLibrary];
    config.preferredAssetRepresentationMode=PHPickerConfigurationAssetRepresentationModeCurrent;
    config.filter=PHPickerFilter.imagesFilter;config.selectionLimit=self.multiple.on?0:1;config.selection=PHPickerConfigurationSelectionOrdered;
    PHPickerViewController *picker=[[PHPickerViewController alloc] initWithConfiguration:config];picker.delegate=self;[self presentViewController:picker animated:YES completion:nil];
}
- (void)beginImportDisplay:(VCImportSession *)session {
    self.importSession=session;self.showingImportGrid=YES;self.busy=YES;++self.refreshGeneration;++self.renderGeneration;
    [self.displayQueue cancelAllOperations];[self.pendingThumbs removeAllObjects];
    if(!self.append)self.displayedIDs=nil;
    [self.thumbFailures removeAllObjects];[self updateBusyUI];
    self.importItems=[NSMutableDictionary dictionary];self.importFailures=[NSMutableSet set];
    [self.thumbs reloadData];[self layoutImageGrid];self.thumbs.contentOffset=CGPointZero;
    self.status.text=[NSString stringWithFormat:@"Đang nhận 0/%lu ảnh từ thư viện…",(unsigned long)session.total];
    [session record:[NSString stringWithFormat:@"picker returned %lu items; file requests <= 6; memory fallbacks <= 2; display decoders <= 2; prepare all JPEGs before commit",(unsigned long)session.total]];
}
- (void)publishImportItem:(NSDictionary *)entry index:(NSUInteger)index session:(VCImportSession *)session {
    if(self.importSession!=session || session.finished)return;
    // Only the UI uses absolute grid positions; picker slots remain batch-relative.
    index+=self.displayedIDs.count;
    session.completed++;if(entry){session.ready++;self.importItems[@(index)]=entry;}
    else [self.importFailures addObject:@(index)];
    self.status.text=[NSString stringWithFormat:@"Đã nhận %lu/%lu ảnh · hoàn tất %lu yêu cầu",(unsigned long)session.ready,
        (unsigned long)session.total,(unsigned long)session.completed];
    [self.thumbs reloadItemsAtIndexPaths:@[[NSIndexPath indexPathForItem:index inSection:0]]];

}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    if(!results.count){[picker dismissViewControllerAnimated:YES completion:^{[self refresh];}];return;}
    VCImportSession *session=[VCImportSession new];session.total=results.count;
    [self beginImportDisplay:session];
    BOOL append=self.append;
    [picker dismissViewControllerAnimated:YES completion:^{
    [session record:@"picker dismissal finished"];
    // Keep the selected results alive and avoid presenting final errors over a dismissing picker.
    dispatch_async(self.worker,^{
        NSString *staging=[[[VCStore directory] stringByAppendingPathComponent:@".incoming"] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        BOOL ready=[[NSFileManager defaultManager] createDirectoryAtPath:staging withIntermediateDirectories:YES
            attributes:@{NSFilePosixPermissions:@0700} error:nil];
        [session record:[NSString stringWithFormat:@"staging ready=%d",ready]];
        if(!ready){dispatch_async(dispatch_get_main_queue(),^{session.finished=YES;self.busy=NO;[self refresh];[self message:@"Không tạo được thư mục nhập ảnh."];});return;}
        NSMutableArray *slots=[NSMutableArray array];for(NSUInteger i=0;i<results.count;i++)[slots addObject:NSNull.null];
        dispatch_group_t group=dispatch_group_create();
        dispatch_semaphore_t fallbackGate=dispatch_semaphore_create(2);
        for(NSUInteger index=0;index<results.count;index++) {
            PHPickerResult *result=results[index];dispatch_group_enter(group);
            [self.importQueue addOperationWithBlock:^{@autoreleasepool {
                @try {
                    NSDictionary *owned=VCLoadPickerImage(result,staging,session,index,fallbackGate);
                    // Show staged thumbnails while the app prepares the final JPEGs.
                    dispatch_async(dispatch_get_main_queue(),^{[self publishImportItem:owned index:index session:session];});
                    if(owned){@synchronized(slots){slots[index]=owned;}}
                } @finally {dispatch_group_leave(group);}
            }}];
        }
        dispatch_group_notify(group,self.worker,^{
            NSMutableArray<NSDictionary *> *entries=[NSMutableArray array];
            // All providers have finished. Prepare one image at a time and
            // publish only complete source/JPEG pairs, in picker order.
            for(NSUInteger i=0;i<slots.count;i++){@autoreleasepool {
                NSDictionary *slot=slots[i];
                if(![slot isKindOfClass:NSDictionary.class])continue;
                dispatch_async(dispatch_get_main_queue(),^{
                    if(self.importSession==session && !session.finished)
                        self.status.text=[NSString stringWithFormat:@"Chuẩn bị JPEG %lu/%lu…",(unsigned long)i+1,(unsigned long)slots.count];
                });
                [VCStore logTransition:[NSString stringWithFormat:@"[VCAM JPEG] import %lu start",(unsigned long)i+1]];
                NSDictionary *prepared=nil;
                @try { prepared=[VCStore prepareImportEntry:slot]; }
                @catch(NSException *e){ [session record:e.name]; }
                if(prepared)[entries addObject:prepared];
                NSString *event=[NSString stringWithFormat:@"[VCAM JPEG] import %lu %@",(unsigned long)i+1,prepared?@"ready":@"failed"];
                [session record:event];[VCStore logTransition:event];
            }}
            NSTimeInterval committing=NSProcessInfo.processInfo.systemUptime;
            BOOL saved=entries.count && [VCStore commitImportedFiles:entries append:append];
            [session record:[NSString stringWithFormat:@"commit %.1f ms saved=%lu/%lu",(NSProcessInfo.processInfo.systemUptime-committing)*1000,
                (unsigned long)(saved?entries.count:0),(unsigned long)results.count]];
            [[NSFileManager defaultManager] removeItemAtPath:staging error:nil];
            NSDictionary *committedState=[VCStore state];
            dispatch_async(dispatch_get_main_queue(),^{
                if(self.importSession!=session)return;
                session.finished=YES;self.busy=NO;
                ++self.refreshGeneration;
                [self renderState:committedState];
                [session record:@"batch finished; committed grid rendered"];
                // Catch a target capture between the snapshot and main-thread handoff.
                dispatch_async(self.worker,^{
                    NSDictionary *latest=[VCStore state];
                    if(![latest isEqual:committedState])dispatch_async(dispatch_get_main_queue(),^{
                        if(!self.busy && !self.movingImage)[self refresh];
                    });
                });
                // Success is shown inline; avoid a modal alert interrupting six quick thumbnails.
                if(!saved || entries.count!=results.count){
                    PHAuthorizationStatus auth=[PHPhotoLibrary authorizationStatusForAccessLevel:PHAccessLevelReadWrite];
                    NSString *hint=@"Mở Nhật ký nhập ảnh để xem đường nhận dữ liệu bị lỗi.";
                    if(!entries.count && (auth==PHAuthorizationStatusDenied || auth==PHAuthorizationStatusRestricted || auth==PHAuthorizationStatusNotDetermined || auth==PHAuthorizationStatusLimited))
                        hint=@"Kiểm tra quyền Ảnh của VCAM trong Cài đặt, bảo đảm các ảnh cần nhập được cấp quyền. Mở Nhật ký nhập ảnh để xem chi tiết.";
                    [self message:[NSString stringWithFormat:@"Nhận %lu ảnh · Lưu %lu ảnh. %@",(unsigned long)results.count,(unsigned long)(saved?entries.count:0),hint]];
                }
            });
        });
    });
    }];
}
- (void)importReport {
    NSString *report=[([self.importSession report] ?: @"Chưa có lượt nhập ảnh trong phiên mở app này.") stringByAppendingString:[self allThumbLogs]];
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Nhật ký nhập ảnh" message:report preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Sao chép" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){UIPasteboard.generalPasteboard.string=report;}]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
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
- (void)openPhoto:(NSString *)identifier number:(NSUInteger)number {
    self.busy=YES;[self updateBusyUI];
    dispatch_async(self.worker,^{@autoreleasepool {
        UIImage *image=[UIImage imageWithData:[VCStore dataForID:identifier]];
        dispatch_async(dispatch_get_main_queue(),^{
            self.busy=NO;[self refresh];if(!image){[self message:@"Không đọc được ảnh."];return;}
            VCPhotoEditor *editor=[VCPhotoEditor new];editor.title=[NSString stringWithFormat:@"Ảnh %lu",(unsigned long)number];editor.original=image;
            __weak typeof(self) weakSelf=self;editor.completion=^(UIImage *result){[weakSelf persist:result identifier:identifier];};
            [self presentViewController:[[UINavigationController alloc] initWithRootViewController:editor] animated:YES completion:nil];
        });
    }});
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
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    for(UIView *view=touch.view;view && view!=self.thumbs;view=view.superview)
        if([view isKindOfClass:UIControl.class])return NO;
    return !self.busy && !self.showingImportGrid;
}
- (BOOL)collectionView:(UICollectionView *)view canMoveItemAtIndexPath:(NSIndexPath *)path {
    return !self.busy && !self.showingImportGrid && self.displayedIDs.count>1 && path.item<self.displayedIDs.count;
}
- (NSIndexPath *)collectionView:(UICollectionView *)view targetIndexPathForMoveFromItemAtIndexPath:(NSIndexPath *)source toProposedIndexPath:(NSIndexPath *)destination {
    return destination.item<self.displayedIDs.count?destination:source;
}
- (void)collectionView:(UICollectionView *)view moveItemAtIndexPath:(NSIndexPath *)source toIndexPath:(NSIndexPath *)destination {
    NSArray *previous=self.displayedIDs;
    if(source.item==destination.item || source.item>=previous.count || destination.item>=previous.count)return;
    NSMutableArray *ordered=[previous mutableCopy];
    NSString *identifier=ordered[source.item];
    [ordered removeObjectAtIndex:source.item];
    [ordered insertObject:identifier atIndex:destination.item];
    self.displayedIDs=ordered;
    self.busy=YES;
    [self updateBusyUI];
    dispatch_async(self.worker,^{
        BOOL ok=[VCStore update:^(NSMutableDictionary *s){
            if(![s[@"images"] isEqualToArray:previous])return;
            s[@"images"]=ordered;
            s[@"start"]=@0;
            s[@"cursors"]=@{};
        }];
        dispatch_async(dispatch_get_main_queue(),^{
            self.busy=NO;
            [self refresh];
            if(!ok)[self message:@"Không lưu được thứ tự ảnh."];
        });
    });
}
- (void)imagePressed:(UILongPressGestureRecognizer *)gesture {
    CGPoint point=[gesture locationInView:self.thumbs];
    if(gesture.state==UIGestureRecognizerStateBegan){
        NSIndexPath *path=[self.thumbs indexPathForItemAtPoint:point];
        if(path && [self collectionView:self.thumbs canMoveItemAtIndexPath:path])
            self.movingImage=[self.thumbs beginInteractiveMovementForItemAtIndexPath:path];
    } else if(self.movingImage){
        if(gesture.state==UIGestureRecognizerStateChanged)[self.thumbs updateInteractiveMovementTargetPosition:point];
        else {
            self.movingImage=NO;
            if(gesture.state==UIGestureRecognizerStateEnded)[self.thumbs endInteractiveMovement];
            else [self.thumbs cancelInteractiveMovement];
        }
    }
}
- (void)confirmDelete:(NSString *)identifier {
    if(self.busy || self.movingImage)return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Xóa ảnh khỏi VCAM?" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Xóa" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action){
        [self updateState:^(NSMutableDictionary *s){
            NSMutableArray *images=[s[@"images"] mutableCopy];
            [images removeObject:identifier];
            s[@"images"]=images;
            s[@"start"]=@0;
            s[@"cursors"]=@{};
        }];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)showImageActions:(NSString *)identifier {
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Ảnh trong VCAM" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Chọn ảnh" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        self.busy=YES;[self updateBusyUI];
        dispatch_async(self.worker,^{
            BOOL ok=[VCStore selectImageForTargets:identifier];
            [VCStore logTransition:ok?@"[VCAM] Chọn thủ công OK":@"[VCAM] Chọn thủ công thất bại"];
            dispatch_async(dispatch_get_main_queue(),^{
                self.busy=NO;
                if(ok)self.activeID=identifier;
                [self refresh];
                if(!ok)[self message:@"Không chuẩn bị hoặc lưu được ảnh đã chọn. Vẫn giữ ảnh trước đó."];
            });
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cắt" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        self.activeID=identifier;
        [self crop];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Lật" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        self.activeID=identifier;
        [self mirror];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Xem và chỉnh sửa" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        NSUInteger index=[self.displayedIDs indexOfObject:identifier];
        if(index!=NSNotFound && !self.busy)[self openPhoto:identifier number:index+1];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)chooseAppearance {
    UIUserInterfaceStyle current=[VCController savedAppearance];
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"Giao diện" message:nil preferredStyle:UIAlertControllerStyleAlert];
    for(NSNumber *value in @[@(UIUserInterfaceStyleLight),@(UIUserInterfaceStyleDark),@(UIUserInterfaceStyleUnspecified)]){
        UIUserInterfaceStyle style=value.integerValue;
        NSString *name=VCAppearanceName(style);
        NSString *title=style==current ? [@"✓  " stringByAppendingString:name] : name;
        [alert addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
            [NSUserDefaults.standardUserDefaults setInteger:style forKey:VCAppearanceKey];
            self.view.window.overrideUserInterfaceStyle=style;
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)menu {
    if(self.busy){[self importReport];return;}UIAlertController *a=[UIAlertController alertControllerWithTitle:@"Tùy chọn" message:nil preferredStyle:UIAlertControllerStyleAlert];
    NSString *appearance=[@"Giao diện: " stringByAppendingString:VCAppearanceName([VCController savedAppearance])];
    BOOL layerEnabled=[self.stateSnapshot[@"previewLayerEnabled"] boolValue];
    [a addAction:[UIAlertAction actionWithTitle:layerEnabled?@"Tắt PreviewLayer":@"Bật PreviewLayer" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        [self updateState:^(NSMutableDictionary *state){state[@"previewLayerEnabled"]=@(!layerEnabled);}];
    }]];
    if(layerEnabled){
        BOOL captureOnly=[self.stateSnapshot[@"layerCaptureOnly"] boolValue];
        NSString *title=captureOnly?@"✓ Chỉ thay ảnh khi chụp":@"Chỉ thay ảnh khi chụp";
        [a addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
            [self updateState:^(NSMutableDictionary *state){
                if([state[@"previewLayerEnabled"] boolValue])state[@"layerCaptureOnly"]=@(!captureOnly);
            }];
        }]];
    }
    [a addAction:[UIAlertAction actionWithTitle:appearance style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){
        [self dismissViewControllerAnimated:YES completion:^{[self chooseAppearance];}];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Nhật ký chuyển ảnh" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){
        VCTransitionViewer *viewer=[VCTransitionViewer new];
        viewer.worker=self.worker;
        [self.navigationController pushViewController:viewer animated:YES];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Nhật ký nhập ảnh" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[self dismissViewControllerAnimated:YES completion:^{[self importReport];}];}]];
    [a addAction:[UIAlertAction actionWithTitle:layerEnabled?@"Chọn ảnh PreviewLayer":@"Nhập hoặc thay bộ ảnh" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[self dismissViewControllerAnimated:YES completion:^{[self choose];}];}]];
    [a addAction:[UIAlertAction actionWithTitle:self.debugOverlay?@"Tắt log trên ảnh":@"Bật log trên ảnh" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){self.debugOverlay=!self.debugOverlay;[NSUserDefaults.standardUserDefaults setBool:self.debugOverlay forKey:@"VCDebugOverlay"];[self refreshDebugOverlays];}]];
    if(!layerEnabled)[a addAction:[UIAlertAction actionWithTitle:@"Bắt đầu lại từ ảnh 1" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[self updateState:^(NSMutableDictionary *s){s[@"start"]=@0;s[@"cursors"]=@{};}];}]];
    [a addAction:[UIAlertAction actionWithTitle:layerEnabled?@"Xóa ảnh PreviewLayer":@"Xóa toàn bộ ảnh" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){
        [self updateState:^(NSMutableDictionary *s){s[@"images"]=@[];s[@"start"]=@0;s[@"cursors"]=@{};}];}]];
    [a addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];[self presentViewController:a animated:YES completion:nil];
}
@end
