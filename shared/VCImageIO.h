#ifndef VC_IMAGE_IO_H
#define VC_IMAGE_IO_H
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <math.h>
#include <string.h>
#include <stdint.h>

// Bộ giải mã JPEG phần mềm (stb_image, public domain) dùng khi ImageIO của máy trả ảnh trống.
// Đặt file stb_image.h cùng thư mục với VCImageIO.h.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#pragma clang diagnostic ignored "-Wunused-parameter"
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wimplicit-fallthrough"
#pragma clang diagnostic ignored "-Wcomma"
#pragma clang diagnostic ignored "-Wconversion"
#pragma clang diagnostic ignored "-Wshorten-64-to-32"
#define STB_IMAGE_STATIC
#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_JPEG
#define STBI_NO_STDIO
#define STBI_NO_LINEAR
#define STBI_NO_HDR
#include "stb_image.h"
#pragma clang diagnostic pop

// ---------------------------------------------------------------------------
// Giải mã ảnh có kiểm tra "ảnh đen": nếu cách giải mã đầu tiên cho ra ảnh đen
// (xảy ra với một số ảnh gốc lớn từ iPhone) thì thử cách giải mã khác.
// ---------------------------------------------------------------------------

// Tạo thumbnail bằng ImageIO. Trả về +1 retained.
static inline CGImageRef VCThumbnailWithOptions(CGImageSourceRef source, NSUInteger limit, BOOL transform, BOOL cacheNow) {
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @(transform),
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @(cacheNow),
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(limit)};
    return CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
}

// YES nếu ảnh trống: đen hoàn toàn, trong suốt, hoặc một màu duy nhất (vd. trắng xóa) khi giải mã lỗi. Vẽ nhỏ 24x24 để kiểm tra.
static inline BOOL VCImageLooksBlack(CGImageRef image) {
    if (!image) return YES;
    enum { side = 24 };
    uint8_t pixels[side * side * 4];
    memset(pixels, 0, sizeof(pixels));
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!space) return NO;
    CGContextRef context = CGBitmapContextCreate(pixels, side, side, 8, side * 4, space,
        (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!context) return NO;
    CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
    CGContextDrawImage(context, CGRectMake(0, 0, side, side), image);
    CGContextRelease(context);
    BOOL sawOpaque = NO;
    unsigned peak = 0, floorValue = 255;
    for (size_t i = 0; i < sizeof(pixels); i += 4) {
        if (pixels[i + 3] < 16) continue;
        sawOpaque = YES;
        unsigned m = MAX(pixels[i], MAX(pixels[i + 1], pixels[i + 2]));
        unsigned n = MIN(pixels[i], MIN(pixels[i + 1], pixels[i + 2]));
        if (m > peak) peak = m;
        if (n < floorValue) floorValue = n;
    }
    return !sawOpaque || peak < 8 || (peak - floorValue) < 4;
}

// Vẽ lại ảnh vào bitmap sRGB 8-bit (giải mã bằng CoreGraphics), áp dụng hướng EXIF (1-8) và thu nhỏ. +1 retained.
static inline CGImageRef VCRenderUpright(CGImageRef image, NSUInteger orientation, NSUInteger limit) {
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    if (!w || !h || !limit) return NULL;
    BOOL swap = orientation >= 5 && orientation <= 8;
    double dw = swap ? (double)h : (double)w, dh = swap ? (double)w : (double)h;
    double scale = MIN(1.0, (double)limit / MAX(dw, dh));
    size_t ow = (size_t)MAX(1.0, (double)llround(dw * scale)), oh = (size_t)MAX(1.0, (double)llround(dh * scale));
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!space) return NULL;
    CGContextRef ctx = CGBitmapContextCreate(NULL, ow, oh, 8, 0, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(space);
    if (!ctx) return NULL;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
    CGContextFillRect(ctx, CGRectMake(0, 0, ow, oh));
    CGContextScaleCTM(ctx, (CGFloat)ow / dw, (CGFloat)oh / dh);
    CGAffineTransform t = CGAffineTransformIdentity;
    switch (orientation) {
        case 3: case 4: t = CGAffineTransformTranslate(t, dw, dh); t = CGAffineTransformRotate(t, M_PI); break;
        case 5: case 8: t = CGAffineTransformTranslate(t, dw, 0); t = CGAffineTransformRotate(t, M_PI_2); break;
        case 6: case 7: t = CGAffineTransformTranslate(t, 0, dh); t = CGAffineTransformRotate(t, -M_PI_2); break;
        default: break;
    }
    switch (orientation) {
        case 2: case 4: t = CGAffineTransformTranslate(t, dw, 0); t = CGAffineTransformScale(t, -1, 1); break;
        case 5: case 7: t = CGAffineTransformTranslate(t, dh, 0); t = CGAffineTransformScale(t, -1, 1); break;
        default: break;
    }
    CGContextConcatCTM(ctx, t);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
    CGImageRef result = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return result;
}

