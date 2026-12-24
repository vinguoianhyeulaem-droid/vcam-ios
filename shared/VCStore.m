#import "VCStore.h"
#import "VCSequence.h"
#import "VCPreviewSignal.h"
#import "VCImageIO.h"
#include <sys/file.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

@interface VCStore ()
+ (NSDictionary *)consumeForBundle:(NSString *)bundle frameToken:(NSString *)token;
+ (NSString *)previewTokenForID:(NSString *)identifier;
+ (NSData *)dataForID:(NSString *)identifier token:(NSString **)outToken;
@end

@implementation VCStore

+ (NSString *)directory {
    NSString *path = @"/var/mobile/Library/VCAMIOS";
    [[NSFileManager defaultManager] createDirectoryAtPath:path
                              withIntermediateDirectories:YES
                                               attributes:@{NSFilePosixPermissions: @0700}
                                                    error:nil];
    return path;
}

+ (NSString *)path {
    return [[self directory] stringByAppendingPathComponent:@"state.plist"];
}

+ (NSMutableDictionary *)read {
    NSMutableDictionary *s = [[NSDictionary dictionaryWithContentsOfFile:[self path]] mutableCopy];
    if (!s) {
        s = [@{
            @"enabled": @NO,
            @"multiple": @YES,
            @"images": @[],
            @"targets": @[],
            @"cursors": @{}
        } mutableCopy];
    }
    return s;
}

+ (NSString *)selectedImageInState:(NSDictionary *)state {
    NSArray *images = state[@"images"];
    if (!images.count) return nil;
    NSArray *targets = state[@"targets"];
    NSDictionary *cursors = state[@"cursors"];
    NSString *bundle = state[@"lastAdvancedBundle"];
    NSNumber *saved = bundle && [targets containsObject:bundle] ? cursors[bundle] : nil;
    // Older installations have cursor values but no lastAdvancedBundle.
    if (!saved) {
        for (NSString *target in targets) {
            saved = cursors[target];
            if (saved) break;
        }
    }
    return images[VCSequenceIndex(images.count, saved != nil, saved.unsignedIntegerValue,
                                  [state[@"start"] unsignedIntegerValue])];
}

