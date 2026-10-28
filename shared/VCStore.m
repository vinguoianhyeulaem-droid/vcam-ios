#import "VCStore.h"
#import "VCSequence.h"
#include <sys/file.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
@implementation VCStore
+ (NSString *)directory {
    NSString *path = @"/var/mobile/Library/VCAMIOS";
    [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];
    return path;
}
+ (NSString *)path { return [[self directory] stringByAppendingPathComponent:@"state.plist"]; }
+ (NSMutableDictionary *)read {
    NSMutableDictionary *s = [[NSDictionary dictionaryWithContentsOfFile:[self path]] mutableCopy];
    if (!s) s = [@{@"enabled":@NO,@"multiple":@YES,@"images":@[],@"targets":@[],@"cursors":@{}} mutableCopy];
    return s;
}
+ (int)lock {
    NSString *path = [[self directory] stringByAppendingPathComponent:@"state.lock"];
    int fd = open(path.fileSystemRepresentation,O_CREAT|O_RDWR,0600);
    if (fd < 0) return -1;
    if (flock(fd,LOCK_EX) != 0) { close(fd); return -1; }
    return fd;
}
+ (NSDictionary *)state {
    int fd = [self lock]; if (fd < 0) return @{};
    NSDictionary *s = [[self read] copy]; flock(fd,LOCK_UN); close(fd); return s;
}
+ (BOOL)update:(void (^)(NSMutableDictionary *))block {
    int fd = [self lock]; if (fd < 0) return NO;
    BOOL ok = NO;
    @try { NSMutableDictionary *s = [self read]; block(s); ok = [s writeToFile:[self path] atomically:YES];
        if (ok) {
            NSSet *keep = [NSSet setWithArray:s[@"images"] ?: @[]];
            for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[self directory] error:nil]) {
                if ([name.pathExtension isEqualToString:@"jpg"] && ![keep containsObject:name.stringByDeletingPathExtension])
                    [[NSFileManager defaultManager] removeItemAtPath:[[self directory] stringByAppendingPathComponent:name] error:nil];
            }
        } }
    @finally { flock(fd,LOCK_UN); close(fd); }
    return ok;
}
+ (BOOL)validID:(NSString *)identifier {
    return [identifier isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:identifier] != nil;
}
+ (NSData *)dataForID:(NSString *)identifier {
    if (![self validID:identifier]) return nil;
    return [NSData dataWithContentsOfFile:[[self directory] stringByAppendingPathComponent:[identifier stringByAppendingString:@".jpg"]]];
}
+ (BOOL)saveImage:(NSData *)data identifier:(NSString *)identifier {
    if (![self validID:identifier] || data.length == 0 || data.length > 8*1024*1024) return NO;
    return [data writeToFile:[[self directory] stringByAppendingPathComponent:[identifier stringByAppendingString:@".jpg"]] atomically:YES];
}
+ (NSDictionary *)nextForBundle:(NSString *)bundle {
    int fd = [self lock]; if (fd < 0) return @{ @"error":@"store-lock" };
    NSDictionary *result;
    @try {
        NSMutableDictionary *s = [self read];
        NSArray *ids = s[@"images"];
        if (![bundle isKindOfClass:NSString.class] || ![s[@"enabled"] boolValue] || ![s[@"targets"] containsObject:bundle] || ids.count == 0) {
            result = @{ @"error":@"disabled-or-unselected" };
        } else {
            NSMutableDictionary *cursors = [s[@"cursors"] mutableCopy] ?: [NSMutableDictionary dictionary];
            NSNumber *saved = cursors[bundle];
            NSUInteger index = VCSequenceIndex(ids.count,saved != nil,saved.unsignedIntegerValue,[s[@"start"] unsignedIntegerValue]);
            NSData *data = [self dataForID:ids[index]];
            if (!data.length || data.length > 8*1024*1024) result = @{ @"error":@"image-missing" };
            else {
                cursors[bundle] = @(VCSequenceNext(ids.count,index)); s[@"cursors"] = cursors;
                if ([s writeToFile:[self path] atomically:YES]) {
                    result = @{ @"jpeg":data,@"index":@(index),@"count":@(ids.count) };
                    NSLog(@"[VCAM_IOS] next bundle=%@ image=%lu/%lu",bundle,(unsigned long)index+1,(unsigned long)ids.count);
                } else result = @{ @"error":@"cursor-save" };
            }
        }
    } @finally { flock(fd,LOCK_UN); close(fd); }
    return result;
}
@end
