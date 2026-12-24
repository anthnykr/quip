#import <AppKit/AppKit.h>

@interface Library : NSObject
@property NSMutableArray<NSMutableDictionary *> *items;
@property(copy) void (^changed)(NSString *message);
@property(readonly) NSUInteger importing;
- (void)importFiles:(NSArray<NSURL *> *)files;
- (NSArray *)matches:(NSString *)query favorites:(BOOL)onlyStars;
- (BOOL)save;
- (NSMutableDictionary *)bookmark:(NSString *)postID;
- (BOOL)addBookmark:(NSString *)postID title:(NSString *)title;
- (NSImage *)thumbnail:(NSDictionary *)item;
- (NSURL *)file:(NSDictionary *)item;
- (void)remove:(NSMutableDictionary *)item;
@end

NSImage *StillImage(NSURL *url, NSInteger size);
NSImage *RemoteStillImage(NSData *data, BOOL thumbnail);
