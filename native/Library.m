#import "Library.h"
#import "quip.h"
#import <Vision/Vision.h>
#import "TinyCLIP.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSImage *renderStill(CGImageSourceRef source, NSInteger size) {
    if (CGImageSourceGetCount(source) != 1)
        return nil;
    NSDictionary *options = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize : @(size)
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    if (!image)
        return nil;
    NSImage *result = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
    CGImageRelease(image);
    return result;
}

NSImage *StillImage(NSURL *url, NSInteger size) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source)
        return nil;
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    NSImage *result = [type isEqual:UTTypeGIF.identifier] ? nil : renderStill(source, size);
    CFRelease(source);
    return result;
}

NSImage *RemoteStillImage(NSData *data, BOOL thumbnail) {
    // Avoid handing unrelated formats to ImageIO, even if the server claims image/png.
    if (data.length < 12)
        return nil;
    const unsigned char *bytes = data.bytes;
    NSString *expected;
    if (!memcmp(bytes, "\x89PNG\r\n\x1a\n", 8))
        expected = UTTypePNG.identifier;
    else if (!memcmp(bytes, "\xff\xd8\xff", 3))
        expected = UTTypeJPEG.identifier;
    else if (!memcmp(bytes, "RIFF", 4) && !memcmp(bytes + 8, "WEBP", 4))
        expected = UTTypeWebP.identifier;
    else
        return nil;

    NSDictionary *options = @{(id)kCGImageSourceShouldCache : @NO};
    CGImageSourceRef source =
        CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)options);
    if (!source)
        return nil;
    NSImage *result = nil;
    if ([(__bridge NSString *)CGImageSourceGetType(source) isEqual:expected] &&
        CGImageSourceGetStatus(source) == kCGImageStatusComplete) {
        NSDictionary *properties = CFBridgingRelease(
            CGImageSourceCopyPropertiesAtIndex(source, 0, (__bridge CFDictionaryRef)options));
        NSUInteger width = [properties[(id)kCGImagePropertyPixelWidth] unsignedIntegerValue];
        NSUInteger height = [properties[(id)kCGImagePropertyPixelHeight] unsignedIntegerValue];
        if (width && height && width <= 8192 && height <= 8192 && width * height <= 16000000)
            result = renderStill(source, thumbnail ? 320 : MAX(width, height));
    }
    CFRelease(source);
    return result;
}

static NSString *normalized(NSString *text) {
    return [[text.lowercaseString
        componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]
        componentsJoinedByString:@" "];
}

