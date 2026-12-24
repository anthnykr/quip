#import "MemeStack.h"
#import "quip.h"

@implementation MemeStack {
    NSURLSession *session;
    NSURLSessionDataTask *searchTask;
    NSArray *featured;
    void (^featuredCompletion)(NSArray *, NSString *);
    NSURLSessionDataTask *featuredTask;
    NSUInteger featuredTicket;
    NSMutableSet<NSURLSessionDataTask *> *imageTasks;
    NSCache *thumbnails;
    NSUInteger generation;
}
- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = 15;
        config.URLCache = nil;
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
- (BOOL)saveKey:(NSString *)value {
    [self cancel];
    [featuredTask cancel];
    featuredTicket = 0;
    featuredTask = nil;
    featured = nil;
    [thumbnails removeAllObjects];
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
    featuredCompletion = nil;
    [searchTask cancel];
    searchTask = nil;
    for (NSURLSessionDataTask *task in imageTasks)
        [task cancel];
    [imageTasks removeAllObjects];
}
- (void)search:(NSString *)query completion:(void (^)(NSArray *, NSString *))completion {
    [self cancel];
    NSUInteger ticket = generation;
    // Keep a pending featured request across picker closes, without updating a stale view.
    if (!query.length) {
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
    url.queryItems = params;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url.URL];
    [request setValue:[[NSString alloc] initWithData:CFBridgingRelease(secret) encoding:NSUTF8StringEncoding]
        forHTTPHeaderField:@"X-API-Key"];
    if (!query.length) {
        featuredTicket = ticket;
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
    NSURLSessionDataTask *task = [session
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
              if (ticket != (query.length ? self->generation : self->featuredTicket))
                  return;
              NSInteger code = [(NSHTTPURLResponse *)response statusCode];
              if (code == 429) {
                  completion(@[], @"Search limit reached. Try again later.");
                  return;
              }
              if (code == 401 || code == 403) {
                  completion(@[], @"Check your MemeStack key in Settings");
                  return;
              }
              if (error || code != 200 || data.length > 4000000) {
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
    else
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
        completion:^(NSImage *image) {
            if (image)
                [self->thumbnails setObject:image forKey:source];
            completion(image);
        }];
}
- (void)image:(NSString *)source completion:(void (^)(NSImage *))completion {
    NSUInteger ticket = generation;
    __block __weak NSURLSessionDataTask *pending;
    NSURLSessionDataTask *task = [session
          dataTaskWithURL:[NSURL URLWithString:source]
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            if (ticket == self->generation) {
                [self->imageTasks removeObject:pending];
                completion(!error && data.length < 25000000 ? [[NSImage alloc] initWithData:data] : nil);
            }
        }];
    pending = task;
    [imageTasks addObject:task];
    [task resume];
}
@end
