#import "Library.h"
#import "TinyCLIP.h"
#import "quip.h"
#include <assert.h>

static NSData *fixture(NSInteger width, NSInteger height, NSBitmapImageFileType type) {
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                       pixelsWide:width
                                                                       pixelsHigh:height
                                                                    bitsPerSample:8
                                                                  samplesPerPixel:3
                                                                         hasAlpha:NO
                                                                         isPlanar:NO
                                                                   colorSpaceName:NSDeviceRGBColorSpace
                                                                      bytesPerRow:0
                                                                     bitsPerPixel:0];
    memset(bitmap.bitmapData, 0, bitmap.bytesPerRow * height);
    NSData *data = [bitmap representationUsingType:type properties:@{}];
    assert(data.length);
    return data;
}

int main(void) {
    @autoreleasepool {
        NSData *png = fixture(960, 540, NSBitmapImageFileTypePNG);
        NSURL *resources = [NSURL fileURLWithPath:@"build/Quip.app/Contents/Resources" isDirectory:YES];
        TinyCLIP *clip = [[TinyCLIP alloc] initWithResources:resources];
        NSImage *black = RemoteStillImage(png, NO);
        NSData *pixels = [clip imageVector:[black CGImageForProposedRect:NULL context:nil hints:nil]];
        NSData *dark = [clip textVector:@"solid black background"];
        NSData *light = [clip textVector:@"solid white background"];
        assert(pixels.length == 512 * sizeof(float));
        assert(dark.length == pixels.length && light.length == pixels.length);
        assert(quip_similarity(pixels.bytes, 512, dark.bytes, 512) >
               quip_similarity(pixels.bytes, 512, light.bytes, 512));
        assert(![clip textVector:@"asdfghjkl"]);
        assert(![clip textVector:@"qwertyuiopasdf"]);
        assert(![clip textVector:@"zz"]);
        assert(NSEqualSizes(RemoteStillImage(png, YES).size, NSMakeSize(320, 180)));
        assert(NSEqualSizes(RemoteStillImage(png, NO).size, NSMakeSize(960, 540)));
        assert(RemoteStillImage(fixture(24, 16, NSBitmapImageFileTypeJPEG), NO));
        // Two lossless WebP pixels, red and green. AppKit doesn't encode WebP.
        NSData *webp = [[NSData alloc]
            initWithBase64EncodedString:@"UklGRh4AAABXRUJQVlA4TBEAAAAvAQAAAA+w//Mf8x8VMqL/AQA="
                                options:0];
        assert(NSEqualSizes(RemoteStillImage(webp, NO).size, NSMakeSize(2, 1)));
        assert(!RemoteStillImage(fixture(24, 16, NSBitmapImageFileTypeTIFF), YES));
        assert(!RemoteStillImage([png subdataWithRange:NSMakeRange(0, 16)], NO));
        assert(RemoteStillImage(fixture(8192, 32, NSBitmapImageFileTypePNG), YES));
        assert(!RemoteStillImage(fixture(32, 8193, NSBitmapImageFileTypePNG), NO));
        assert(RemoteStillImage(fixture(4000, 4000, NSBitmapImageFileTypePNG), YES));
        assert(!RemoteStillImage(fixture(4001, 4000, NSBitmapImageFileTypePNG), YES));
    }
}