@implementation Library {
    NSURL *root, *indexURL;
    NSCache *images;
    NSMutableDictionary *vectors;
    TinyCLIP *clip;
    NSString *lastQuery;
    NSData *queryVector;
    NSOperationQueue *worker, *imports, *queries;
}
- (instancetype)init {
    if ((self = [super init])) {
        NSFileManager *fm = NSFileManager.defaultManager;
        root = [[fm URLsForDirectory:NSApplicationSupportDirectory
                           inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"Quip"];
        [fm createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:nil];
        indexURL = [root URLByAppendingPathComponent:@"Library.plist"];
        _items = [NSMutableArray array];
        for (NSDictionary *item in [NSArray arrayWithContentsOfURL:indexURL])
            [_items addObject:item.mutableCopy];
        images = [NSCache new];
        images.countLimit = 100;
        vectors = [NSMutableDictionary dictionary];
        worker = [NSOperationQueue new];
        worker.maxConcurrentOperationCount = 1;
        imports = [NSOperationQueue new];
        imports.maxConcurrentOperationCount = 1;
        queries = [NSOperationQueue new];
        queries.maxConcurrentOperationCount = 1;
        clip = [[TinyCLIP alloc] initWithResources:NSBundle.mainBundle.resourceURL];
        for (NSMutableDictionary *item in _items)
            if (item[@"file"])
                [self analyze:item];
    }
    return self;
}
- (NSURL *)file:(NSDictionary *)item {
    return [root URLByAppendingPathComponent:item[@"file"]];
}
- (BOOL)save {
    if (![_items writeToURL:indexURL atomically:YES]) {
        self.changed(@"Couldn’t save your library");
        return NO;
    }
    return YES;
}
- (NSMutableDictionary *)bookmark:(NSString *)postID {
    for (NSMutableDictionary *item in _items)
        if ([item[@"postID"] isEqual:postID])
            return item;
    return nil;
}
- (BOOL)addBookmark:(NSString *)postID title:(NSString *)title {
    if ([self bookmark:postID])
        return YES;
    if (!title.length)
        title = [NSString stringWithFormat:@"Bookmark %lu", _items.count + 1];
    NSMutableDictionary *item = [@{@"postID" : postID, @"title" : title, @"words" : @""} mutableCopy];
    [_items insertObject:item atIndex:0];
    if ([self save])
        return YES;
    [_items removeObject:item];
    return NO;
}
- (void)remove:(NSMutableDictionary *)item {
    if (!item[@"postID"] && ![NSFileManager.defaultManager removeItemAtURL:[self file:item] error:nil]) {
        self.changed(@"Couldn’t remove image");
        return;
    }
    if (item[@"file"]) {
        [vectors removeObjectForKey:item[@"file"]];
        [NSFileManager.defaultManager removeItemAtURL:[self vectorURL:item] error:nil];
    }
    [_items removeObject:item];
    [self save];
}
- (NSImage *)thumbnail:(NSDictionary *)item {
    NSImage *image = [images objectForKey:item[@"file"]];
    if (!image) {
        image = StillImage([self file:item], 320);
        if (image)
            [images setObject:image forKey:item[@"file"]];
    }
    return image;
}
- (void)importFiles:(NSArray<NSURL *> *)files {
    _importing += files.count;
    [imports addOperationWithBlock:^{
        NSUInteger skipped = 0;
        for (NSURL *url in files)
            @autoreleasepool {
                NSImage *image = StillImage(url, 320);
                NSString *name = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:url.pathExtension];
                NSURL *dest = [self->root URLByAppendingPathComponent:name];
                BOOL copied = image && [NSFileManager.defaultManager copyItemAtURL:url toURL:dest error:nil];
                [url stopAccessingSecurityScopedResource];
                if (!copied) {
                    skipped++;
                    continue;
                }
                NSMutableDictionary *item =
                    [@{@"file" : name, @"title" : url.lastPathComponent.stringByDeletingPathExtension}
                        mutableCopy];
                [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                    self->_importing--;
                    [self->images setObject:image forKey:name];
                    [self.items insertObject:item atIndex:0];
                    if ([self save])
                        self.changed(nil);
                    [self analyze:item];
                }];
            }
        if (skipped)
            [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                self->_importing -= skipped;
                self.changed([NSString stringWithFormat:@"Skipped %lu unsupported or unreadable", skipped]);
            }];
    }];
}
- (NSURL *)vectorURL:(NSDictionary *)item {
    return [[self file:item] URLByAppendingPathExtension:@"tinyclip40-v1"];
}
- (void)analyze:(NSMutableDictionary *)item {
    NSURL *url = [self file:item];
    NSURL *cache = [self vectorURL:item];
    BOOL needsOCR = !item[@"words"];
    [worker addOperationWithBlock:^{
        NSData *vector = [NSData dataWithContentsOfURL:cache];
        if (vector.length != 512 * sizeof(float))
            vector = nil;
        NSImage *image = nil;
        if (!vector || needsOCR)
            image = StillImage(url, 1280);
        if (!vector)
            vector = [self->clip imageVector:[image CGImageForProposedRect:NULL context:nil hints:nil]];
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            if ([self.items indexOfObjectIdenticalTo:item] == NSNotFound)
                return;
            if (vector) {
                self->vectors[item[@"file"]] = vector;
                if (image)
                    [vector writeToURL:cache atomically:YES];
                if (self->lastQuery.length)
                    self.changed(nil);
            } else {
                self.changed(@"Visual search unavailable for this image");
            }
        }];
        if (needsOCR)
            [self recognize:image item:item];
    }];
}
- (void)recognize:(NSImage *)image item:(NSMutableDictionary *)item {
    VNRecognizeTextRequest *ocr = [VNRecognizeTextRequest new];
    VNClassifyImageRequest *classify = [VNClassifyImageRequest new];
    VNImageRequestHandler *handler =
        image ? [[VNImageRequestHandler alloc] initWithCGImage:[image CGImageForProposedRect:NULL
                                                                                     context:nil
                                                                                       hints:nil]
                                                       options:@{}]
              : nil;
    BOOL success = [handler performRequests:@[ ocr, classify ] error:nil];
    NSMutableArray *words = [NSMutableArray array];
    for (VNRecognizedTextObservation *line in ocr.results) {
        NSString *text = [line topCandidates:1].firstObject.string;
        if (text)
            [words addObject:text];
    }
    for (VNClassificationObservation *label in classify.results) {
        if (label.confidence > .15)
            [words addObject:label.identifier];
    }
    [[NSOperationQueue mainQueue] addOperationWithBlock:^{
        if ([self.items indexOfObjectIdenticalTo:item] == NSNotFound)
            return;
        if (!success) {
            self.changed(@"Couldn’t read text in this image");
            return;
        }
        item[@"words"] = [words componentsJoinedByString:@" "];
        if ([self save])
            self.changed(nil);
    }];
}
- (void)updateQuery:(NSString *)q {
    if ([lastQuery isEqual:q])
        return;
    lastQuery = q;
    queryVector = nil;
    [queries cancelAllOperations];
    if (!q.length)
        return;
    [queries addOperationWithBlock:^{
        NSData *data = [self->clip textVector:q];
        if (!data)
            return;
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            if ([self->lastQuery isEqual:q]) {
                self->queryVector = data;
                self.changed(nil);
            }
        }];
    }];
}
- (NSArray *)matches:(NSString *)query favorites:(BOOL)onlyStars {
    NSArray *source =
        onlyStars ? [_items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"star == YES"]]
                  : _items;
    NSUInteger count = source.count;
    if (!count)
        return @[];
    NSMutableArray *rows = [NSMutableArray array];
    NSString *q = [normalized(query) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    [self updateQuery:q];
    if (query.length && !q.length)
        return @[];
    NSMutableData *similarities = [NSMutableData dataWithLength:count * sizeof(double)];
    NSMutableData *uses = [NSMutableData dataWithLength:count * sizeof(uint64_t)];
    NSMutableData *order = [NSMutableData dataWithLength:count * sizeof(uint64_t)];
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *item = source[i];
        NSString *text =
            normalized([NSString stringWithFormat:@"%@ %@", item[@"title"], item[@"words"] ?: @""]);
        [rows addObject:text];
        NSData *v = item[@"file"] ? vectors[item[@"file"]] : nil;
        if (queryVector && v)
            ((double *)similarities.mutableBytes)[i] = quip_similarity(
                queryVector.bytes, queryVector.length / sizeof(float), v.bytes, v.length / sizeof(float));
        ((uint64_t *)uses.mutableBytes)[i] = [item[@"uses"] unsignedLongLongValue];
    }
    NSData *input = [q dataUsingEncoding:NSUTF8StringEncoding];
    NSData *corpus = [[rows componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    NSUInteger total = quip_search(input.bytes, input.length, corpus.bytes, corpus.length, similarities.bytes,
                                   count, uses.bytes, count, order.mutableBytes, count);
    NSMutableArray *results = [NSMutableArray array];
    for (NSUInteger i = 0; i < total; i++)
        [results addObject:source[((const uint64_t *)order.bytes)[i]]];
    return results;
}
@end
