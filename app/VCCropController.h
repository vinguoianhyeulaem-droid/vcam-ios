#import <UIKit/UIKit.h>
@interface VCCropController : UIViewController
@property(nonatomic,strong) UIImage *image;
@property(nonatomic,copy) void (^completion)(UIImage *image);
@end
