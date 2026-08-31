#import "TrackpadBridge.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <stdlib.h>
#import <string.h>

@interface CHDrawing : NSObject
- (void)addPoint:(CGPoint)point;
- (void)endStroke;
- (void)addStartTime:(double)time;
- (void)addEndTime:(double)time;
- (void)setLineHeight:(double)lineHeight;
@end

@interface CHRecognizer : NSObject
- (instancetype)initWithMode:(int)mode locale:(NSLocale *)locale;
- (NSArray *)recognitionResultsForDrawing:(CHDrawing *)drawing options:(id)options;
- (void)setMaxRecognitionResultCount:(NSUInteger)count;
@end

@interface CHTextRecognitionResult : NSObject
- (NSString *)string;
@end

static CHRecognizer *recognizer;
static Class drawingClass;

static bool loadRecognizer(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        const char *path =
            "/System/Library/PrivateFrameworks/CoreHandwriting.framework/"
            "Versions/A/CoreHandwriting";
        if (dlopen(path, RTLD_NOW | RTLD_LOCAL) == NULL) {
            return;
        }
        drawingClass = NSClassFromString(@"CHDrawing");
        Class recognizerClass = NSClassFromString(@"CHRecognizer");
        NSLocale *locale = [[NSLocale alloc] initWithLocaleIdentifier:@"zh-Hans"];
        // Mode 4 is CoreHandwriting's continuous text mode. Unlike mode 1,
        // it segments spatially separated stroke groups into multiple
        // characters and ranks complete text candidates.
        recognizer = [[recognizerClass alloc] initWithMode:4 locale:locale];
        [recognizer setMaxRecognitionResultCount:24];
    });
    return recognizer != nil && drawingClass != Nil;
}

char *TWRecognizeHandwriting(
    const TWHandwritingPoint *points,
    int pointCount,
    int maximumCandidateCount
) {
    @autoreleasepool {
        if (points == NULL || pointCount <= 0 || !loadRecognizer()) {
            return strdup("[]");
        }

        CHDrawing *drawing = [[drawingClass alloc] init];
        [drawing setLineHeight:700.0];
        int currentStroke = -1;
        double strokeStart = 0;

        for (int index = 0; index < pointCount; index++) {
            TWHandwritingPoint point = points[index];
            if (point.strokeIndex != currentStroke) {
                if (currentStroke >= 0) {
                    [drawing addEndTime:points[index - 1].timestamp];
                    [drawing endStroke];
                }
                currentStroke = point.strokeIndex;
                strokeStart = point.timestamp;
                [drawing addStartTime:strokeStart];
            }
            [drawing addPoint:CGPointMake(point.x * 1000.0, point.y * 700.0)];
        }
        [drawing addEndTime:points[pointCount - 1].timestamp];
        [drawing endStroke];

        NSArray *results = [recognizer recognitionResultsForDrawing:drawing options:nil];
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        NSInteger limit = MIN(
            results.count,
            MAX(1, maximumCandidateCount)
        );
        for (NSInteger index = 0; index < limit; index++) {
            id result = results[index];
            if ([result respondsToSelector:@selector(string)]) {
                NSString *string = [result string];
                if (string.length > 0 && ![candidates containsObject:string]) {
                    [candidates addObject:string];
                }
            }
        }

        NSData *json = [NSJSONSerialization dataWithJSONObject:candidates options:0 error:nil];
        NSString *encoded = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
        return strdup(encoded.UTF8String ?: "[]");
    }
}

void TWFreeRecognitionString(char *string) {
    free(string);
}
