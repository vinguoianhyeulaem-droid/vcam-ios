#import <UIKit/UIKit.h>
#import "VCController.h"
@interface VCApp : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation VCApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window=[[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UINavigationController *nav=[[UINavigationController alloc] initWithRootViewController:[VCController new]];
    self.window.overrideUserInterfaceStyle=[VCController savedAppearance];
    self.window.rootViewController=nav;
    [self.window makeKeyAndVisible];return YES;
}
@end
int main(int argc,char **argv) {@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(VCApp.class));}}
