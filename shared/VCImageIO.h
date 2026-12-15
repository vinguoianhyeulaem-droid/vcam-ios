#ifndef VC_IMAGE_IO_H
#define VC_IMAGE_IO_H
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <math.h>

// ImageIO downsamples from a file; never construct a full-resolution UIImage first.
static inline CGImageRef VCCreateThumbnail(NSURL *url, NSUInteger limit) {
    if (!url || !limit) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache: @NO});
    if (!source) return NULL;
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(limit)});
    CFRelease(source);
    return image; // caller releases
}

// Return display dimensions without decoding pixels. Match the existing 1600px output.
static inline NSDictionary *VCImageDimensions(NSURL *url) {
    if (!url) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache: @NO});
    if (!source) return nil;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    CFRelease(source);
    double w = [props[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    double h = [props[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    NSUInteger orientation = [props[(__bridge NSString *)kCGImagePropertyOrientation] unsignedIntegerValue];
    if (w <= 0 || h <= 0 || !isfinite(w) || !isfinite(h)) return nil;
    if (orientation >= 5 && orientation <= 8) {
        double t = w;
        w = h;
        h = t;
    }
    double scale = MIN(1.0, 1600.0 / MAX(w, h));
    return @{@"width": @(llround(w * scale)), @"height": @(llround(h * scale))};
}

static inline NSData *VCNormalizedJPEG(NSURL *url) {
    CGImageRef image = VCCreateThumbnail(url, 1600);
    if (!image) return nil;
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
        CFSTR("public.jpeg"), 1, NULL);
    BOOL ok = NO;
    if (destination) {
        CGImageDestinationAddImage(destination, image, (__bridge CFDictionaryRef)@{
            (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @0.9,
            (__bridge NSString *)kCGImagePropertyOrientation: @1});
        ok = CGImageDestinationFinalize(destination);
        CFRelease(destination);
    }
    CGImageRelease(image);
    return ok && data.length && data.length <= 8 * 1024 * 1024 ? data : nil;
}
#endif