static inline void VCSoftPixelsRelease(void *info, const void *data, size_t size) {
    stbi_image_free((void *)data);
}

// Giải mã JPEG hoàn toàn bằng phần mềm (không dùng bộ giải mã của hệ thống). Trả về +1 retained.
static inline CGImageRef VCCreateImageFromJPEGSoftware(NSURL *url, BOOL displayP3) {
    if (!url) return NULL;
    NSData *file = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
    if (!file.length || file.length > 64ULL * 1024 * 1024) return NULL;
    int w = 0, h = 0, comp = 0;
    // Check before allocation: RGBA alone costs four bytes per source pixel.
    if (!stbi_info_from_memory(file.bytes, (int)file.length, &w, &h, &comp) ||
        w <= 0 || h <= 0 || (uint64_t)w * h > 16000000ULL) return NULL;
    unsigned char *pixels = stbi_load_from_memory((const stbi_uc *)file.bytes, (int)file.length, &w, &h, &comp, 4);
    if (!pixels) return NULL;
    if (w <= 0 || h <= 0 || (uint64_t)w * h > 16000000ULL) {
        stbi_image_free(pixels);
        return NULL;
    }
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixels, (size_t)w * (size_t)h * 4, VCSoftPixelsRelease);
    if (!provider) { stbi_image_free(pixels); return NULL; }
    CGColorSpaceRef space = CGColorSpaceCreateWithName(displayP3 ? kCGColorSpaceDisplayP3 : kCGColorSpaceSRGB);
    if (!space) space = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate((size_t)w, (size_t)h, 8, 32, (size_t)w * 4, space,
        (CGBitmapInfo)kCGImageAlphaNoneSkipLast, provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return image;
}

