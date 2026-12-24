#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import "../shared/VCStore.h"
#import "../shared/VCPreviewSignal.h"
#import "../shared/VCImageIO.h"
#include <stdlib.h>
#include <sys/file.h>
#include <fcntl.h>
#include <unistd.h>

static NSString *testRoot;
static NSUInteger checks;
@interface VCTestStore : VCStore
@end
@implementation VCTestStore
+ (NSString *)directory { return testRoot; }
@end
static void Check(BOOL condition,NSString *name) {
    if(!condition){NSLog(@"FAIL: %@",name);exit(1);} checks++;
}
static NSURL *Fixture(NSString *name,size_t width,size_t height,NSUInteger orientation) {
    NSString *path=[testRoot stringByAppendingPathComponent:name];
    CGColorSpaceRef color=CGColorSpaceCreateDeviceRGB();
    CGContextRef context=CGBitmapContextCreate(NULL,width,height,8,0,color,kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(color);Check(context!=NULL,@"fixture context");
    CGContextSetRGBFillColor(context,.2,.6,.8,1);CGContextFillRect(context,CGRectMake(0,0,width,height));
    CGImageRef image=CGBitmapContextCreateImage(context);CGContextRelease(context);
    CGImageDestinationRef dest=CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],CFSTR("public.jpeg"),1,NULL);
    Check(dest!=NULL,@"fixture destination");
    CGImageDestinationAddImage(dest,image,(__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGImagePropertyOrientation:@(orientation)});
    Check(CGImageDestinationFinalize(dest),@"fixture JPEG");CFRelease(dest);CGImageRelease(image);
    return [NSURL fileURLWithPath:path];
}
static NSDictionary *Stage(NSURL *source) {
    NSString *identifier=NSUUID.UUID.UUIDString;
    NSString *path=[testRoot stringByAppendingPathComponent:[identifier stringByAppendingString:@".staged"]];
    Check([[NSFileManager defaultManager] copyItemAtURL:source toURL:[NSURL fileURLWithPath:path] error:nil],@"stage copy");
    return @{@"id":identifier,@"path":path};
}
static BOOL Exists(NSString *identifier,NSString *suffix) {
    return [[NSFileManager defaultManager] fileExistsAtPath:[testRoot stringByAppendingPathComponent:[identifier stringByAppendingString:suffix]]];
}
int main(void) {
    @autoreleasepool {
        testRoot=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        Check(VCPreviewActionForReply(nil,NO)==VCPreviewKeep,@"IPC timeout retains preview");
        Check(VCPreviewActionForReply(@{@"available":@NO,@"error":@"image-missing"},NO)==VCPreviewKeep,@"missing image retains preview");
        Check(VCPreviewActionForReply(@{@"available":@NO,@"error":@"store-lock"},NO)==VCPreviewKeep,@"store lock retains preview");
        Check(VCPreviewActionForReply(@{@"available":@YES},NO)==VCPreviewKeep,@"failed render retains preview");
        Check(VCPreviewActionForReply(@{@"available":@YES},YES)==VCPreviewReplace,@"complete frame replaces preview");
        Check(VCPreviewActionForReply(@{@"available":@NO,@"error":@"disabled-or-unselected"},NO)==VCPreviewClear,@"disabled releases preview");
        Check([[NSFileManager defaultManager] createDirectoryAtPath:testRoot withIntermediateDirectories:YES attributes:nil error:nil],@"test directory");
        NSURL *large=Fixture(@"fixture.jpg",2400,1200,6);
        NSDictionary *first=Stage(large),*second=Stage(large);
        NSArray *ordered=@[second,first]; // deliberately not completion/staging order
        Check([VCTestStore commitImportedFiles:ordered append:NO],@"replace import");
        Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:second[@"id"]],@"initial highlight");
        NSArray *ids=[VCTestStore state][@"images"];
        Check([ids isEqualToArray:@[second[@"id"],first[@"id"]]],@"picker order");
        Check(Exists(first[@"id"],@".source") && !Exists(first[@"id"],@".jpg"),@"commit does not encode JPEG");
        Check([[NSData dataWithContentsOfURL:[VCTestStore imageURLForID:first[@"id"]]] isEqualToData:[NSData dataWithContentsOfURL:large]],@"original copy exact");
        NSDictionary *dims=VCImageDimensions([VCTestStore imageURLForID:first[@"id"]]);
        Check([dims[@"width"] integerValue]==800 && [dims[@"height"] integerValue]==1600,@"EXIF orientation dimensions");
        CGImageRef thumb=VCCreateThumbnail([VCTestStore imageURLForID:first[@"id"]],256);
        Check(thumb && MAX(CGImageGetWidth(thumb),CGImageGetHeight(thumb))<=256,@"bounded thumbnail");
        if(thumb)CGImageRelease(thumb);

        // Many readers contend for the very same uncached image: one complete derivative.
        dispatch_group_t group=dispatch_group_create();
        NSMutableArray *readers=[NSMutableArray array];
        for(NSUInteger i=0;i<8;i++)dispatch_group_async(group,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{@autoreleasepool {
            NSData *data=[VCTestStore dataForID:first[@"id"]];
            @synchronized(readers){[readers addObject:data ?: NSData.data];}
        }});
        Check(dispatch_group_wait(group,dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC))==0,@"concurrent readers finish");
        NSData *jpeg=readers.firstObject;Check(jpeg.length>0 && jpeg.length<=8*1024*1024,@"JPEG IPC size contract");
        for(NSData *data in readers)Check([data isEqualToData:jpeg],@"readers share same derivative");
        CGImageSourceRef decoded=CGImageSourceCreateWithData((__bridge CFDataRef)jpeg,NULL);
        Check(decoded && CFEqual(CGImageSourceGetType(decoded),CFSTR("public.jpeg")),@"daemon still gets JPEG");
        CGImageRef image=CGImageSourceCreateImageAtIndex(decoded,0,NULL);
        Check(image && CGImageGetWidth(image)==800 && CGImageGetHeight(image)==1600,@"output upright at old limit");
        if(image)CGImageRelease(image);if(decoded)CFRelease(decoded);

        NSDictionary *third=Stage(large);
        Check([VCTestStore update:^(NSMutableDictionary *s){
            s[@"enabled"]=@YES;s[@"targets"]=@[@"test.target"];s[@"start"]=@1;s[@"cursors"]=@{@"test.target":@0};
        }],@"existing selection before append");
        NSDictionary *oldPreview=[VCTestStore previewForBundle:@"test.target" knownToken:nil];
        Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:ids[0]],@"legacy cursor zero overrides start");
        Check([VCTestStore commitImportedFiles:@[third] append:YES],@"append");
        NSDictionary *appended=[VCTestStore state];
        Check([appended[@"images"] isEqualToArray:[ids arrayByAddingObject:third[@"id"]]],@"append preserves old positions");
        Check([appended[@"start"] isEqual:@1] && [appended[@"cursors"][@"test.target"] isEqual:@0],@"append preserves start and cursor");
        Check([[VCTestStore selectedImageInState:appended] isEqual:ids[0]],@"append keeps highlight");
        Check([[VCTestStore previewForBundle:@"test.target" knownToken:oldPreview[@"token"]][@"unchanged"] boolValue],@"append preserves preview token");
        CGImageRef retainedThumb=VCCreateThumbnail([VCTestStore imageURLForID:ids[0]],320);
        Check(retainedThumb && !VCImageLooksBlack(retainedThumb),@"first thumbnail still decodes after append");
        if(retainedThumb)CGImageRelease(retainedThumb);
        Check(!Exists(third[@"id"],@".jpg") && [VCTestStore selectImageForTargets:third[@"id"]],@"select cold third image");
        Check(Exists(third[@"id"],@".jpg") && [[VCTestStore state][@"cursors"] count]==0,@"third ready and old cursor cleared");
        Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:third[@"id"]],@"manual selection highlights third");
        NSDictionary *manual=[VCTestStore previewForBundle:@"test.target" knownToken:oldPreview[@"token"]];
        Check([manual[@"index"] isEqual:@2] && [manual[@"jpeg"] length] && ![manual[@"token"] isEqual:oldPreview[@"token"]],@"target receives third preview");
        Check(![VCTestStore selectImageForTargets:NSUUID.UUID.UUIDString],@"missing selection rejected");
        Check([[VCTestStore nextForBundle:@"test.target"][@"index"] isEqual:@2],@"capture still uses third image");
        Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:ids[0]],@"return to VCAM highlights first after wrap");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"targets"]=@[@"test.target",@"test.second"];}],@"two targets");
        Check([[VCTestStore nextForBundle:@"test.second"][@"index"] isEqual:@2],@"second target starts independently");
        Check([[VCTestStore nextForBundle:@"test.second"][@"index"] isEqual:@0],@"second target advances again");
        for(NSUInteger i=0;i<2;i++)
            Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:ids[1]],@"foreground reads follow last target without consuming");
        Check([[VCTestStore previewForBundle:@"test.target" knownToken:nil][@"index"] isEqual:@0],@"highlight does not change first target");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"enabled"]=@YES;s[@"targets"]=@[@"test.target"];s[@"start"]=@1;s[@"cursors"]=@{};}],@"enable and target");
        NSDictionary *next=[VCTestStore nextForBundle:@"test.target"];
        Check([next[@"index"] unsignedIntegerValue]==1 && [next[@"count"] unsignedIntegerValue]==3 && [next[@"jpeg"] length]>0,@"start/next contract");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"advanceAfterCapture"]=@NO;}],@"pause automatic advance");
        for (NSUInteger attempt=0;attempt<2;attempt++) {
            NSDictionary *repeat=[VCTestStore nextForBundle:@"test.target"];
            Check([repeat[@"index"] isEqual:@2] && [repeat[@"jpeg"] length]>0,@"paused capture repeats current image");
            Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:third[@"id"]],@"paused highlight stays put");
        }
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"advanceAfterCapture"]=@YES;}],@"resume automatic advance");
        Check([[VCTestStore nextForBundle:@"test.target"][@"index"] isEqual:@2],@"resume from held image");
        Check([[VCTestStore nextForBundle:@"test.target"][@"index"] isEqual:@0],@"automatic advance wraps");
        NSDictionary *frame=[VCTestStore previewForBundle:@"test.target" knownToken:nil];
        NSString *frameToken=frame[@"token"];
        Check([frame[@"index"] isEqual:@1] && frameToken.length,@"video preview follows photo cursor");
        Check([[VCTestStore previewForBundle:@"test.target" knownToken:frameToken][@"unchanged"] boolValue],@"preview alone does not advance");
        Check([[VCTestStore frameSavedForBundle:@"other.target" token:frameToken][@"error"] isEqual:@"disabled-or-unselected"],@"reject unselected frame");
        Check([[VCTestStore frameSavedForBundle:@"test.target" token:nil][@"error"] isEqual:@"invalid-token"],@"missing token cannot consume a photo");
        NSDictionary *savedFrame=[VCTestStore frameSavedForBundle:@"test.target" token:frameToken];
        Check([savedFrame[@"advanced"] boolValue] && !savedFrame[@"jpeg"],@"saved video snapshot advances without JPEG");
        Check([[VCTestStore frameSavedForBundle:@"test.target" token:frameToken][@"error"] isEqual:@"stale-frame"],@"ignore duplicate save");
        NSDictionary *following=[VCTestStore previewForBundle:@"test.target" knownToken:frameToken];
        Check([following[@"index"] isEqual:@2] && [following[@"jpeg"] length],@"next preview after snapshot");
        Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:third[@"id"]],@"saved video frame updates highlight exactly once");
        NSDictionary *beforeReport=[VCTestStore state];
        NSString *report=[VCTestStore transitionReport];
        Check([report containsString:@"frameSaved 2 → 3/3"] && [report containsString:@"stale-frame"],@"trace captures successful and duplicate saves");
        Check([report containsString:@"next 3 → 3/3"] && ![report containsString:frameToken],@"held frames logged without token");
        Check([VCTestStore clearTransitions] && ![[VCTestStore transitionReport] containsString:@"[STORE]"],@"clear transition history");
        Check([[VCTestStore state] isEqual:beforeReport],@"report and clear leave cursor intact");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"advanceAfterCapture"]=@NO;}],@"pause video advance");
        Check([[VCTestStore frameSavedForBundle:@"test.target" token:following[@"token"]][@"advanced"] isEqual:@NO],@"hold saved frame");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"advanceAfterCapture"]=@YES;}],@"resume video advance");
        Check([[VCTestStore frameSavedForBundle:@"test.target" token:following[@"token"]][@"advanced"] boolValue],@"resume held frame");
        Check([[VCTestStore previewForBundle:@"test.target" knownToken:nil][@"index"] isEqual:@0],@"video wraps");
        Check([[VCTestStore nextForBundle:@"other.target"][@"error"] isEqual:@"disabled-or-unselected"],@"target filter");
        NSDictionary *fourth=Stage(large), *fifth=Stage(large);
        Check([[VCTestStore nextForBundle:@"test.target"][@"index"] isEqual:@0],@"advance to second before append");
        Check([VCTestStore commitImportedFiles:@[fourth,fifth] append:YES],@"append batch after automatic capture");
        NSDictionary *batch=[VCTestStore state];
        Check([batch[@"lastAdvancedBundle"] isEqual:@"test.target"] && [[VCTestStore selectedImageInState:batch] isEqual:ids[1]],@"batch retains second thumbnail");
        NSDictionary *batchPreview=[VCTestStore previewForBundle:@"test.target" knownToken:nil];
        Check([batchPreview[@"index"] isEqual:@1],@"app and target agree after batch");
        Check([[VCTestStore frameSavedForBundle:@"test.target" token:batchPreview[@"token"]][@"advanced"] boolValue],@"save advances appended batch");
        Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:third[@"id"]],@"highlight follows save after append");
        Check([[VCTestStore nextForBundle:@"test.target"][@"index"] isEqual:@2] && [[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:fourth[@"id"]],@"sequence reaches appended photos");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"enabled"]=@NO;}],@"disable");
        Check([VCTestStore nextForBundle:@"test.target"][@"jpeg"]==nil,@"disabled stays disabled");
        Check([VCTestStore selectImageForTargets:ids[1]],@"manually select second");
        Check([VCTestStore commitImportedFiles:@[Stage(large)] append:YES],@"append after manual selection");
        Check([[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:ids[1]],@"manual second stays selected on append");

        NSDictionary *valid=Stage(large);
        NSDictionary *missing=@{@"id":NSUUID.UUID.UUIDString,@"path":[testRoot stringByAppendingPathComponent:@"missing"]};
        NSArray *before=[VCTestStore state][@"images"];
        Check(![VCTestStore commitImportedFiles:@[valid,missing] append:NO],@"partial promotion rolls back");
        Check([[VCTestStore state][@"images"] isEqualToArray:before] && !Exists(valid[@"id"],@".source"),@"failed batch keeps previous selection");

        NSURL *small=Fixture(@"edited.jpg",320,180,1);NSData *edited=[NSData dataWithContentsOfURL:small];
        Check([VCTestStore saveImage:edited identifier:first[@"id"]],@"save edit");
        Check(!Exists(first[@"id"],@".source") && [[VCTestStore dataForID:first[@"id"]] isEqualToData:edited],@"warm/read cannot restore original over edit");
        // A legacy JPEG-only record must continue to work without migration.
        NSString *legacy=NSUUID.UUID.UUIDString;
        Check([VCTestStore saveImage:edited identifier:legacy],@"legacy JPEG-only write");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"images"]=@[legacy];s[@"cursors"]=@{};}],@"replace with legacy ID");
        Check([[VCTestStore dataForID:legacy] isEqualToData:edited],@"legacy JPEG-only read");
        Check(!Exists(first[@"id"],@".jpg") && !Exists(second[@"id"],@".source") && !Exists(third[@"id"],@".source"),@"delete old originals and derivatives");
        Check([VCTestStore dataForID:@"../state"]==nil,@"invalid identifier rejected");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"images"]=@[];}],@"clear selection");
        Check(![VCTestStore selectedImageInState:[VCTestStore state]],@"no highlight on empty grid");
        Check(!Exists(legacy,@".jpg"),@"clear removes legacy JPEG");
        NSString *a=NSUUID.UUID.UUIDString,*b=NSUUID.UUID.UUIDString;
        Check([VCTestStore saveImage:edited identifier:a] && [VCTestStore saveImage:edited identifier:b],@"mode fixtures");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"images"]=@[a,b];s[@"multiple"]=@NO;
            s[@"enabled"]=@YES;s[@"targets"]=@[@"kept.target"];s[@"start"]=@1;s[@"cursors"]=@{@"kept.target":@1};}],@"mode initial state");
        Check([VCTestStore setMultiple:YES currentIdentifier:b],@"enable multi");
        NSDictionary *mode=[VCTestStore state];
        Check([mode[@"images"] isEqualToArray:@[b,a]],@"current becomes physical first image");
        Check([mode[@"start"] unsignedIntegerValue]==0 && [mode[@"cursors"] count]==0,@"mode resets sequence");
        Check([mode[@"enabled"] boolValue] && [mode[@"targets"] isEqualToArray:@[@"kept.target"]],@"mode preserves power and target");
        Check([VCTestStore setMultiple:NO currentIdentifier:b],@"disable multi");
        mode=[VCTestStore state];
        Check(![mode[@"multiple"] boolValue] && [mode[@"images"] count]==0,@"disable clears all image IDs");
        Check(!Exists(a,@".jpg") && !Exists(b,@".jpg"),@"disable deletes stored images");
        Check([VCTestStore setMultiple:YES currentIdentifier:nil] && [[VCTestStore state][@"images"] count]==0,@"enable empty does not resurrect deleted images");
        NSString *single=NSUUID.UUID.UUIDString;
        Check([VCTestStore saveImage:edited identifier:single],@"single fixture");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"multiple"]=@NO;s[@"images"]=@[single];}],@"single mode image");
        Check([VCTestStore setMultiple:YES currentIdentifier:single] && [[VCTestStore state][@"images"] isEqualToArray:@[single]],@"single image retained once at index zero");
        Check([VCTestStore setMultiple:NO currentIdentifier:nil] && !Exists(single,@".jpg"),@"clear single with no active ID");
        // Reproduce the two PhotoKit saves without first opening images 2/3
        // in the editor. A lost acknowledgement must not require a second save.
        Check([VCTestStore setMultiple:YES currentIdentifier:nil] &&
              [VCTestStore commitImportedFiles:@[Stage(large),Stage(large),Stage(large)] append:NO],@"cold preview sequence");
        Check([VCTestStore update:^(NSMutableDictionary *s){
            s[@"enabled"]=@YES;s[@"advanceAfterCapture"]=@YES;s[@"targets"]=@[@"camera.test",@"other.test"];
        }],@"two selected targets");
        NSDictionary *current=[VCTestStore previewForBundle:@"camera.test" knownToken:nil];
        for(NSUInteger i=1;i<=2;i++){
            NSString *previousToken=current[@"token"];
            [VCTestStore frameSavedForBundle:@"camera.test" token:previousToken];
            NSDictionary *cold=[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:previousToken];
            NSString *prepareID=cold[@"prepareID"];
            Check([cold[@"retry"] boolValue] && prepareID.length && !cold[@"jpeg"],@"cold preview returns promptly without decoding");
            Check(!Exists(prepareID,@".jpg"),@"IPC fast path did not write JPEG");
            Check([[VCTestStore nextForBundle:@"camera.test"][@"error"] isEqual:@"image-missing"] &&
                  !Exists(prepareID,@".jpg"),@"cold still capture does not decode or consume the frame");
            NSString *lockPath=[testRoot stringByAppendingPathComponent:@".jpeg-normalize.lock"];
            int gate=open(lockPath.fileSystemRepresentation,O_CREAT|O_RDWR,0600);
            Check(gate>=0 && flock(gate,LOCK_EX|LOCK_NB)==0,@"hold normalization gate");
            Check(![VCTestStore preparePreviewID:prepareID progress:nil],@"worker yields on contention");
            close(gate);
            Check([VCTestStore preparePreviewID:prepareID progress:nil],@"worker creates JPEG after gate releases");
            current=[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:previousToken];
            Check([current[@"index"] isEqual:@(i)] && [current[@"jpeg"] length],@"cold preview after one-way save");
            Check([[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:current[@"token"]][@"unchanged"] boolValue],@"follow-up poll does not advance");
        }
        Check([[VCTestStore previewForBundle:@"other.test" knownToken:nil][@"index"] isEqual:@0],@"other target stays at first");
        NSDictionary *pairA=[VCTestStore prepareImportEntry:Stage(large)];
        NSDictionary *pairB=[VCTestStore prepareImportEntry:Stage(large)];
        Check(pairA && pairB && [VCTestStore commitImportedFiles:@[pairA,pairB] append:NO],@"publish prepared batch");
        for(NSDictionary *pair in @[pairA,pairB])
            Check(Exists(pair[@"id"],@".source") && Exists(pair[@"id"],@".jpg"),@"both files promoted");
        NSDictionary *initial=[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:nil];
        Check([initial[@"jpeg"] length] && [initial[@"index"] isEqual:@0],@"first preview is warm");
        Check(![VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:nil layer:YES][@"jpeg"],@"layer preview defaults off");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"previewLayerEnabled"]=@YES;}],@"enable layer preview");
        NSDictionary *layerReply=[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:nil layer:YES];
        Check([layerReply[@"jpeg"] isEqual:initial[@"jpeg"]] && [layerReply[@"token"] isEqual:initial[@"token"]],@"both routes share selection");
        Check(![VCTestStore cachedPreviewForBundle:@"unselected" knownToken:nil layer:YES][@"jpeg"],@"layer respects target filter");
        Check([[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:initial[@"token"] layer:YES][@"unchanged"] boolValue],@"layer polls do not consume images");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"layerCaptureOnly"]=@YES;}],@"enable layer-only still mode");
        NSDictionary *nativeLayer=[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:initial[@"token"] layer:YES];
        Check([nativeLayer[@"nativeLayer"] boolValue] && !nativeLayer[@"jpeg"] && !nativeLayer[@"unchanged"],@"release existing overlay even when token matches");
        Check(![VCTestStore cachedPreviewForBundle:@"unselected" knownToken:nil layer:YES][@"nativeLayer"],@"layer-only mode respects target filter");
        NSDictionary *nativeVideo=[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:initial[@"token"]];
        Check([nativeVideo[@"nativeVideo"] boolValue] && !nativeVideo[@"jpeg"] && !nativeVideo[@"unchanged"] &&
              VCPreviewActionForReply(nativeVideo,NO)==VCPreviewClear,@"clear cached video even when token matches");
        Check(![VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:nil][@"jpeg"],@"no cold video prefetch in capture-only mode");
        Check([[VCTestStore nextForBundle:@"camera.test"][@"jpeg"] isEqual:initial[@"jpeg"]],@"still callback gets selected JPEG");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"layerCaptureOnly"]=@NO;}] &&
              [[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:nil layer:YES][@"jpeg"] isEqual:initial[@"jpeg"]],@"overlay resumes on same selection");
        NSDictionary *singleLayer=[VCTestStore state];
        Check([singleLayer[@"images"] count]==1 && ![singleLayer[@"multiple"] boolValue] &&
              ![singleLayer[@"advanceAfterCapture"] boolValue],@"layer forces one image and disables advance");
        Check(![[VCTestStore frameSavedForBundle:@"camera.test" token:initial[@"token"]][@"advanced"] boolValue] &&
              [[VCTestStore nextForBundle:@"camera.test"][@"index"] isEqual:@0],@"video and still stay on same image");
        Check(![VCTestStore commitImportedFiles:@[Stage(large)] append:YES] &&
              ![VCTestStore commitImportedFiles:@[Stage(large),Stage(large)] append:NO],@"layer rejects append and multi import");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"layerCaptureOnly"]=@YES;s[@"previewLayerEnabled"]=@NO;}],@"restore original mode");
        Check([[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:nil][@"jpeg"] isEqual:initial[@"jpeg"]],@"saved capture-only option is inert with layer mode off");
        Check([[VCTestStore state][@"multiple"] boolValue] && [[VCTestStore state][@"advanceAfterCapture"] boolValue],@"restore switches");
        [VCTestStore frameSavedForBundle:@"camera.test" token:initial[@"token"]];
        NSDictionary *afterSave=[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:initial[@"token"]];
        Check([afterSave[@"jpeg"] length] && [afterSave[@"index"] isEqual:@1] && !afterSave[@"retry"],@"next preview immediately available");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"layerCaptureOnly"]=@NO;s[@"previewLayerEnabled"]=@YES;}],@"enable on second image");
        Check([[VCTestStore cachedPreviewForBundle:@"other.test" knownToken:nil layer:YES][@"token"] isEqual:afterSave[@"token"]],@"all targets use highlighted image");
        NSDictionary *replacement=[VCTestStore prepareImportEntry:Stage(large)];
        Check(replacement && [VCTestStore commitImportedFiles:@[replacement] append:NO] &&
              Exists(pairA[@"id"],@".jpg") && Exists(pairB[@"id"],@".jpg"),@"replacement preserves parked files");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"previewLayerEnabled"]=@NO;}],@"disable layer preview");
        Check(VCPreviewActionForReply([VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:afterSave[@"token"] layer:YES],NO)==VCPreviewClear,@"disable removes overlay even if token unchanged");
        Check([VCTestStore update:^(NSMutableDictionary *s){s[@"captureOnly"]=@YES;}],@"simulate old capture-only preference");
        NSDictionary *upgraded=[VCTestStore cachedPreviewForBundle:@"camera.test" knownToken:nil];
        Check(![VCTestStore state][@"captureOnly"] && [upgraded[@"jpeg"] length] &&
              [upgraded[@"index"] isEqual:@1],@"upgrade restores preview without resetting cursor");
        NSDictionary *broken=[VCTestStore prepareImportEntry:Stage(large)];
        Check(broken && [[NSFileManager defaultManager] removeItemAtPath:[broken[@"path"] stringByAppendingString:@".jpg"] error:nil],@"simulate lost staged JPEG");
        Check(![VCTestStore commitImportedFiles:@[broken] append:NO] && !Exists(broken[@"id"],@".source") &&
              [[VCTestStore selectedImageInState:[VCTestStore state]] isEqual:pairB[@"id"]],@"incomplete pair rolls back without changing selection");
        [[NSFileManager defaultManager] removeItemAtPath:testRoot error:nil];
        NSLog(@"PASS: %lu native storage/image assertions",(unsigned long)checks);
    }
    return 0;
}