+ (int)lock {
    NSString *path = [[self directory] stringByAppendingPathComponent:@"state.lock"];
    int fd = open(path.fileSystemRepresentation, O_CREAT | O_RDWR, 0600);
    if (fd < 0) return -1;
    if (flock(fd, LOCK_EX) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

+ (NSDictionary *)state {
    int fd = [self lock];
    if (fd < 0) return @{};
    @try {
        return [[self read] copy];
    } @finally {
        flock(fd, LOCK_UN);
        close(fd);
    }
}

+ (NSString *)imagePath:(NSString *)identifier suffix:(NSString *)suffix {
    return [[self directory] stringByAppendingPathComponent:[identifier stringByAppendingString:suffix]];
}

+ (int)imageLock:(NSString *)identifier {
    NSString *dir = [[self directory] stringByAppendingPathComponent:@".image-locks"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:@{NSFilePosixPermissions: @0700}
                                                    error:nil];
    // Keep lock files: unlinking a lock can create two independent locks for one image.
    int fd = open([[dir stringByAppendingPathComponent:identifier] fileSystemRepresentation], O_CREAT | O_RDWR, 0600);
    if (fd < 0) return -1;
    if (flock(fd, LOCK_EX) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

// A cross-process gate prevents separate JPEG misses from decoding large
// images concurrently. Cached JPEG reads do not use this gate.
+ (int)normalizationLock {
    NSString *path = [[self directory] stringByAppendingPathComponent:@".jpeg-normalize.lock"];
    int fd = open(path.fileSystemRepresentation, O_CREAT | O_RDWR, 0600);
    if (fd < 0) return -1;
    if (flock(fd, LOCK_EX) != 0) { close(fd); return -1; }
    return fd;
}

+ (BOOL)validID:(NSString *)identifier {
    return [identifier isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:identifier] != nil;
}

+ (void)removeFilesForID:(NSString *)identifier {
    if (![self validID:identifier]) return;
    int fd = [self imageLock:identifier];
    if (fd < 0) return;
    @try {
        for (NSString *suffix in @[@".jpg", @".source", @".note"]) {
            [[NSFileManager defaultManager] removeItemAtPath:[self imagePath:identifier suffix:suffix] error:nil];
        }
    } @finally {
        flock(fd, LOCK_UN);
        close(fd);
    }
}

+ (void)removeOldImages:(NSArray *)before keeping:(NSArray *)after {
    NSSet *keep = [NSSet setWithArray:after ?: @[]];
    for (NSString *identifier in before) {
        if (![keep containsObject:identifier]) {
            [self removeFilesForID:identifier];
        }
    }
}

+ (BOOL)update:(void (^)(NSMutableDictionary *))block {
    if (!block) return NO;
    int fd = [self lock];
    if (fd < 0) return NO;
    BOOL ok = NO;
    @try {
        NSMutableDictionary *s = [self read];
        NSArray *before = [s[@"images"] copy] ?: @[];
        block(s);
        if (![s[@"cursors"] count]) [s removeObjectForKey:@"lastAdvancedBundle"];
        ok = [s writeToFile:[self path] atomically:YES];
        // Only delete IDs removed by this transaction; never delete another import's files.
        if (ok) {
            [self removeOldImages:before keeping:s[@"images"]];
        }
    } @finally {
        flock(fd, LOCK_UN);
        close(fd);
    }
    if (ok) VCPostPreviewChanged();
    return ok;
}

+ (BOOL)setMultiple:(BOOL)multiple currentIdentifier:(NSString *)identifier {
    return [self update:^(NSMutableDictionary *s) {
        s[@"multiple"] = @(multiple);
        NSMutableArray *images = multiple ? ([s[@"images"] mutableCopy] ?: [NSMutableArray array]) : [NSMutableArray array];
        if (multiple && identifier && [images containsObject:identifier]) {
            [images removeObject:identifier];
            [images insertObject:identifier atIndex:0];
        }
        s[@"images"] = images;
        s[@"start"] = @0;
        s[@"cursors"] = @{};
    }];
}

+ (BOOL)commitImportedFiles:(NSArray<NSDictionary *> *)entries append:(BOOL)append {
    if (!entries.count) return NO;
    int fd = [self lock];
    if (fd < 0) return NO;
    BOOL ok = NO;
    NSMutableArray *promoted = [NSMutableArray array];
    @try {
        NSMutableDictionary *s = [self read];
        NSArray *before = [s[@"images"] copy] ?: @[];
        NSMutableArray *list = append ? [before mutableCopy] : [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet setWithArray:before];
        for (NSDictionary *entry in entries) {
            NSString *identifier = entry[@"id"], *path = entry[@"path"];
            if (![self validID:identifier] || ![path isKindOfClass:NSString.class] || [seen containsObject:identifier]) {
                return NO;
            }
            [seen addObject:identifier];
            NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
            unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
            if (![attrs[NSFileType] isEqual:NSFileTypeRegular] || size == 0 || size > 64ULL * 1024 * 1024) {
                return NO;
            }
            // Staging lives on the same volume; promotion is a rename, no pixel work here.
            if (![[NSFileManager defaultManager] moveItemAtPath:path
                                                      toPath:[self imagePath:identifier suffix:@".source"]
                                                       error:nil]) {
                return NO;
            }
            [promoted addObject:identifier];
            [list addObject:identifier];
        }
        s[@"images"] = list;
        // Appending leaves all existing indices valid. Keep the live cursors
        // read under state.lock, including captures made while picking photos.
        if (!append || !before.count) {
            [s removeObjectForKey:@"lastAdvancedBundle"];
            s[@"start"] = @0;
            s[@"cursors"] = @{};
        }
        ok = [s writeToFile:[self path] atomically:YES];
        if (ok) {
            [self removeOldImages:before keeping:list];
        }
    } @finally {
        if (!ok) {
            for (NSString *identifier in promoted) {
                [self removeFilesForID:identifier];
            }
        }
        flock(fd, LOCK_UN);
        close(fd);
    }
    if (ok) VCPostPreviewChanged();
    return ok;
}

+ (BOOL)selectImageForTargets:(NSString *)identifier {
    // Prepare outside state.lock so the daemon can continue serving the old
    // selection. Resolve the UUID again in case the list changed during decode.
    if (![self validID:identifier] || ![self dataForID:identifier].length) return NO;
    __block BOOL found = NO;
    BOOL saved = [self update:^(NSMutableDictionary *state) {
        NSArray *images = state[@"images"];
        NSUInteger index = images.count ? [images indexOfObject:identifier] : NSNotFound;
        if (index == NSNotFound) return;
        state[@"start"] = @(index);
        state[@"cursors"] = @{};
        found = YES;
    }];
    return saved && found;
}

+ (NSURL *)imageURLForID:(NSString *)identifier {
    if (![self validID:identifier]) return nil;
    // Prefer the 1600px derivative when already prepared; edits replace that JPEG.
    for (NSString *suffix in @[@".jpg", @".source"]) {
        NSString *path = [self imagePath:identifier suffix:suffix];
        if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
            return [NSURL fileURLWithPath:path];
        }
    }
    return nil;
}

+ (NSData *)dataForID:(NSString *)identifier {
    return [self dataForID:identifier token:NULL];
}

+ (NSData *)dataForID:(NSString *)identifier token:(NSString **)outToken {
    if (outToken) *outToken = nil;
    if (![self validID:identifier]) return nil;
    int fd = [self imageLock:identifier];
    if (fd < 0) return nil;
    NSData *result = nil;
    @try {
        NSString *jpegPath = [self imagePath:identifier suffix:@".jpg"];
        result = [NSData dataWithContentsOfFile:jpegPath options:NSDataReadingMappedIfSafe error:nil];
        if (!result.length) {
            NSURL *source = [NSURL fileURLWithPath:[self imagePath:identifier suffix:@".source"]];
            if (![[NSFileManager defaultManager] fileExistsAtPath:source.path]) return nil;
            int normalizeFD = [self normalizationLock];
            if (normalizeFD < 0) return nil;
            @try {
            // Ghi lại cách chuẩn hóa ảnh (định dạng, kích thước, từng bước giải mã, thời gian) để hiển thị log trên ô ảnh.
            NSString *note = nil;
            CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
            result = VCNormalizedJPEGEx(source, &note);
            double elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000.0;
            unsigned long long sourceSize = [[[NSFileManager defaultManager] attributesOfItemAtPath:source.path error:nil] fileSize];
            BOOL written = YES;
            if (result.length && ![result writeToFile:jpegPath atomically:YES]) {
                written = NO;
                result = nil;
            }
            NSString *line = [NSString stringWithFormat:@"%@ | %.0fms src=%lluKB out=%luKB%@%@",
                note ?: @"-", elapsed, sourceSize / 1024, (unsigned long)(result.length / 1024),
                written ? @"" : @" | GHI FILE LOI",
                result.length ? @"" : @" | KHONG TAO DUOC JPEG"];
            [line writeToFile:[self imagePath:identifier suffix:@".note"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
            } @finally { flock(normalizeFD, LOCK_UN); close(normalizeFD); }
        }
        if (result.length > 8 * 1024 * 1024) {
            result = nil;
        }
        // Capture the file identity under the same image lock as its bytes.
        if (outToken && result.length) *outToken = [self previewTokenForID:identifier];
    } @finally {
        flock(fd, LOCK_UN);
        close(fd);
    }
    return result;
}

+ (NSString *)decodeNoteForID:(NSString *)identifier {
    if (![self validID:identifier]) return nil;
    return [NSString stringWithContentsOfFile:[self imagePath:identifier suffix:@".note"] encoding:NSUTF8StringEncoding error:nil];
}

+ (BOOL)saveImage:(NSData *)data identifier:(NSString *)identifier {
    if (![self validID:identifier] || !data.length || data.length > 8 * 1024 * 1024) return NO;
    int stateFD = [self lock];
    if (stateFD < 0) return NO;
    BOOL ok = NO;
    @try {
        // An edit and a preview must see a consistent file identity and bytes.
        // Match the state -> image lock order used by nextForBundle and deletion.
        int fd = [self imageLock:identifier];
        if (fd < 0) return NO;
        @try {
            ok = [data writeToFile:[self imagePath:identifier suffix:@".jpg"] atomically:YES];
            if (ok) {
                [[NSFileManager defaultManager] removeItemAtPath:[self imagePath:identifier suffix:@".source"] error:nil];
                [[NSString stringWithFormat:@"luu tu trinh chinh sua | out=%luKB", (unsigned long)(data.length / 1024)]
                    writeToFile:[self imagePath:identifier suffix:@".note"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
            }
        } @finally {
            flock(fd, LOCK_UN);
            close(fd);
        }
    } @finally {
        flock(stateFD, LOCK_UN);
        close(stateFD);
    }
    if (ok) VCPostPreviewChanged();
    return ok;
}

// UUID changes on replacement. File identity changes on an edit of the same UUID.
// A lazy .source -> .jpg warm may refresh the token once, without changing the image.
+ (NSString *)previewTokenForID:(NSString *)identifier {
    NSURL *url = [self imageURLForID:identifier];
    struct stat st;
    if (!url || stat(url.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return nil;
    return [NSString stringWithFormat:@"%@:%@:%llu:%lld:%lld:%ld",
        identifier, url.pathExtension, (unsigned long long)st.st_ino,
        (long long)st.st_size, (long long)st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec];
}

// Short snapshot only. Never hold state.lock while normalizing a preview.
+ (NSDictionary *)previewSelectionForBundle:(NSString *)bundle {
    int fd = [self lock];
    if (fd < 0) return @{@"available": @NO, @"error": @"store-lock"};
    @try {
        NSDictionary *s = [self read];
        NSArray *ids = s[@"images"];
        if (![bundle isKindOfClass:NSString.class] || ![s[@"enabled"] boolValue] || ![s[@"targets"] containsObject:bundle] || !ids.count)
            return @{@"available": @NO, @"error": @"disabled-or-unselected"};
        NSNumber *saved = s[@"cursors"][bundle];
        NSUInteger index = VCSequenceIndex(ids.count, saved != nil, saved.unsignedIntegerValue, [s[@"start"] unsignedIntegerValue]);
        NSString *identifier = ids[index];
        NSString *token = [self previewTokenForID:identifier];
        if (!token.length) return @{@"available": @NO, @"error": @"image-missing"};
        return @{@"available": @YES, @"id": identifier, @"token": token, @"index": @(index), @"count": @(ids.count)};
    } @finally { flock(fd, LOCK_UN); close(fd); }
}

+ (NSDictionary *)previewForBundle:(NSString *)bundle knownToken:(NSString *)knownToken {
    // Revalidate after the unlocked read. Edits or replacement during JPEG
    // preparation must not pair old bytes with a newer token.
    for (NSUInteger attempt = 0; attempt < 2; attempt++) {
        @autoreleasepool {
            NSDictionary *selection = [self previewSelectionForBundle:bundle];
            if (![selection[@"available"] boolValue]) return selection;
            NSString *identifier = selection[@"id"], *token = selection[@"token"];
            if ([knownToken isEqualToString:token]) return @{@"available": @YES, @"unchanged": @YES, @"token": token};
            NSString *loadedToken = nil;
            NSData *data = [self dataForID:identifier token:&loadedToken];
            NSDictionary *latest = [self previewSelectionForBundle:bundle];
            if (![latest[@"available"] boolValue]) return latest;
            if (![identifier isEqualToString:latest[@"id"]] || ![loadedToken isEqualToString:latest[@"token"]]) {
                if (!data.length && [identifier isEqualToString:latest[@"id"]] && [token isEqualToString:latest[@"token"]])
                    return @{@"available": @NO, @"error": @"image-missing"};
                continue;
            }
            if (!data.length || data.length > 8 * 1024 * 1024)
                return @{@"available": @NO, @"error": @"image-missing"};
            return @{@"available": @YES, @"token": loadedToken, @"jpeg": data, @"index": latest[@"index"], @"count": latest[@"count"]};
        }
    }
    return @{@"available": @NO, @"retry": @YES, @"error": @"selection-changed"};
}

+ (NSDictionary *)nextForBundle:(NSString *)bundle {
    return [self consumeForBundle:bundle frameToken:nil];
}

+ (NSDictionary *)frameSavedForBundle:(NSString *)bundle token:(NSString *)token {
    if (![token isKindOfClass:NSString.class] || !token.length || token.length > 512)
        return @{@"error": @"invalid-token"};
    return [self consumeForBundle:bundle frameToken:token];
}

+ (NSDictionary *)consumeForBundle:(NSString *)bundle frameToken:(NSString *)token {
    int fd = [self lock];
    if (fd < 0) return @{@"error": @"store-lock"};
    NSDictionary *result = nil;
    BOOL cursorChanged = NO;
    @try {
        NSMutableDictionary *s = [self read];
        NSArray *ids = s[@"images"];
        if (![bundle isKindOfClass:NSString.class] || ![s[@"enabled"] boolValue] || ![s[@"targets"] containsObject:bundle] || ids.count == 0) {
            result = @{@"error": @"disabled-or-unselected"};
        } else {
            NSMutableDictionary *cursors = [s[@"cursors"] mutableCopy] ?: [NSMutableDictionary dictionary];
            NSNumber *saved = cursors[bundle];
            NSUInteger index = VCSequenceIndex(ids.count, saved != nil, saved.unsignedIntegerValue, [s[@"start"] unsignedIntegerValue]);
            // Compare and advance under the same lock. A saved video frame
            // already has its pixels, so don't decode or transfer another JPEG.
            NSData *data = token ? nil : [self dataForID:ids[index]];
            if (token && ![token isEqualToString:[self previewTokenForID:ids[index]]]) {
                result = @{@"error": @"stale-frame"};
            } else if (!token && (!data.length || data.length > 8 * 1024 * 1024)) {
                result = @{@"error": @"image-missing"};
            } else {
                NSNumber *setting = s[@"advanceAfterCapture"];
                BOOL advance = ids.count > 1 && (!setting || setting.boolValue);
                if (advance) {
                    cursors[bundle] = @(VCSequenceNext(ids.count, index));
                    s[@"cursors"] = cursors;
                    s[@"lastAdvancedBundle"] = bundle;
                }
                if (!advance || [s writeToFile:[self path] atomically:YES]) {
                    cursorChanged = advance;
                    result = token ? @{@"advanced": @(advance), @"index": @(index)} : @{
                        @"jpeg": data,
                        @"index": @(index),
                        @"count": @(ids.count)
                    };
                    NSLog(@"[VCAM_IOS] next bundle=%@ image=%lu/%lu", bundle, (unsigned long)index + 1, (unsigned long)ids.count);
                } else {
                    result = @{@"error": @"cursor-save"};
                }
            }
        }
    } @finally {
        flock(fd, LOCK_UN);
        close(fd);
    }
    if (cursorChanged) VCPostPreviewChanged();
    return result;
}

@end