// Giải mã ảnh về tối đa `limit` px, đã xoay đúng hướng. Thử lần lượt:
//   S1: thumbnail ImageIO (cách cũ)
//   S2: thumbnail "lười" rồi vẽ lại bằng CoreGraphics
//   S4: (chỉ JPEG) giải mã bằng phần mềm stb_image rồi vẽ thu nhỏ
//   S3: giải mã đầy đủ bằng ImageIO rồi vẽ thu nhỏ bằng CoreGraphics
// `note` (tùy chọn) nhận mô tả định dạng và kết quả từng cách để ghi nhật ký. Trả về +1 retained.
static inline CGImageRef VCCreateNormalizedImage(NSURL *url, NSUInteger limit, NSString **note) {
    if (note) *note = nil;
    if (!url || !limit) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache: @NO});
    if (!source) { if (note) *note = @"khong mo duoc file anh"; return NULL; }
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSUInteger orientation = [props[(__bridge NSString *)kCGImagePropertyOrientation] unsignedIntegerValue];
    if (orientation < 1 || orientation > 8) orientation = 1;
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    NSMutableString *log = [NSMutableString stringWithFormat:@"%@ %@x%@ depth=%@ profile=%@ o=%lu",
        type ?: @"?",
        props[(__bridge NSString *)kCGImagePropertyPixelWidth] ?: @"?",
        props[(__bridge NSString *)kCGImagePropertyPixelHeight] ?: @"?",
        props[(__bridge NSString *)kCGImagePropertyDepth] ?: @"?",
        props[(__bridge NSString *)kCGImagePropertyProfileName] ?: @"?",
        (unsigned long)orientation];

    CGImageRef best = NULL, first = NULL;
    CGImageRef s1 = VCThumbnailWithOptions(source, limit, YES, YES);
    if (s1 && !VCImageLooksBlack(s1)) {
        best = s1;
        [log appendString:@" | S1 ok"];
    } else {
        [log appendFormat:@" | S1 %@", s1 ? @"den" : @"nil"];
        first = s1;
    }
    if (!best) {
        CGImageRef lazy = VCThumbnailWithOptions(source, limit, YES, NO);
        CGImageRef drawn = lazy ? VCRenderUpright(lazy, 1, limit) : NULL;
        if (lazy) CGImageRelease(lazy);
        if (drawn && !VCImageLooksBlack(drawn)) {
            best = drawn;
            [log appendString:@" | S2 ok"];
        } else {
            [log appendFormat:@" | S2 %@", drawn ? @"den" : @"nil"];
            if (drawn) CGImageRelease(drawn);
        }
    }
    if (!best && [type isEqualToString:@"public.jpeg"]) {
        NSString *profile = props[(__bridge NSString *)kCGImagePropertyProfileName];
        BOOL p3 = [profile rangeOfString:@"P3" options:NSCaseInsensitiveSearch].location != NSNotFound;
        CGImageRef soft = VCCreateImageFromJPEGSoftware(url, p3);
        CGImageRef drawn = soft ? VCRenderUpright(soft, orientation, limit) : NULL;
        if (soft) CGImageRelease(soft);
        if (drawn && !VCImageLooksBlack(drawn)) {
            best = drawn;
            [log appendString:@" | S4 ok"];
        } else {
            [log appendFormat:@" | S4 %@", drawn ? @"trong" : @"nil"];
            if (drawn) CGImageRelease(drawn);
        }
    }
    double sourceWidth = [props[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    double sourceHeight = [props[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    if (!best && sourceWidth > 0 && sourceHeight > 0 && sourceWidth * sourceHeight <= 16000000.0) {
        CGImageRef full = CGImageSourceCreateImageAtIndex(source, 0,
            (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache: @NO,
                                        (__bridge NSString *)kCGImageSourceShouldAllowFloat: @NO});
        CGImageRef drawn = full ? VCRenderUpright(full, orientation, limit) : NULL;
        if (full) CGImageRelease(full);
        if (drawn && !VCImageLooksBlack(drawn)) {
            best = drawn;
            [log appendString:@" | S3 ok"];
        } else {
            [log appendFormat:@" | S3 %@", drawn ? @"trong" : @"nil"];
            if (drawn) CGImageRelease(drawn);
        }
    }
    CFRelease(source);
    if (!best) { best = first; first = NULL; } // ảnh có thể thật sự đen: vẫn trả về kết quả đầu tiên
    if (first) CGImageRelease(first);
    if (note) *note = [log copy];
    return best;
}

// ImageIO downsamples from a file; never construct a full-resolution UIImage first.
static inline CGImageRef VCCreateThumbnail(NSURL *url, NSUInteger limit) {
    return VCCreateNormalizedImage(url, limit, NULL); // caller releases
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

static inline NSData *VCEncodeJPEG(CGImageRef image) {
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
    return ok && data.length ? data : nil;
}

static inline BOOL VCJPEGLooksBlack(NSData *data) {
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return YES;
    CGImageRef thumb = VCThumbnailWithOptions(source, 96, YES, YES);
    CFRelease(source);
    BOOL black = VCImageLooksBlack(thumb);
    if (thumb) CGImageRelease(thumb);
    return black;
}

// Conservative no-reencode path: one complete, upright, small JFIF JPEG.
// Reject all arbitrary APP/COM metadata, profiles, thumbnails, trailing bytes
// and unusual JPEG coding; the normal pipeline preserves its previous behavior.
static inline BOOL VCJPEGHasOnlySafeSegments(NSData *data) {
    const uint8_t *b = data.bytes;
    NSUInteger n = data.length, p = 2;
    if (n < 4 || b[0] != 0xff || b[1] != 0xd8) return NO;
    BOOL frame = NO, scan = NO, entropy = NO, jfif = NO;
    while (p < n) {
        if (entropy) {
            while (p < n && b[p] != 0xff) p++;
            if (p >= n) return NO;
        }
        if (b[p++] != 0xff) return NO;
        while (p < n && b[p] == 0xff) p++;
        if (p >= n) return NO;
        uint8_t marker = b[p++];
        if (entropy && (marker == 0x00 || (marker >= 0xd0 && marker <= 0xd7))) continue;
        entropy = NO;
        if (marker == 0xd9) return frame && scan && jfif && p == n;
        if (p + 2 > n) return NO;
        NSUInteger length = ((NSUInteger)b[p] << 8) | b[p+1];
        if (length < 2 || length > n-p) return NO;
        const uint8_t *payload = b+p+2;
        if (marker == 0xe0) {
            // Only a plain JFIF header with no embedded thumbnail.
            if (jfif || frame || length != 16 || memcmp(payload,"JFIF\0",5)!=0 ||
                payload[5] != 1 || payload[12] != 0 || payload[13] != 0) return NO;
            jfif = YES;
        } else if (marker == 0xc0 || marker == 0xc2) {
            if (frame || length < 8 || payload[0] != 8) return NO;
            NSUInteger h = ((NSUInteger)payload[1]<<8)|payload[2];
            NSUInteger w = ((NSUInteger)payload[3]<<8)|payload[4];
            if (!w || !h || w > 1600 || h > 1600 || payload[5]!=3 || length!=17) return NO;
            frame = YES;
        } else if (marker == 0xda) {
            if (!frame || length < 6) return NO;
            scan = YES;
            entropy = YES;
        } else if (marker != 0xdb && marker != 0xc4 && marker != 0xdd) {
            return NO;
        }
        p += length;
    }
    return NO;
}
static inline NSData *VCCompatibleJPEG(NSURL *url, NSString **note) {
    if (!url) return nil;
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
    unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
    if (![attrs[NSFileType] isEqual:NSFileTypeRegular] || size < 4 || size > 8ULL*1024*1024) return nil;
    NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
    if (!data.length || data.length > 8ULL*1024*1024 || !VCJPEGHasOnlySafeSegments(data)) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache:@NO});
    if (!source) return nil;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSUInteger w=[props[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger h=[props[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    NSUInteger o=[props[(__bridge NSString *)kCGImagePropertyOrientation] unsignedIntegerValue];
    BOOL ok = [(__bridge NSString *)CGImageSourceGetType(source) isEqualToString:@"public.jpeg"] &&
        CGImageSourceGetCount(source)==1 && CGImageSourceGetStatusAtIndex(source,0)==kCGImageStatusComplete &&
        w && h && w<=1600 && h<=1600 && (o==0 || o==1) &&
        [props[(__bridge NSString *)kCGImagePropertyColorModel] isEqualToString:(__bridge NSString *)kCGImagePropertyColorModelRGB] &&
        [props[(__bridge NSString *)kCGImagePropertyDepth] unsignedIntegerValue]==8;
    CGImageRef thumb = ok ? VCThumbnailWithOptions(source,96,YES,YES) : NULL;
    ok = ok && thumb && !VCImageLooksBlack(thumb);
    if (thumb) CGImageRelease(thumb);
    CFRelease(source);
    if (!ok) return nil;
    if (note) *note=[NSString stringWithFormat:@"public.jpeg %lux%lu depth=8 o=1 | JPEG original compatible (no reencode)",(unsigned long)w,(unsigned long)h];
    return data;
}

// Như VCNormalizedJPEG nhưng trả thêm mô tả cách giải mã để ghi nhật ký.
static inline NSData *VCNormalizedJPEGEx(NSURL *url, NSString **note) {
    NSData *compatible = VCCompatibleJPEG(url, note);
    if (compatible) return compatible;
    NSString *decode = nil;
    CGImageRef image = VCCreateNormalizedImage(url, 1600, &decode);
    if (!image) { if (note) *note = decode ?: @"khong giai ma duoc"; return nil; }
    NSMutableString *log = [NSMutableString stringWithString:decode ?: @""];
    NSData *data = VCEncodeJPEG(image);
    if (data && VCJPEGLooksBlack(data)) {
        // Bộ mã hóa JPEG cho ra ảnh đen: vẽ lại sang sRGB 8-bit rồi mã hóa lại.
        CGImageRef flat = VCRenderUpright(image, 1, 1600);
        NSData *again = flat ? VCEncodeJPEG(flat) : nil;
        if (flat) CGImageRelease(flat);
        if (again && !VCJPEGLooksBlack(again)) { data = again; [log appendString:@" | JPEG sRGB ok"]; }
        else [log appendString:@" | JPEG den"];
    }
    CGImageRelease(image);
    if (note) *note = [log copy];
    return data.length && data.length <= 8 * 1024 * 1024 ? data : nil;
}

static inline NSData *VCNormalizedJPEG(NSURL *url) {
    return VCNormalizedJPEGEx(url, NULL);
}
#endif
