#ifndef TRACKPAD_BRIDGE_H
#define TRACKPAD_BRIDGE_H

#include <stdbool.h>

typedef void (*TWFourFingerTapCallback)(void);
typedef void (*TWStrokeCallback)(
    int phase,
    float x,
    float y,
    float pressure,
    double timestamp
);

typedef struct {
    float x;
    float y;
    int strokeIndex;
    double timestamp;
} TWHandwritingPoint;

bool TWStartTrackpadMonitor(
    TWFourFingerTapCallback tapCallback,
    TWStrokeCallback strokeCallback
);
void TWSetHandwritingCaptureEnabled(bool enabled);
void TWStopFourFingerTapMonitor(void);

char *TWRecognizeHandwriting(
    const TWHandwritingPoint *points,
    int pointCount,
    int maximumCandidateCount
);
void TWFreeRecognitionString(char *string);
void TWHideSystemCursor(void);
void TWReassertSystemCursorHidden(void);
void TWShowSystemCursor(void);

#endif
