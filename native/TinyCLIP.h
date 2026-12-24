#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@interface TinyCLIP : NSObject
- (instancetype)initWithResources:(NSURL *)resources;
- (NSData *)imageVector:(CGImageRef)image;
- (NSData *)textVector:(NSString *)query;
@end
