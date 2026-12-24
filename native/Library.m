#import "Library.h"
#import "quip.h"
#import <Vision/Vision.h>
#import <NaturalLanguage/NaturalLanguage.h>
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
    NLEmbedding *embedding, *queryModel;
    NSOperationQueue *worker, *imports;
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
        [worker addOperationWithBlock:^{
            self->embedding = [NLEmbedding sentenceEmbeddingForLanguage:NLLanguageEnglish];
        }];
        [self indexText];
        for (NSMutableDictionary *item in _items)
            if (item[@"file"] && !item[@"words"])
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
    [self indexText];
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
                if (!image) {
                    skipped++;
                    continue;
                }
                NSString *name = [NSUUID.UUID.UUIDString stringByAppendingPathExtension:url.pathExtension];
                NSURL *dest = [self->root URLByAppendingPathComponent:name];
                if (![NSFileManager.defaultManager copyItemAtURL:url toURL:dest error:nil]) {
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
- (void)analyze:(NSMutableDictionary *)item {
    NSURL *url = [self file:item];
    [worker addOperationWithBlock:^{
        NSImage *image = StillImage(url, 1280);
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
            item[@"words"] = [words componentsJoinedByString:@" "];
            if ([self save])
                self.changed(success ? nil : @"Imported. Search by name only.");
        }];
    }];
}
- (NSData *)vector:(NSString *)text model:(NLEmbedding *)model {
    if (!model || !text.length)
        return nil;
    NSArray<NSNumber *> *values = [model vectorForString:text];
    NSMutableData *data = [NSMutableData dataWithLength:values.count * sizeof(double)];
    double *out = data.mutableBytes;
    for (NSNumber *n in values)
        *out++ = n.doubleValue;
    return data;
}
- (void)indexText {
    for (NSDictionary *item in _items) {
        if (!item[@"words"])
            continue;
        NSString *text = normalized([NSString stringWithFormat:@"%@ %@", item[@"title"], item[@"words"]]);
        if (vectors[text])
            continue;
        vectors[text] = [NSData data];
        [worker addOperationWithBlock:^{
            NSData *data = [self vector:text model:self->embedding];
            if (data)
                [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                    self->vectors[text] = data;
                }];
        }];
    }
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
    if (q.length && !queryModel)
        queryModel = [NLEmbedding sentenceEmbeddingForLanguage:NLLanguageEnglish];
    NSData *queryVector = [self vector:q model:queryModel];
    NSMutableData *similarities = [NSMutableData dataWithLength:count * sizeof(double)];
    NSMutableData *uses = [NSMutableData dataWithLength:count * sizeof(uint64_t)];
    NSMutableData *order = [NSMutableData dataWithLength:count * sizeof(uint64_t)];
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *item = source[i];
        NSString *text =
            normalized([NSString stringWithFormat:@"%@ %@", item[@"title"], item[@"words"] ?: @""]);
        [rows addObject:text];
        NSData *v = vectors[text];
        if (queryVector)
            ((double *)similarities.mutableBytes)[i] = quip_similarity(
                queryVector.bytes, queryVector.length / sizeof(double), v.bytes, v.length / sizeof(double));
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
