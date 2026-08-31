#include "TrackpadBridge.h"

#include <ApplicationServices/ApplicationServices.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <math.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTReadout;

typedef struct {
    int frame;
    double timestamp;
    int identifier;
    int state;
    int unknown3;
    int unknown4;
    MTReadout normalized;
    float size;
    int unknown5;
    float angle;
    float majorAxis;
    float minorAxis;
    MTReadout millimeters;
    int unknown6[2];
    float density;
} MTFinger;

typedef void *MTDeviceRef;
typedef int (*MTContactCallback)(int, MTFinger *, int, double, int);
typedef MTDeviceRef (*MTDeviceCreateDefaultFunction)(void);
typedef void (*MTRegisterCallbackFunction)(MTDeviceRef, MTContactCallback);
typedef void (*MTUnregisterCallbackFunction)(MTDeviceRef, MTContactCallback);
typedef void (*MTDeviceStartFunction)(MTDeviceRef, int);
typedef void (*MTDeviceStopFunction)(MTDeviceRef);
typedef void (*MTDeviceReleaseFunction)(MTDeviceRef);
typedef int (*GetCGSConnectionIDFunction)(void);
typedef CGError (*CGSSetConnectionPropertyFunction)(
    int,
    int,
    CFStringRef,
    CFTypeRef
);

static void *frameworkHandle;
static MTDeviceRef device;
static MTUnregisterCallbackFunction unregisterCallback;
static MTDeviceStopFunction stopDevice;
static MTDeviceReleaseFunction releaseDevice;
static TWFourFingerTapCallback tapCallback;
static TWStrokeCallback strokeCallback;
static bool handwritingCaptureEnabled;
static bool strokeActive;
static int strokeIdentifier = -1;
static MTFinger lastStrokeFinger;
static bool twoFingerSwipeActive;
static MTFinger lastTwoFingerCenter;
static bool suppressStrokeUntilAllFingersLift;
static void *skyLightHandle;
static GetCGSConnectionIDFunction getConnectionID;
static CGSSetConnectionPropertyFunction setConnectionProperty;
static bool cursorBackgroundPropertyConfigured;

static bool tracking;
static double beganAt;
static int maximumFingerCount;
static float centroidMovement;
static bool hasFourFingerCentroid;
static MTPoint fourFingerCentroid;

static void resetGesture(void) {
    tracking = false;
    beganAt = 0;
    maximumFingerCount = 0;
    centroidMovement = 0;
    hasFourFingerCentroid = false;
}

static void invokeTapCallback(void *context) {
    (void)context;
    if (tapCallback != NULL) {
        tapCallback();
    }
}

typedef struct {
    int phase;
    float x;
    float y;
    float pressure;
    double timestamp;
} StrokeEvent;

static void invokeStrokeCallback(void *context) {
    StrokeEvent *event = context;
    if (strokeCallback != NULL) {
        strokeCallback(
            event->phase,
            event->x,
            event->y,
            event->pressure,
            event->timestamp
        );
    }
    free(event);
}

static void emitStrokeEvent(int phase, MTFinger finger, double timestamp) {
    if (strokeCallback == NULL) {
        return;
    }
    StrokeEvent *event = malloc(sizeof(StrokeEvent));
    if (event == NULL) {
        return;
    }
    event->phase = phase;
    event->x = finger.normalized.position.x;
    event->y = finger.normalized.position.y;
    event->pressure = finger.size;
    event->timestamp = timestamp;
    dispatch_async_f(dispatch_get_main_queue(), event, invokeStrokeCallback);
}

