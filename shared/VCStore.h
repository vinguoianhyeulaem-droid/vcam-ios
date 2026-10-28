#import <Foundation/Foundation.h>
@interface VCStore : NSObject
+ (NSDictionary *)state;
+ (BOOL)update:(void (^)(NSMutableDictionary *state))block;
+ (NSString *)directory;
+ (NSData *)dataForID:(NSString *)identifier;
+ (BOOL)saveImage:(NSData *)data identifier:(NSString *)identifier;
+ (NSDictionary *)nextForBundle:(NSString *)bundle;
@end
