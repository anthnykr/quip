#import <AppKit/AppKit.h>

@interface MemeStack : NSObject <NSURLSessionTaskDelegate>
@property(copy) void (^expired)(void);
- (void)checkExpiry;
- (void)remember:(NSDictionary *)card;
- (NSDictionary *)card:(NSString *)postID;
- (void)resolve:(NSArray<NSString *> *)ids completion:(void (^)(NSString *))completion;
- (BOOL)saveKey:(NSString *)value;
- (BOOL)hasKey;
- (void)cancel;
- (void)search:(NSString *)query completion:(void (^)(NSArray *, NSString *))completion;
- (void)thumbnail:(NSString *)source completion:(void (^)(NSImage *))completion;
- (void)preload:(NSString *)source;
- (void)fullImage:(NSString *)source completion:(void (^)(NSImage *))completion;
@end