static int contactFrameCallback(
    int callbackDevice,
    MTFinger *fingers,
    int fingerCount,
    double timestamp,
    int frame
) {
    (void)callbackDevice;
    (void)frame;

    if (handwritingCaptureEnabled) {
        if (fingerCount == 1) {
            if (twoFingerSwipeActive) {
                emitStrokeEvent(12, lastTwoFingerCenter, timestamp);
                twoFingerSwipeActive = false;
                suppressStrokeUntilAllFingersLift = true;
            }
            if (!suppressStrokeUntilAllFingersLift) {
                MTFinger finger = fingers[0];
                if (!strokeActive) {
                    strokeActive = true;
                    strokeIdentifier = finger.identifier;
                    lastStrokeFinger = finger;
                    emitStrokeEvent(0, finger, timestamp);
                } else if (finger.identifier == strokeIdentifier) {
                    lastStrokeFinger = finger;
                    emitStrokeEvent(1, finger, timestamp);
                }
            }
        } else {
            if (strokeActive) {
                emitStrokeEvent(
                    fingerCount == 0 ? 2 : 3,
                    lastStrokeFinger,
                    timestamp
                );
                strokeActive = false;
                strokeIdentifier = -1;
            }

            if (fingerCount == 2) {
                suppressStrokeUntilAllFingersLift = true;
                MTFinger center = fingers[0];
                center.normalized.position.x =
                    (fingers[0].normalized.position.x +
                     fingers[1].normalized.position.x) / 2.0f;
                center.normalized.position.y =
                    (fingers[0].normalized.position.y +
                     fingers[1].normalized.position.y) / 2.0f;
                lastTwoFingerCenter = center;
                emitStrokeEvent(twoFingerSwipeActive ? 11 : 10, center, timestamp);
                twoFingerSwipeActive = true;
            } else if (twoFingerSwipeActive) {
                emitStrokeEvent(12, lastTwoFingerCenter, timestamp);
                twoFingerSwipeActive = false;
            }
            if (fingerCount == 0) {
                suppressStrokeUntilAllFingersLift = false;
            }
        }
    }

    if (fingerCount > 0 && !tracking) {
        resetGesture();
        tracking = true;
        beganAt = timestamp;
    }

    if (tracking && fingerCount > 0) {
        if (fingerCount > maximumFingerCount) {
            maximumFingerCount = fingerCount;
        }

        if (fingerCount == 4) {
            float sumX = 0.0f;
            float sumY = 0.0f;
            for (int index = 0; index < fingerCount && index < 32; index++) {
                sumX += fingers[index].normalized.position.x;
                sumY += fingers[index].normalized.position.y;
            }
            MTPoint centroid = {
                sumX / (float)fingerCount,
                sumY / (float)fingerCount
            };
            if (!hasFourFingerCentroid) {
                fourFingerCentroid = centroid;
                hasFourFingerCentroid = true;
            } else {
                float dx = centroid.x - fourFingerCentroid.x;
                float dy = centroid.y - fourFingerCentroid.y;
                float movement = sqrtf(dx * dx + dy * dy);
                if (movement > centroidMovement) {
                    centroidMovement = movement;
                }
            }
        }
    }

    if (tracking && fingerCount == 0) {
        double duration = timestamp - beganAt;
        bool isFourFingerTap =
            maximumFingerCount == 4 &&
            duration <= 0.55 &&
            centroidMovement <= 0.045;

        resetGesture();
        if (isFourFingerTap && tapCallback != NULL) {
            dispatch_async_f(
                dispatch_get_main_queue(),
                NULL,
                invokeTapCallback
            );
        }
    }

    return 0;
}

