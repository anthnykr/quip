#import "TinyCLIP.h"
#import <CoreML/CoreML.h>
#import <Vision/Vision.h>

@implementation TinyCLIP {
    NSURL *root;
    MLModel *imageModel, *textModel;
    NSDictionary<NSString *, NSNumber *> *vocab, *ranks;
}
- (instancetype)initWithResources:(NSURL *)resources {
    if ((self = [super init]))
        root = resources;
    return self;
}
- (MLModel *)load:(NSString *)name {
    MLModelConfiguration *config = [MLModelConfiguration new];
    config.computeUnits = MLComputeUnitsCPUOnly;
    return [MLModel modelWithContentsOfURL:[root URLByAppendingPathComponent:name]
                             configuration:config
                                     error:nil];
}
- (NSData *)predict:(MLModel *)model inputs:(NSDictionary *)inputs {
    MLDictionaryFeatureProvider *features = [[MLDictionaryFeatureProvider alloc] initWithDictionary:inputs
                                                                                              error:nil];
    id<MLFeatureProvider> output = [model predictionFromFeatures:features error:nil];
    MLMultiArray *vector = [output featureValueForName:@"embedding"].multiArrayValue;
    if (vector.count != 512 || vector.dataType != MLMultiArrayDataTypeFloat32)
        return nil;
    __block NSData *result;
    [vector getBytesWithHandler:^(const void *bytes, NSInteger size) {
        result = [NSData dataWithBytes:bytes length:512 * sizeof(float)];
    }];
    return result;
}
- (NSData *)imageVector:(CGImageRef)image {
    if (!image)
        return nil;
    if (!imageModel)
        imageModel = [self load:@"tinyclip_compact_image.mlmodelc"];
    if (!imageModel)
        return nil;
    MLFeatureValue *pixels = [MLFeatureValue
        featureValueWithCGImage:image
                     constraint:imageModel.modelDescription.inputDescriptionsByName[@"image"].imageConstraint
                        options:@{
                            MLFeatureValueImageOptionCropAndScale : @(VNImageCropAndScaleOptionCenterCrop)
                        }
                          error:nil];
    return pixels ? [self predict:imageModel inputs:@{@"image" : pixels}] : nil;
}
- (void)loadTokenizer {
    NSData *data = [NSData dataWithContentsOfURL:[root URLByAppendingPathComponent:@"vocab.json"]];
    if (data)
        vocab = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSString *merges = [NSString stringWithContentsOfURL:[root URLByAppendingPathComponent:@"merges.txt"]
                                                encoding:NSUTF8StringEncoding
                                                   error:nil];
    NSMutableDictionary *pairs = [NSMutableDictionary dictionary];
    for (NSString *line in [merges componentsSeparatedByString:@"\n"])
        pairs[line] = @(pairs.count);
    ranks = pairs;
}
// CLIP byte-pair encoding for normalized English words. Each pass joins all
// occurrences of the highest-priority adjacent pair, including the word end.
- (NSArray<NSNumber *> *)tokens:(NSString *)word {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSUInteger i = 0; i < word.length; i++)
        [parts addObject:[word substringWithRange:NSMakeRange(i, 1)]];
    parts[parts.count - 1] = [parts.lastObject stringByAppendingString:@"</w>"];
    while (parts.count > 1) {
        NSInteger best = NSIntegerMax;
        NSString *left = nil, *right = nil;
        for (NSUInteger i = 1; i < parts.count; i++) {
            NSNumber *rank = ranks[[NSString stringWithFormat:@"%@ %@", parts[i - 1], parts[i]]];
            if (rank && rank.integerValue < best) {
                best = rank.integerValue;
                left = parts[i - 1];
                right = parts[i];
            }
        }
        if (!left)
            break;
        for (NSUInteger i = 1; i < parts.count; i++) {
            if ([parts[i - 1] isEqual:left] && [parts[i] isEqual:right]) {
                parts[i - 1] = [left stringByAppendingString:right];
                [parts removeObjectAtIndex:i];
            }
        }
    }
    return [vocab objectsForKeys:parts notFoundMarker:@0];
}
- (NSData *)textVector:(NSString *)query {
    if (query.length < 3 || query.length > 512)
        return nil;
    if (!ranks)
        [self loadTokenizer];
    if (!vocab || !ranks.count)
        return nil;
    NSMutableArray *ids = [NSMutableArray arrayWithObject:@49406];
    BOOL hasWord = NO;
    for (NSString *word in [query componentsSeparatedByString:@" "]) {
        if (!word.length)
            continue;
        if (word.length > 48 || [word rangeOfString:@"[^a-z]|[bcdfghjklmnpqrstvwxz]{6}"
                                            options:NSRegularExpressionSearch]
                                        .location != NSNotFound)
            return nil;
        NSArray *tokens = [self tokens:word];
        if (word.length >= 3 && tokens.count <= 2)
            hasWord = YES;
        [ids addObjectsFromArray:tokens];
        if (ids.count > 76)
            return nil;
    }
    // Fragmented strings often yield plausible nearest neighbors for random input.
    // Literal filename, caption and tag matching still runs for every query.
    if (!hasWord)
        return nil;
    if (!textModel)
        textModel = [self load:@"tinyclip_compact_text.mlmodelc"];
    if (!textModel)
        return nil;
    MLMultiArray *text = [[MLMultiArray alloc] initWithShape:@[ @1, @77 ]
                                                    dataType:MLMultiArrayDataTypeInt32
                                                       error:nil];
    MLMultiArray *end = [[MLMultiArray alloc] initWithShape:@[ @1 ]
                                                   dataType:MLMultiArrayDataTypeInt32
                                                      error:nil];
    end[0] = @(ids.count);
    [ids addObject:@49407];
    for (NSUInteger i = 0; i < 77; i++)
        text[i] = i < ids.count ? ids[i] : @0;
    return [self predict:textModel inputs:@{@"text" : text, @"eot" : end}];
}
@end
