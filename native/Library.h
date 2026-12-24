#import <AppKit/AppKit.h>

@interface Library : NSObject
@property NSMutableArray<NSMutableDictionary *> *items;
@property(copy) void (^changed)(NSString *message);
- (void)importFiles:(NSArray<NSURL *> *)files;
- (NSArray *)matches:(NSString *)query favourites:(BOOL)onlyStars;
- (void)save;
- (NSImage *)thumbnail:(NSDictionary *)item;
- (NSURL *)file:(NSDictionary *)item;
- (void)remove:(NSMutableDictionary *)item;
@end

NSImage *StillImage(NSURL *url, NSInteger size);
