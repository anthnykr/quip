#import "MemeStack.h"
#import "quip.h"

@implementation MemeStack {
    NSURLSession *session;
    NSURLSessionDataTask *searchTask;
    NSUInteger generation;
}
- (instancetype)init {
    if ((self = [super init])) {
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = 15;
        config.URLCache = nil;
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
    [searchTask cancel];
    searchTask = nil;
}
- (void)search:(NSString *)query completion:(void (^)(NSArray *, NSString *))completion {
    [self cancel];
    NSUInteger ticket = generation;
    NSMutableDictionary *keyQuery = self.identity.mutableCopy;
    keyQuery[(id)kSecReturnData] = @YES;
    CFTypeRef secret = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)keyQuery, &secret) != errSecSuccess) {
        completion(@[], @"Check your MemeStack key in Settings");
        return;
    }
    NSURLComponents *url = [NSURLComponents componentsWithString:@"https://api.memestack.ai/v2/search"];
    url.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"q" value:query],
        [NSURLQueryItem queryItemWithName:@"kind" value:@"meme"],
        [NSURLQueryItem queryItemWithName:@"limit" value:@"24"]
    ];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url.URL];
    [request setValue:[[NSString alloc] initWithData:CFBridgingRelease(secret) encoding:NSUTF8StringEncoding]
        forHTTPHeaderField:@"X-API-Key"];
    searchTask = [session
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
              if (ticket != self->generation)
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
              completion(items ?: @[], items ? @"No matching memes" : @"Couldn’t read MemeStack results");
          }];
    [searchTask resume];
}
- (void)image:(NSString *)source completion:(void (^)(NSImage *))completion {
    NSUInteger ticket = generation;
    [[session dataTaskWithURL:[NSURL URLWithString:source]
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                if (ticket == self->generation)
                    completion(!error && data.length < 25000000 ? [[NSImage alloc] initWithData:data] : nil);
            }] resume];
}
@end
