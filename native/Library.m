#import "Library.h"
#import "quip.h"
#import <Vision/Vision.h>
#import <NaturalLanguage/NaturalLanguage.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSImage *StillImage(NSURL *url, NSInteger size) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source)
        return nil;
    CGImageRef image = NULL;
    if (CGImageSourceGetCount(source) == 1 &&
        ![(__bridge NSString *)CGImageSourceGetType(source) isEqual:UTTypeGIF.identifier]) {
        NSDictionary *options = @{
            (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
            (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize : @(size)
        };
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    }
    CFRelease(source);
    if (!image)
        return nil;
    NSImage *result = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
    CGImageRelease(image);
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
    NSOperationQueue *worker;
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
        [worker addOperationWithBlock:^{
            self->embedding = [NLEmbedding sentenceEmbeddingForLanguage:NLLanguageEnglish];
        }];
        [self indexText];
    }
    return self;
}
- (NSURL *)file:(NSDictionary *)item {
    return [root URLByAppendingPathComponent:item[@"file"]];
}
- (void)save {
    if (![_items writeToURL:indexURL atomically:YES])
        self.changed(@"Couldn’t save your library");
    [self indexText];
}
- (void)remove:(NSMutableDictionary *)item {
    if (![NSFileManager.defaultManager removeItemAtURL:[self file:item] error:nil]) {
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
    [worker addOperationWithBlock:^{
        NSUInteger skipped = 0;
        for (NSURL *url in files)
            @autoreleasepool {
                NSImage *image = StillImage(url, 1280);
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
                VNRecognizeTextRequest *ocr = [VNRecognizeTextRequest new];
                VNClassifyImageRequest *classify = [VNClassifyImageRequest new];
                VNImageRequestHandler *handler = [[VNImageRequestHandler alloc]
                    initWithCGImage:[image CGImageForProposedRect:NULL context:nil hints:nil]
                            options:@{}];
                [handler performRequests:@[ ocr, classify ] error:nil];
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
                NSMutableDictionary *item = [@{
                    @"file" : name,
                    @"title" : url.lastPathComponent.stringByDeletingPathExtension,
                    @"words" : [words componentsJoinedByString:@" "]
                } mutableCopy];
                [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                    [self.items insertObject:item atIndex:0];
                    [self save];
                    self.changed(nil);
                }];
            }
        [[NSOperationQueue mainQueue] addOperationWithBlock:^{
            self.changed(
                skipped ? [NSString stringWithFormat:@"Skipped %lu unreadable or unsupported files", skipped]
                        : @"Import complete");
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
- (NSArray *)matches:(NSString *)query favourites:(BOOL)onlyStars {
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
        NSString *text = normalized([NSString stringWithFormat:@"%@ %@", item[@"title"], item[@"words"]]);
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
