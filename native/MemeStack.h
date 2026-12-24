#import <AppKit/AppKit.h>

@interface MemeStack : NSObject <NSURLSessionTaskDelegate>
- (BOOL)saveKey:(NSString *)value;
- (BOOL)hasKey;
- (void)cancel;
- (void)search:(NSString *)query completion:(void (^)(NSArray *, NSString *))completion;
- (void)thumbnail:(NSString *)source completion:(void (^)(NSImage *))completion;
- (void)image:(NSString *)source completion:(void (^)(NSImage *))completion;
@end