bool TWStartTrackpadMonitor(
    TWFourFingerTapCallback callback,
    TWStrokeCallback handwritingCallback
) {
    if (device != NULL) {
        tapCallback = callback;
        strokeCallback = handwritingCallback;
        return true;
    }

    frameworkHandle = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport",
        RTLD_NOW | RTLD_LOCAL
    );
    if (frameworkHandle == NULL) {
        return false;
    }

    MTDeviceCreateDefaultFunction createDefault =
        (MTDeviceCreateDefaultFunction)dlsym(frameworkHandle, "MTDeviceCreateDefault");
    MTRegisterCallbackFunction registerCallback =
        (MTRegisterCallbackFunction)dlsym(frameworkHandle, "MTRegisterContactFrameCallback");
    MTDeviceStartFunction startDevice =
        (MTDeviceStartFunction)dlsym(frameworkHandle, "MTDeviceStart");
    unregisterCallback =
        (MTUnregisterCallbackFunction)dlsym(frameworkHandle, "MTUnregisterContactFrameCallback");
    stopDevice = (MTDeviceStopFunction)dlsym(frameworkHandle, "MTDeviceStop");
    releaseDevice = (MTDeviceReleaseFunction)dlsym(frameworkHandle, "MTDeviceRelease");

    if (createDefault == NULL || registerCallback == NULL || startDevice == NULL) {
        TWStopFourFingerTapMonitor();
        return false;
    }

    device = createDefault();
    if (device == NULL) {
        TWStopFourFingerTapMonitor();
        return false;
    }

    tapCallback = callback;
    strokeCallback = handwritingCallback;
    resetGesture();
    registerCallback(device, contactFrameCallback);
    startDevice(device, 0);
    return true;
}

void TWSetHandwritingCaptureEnabled(bool enabled) {
    handwritingCaptureEnabled = enabled;
    strokeActive = false;
    strokeIdentifier = -1;
    twoFingerSwipeActive = false;
    suppressStrokeUntilAllFingersLift = false;
}

static void configureCursorBackground(void) {
    if (cursorBackgroundPropertyConfigured) {
        return;
    }
    if (skyLightHandle == NULL) {
        skyLightHandle = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
            RTLD_NOW | RTLD_LOCAL
        );
    }
    if (skyLightHandle == NULL) {
        return;
    }
    if (getConnectionID == NULL) {
        getConnectionID = (GetCGSConnectionIDFunction)dlsym(
            RTLD_DEFAULT,
            "GetCGSConnectionID"
        );
        if (getConnectionID == NULL) {
            getConnectionID = (GetCGSConnectionIDFunction)dlsym(
                skyLightHandle,
                "GetCGSConnectionID"
            );
        }
    }
    if (setConnectionProperty == NULL) {
        setConnectionProperty = (CGSSetConnectionPropertyFunction)dlsym(
            skyLightHandle,
            "CGSSetConnectionProperty"
        );
    }
    if (getConnectionID == NULL || setConnectionProperty == NULL) {
        return;
    }

    int connection = getConnectionID();
    cursorBackgroundPropertyConfigured =
        setConnectionProperty(
            connection,
            connection,
            CFSTR("SetsCursorInBackground"),
            kCFBooleanTrue
        ) == kCGErrorSuccess;
}

void TWHideSystemCursor(void) {
    configureCursorBackground();
    // Pointer events are suppressed by the app's event tap while handwriting
    // is active, so cursor/hardware disassociation is unnecessary and causes
    // WindowServer to restore the cursor at a screen edge.
    CGAssociateMouseAndMouseCursorPosition(true);
    CGDisplayHideCursor(0);
}

void TWReassertSystemCursorHidden(void) {
    configureCursorBackground();
    CGAssociateMouseAndMouseCursorPosition(true);
    CGDisplayShowCursor(0);
    CGDisplayHideCursor(0);
}

void TWShowSystemCursor(void) {
    CGAssociateMouseAndMouseCursorPosition(true);
    CGDisplayShowCursor(0);
}

void TWStopFourFingerTapMonitor(void) {
    if (device != NULL) {
        if (unregisterCallback != NULL) {
            unregisterCallback(device, contactFrameCallback);
        }
        if (stopDevice != NULL) {
            stopDevice(device);
        }
        if (releaseDevice != NULL) {
            releaseDevice(device);
        }
    }

    device = NULL;
    tapCallback = NULL;
    strokeCallback = NULL;
    handwritingCaptureEnabled = false;
    strokeActive = false;
    strokeIdentifier = -1;
    unregisterCallback = NULL;
    stopDevice = NULL;
    releaseDevice = NULL;
    resetGesture();

    if (frameworkHandle != NULL) {
        dlclose(frameworkHandle);
        frameworkHandle = NULL;
    }
}
