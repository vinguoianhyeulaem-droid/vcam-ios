#pragma once
#import <Foundation/Foundation.h>

@interface VCStore : NSObject
+ (NSDictionary *)state;
+ (void)logTransition:(NSString *)event;
+ (NSString *)transitionReport;
+ (BOOL)clearTransitions;
// Read-only: the next image for the most recently advanced target.
+ (NSString *)selectedImageInState:(NSDictionary *)state;
+ (BOOL)setMultiple:(BOOL)multiple currentIdentifier:(NSString *)identifier;
+ (BOOL)update:(void (^)(NSMutableDictionary *state))block;
+ (NSString *)directory;
// Source for ImageIO previews. Original import or legacy/edited JPEG; no decode.
+ (NSURL *)imageURLForID:(NSString *)identifier;
// Prepare a sibling JPEG on the app's worker before publishing the batch.
+ (NSDictionary *)prepareImportEntry:(NSDictionary *)entry;
// Entries are {id: UUID, path: owned staging file, prepared?: YES}.
+ (BOOL)commitImportedFiles:(NSArray<NSDictionary *> *)entries append:(BOOL)append;
+ (BOOL)selectImageForTargets:(NSString *)identifier;
+ (NSData *)dataForID:(NSString *)identifier;
+ (BOOL)saveImage:(NSData *)data identifier:(NSString *)identifier;
+ (NSDictionary *)nextForBundle:(NSString *)bundle;
+ (NSDictionary *)frameSavedForBundle:(NSString *)bundle token:(NSString *)token;
// Read the next image without consuming its cursor. Return no JPEG when token matches.
+ (NSDictionary *)previewForBundle:(NSString *)bundle knownToken:(NSString *)knownToken;
// Daemon fast path: no image lock or decode. A cold miss returns prepareID
// so the caller can report a missing app-generated JPEG without advancing.
+ (NSDictionary *)cachedPreviewForBundle:(NSString *)bundle knownToken:(NSString *)knownToken;
+ (NSDictionary *)cachedPreviewForBundle:(NSString *)bundle knownToken:(NSString *)knownToken layer:(BOOL)layer;
+ (BOOL)preparePreviewID:(NSString *)identifier progress:(void (^)(NSString *))progress;
@end
