#import "MemeStack.h"
#import "Library.h"
#import "quip.h"

// NSURLSession's completion-handler API buffers the entire response before calling us.
@interface BoundedResponse : NSObject <NSURLSessionDataDelegate>
@property NSInteger limit;
@property NSMutableData *body;
@property(copy) void (^finish)(NSData *, NSInteger);
@end

@implementation BoundedResponse
- (void)URLSession:(NSURLSession *)session
              dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))reply {
    if ([(NSHTTPURLResponse *)response statusCode] != 200 || response.expectedContentLength > self.limit) {
        reply(NSURLSessionResponseCancel);
        return;
    }
    self.body = [NSMutableData data];
    reply(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)task
    didReceiveData:(NSData *)data {
    if (!self.body || data.length > self.limit - self.body.length) {
        self.body = nil;
        [task cancel];
        return;
    }
    [self.body appendData:data];
}
- (void)URLSession:(NSURLSession *)session
                    task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    self.finish(error ? nil : self.body, [(NSHTTPURLResponse *)task.response statusCode]);
}
@end

@implementation MemeStack {
    NSURLSession *session;
    NSURLSessionDataTask *searchTask;
    NSArray *featured;
    void (^featuredCompletion)(NSArray *, NSString *);
    NSURLSessionDataTask *featuredTask;
    NSTimer *expiry;
    NSMutableDictionary *bookmarks;
    NSMutableSet *pendingIDs;
    NSMutableSet<NSURLSessionDataTask *> *imageTasks;
    NSCache *thumbnails;
    NSTimer *preloadTimer;
    NSString *fullSource;
    NSURLSessionDataTask *fullTask;
    NSImage *fullImage;
    void (^copyCompletion)(NSImage *);
    NSUInteger generation;
}
- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = 15;
        config.URLCache = nil;
        bookmarks = [NSMutableDictionary dictionary];
        pendingIDs = [NSMutableSet set];
        thumbnails = [NSCache new];
        thumbnails.countLimit = 48;
        imageTasks = [NSMutableSet set];
        session = [NSURLSession sessionWithConfiguration:config
                                                delegate:self
                                           delegateQueue:NSOperationQueue.mainQueue];
    }
    return self;
}
- (void)URLSession:(NSURLSession *)s
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)r
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completion {
    // Never forward a user's X-API-Key to another origin.
    completion([request.URL.host isEqual:@"api.memestack.ai"] && [request.URL.scheme isEqual:@"https"]
                   ? request
                   : nil);
}
- (NSDictionary *)identity {
    return @{
        (id)kSecClass : (id)kSecClassGenericPassword,
        (id)kSecAttrService : NSBundle.mainBundle.bundleIdentifier,
        (id)kSecAttrAccount : @"MemeStack"
    };
}
- (void)clearCache {
    [self cancel];
    [expiry invalidate];
    expiry = nil;
    [bookmarks removeAllObjects];
    [pendingIDs removeAllObjects];
    [featuredTask cancel];
    featuredTask = nil;
    featured = nil;
    [thumbnails removeAllObjects];
}
- (void)checkExpiry {
    if (expiry && expiry.fireDate.timeIntervalSinceNow <= 0)
        [self expire];
}
- (void)expire {
    [self clearCache];
    if (self.expired)
        self.expired();
}
- (BOOL)saveKey:(NSString *)value {
    [self clearCache];
    NSDictionary *identity = self.identity;
    if (!value.length) {
        OSStatus result = SecItemDelete((__bridge CFDictionaryRef)identity);
        return result == errSecSuccess || result == errSecItemNotFound;
    }
    NSDictionary *attr = @{(id)kSecValueData : [value dataUsingEncoding:NSUTF8StringEncoding]};
    OSStatus result = SecItemUpdate((__bridge CFDictionaryRef)identity, (__bridge CFDictionaryRef)attr);
    if (result == errSecItemNotFound) {
        NSMutableDictionary *add = identity.mutableCopy;
        [add addEntriesFromDictionary:attr];
        result = SecItemAdd((__bridge CFDictionaryRef)add, NULL);
    }
    return result == errSecSuccess;
}
- (BOOL)hasKey {
    return SecItemCopyMatching((__bridge CFDictionaryRef)self.identity, NULL) == errSecSuccess;
}
- (void)cancel {
    generation++;
    [self resetFullImage];
    featuredCompletion = nil;
    [searchTask cancel];
    searchTask = nil;
    for (NSURLSessionDataTask *task in imageTasks)
        [task cancel];
    [imageTasks removeAllObjects];
}
- (void)remember:(NSDictionary *)card {
    bookmarks[card[@"id"]] = card;
}
- (NSDictionary *)card:(NSString *)postID {
    return bookmarks[postID];
}
- (void)resolve:(NSArray<NSString *> *)ids completion:(void (^)(NSString *))completion {
    NSMutableArray *missing = [NSMutableArray array];
    for (NSString *postID in ids) {
        if (!bookmarks[postID] && ![pendingIDs containsObject:postID]) {
            [pendingIDs addObject:postID];
            [missing addObject:postID];
        }
    }
    if (!missing.count)
        return;
    [self fetch:nil
               ids:missing
        completion:^(NSArray *items, NSString *error) {
            [self->pendingIDs minusSet:[NSSet setWithArray:missing]];
            for (NSDictionary *card in items)
                if ([missing containsObject:card[@"id"]])
                    [self remember:card];
            completion(error);
        }];
}
- (void)search:(NSString *)query completion:(void (^)(NSArray *, NSString *))completion {
    [self fetch:query ids:nil completion:completion];
}
- (NSURLSessionDataTask *)download:(NSURLRequest *)request
                             limit:(NSInteger)limit
                        completion:(void (^)(NSData *, NSInteger))completion {
    BoundedResponse *response = [BoundedResponse new];
    response.limit = limit;
    response.finish = completion;
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
    task.delegate = response;
    return task;
}
- (void)fetch:(NSString *)query ids:(NSArray *)ids completion:(void (^)(NSArray *, NSString *))completion {
    NSUInteger ticket = generation;
    // Keep a pending featured request across picker closes, without updating a stale view.
    if (!ids && !query.length) {
        if (featured) {
            completion(featured, nil);
            return;
        }
        if (featuredTask) {
            featuredCompletion = completion;
            return;
        }
    }
    NSMutableDictionary *keyQuery = self.identity.mutableCopy;
    keyQuery[(id)kSecReturnData] = @YES;
    CFTypeRef secret = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)keyQuery, &secret) != errSecSuccess) {
        completion(@[], @"Check your MemeStack key in Settings");
        return;
    }
    NSURLComponents *url = [NSURLComponents componentsWithString:@"https://api.memestack.ai/v2/featured"];
    NSMutableArray *params = [NSMutableArray array];
    [params addObject:[NSURLQueryItem queryItemWithName:@"kind" value:@"meme"]];
    [params addObject:[NSURLQueryItem queryItemWithName:@"limit" value:@"24"]];
    if (query.length) {
        url.path = @"/v2/search";
        [params addObject:[NSURLQueryItem queryItemWithName:@"q" value:query]];
    }
    if (ids) {
        url.path = @"/v2/posts";
        url.queryItems = @[ [NSURLQueryItem queryItemWithName:@"ids"
                                                        value:[ids componentsJoinedByString:@","]] ];
    } else
        url.queryItems = params;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url.URL];
    [request setValue:[[NSString alloc] initWithData:CFBridgingRelease(secret) encoding:NSUTF8StringEncoding]
        forHTTPHeaderField:@"X-API-Key"];
    // One deadline for all in-memory responses, including views retained while hidden.
    if (!expiry) {
        expiry = [NSTimer timerWithTimeInterval:24 * 60 * 60
                                        repeats:NO
                                          block:^(NSTimer *timer) {
                                              [self expire];
                                          }];
        [NSRunLoop.mainRunLoop addTimer:expiry forMode:NSRunLoopCommonModes];
    }
    NSTimer *window = expiry;
    if (!ids && !query.length) {
        featuredCompletion = completion;
        completion = ^(NSArray *items, NSString *message) {
            if (!message)
                self->featured = items;
            self->featuredTask = nil;
            if (self->featuredCompletion)
                self->featuredCompletion(items, message);
            self->featuredCompletion = nil;
        };
    }
    NSURLSessionDataTask *task =
        [self download:request
                 limit:4000000
            completion:^(NSData *data, NSInteger code) {
                if (window != self->expiry || (query.length && ticket != self->generation))
                    return;
                if (code == 429) {
                    completion(@[], @"Search limit reached. Try again later.");
                    return;
                }
                if (code == 401 || code == 403) {
                    completion(@[], @"Check your MemeStack key in Settings");
                    return;
                }
                if (!data.length) {
                    completion(@[], @"Couldn’t reach MemeStack. Try again.");
                    return;
                }
                NSMutableData *buffer = [NSMutableData dataWithLength:data.length * 2];
                buffer.length = quip_cards(data.bytes, data.length, buffer.mutableBytes, buffer.length);
                NSArray *items = [NSJSONSerialization JSONObjectWithData:buffer options:0 error:nil];
                completion(items ?: @[], items ? nil : @"Couldn’t read MemeStack results");
            }];
    if (query.length)
        searchTask = task;
    else if (!ids)
        featuredTask = task;
    [task resume];
}
- (void)thumbnail:(NSString *)source completion:(void (^)(NSImage *))completion {
    NSImage *cached = [thumbnails objectForKey:source];
    if (cached) {
        completion(cached);
        return;
    }
    [self image:source
         thumbnail:YES
        completion:^(NSImage *image) {
            if (image)
                [self->thumbnails setObject:image forKey:source];
            completion(image);
        }];
}
- (void)resetFullImage {
    [preloadTimer invalidate];
    preloadTimer = nil;
    if (fullTask) {
        [fullTask cancel];
        [imageTasks removeObject:fullTask];
        fullTask = nil;
    }
    fullSource = nil;
    fullImage = nil;
    copyCompletion = nil;
}
- (void)preload:(NSString *)source {
    if (copyCompletion || [fullSource isEqual:source])
        return;
    [self resetFullImage];
    if (!source.length)
        return;
    fullSource = source;
    preloadTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                   repeats:NO
                                                     block:^(NSTimer *timer) {
                                                         [self startFullImage];
                                                     }];
}
- (void)fullImage:(NSString *)source completion:(void (^)(NSImage *))completion {
    if (![fullSource isEqual:source]) {
        [self resetFullImage];
        fullSource = source;
    }
    if (fullImage) {
        completion(fullImage);
        return;
    }
    copyCompletion = completion;
    if (!fullTask)
        [self startFullImage];
}
- (void)startFullImage {
    [preloadTimer invalidate];
    preloadTimer = nil;
    fullTask = [self image:fullSource
                 thumbnail:NO
                completion:^(NSImage *image) {
                    self->fullTask = nil;
                    self->fullImage = image;
                    void (^completion)(NSImage *) = self->copyCompletion;
                    self->copyCompletion = nil;
                    if (completion)
                        completion(image);
                }];
}
- (NSURLSessionDataTask *)image:(NSString *)source
                      thumbnail:(BOOL)thumbnail
                     completion:(void (^)(NSImage *))completion {
    __block __weak NSURLSessionDataTask *pending;
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:source]];
    NSURLSessionDataTask *task = [self download:request
                                          limit:thumbnail ? 4000000 : 25000000
                                     completion:^(NSData *data, NSInteger code) {
                                         if (pending && [self->imageTasks containsObject:pending]) {
                                             [self->imageTasks removeObject:pending];
                                             completion(RemoteStillImage(data, thumbnail));
                                         }
                                     }];
    pending = task;
    [imageTasks addObject:task];
    [task resume];
    return task;
}
@end
