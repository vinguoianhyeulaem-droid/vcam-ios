#import <Foundation/Foundation.h>
@interface CPDistributedMessagingCenter : NSObject
+ (instancetype)centerNamed:(NSString *)name;
- (void)runServerOnCurrentThread;
- (void)registerForMessageName:(NSString *)name target:(id)target selector:(SEL)selector;
- (NSDictionary *)sendMessageAndReceiveReplyName:(NSString *)name userInfo:(NSDictionary *)info;
@end
#ifdef __cplusplus
extern "C" {
#endif
void rocketbootstrap_distributedmessagingcenter_apply(CPDistributedMessagingCenter *center);
#ifdef __cplusplus
}
#endif
