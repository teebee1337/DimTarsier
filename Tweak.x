#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreMotion/CoreMotion.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <notify.h>
#include <dlfcn.h>
#include <stdint.h>
#include <math.h>
#include <string.h>
#import "DimTarsierShared.h"

// Pure C function pointers + dispatch_*_f + CFNotificationCenter:
// ZERO Objective-C block literals and ZERO __CFConstantString literals
// for 100% arm64e PAC safety inside SpringBoard on iOS 15.

@interface UIWindow (DimTarsierPrivate)
- (void)_setSecure:(BOOL)secure;
@end

@interface UIDevice (DimTarsierPrivate)
@property (nonatomic, readonly) float _backlightLevel;
@end

@interface SpringBoard : UIApplication
- (void)frontDisplayDidChange:(id)display;
@end

@interface SBApplication : NSObject
@property (nonatomic, readonly) NSString *bundleIdentifier;
@end

@interface CALayer (DimTarsierPrivate)
@property (nonatomic, assign) uint32_t disableUpdateMask;
@end

// Configuration state (main thread)
static BOOL gManualEnabled = NO;
static NSInteger gMeshPattern = DTMeshPatternCheckerboard50;
static BOOL gPixelShiftEnabled = YES;
static NSInteger gPixelShiftInterval = 60;
static double gExtraDimAmount = 0.0;
static NSInteger gTintMode = DTTintModeOff;
static double gTintIntensity = 0.50;
static BOOL gAutoBrightnessEnabled = NO;
static double gBrightnessThreshold = 0.15;
static BOOL gAutoReduceWhitePoint = NO;
static BOOL gScheduleEnabled = NO;
static NSInteger gScheduleStartMinutes = 22 * 60; // 22:00
static NSInteger gScheduleEndMinutes   = 7 * 60;  // 07:00
static BOOL gCleanScreenshots = YES;
static BOOL gShakeToDisable = YES;
static BOOL gDisableDuringCalls = YES;
static BOOL gAutoNightShift = NO;
static NSInteger gCCMeshCycleMask = 0;
static NSDictionary *gAppRules = nil;

// Runtime state (main thread)
static BOOL gSpringBoardReady = NO;
static BOOL gIsActive = NO;
static BOOL gLastAutoTriggered = NO;
static BOOL gAutoSuppressedByUser = NO;
static BOOL gBrightnessTriggerOn = NO;
static BOOL gScreenBlanked = NO;
static BOOL gSkipNextFadeIn = NO;
static BOOL gWakeBrightnessGuard = NO;
static uint64_t gWakeRecheckGen = 0;
static uint64_t gNightShiftRecheckGen = 0;
static NSString *gFrontAppID = nil;
static BOOL gAppRuleOverridden = NO;
static BOOL gCallOverridden = NO;
static uint64_t gFadeGen = 0;
static uint32_t gAppliedUpdateMask = UINT32_MAX;
static id gBlueLightClient = nil;
static id gCallObserver = nil;
static id gCallObserverDelegate = nil;
static Class gCallObserverDelegateClass = Nil;
static int gStateNotifyToken = -1;
static int gBlankedNotifyToken = -1;
static int gLockNotifyToken = -1;

// Overlay views (main thread)
static Class gOverlayWindowClass = Nil;
static Class gOverlayVCClass = Nil;
static Class gBackdropViewClass = Nil;
static UIWindow *gOverlayWindow = nil;
static UIView *gTintBackdropView = nil;
static UIView *gDimView = nil;
static UIView *gMeshView = nil;
static NSInteger gAppliedPattern = -1;
static double gAppliedDimAlpha = -1.0;
static NSInteger gAppliedTintMode = -1;
static double gAppliedTintStrength = -1.0;
static CGRect gAppliedScreenBounds = {{0.0, 0.0}, {0.0, 0.0}};
static NSInteger gShiftStep = 0;
static NSInteger gAppliedShiftStep = -1;
static NSInteger gAppliedShiftPattern = -1;
static BOOL gAppliedShiftEnabled = NO;
static dispatch_source_t gPixelShiftTimer = nil;
static NSInteger gPixelShiftTimerInterval = 0;
static dispatch_source_t gTriggerTimer = nil;
static NSInteger gTriggerTimerInterval = 0;
static dispatch_source_t gScheduleTimer = nil;
static NSInteger gScheduleTimerStart = -1;
static NSInteger gScheduleTimerEnd = -1;
static CMMotionManager *gMotionManager = nil;
static dispatch_queue_t gShakeQueue = nil;
static dispatch_source_t gShakeTimer = nil;
static BOOL gShakeRunning = NO;
static CFTimeInterval gLastShakeSpikeTime = 0.0;
static NSInteger gShakeSpikeCount = 0;
static double gShakeLastSignX = 0.0;
static double gShakeLastSignY = 0.0;
static double gShakeLastSignZ = 0.0;

static void dt_updateStateAndOverlay(void);
static void dt_applyVisualSettings(void);
static void dt_updateTimers(void);
static void dt_handleToggleRequest(void);
static void dt_handleSetActiveRequest(BOOL target);
static void dt_handleCycleMeshRequest(void);
static void dt_publishMeshState(void);

#pragma mark - Dynamic Overlay Window Subclass (PAC-safe, zero touch interference)

static BOOL dt_win_ignoresHitTest(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return YES;
}

static BOOL dt_win_canAffectStatusBar(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return NO;
}

static BOOL dt_win_shouldCreateSecure(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return gCleanScreenshots;
}

static BOOL dt_win_canBecomeKey(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return NO;
}

static UIView *dt_win_hitTest(id self, SEL _cmd, CGPoint pt, UIEvent *event) {
    (void)self; (void)_cmd; (void)pt; (void)event;
    return nil;
}

static NSString *dt_caContextSecureKey(void) {
    CFStringRef *sym = (CFStringRef *)dlsym(RTLD_DEFAULT, "kCAContextSecure");
    if (sym && *sym) return (__bridge NSString *)*sym;
    return dt_str("secure");
}

static void dt_win_configureContextOptions(id self, SEL _cmd, NSMutableDictionary *options) {
    struct objc_super sup = { self, [UIWindow class] };
    ((void (*)(struct objc_super *, SEL, id))objc_msgSendSuper)(&sup, _cmd, options);
    if ([options isKindOfClass:[NSMutableDictionary class]]) {
        NSString *key = dt_caContextSecureKey();
        if (key) options[key] = @(gCleanScreenshots);
    }
}

static void dt_ensureBoundContextSecure(UIWindow *win) {
    if (!win) return;
    SEL selSetWinSecure = sel_registerName("_setSecure:");
    if ([win respondsToSelector:selSetWinSecure]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(win, selSetWinSecure, gCleanScreenshots);
    }
    SEL selBound = sel_registerName("_boundContext");
    SEL selSetSecure = sel_registerName("setSecure:");
    if ([win respondsToSelector:selBound]) {
        id ctx = ((id (*)(id, SEL))objc_msgSend)(win, selBound);
        if (ctx && [ctx respondsToSelector:selSetSecure]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(ctx, selSetSecure, gCleanScreenshots);
        }
    }
}

static Class dt_getOverlayWindowClass(void) {
    if (gOverlayWindowClass) return gOverlayWindowClass;
    Class existing = objc_getClass("DimTarsierOverlayWindow");
    if (existing) {
        gOverlayWindowClass = existing;
        return existing;
    }
    Class cls = objc_allocateClassPair([UIWindow class], "DimTarsierOverlayWindow", 0);
    if (!cls) return [UIWindow class];
    Class meta = object_getClass((id)cls);
    if (meta) {
        class_addMethod(meta, sel_registerName("_isSecure"), (IMP)dt_win_shouldCreateSecure, "B@:");
    }
    class_addMethod(cls, sel_registerName("_isSecure"), (IMP)dt_win_shouldCreateSecure, "B@:");
    class_addMethod(cls, sel_registerName("_ignoresHitTest"), (IMP)dt_win_ignoresHitTest, "B@:");
    class_addMethod(cls, sel_registerName("_canAffectStatusBarAppearance"), (IMP)dt_win_canAffectStatusBar, "B@:");
    class_addMethod(cls, sel_registerName("_shouldCreateContextAsSecure"), (IMP)dt_win_shouldCreateSecure, "B@:");
    class_addMethod(cls, sel_registerName("_configureContextOptions:"), (IMP)dt_win_configureContextOptions, "v@:@");
    class_addMethod(cls, sel_registerName("canBecomeKeyWindow"), (IMP)dt_win_canBecomeKey, "B@:");
    class_addMethod(cls, sel_registerName("hitTest:withEvent:"), (IMP)dt_win_hitTest, "@@:{CGPoint=dd}@");
    objc_registerClassPair(cls);
    gOverlayWindowClass = cls;
    return cls;
}

static BOOL dt_vc_shouldAutorotate(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return NO;
}

static NSUInteger dt_vc_supportedOrientations(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return UIInterfaceOrientationMaskPortrait;
}

static Class dt_getOverlayVCClass(void) {
    if (gOverlayVCClass) return gOverlayVCClass;
    Class existing = objc_getClass("DimTarsierOverlayVC");
    if (existing) {
        gOverlayVCClass = existing;
        return existing;
    }
    Class cls = objc_allocateClassPair([UIViewController class], "DimTarsierOverlayVC", 0);
    if (!cls) return [UIViewController class];
    class_addMethod(cls, @selector(shouldAutorotate), (IMP)dt_vc_shouldAutorotate, "B@:");
    class_addMethod(cls, @selector(supportedInterfaceOrientations), (IMP)dt_vc_supportedOrientations, "Q@:");
    class_addMethod(cls, sel_registerName("_canShowWhileLocked"), (IMP)dt_win_shouldCreateSecure, "B@:");
    objc_registerClassPair(cls);
    gOverlayVCClass = cls;
    return cls;
}

static Class dt_bdv_layerClass(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    Class bd = objc_getClass("CABackdropLayer");
    return bd ? bd : [CALayer class];
}

static Class dt_getBackdropViewClass(void) {
    if (gBackdropViewClass) return gBackdropViewClass;
    Class existing = objc_getClass("DimTarsierBackdropView");
    if (existing) {
        gBackdropViewClass = existing;
        return existing;
    }
    Class cls = objc_allocateClassPair([UIView class], "DimTarsierBackdropView", 0);
    if (!cls) return Nil;
    Class meta = object_getClass((id)cls);
    if (meta) {
        class_addMethod(meta, @selector(layerClass), (IMP)dt_bdv_layerClass, "#@:");
    }
    objc_registerClassPair(cls);
    gBackdropViewClass = cls;
    return cls;
}

#pragma mark - System State Readers (Compatible with AdvancedBrightnessSlider)

static float dt_currentBrightness(void) {
    UIDevice *dev = [UIDevice currentDevice];
    SEL selBacklight = sel_registerName("_backlightLevel");
    if ([dev respondsToSelector:selBacklight]) {
        float lvl = ((float (*)(id, SEL))objc_msgSend)(dev, selBacklight);
        if (isfinite(lvl) && lvl >= 0.0f && lvl <= 1.0f) {
            return lvl;
        }
    }
    float sb = (float)[UIScreen mainScreen].brightness;
    return (isfinite(sb) && sb >= 0.0f && sb <= 1.0f) ? sb : 0.5f;
}

static BOOL dt_isReduceWhitePointEnabled(void) {
    Class axClass = objc_getClass("AXSettings");
    if (!axClass) return NO;
    SEL sharedSel = sel_registerName("sharedInstance");
    SEL rwpSel = sel_registerName("reduceWhitePointEnabled");
    if (![axClass respondsToSelector:sharedSel]) return NO;
    id shared = ((id (*)(id, SEL))objc_msgSend)(axClass, sharedSel);
    if (!shared || ![shared respondsToSelector:rwpSel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(shared, rwpSel);
}

static BOOL dt_isWithinNightSchedule(void) {
    if (!gScheduleEnabled) return NO;
    NSCalendar *cal = [NSCalendar autoupdatingCurrentCalendar];
    NSDateComponents *comps = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:[NSDate date]];
    NSInteger nowMin = comps.hour * 60 + comps.minute;
    NSInteger start = gScheduleStartMinutes;
    NSInteger end = gScheduleEndMinutes;
    if (start == end) return NO;
    if (start < end) {
        return (nowMin >= start && nowMin < end);
    } else {
        return (nowMin >= start || nowMin < end);
    }
}

static NSTimeInterval dt_secondsUntilNextScheduleBoundary(void) {
    if (!gScheduleEnabled) return 0.0;
    NSInteger start = gScheduleStartMinutes;
    NSInteger end = gScheduleEndMinutes;
    if (start == end) return 0.0;

    NSDate *now = [NSDate date];
    NSCalendar *cal = [NSCalendar autoupdatingCurrentCalendar];
    NSInteger boundaries[2] = { start, end };
    NSTimeInterval best = 0.0;

    // Use NSCalendar matching so 23h/25h DST transition nights stay exact
    for (NSInteger i = 0; i < 2; i++) {
        NSDateComponents *target = [[NSDateComponents alloc] init];
        target.hour = boundaries[i] / 60;
        target.minute = boundaries[i] % 60;
        target.second = 0;
        NSDate *next = [cal nextDateAfterDate:now
                           matchingComponents:target
                                      options:NSCalendarMatchNextTime];
        if (next) {
            NSTimeInterval delta = [next timeIntervalSinceDate:now];
            if (delta > 0.0 && delta <= 26.0 * 3600.0 && (best <= 0.0 || delta < best)) {
                best = delta;
            }
        }
    }
    if (best > 0.0) {
        // Small margin past the :00 boundary prevents early wake from wall/uptime clock skew
        return (best < 0.5) ? 1.0 : (best + 0.5);
    }

    NSDateComponents *comps = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond) fromDate:now];
    NSInteger nowSec = comps.hour * 3600 + comps.minute * 60 + comps.second;
    NSInteger secBoundaries[2] = { start * 60, end * 60 };
    NSInteger fallback = 24 * 3600 + 1;
    for (NSInteger i = 0; i < 2; i++) {
        NSInteger delta = secBoundaries[i] - nowSec;
        if (delta <= 0) delta += 24 * 3600;
        if (delta < fallback) fallback = delta;
    }
    if (fallback <= 0 || fallback > 24 * 3600) return 0.0;
    return (NSTimeInterval)fallback + 0.5;
}

static BOOL dt_isNightShiftActive(void) {
    if (!gBlueLightClient) {
        Class cls = objc_getClass("CBBlueLightClient");
        if (!cls) {
            dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY);
            cls = objc_getClass("CBBlueLightClient");
        }
        if (!cls) return NO;
        gBlueLightClient = [[cls alloc] init];
        if (!gBlueLightClient) return NO;
    }
    SEL sel = sel_registerName("getBlueLightStatus:");
    if (![gBlueLightClient respondsToSelector:sel]) return NO;
    // Status struct: offset 0 = BOOL active (service active), offset 1 = BOOL enabled (Night Shift currently on)
    uint64_t buf[32];
    memset(buf, 0, sizeof(buf));
    BOOL ok = ((BOOL (*)(id, SEL, void *))objc_msgSend)(gBlueLightClient, sel, buf);
    if (!ok) {
        // CoreBrightness may have restarted; drop the stale client so the next poll recreates it
        gBlueLightClient = nil;
        return NO;
    }
    const uint8_t *bytes = (const uint8_t *)buf;
    return (bytes[0] != 0 && bytes[1] != 0);
}

static BOOL dt_isUILocked(void) {
    Class cls = objc_getClass("SBLockScreenManager");
    SEL sharedSel = sel_registerName("sharedInstance");
    SEL lockedSel = sel_registerName("isUILocked");
    if (cls && [cls respondsToSelector:sharedSel]) {
        id mgr = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
        if (mgr && [mgr respondsToSelector:lockedSel]) {
            return ((BOOL (*)(id, SEL))objc_msgSend)(mgr, lockedSel);
        }
    }
    if (gLockNotifyToken >= 0) {
        uint64_t st = 0;
        if (notify_get_state(gLockNotifyToken, &st) == NOTIFY_STATUS_OK) return (st != 0);
    }
    return NO;
}

static NSInteger dt_currentAppRule(void) {
    if (!gFrontAppID || gAppRules.count == 0) return DTAppRuleDefault;
    if (dt_isUILocked()) return DTAppRuleDefault;
    id val = gAppRules[gFrontAppID];
    if (![val isKindOfClass:[NSNumber class]]) return DTAppRuleDefault;
    NSInteger rule = [(NSNumber *)val integerValue];
    return (rule == DTAppRuleOff || rule == DTAppRuleOn) ? rule : DTAppRuleDefault;
}

static BOOL dt_tuCallIsLive(id call) {
    if (!call) return NO;
    SEL endedSel = sel_registerName("hasEnded");
    if ([call respondsToSelector:endedSel] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(call, endedSel)) {
        return NO;
    }
    SEL statusSel = sel_registerName("status");
    if ([call respondsToSelector:statusSel]) {
        int status = ((int (*)(id, SEL))objc_msgSend)(call, statusSel);
        // TUCallStatus: 1 active, 2 held, 3 dialing/sending, 4 ringing, 5 disconnecting, 6 disconnected
        return (status >= 1 && status <= 4);
    }
    SEL activeSel = sel_registerName("isActive");
    if ([call respondsToSelector:activeSel]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(call, activeSel);
    }
    return YES;
}

static BOOL dt_isInCall(void) {
    // Cellular, FaceTime audio/video and Wi-Fi calling via TUCallCenter
    Class tuCls = objc_getClass("TUCallCenter");
    if (tuCls) {
        SEL sharedSel = sel_registerName("sharedInstance");
        if ([tuCls respondsToSelector:sharedSel]) {
            id cc = ((id (*)(id, SEL))objc_msgSend)(tuCls, sharedSel);
            if (cc) {
                // Prefer per-call status so a just-ended call lingering in the list
                // does not keep DimTarsier hidden after hangup. Check audio+video calls
                // first so FaceTime Video is covered alongside cellular/audio calls.
                SEL avCallsSel = sel_registerName("currentAudioAndVideoCalls");
                SEL callsSel = sel_registerName("calls");
                NSArray *tuCalls = nil;
                if ([cc respondsToSelector:avCallsSel]) {
                    id raw = ((id (*)(id, SEL))objc_msgSend)(cc, avCallsSel);
                    if ([raw isKindOfClass:[NSArray class]]) tuCalls = (NSArray *)raw;
                }
                if (!tuCalls && [cc respondsToSelector:callsSel]) {
                    id raw = ((id (*)(id, SEL))objc_msgSend)(cc, callsSel);
                    if ([raw isKindOfClass:[NSArray class]]) tuCalls = (NSArray *)raw;
                }
                if (tuCalls) {
                    for (id call in tuCalls) {
                        if (dt_tuCallIsLive(call)) return YES;
                    }
                } else {
                    SEL countSel = sel_registerName("currentCallCount");
                    if ([cc respondsToSelector:countSel] &&
                        ((NSUInteger (*)(id, SEL))objc_msgSend)(cc, countSel) > 0) {
                        return YES;
                    }
                    SEL avSel = sel_registerName("currentAudioAndVideoCallCount");
                    if ([cc respondsToSelector:avSel] &&
                        ((NSUInteger (*)(id, SEL))objc_msgSend)(cc, avSel) > 0) {
                        return YES;
                    }
                }
            }
        }
    }
    // CallKit VoIP calls (WhatsApp, Telegram, Discord, Signal, etc.)
    if (gCallObserver) {
        SEL callsSel = sel_registerName("calls");
        SEL endedSel = sel_registerName("hasEnded");
        if ([gCallObserver respondsToSelector:callsSel]) {
            NSArray *calls = ((id (*)(id, SEL))objc_msgSend)(gCallObserver, callsSel);
            for (id call in calls) {
                BOOL ended = [call respondsToSelector:endedSel]
                    ? ((BOOL (*)(id, SEL))objc_msgSend)(call, endedSel)
                    : NO;
                if (!ended) return YES;
            }
        }
    }
    return NO;
}

static void dt_mainWakeBrightnessRecheck(void *ctx);

static BOOL dt_evaluateAutoTriggers(void) {
    // Brightness trigger with hysteresis: on at <= threshold, off only above threshold + 3%
    if (gAutoBrightnessEnabled) {
        double b = (double)dt_currentBrightness();
        // Right at screen wake, _backlightLevel can transiently report 0.0 before ramping up.
        // Keep the previous brightness latch and re-check shortly after so daylight wakes don't flash.
        if (gWakeBrightnessGuard && b <= 0.0005) {
            gWakeRecheckGen++;
            uint64_t gen = gWakeRecheckGen;
            dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                             dispatch_get_main_queue(), (void *)(uintptr_t)gen, dt_mainWakeBrightnessRecheck);
        } else if (gBrightnessTriggerOn) {
            if (b > gBrightnessThreshold + 0.03) gBrightnessTriggerOn = NO;
        } else if (b <= gBrightnessThreshold + 0.005) {
            gBrightnessTriggerOn = YES;
        }
    } else {
        gBrightnessTriggerOn = NO;
    }
    if (gBrightnessTriggerOn) return YES;
    if (gAutoReduceWhitePoint && dt_isReduceWhitePointEnabled()) return YES;
    if (gScheduleEnabled && dt_isWithinNightSchedule()) return YES;
    if (gAutoNightShift && dt_isNightShiftActive()) return YES;
    return NO;
}

#pragma mark - Native 1:1 Physical Pixel Mesh Pattern Generator

static UIImage *dt_createMeshTileImage(NSInteger pattern) {
    if (pattern == DTMeshPatternNone) return nil;

    // 24x24 physical pixels is an exact multiple of 2, 3, 4, 6 and 8
    const size_t size = 24;
    uint8_t pixels[size * size * 4];
    memset(pixels, 0, sizeof(pixels));

    for (size_t y = 0; y < size; y++) {
        for (size_t x = 0; x < size; x++) {
            BOOL blackOff = dt_isMeshPixelOff(pattern, (NSInteger)x, (NSInteger)y);
            if (blackOff) {
                size_t idx = (y * size + x) * 4;
                pixels[idx + 0] = 0;
                pixels[idx + 1] = 0;
                pixels[idx + 2] = 0;
                pixels[idx + 3] = 255;
            }
        }
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    if (!cs) return nil;
    CGContextRef ctx = CGBitmapContextCreate(
        pixels,
        size,
        size,
        8,
        size * 4,
        cs,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big
    );
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;

    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!cgImg) return nil;

    CGFloat nativeScale = [UIScreen mainScreen].nativeScale;
    if (nativeScale < 1.0) nativeScale = 1.0;
    UIImage *tile = [UIImage imageWithCGImage:cgImg scale:nativeScale orientation:UIImageOrientationUp];
    CGImageRelease(cgImg);
    return tile;
}

typedef struct {
    float m11, m12, m13, m14, m15;
    float m21, m22, m23, m24, m25;
    float m31, m32, m33, m34, m35;
    float m41, m42, m43, m44, m45;
} DTCAColorMatrix;

static id dt_createColorMatrixFilter(NSInteger mode, double strength) {
    Class filterCls = objc_getClass("CAFilter");
    SEL selFilter = sel_registerName("filterWithType:");
    SEL selMatrix = sel_registerName("valueWithCAColorMatrix:");
    if (!filterCls || ![filterCls respondsToSelector:selFilter] || ![NSValue respondsToSelector:selMatrix]) {
        return nil;
    }

    float tR = 1.0f, tG = 1.0f, tB = 1.0f;
    switch (mode) {
        case DTTintModeWarm:  tR = 1.00f; tG = 0.64f; tB = 0.22f; break; // ~2600K warm candlelight
        case DTTintModeAmber: tR = 1.00f; tG = 0.36f; tB = 0.02f; break; // ~1700K deep amber (zero-blue)
        case DTTintModeRed:   tR = 0.90f; tG = 0.02f; tB = 0.00f; break; // Dark-adapted red night vision
        default: return nil;
    }

    double clamped = strength;
    if (clamped < 0.0) clamped = 0.0;
    if (clamped > 1.0) clamped = 1.0;
    // Gentle perceptual curve so 20%-50% is clearly visible while 100% reaches full filter depth
    float s = (float)pow(clamped, 0.78);

    // Pure channel scaling with zero offset: #000000 stays strictly (0, 0, 0) on OLED
    float mR = 1.0f - s * (1.0f - tR);
    float mG = 1.0f - s * (1.0f - tG);
    float mB = 1.0f - s * (1.0f - tB);

    DTCAColorMatrix mat = {
        mR,   0.0f, 0.0f, 0.0f, 0.0f,
        0.0f, mG,   0.0f, 0.0f, 0.0f,
        0.0f, 0.0f, mB,   0.0f, 0.0f,
        0.0f, 0.0f, 0.0f, 1.0f, 0.0f
    };

    id filter = ((id (*)(id, SEL, id))objc_msgSend)(filterCls, selFilter, dt_str("colorMatrix"));
    if (!filter) return nil;
    NSValue *val = ((id (*)(id, SEL, DTCAColorMatrix))objc_msgSend)([NSValue class], selMatrix, mat);
    if (!val) return nil;
    [filter setValue:val forKey:dt_str("inputColorMatrix")];
    return filter;
}

#pragma mark - Overlay Window Lifecycle

static UIWindowScene *dt_findMainWindowScene(void) {
    UIApplication *app = [UIApplication sharedApplication];
    if (!app) return nil;
    if ([app respondsToSelector:@selector(connectedScenes)]) {
        UIScreen *mainScreen = [UIScreen mainScreen];
        UIWindowScene *fallback = nil;
        for (UIScene *scene in app.connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                UIWindowScene *ws = (UIWindowScene *)scene;
                if (ws.screen == mainScreen) {
                    return ws;
                }
                if (!fallback) fallback = ws;
            }
        }
        return fallback;
    }
    return nil;
}

// The tint backdrop samples the shared window-server group. Left in the
// hierarchy while hidden, that layer keeps a stale capture registered and
// Control Center's own blur draws a smeared band (often the green privacy
// indicator) even after DimTarsier is off. It is created only while a tint
// is showing and removed as soon as the tint or the overlay goes away.
static void dt_configureTintBackdropLayer(CALayer *bd) {
    if (!bd) return;
    SEL selScale = sel_registerName("setScale:");
    if ([bd respondsToSelector:selScale]) {
        ((void (*)(id, SEL, double))objc_msgSend)(bd, selScale, 1.0);
    }
    SEL selGlobal = sel_registerName("setUsesGlobalGroupNamespace:");
    if ([bd respondsToSelector:selGlobal]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, selGlobal, YES);
    }
    // Never write the color matrix back into the shared capture other materials read.
    SEL selInPlace = sel_registerName("setAllowsInPlaceFiltering:");
    if ([bd respondsToSelector:selInPlace]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, selInPlace, NO);
    }
    // An oversized or hidden backdrop must not disable Control Center's blur.
    SEL selOccluded = sel_registerName("setDisablesOccludedBackdropBlurs:");
    if ([bd respondsToSelector:selOccluded]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, selOccluded, NO);
    }
    SEL selWindowServer = sel_registerName("setWindowServerAware:");
    if ([bd respondsToSelector:selWindowServer]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, selWindowServer, YES);
    }
}

static void dt_detachTintBackdrop(void) {
    if (!gTintBackdropView) return;
    UIView *bdv = gTintBackdropView;
    gTintBackdropView = nil;
    gAppliedTintMode = -1;
    gAppliedTintStrength = -1.0;
    CALayer *bd = bdv.layer;
    SEL selEnabled = sel_registerName("setEnabled:");
    SEL selGlobal = sel_registerName("setUsesGlobalGroupNamespace:");
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    bd.filters = nil;
    if ([bd respondsToSelector:selEnabled]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, selEnabled, NO);
    }
    // Leave the shared group before removal so the window server drops our capture
    // in the same commit, instead of keeping a dead member that other blurs sample.
    if ([bd respondsToSelector:selGlobal]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, selGlobal, NO);
    }
    bdv.frame = CGRectZero;
    bdv.hidden = YES;
    [bdv removeFromSuperview];
    [CATransaction commit];
}

static UIView *dt_ensureTintBackdrop(void) {
    if (gTintBackdropView) return gTintBackdropView;
    if (!gOverlayWindow || !gOverlayWindow.rootViewController) return nil;
    Class bdvCls = dt_getBackdropViewClass();
    if (!bdvCls) return nil;
    UIView *host = gOverlayWindow.rootViewController.view;
    if (!host) return nil;

    UIView *bdv = [[bdvCls alloc] initWithFrame:gOverlayWindow.bounds];
    bdv.userInteractionEnabled = NO;
    bdv.backgroundColor = [UIColor clearColor];
    bdv.opaque = NO;
    bdv.hidden = YES;
    bdv.clipsToBounds = YES;
    dt_configureTintBackdropLayer(bdv.layer);
    SEL selEnabled = sel_registerName("setEnabled:");
    if ([bdv.layer respondsToSelector:selEnabled]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(bdv.layer, selEnabled, NO);
    }
    // Behind the dim layer and the pixel mesh.
    [host insertSubview:bdv atIndex:0];
    gTintBackdropView = bdv;
    // New layer has no capture-exclusion mask yet. Force the mask pass to reapply.
    gAppliedUpdateMask = UINT32_MAX;
    return bdv;
}

static void dt_layoutOverlayFrames(BOOL force) {
    if (!gOverlayWindow) return;
    UIScreen *screen = [UIScreen mainScreen];
    CGRect screenBounds = screen.bounds;
    if (!force && CGRectEqualToRect(screenBounds, gAppliedScreenBounds)) return;
    gAppliedScreenBounds = screenBounds;

    CGRect fixedBounds = screen.fixedCoordinateSpace.bounds;
    if (fixedBounds.size.width < 1.0 || fixedBounds.size.height < 1.0) {
        fixedBounds = screenBounds;
    }
    CGFloat maxDim = MAX(fixedBounds.size.width, fixedBounds.size.height);
    // Keep coverDim even so gMeshView center - bounds/2 lands on an exact integer origin
    CGFloat evenMax = ceil(maxDim / 2.0) * 2.0;
    // Oversized square covers 100% of the display in portrait, landscape and during rotation transitions
    CGRect coverRect = CGRectMake(-24.0, -24.0, evenMax + 48.0, evenMax + 48.0);

    gOverlayWindow.frame = screenBounds;
    if (gTintBackdropView) {
        // Window bounds, not the oversized mesh cover. A backdrop whose origin
        // sits outside the window publishes a shifted sample into the shared group.
        gTintBackdropView.frame = gOverlayWindow.bounds;
    }
    gDimView.frame = coverRect;
    gMeshView.bounds = CGRectMake(0.0, 0.0, coverRect.size.width, coverRect.size.height);
    gMeshView.center = CGPointMake(CGRectGetMidX(coverRect), CGRectGetMidY(coverRect));
}

static void dt_ensureOverlayWindow(void) {
    if (gOverlayWindow || !gSpringBoardReady) return;

    Class winClass = dt_getOverlayWindowClass();
    UIWindowScene *scene = dt_findMainWindowScene();
    UIWindow *win = nil;
    if (scene && [winClass instancesRespondToSelector:@selector(initWithWindowScene:)]) {
        win = [[winClass alloc] initWithWindowScene:scene];
    } else {
        win = [[winClass alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }
    if (!win) return;

    win.frame = [UIScreen mainScreen].bounds;
    win.windowLevel = 100000.0; // Above apps, Lock Screen, Control Center, Notification Center & Keyboard
    win.backgroundColor = [UIColor clearColor];
    win.opaque = NO;
    win.clipsToBounds = NO;
    win.userInteractionEnabled = NO;
    win.accessibilityElementsHidden = YES;
    win.hidden = YES;

    dt_ensureBoundContextSecure(win);

    Class vcClass = dt_getOverlayVCClass();
    UIViewController *vc = [[vcClass alloc] init];
    vc.view.backgroundColor = [UIColor clearColor];
    vc.view.clipsToBounds = NO;
    vc.view.userInteractionEnabled = NO;
    vc.view.opaque = NO;
    win.rootViewController = vc;

    CGFloat nativeScale = [UIScreen mainScreen].nativeScale;
    if (nativeScale < 1.0) nativeScale = 1.0;

    // The color-tint CABackdropLayer is created lazily by dt_ensureTintBackdrop
    // and only while a tint is showing. Inserting it here would leave it in the
    // shared backdrop group for the rest of the session, which smears Control Center.

    gDimView = [[UIView alloc] initWithFrame:win.bounds];
    gDimView.backgroundColor = [UIColor blackColor];
    gDimView.userInteractionEnabled = NO;
    gDimView.alpha = 0.0;

    gMeshView = [[UIView alloc] initWithFrame:CGRectInset(win.bounds, -4.0, -4.0)];
    gMeshView.backgroundColor = [UIColor clearColor];
    gMeshView.userInteractionEnabled = NO;
    gMeshView.opaque = NO;
    gMeshView.contentScaleFactor = nativeScale;
    gMeshView.layer.contentsScale = nativeScale;
    gMeshView.layer.magnificationFilter = kCAFilterNearest;
    gMeshView.layer.minificationFilter = kCAFilterNearest;
    gMeshView.layer.allowsEdgeAntialiasing = NO;

    [vc.view addSubview:gDimView];
    [vc.view addSubview:gMeshView];

    gOverlayWindow = win;
    gAppliedPattern = -1;
    gAppliedDimAlpha = -1.0;
    gAppliedTintMode = -1;
    gAppliedTintStrength = -1.0;
    gAppliedScreenBounds = CGRectZero;
    gAppliedShiftStep = -1;
    gAppliedShiftPattern = -1;
    gAppliedUpdateMask = UINT32_MAX;
    dt_layoutOverlayFrames(YES);
}

static void dt_applyPixelShiftTransform(void) {
    if (!gMeshView) return;
    if (gAppliedShiftPattern == gMeshPattern &&
        gAppliedShiftEnabled == gPixelShiftEnabled &&
        gAppliedShiftStep == gShiftStep) {
        return;
    }
    gAppliedShiftPattern = gMeshPattern;
    gAppliedShiftEnabled = gPixelShiftEnabled;
    gAppliedShiftStep = gShiftStep;

    if (!gPixelShiftEnabled || gMeshPattern == DTMeshPatternNone) {
        gMeshView.transform = CGAffineTransformIdentity;
        return;
    }

    CGFloat nativeScale = [UIScreen mainScreen].nativeScale;
    if (nativeScale < 1.0) nativeScale = 1.0;

    NSInteger dx = 0;
    NSInteger dy = 0;
    switch (gMeshPattern) {
        case DTMeshPatternScanlinesH:
            // Flip rows every tick
            dx = 0;
            dy = gShiftStep % 2;
            break;
        case DTMeshPatternScanlinesV:
        case DTMeshPatternCheckerboard50:
            // Flip columns / checkerboard phase every tick
            dx = gShiftStep % 2;
            dy = 0;
            break;
        case DTMeshPatternDiagonal33:
        case DTMeshPatternDiagonal67:
            // Advance 3-phase diagonal every tick
            dx = gShiftStep % 3;
            dy = 0;
            break;
        case DTMeshPatternBlockChecker50:
        case DTMeshPatternStagger12:
        case DTMeshPatternBayer37:
        case DTMeshPatternCrosshatch44:
        case DTMeshPatternUltra88: {
            // Full 4x4 (16-step) cycle for uniform pixel wear
            NSInteger idx = gShiftStep % 16;
            dx = idx % 4;
            dy = idx / 4;
            break;
        }
        default: {
            // Full 2x2 (4-step) cycle for Fine25 and Deep75
            static const NSInteger kOffsets2[4][2] = {
                {0, 0}, {1, 0}, {1, 1}, {0, 1}
            };
            NSInteger idx = gShiftStep % 4;
            dx = kOffsets2[idx][0];
            dy = kOffsets2[idx][1];
            break;
        }
    }

    gMeshView.transform = CGAffineTransformMakeTranslation((CGFloat)dx / nativeScale, (CGFloat)dy / nativeScale);
}

static void dt_fadeHideFired(void *ctx) {
    uint64_t gen = (uint64_t)(uintptr_t)ctx;
    @autoreleasepool {
        if (gen != gFadeGen) return;
        if (!gIsActive && gOverlayWindow) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            dt_detachTintBackdrop();
            gOverlayWindow.hidden = YES;
            [CATransaction commit];
        }
    }
}

static void dt_animateOverlayOpacity(float toValue) {
    CALayer *layer = gOverlayWindow.rootViewController.view.layer;
    if (!layer) return;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [layer removeAnimationForKey:dt_str("dtFade")];
        layer.opacity = toValue;
        [CATransaction commit];
        return;
    }
    CALayer *pres = layer.presentationLayer;
    float fromValue = pres ? pres.opacity : layer.opacity;
    CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:dt_str("opacity")];
    anim.fromValue = @(fromValue);
    anim.toValue = @(toValue);
    anim.duration = 0.3;
    anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    layer.opacity = toValue;
    [layer addAnimation:anim forKey:dt_str("dtFade")];
}

static void dt_applyVisualSettings(void) {
    if (!gSpringBoardReady) return;

    if (!gIsActive) {
        // Drop the backdrop before the fade. Waiting until the window hides leaves
        // the stale capture in the shared group for the whole fade, and a hidden
        // window does not reliably unregister it.
        dt_detachTintBackdrop();
        if (gOverlayWindow && !gOverlayWindow.hidden) {
            CALayer *root = gOverlayWindow.rootViewController.view.layer;
            BOOL instantHide = (UIAccessibilityIsReduceMotionEnabled() || gScreenBlanked);
            if (root && root.opacity > 0.0f && !instantHide) {
                gFadeGen++;
                dt_animateOverlayOpacity(0.0f);
                dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.32 * NSEC_PER_SEC)),
                                 dispatch_get_main_queue(),
                                 (void *)(uintptr_t)gFadeGen,
                                 dt_fadeHideFired);
            } else if (instantHide || !root || ![root animationForKey:dt_str("dtFade")]) {
                if (root) {
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    [root removeAnimationForKey:dt_str("dtFade")];
                    root.opacity = 0.0f;
                    [CATransaction commit];
                }
                gFadeGen++;
                dt_fadeHideFired((void *)(uintptr_t)gFadeGen);
            }
        }
        return;
    }

    dt_ensureOverlayWindow();
    if (!gOverlayWindow) return;

    dt_layoutOverlayFrames(NO);

    double dimAlpha = gExtraDimAmount;
    if (!isfinite(dimAlpha) || dimAlpha < 0.0) dimAlpha = 0.0;
    if (dimAlpha > 0.85) dimAlpha = 0.85;
    if (fabs(dimAlpha - gAppliedDimAlpha) > 0.0005) {
        gAppliedDimAlpha = dimAlpha;
        gDimView.hidden = (dimAlpha <= 0.0005);
        gDimView.alpha = (CGFloat)dimAlpha;
    }

    {
        double strength = gTintIntensity;
        if (!isfinite(strength) || strength < 0.0) strength = 0.0;
        if (strength > 1.0) strength = 1.0;
        NSInteger effectiveTint = (gTintMode == DTTintModeOff || strength <= 0.001) ? DTTintModeOff : gTintMode;
        double effectiveStrength = (effectiveTint == DTTintModeOff) ? 0.0 : strength;
        BOOL needBackdrop = (effectiveTint != DTTintModeOff);

        if (!needBackdrop) {
            if (gTintBackdropView) dt_detachTintBackdrop();
        } else if (!gTintBackdropView ||
                   effectiveTint != gAppliedTintMode ||
                   fabs(effectiveStrength - gAppliedTintStrength) > 0.0005) {
            UIView *bdv = dt_ensureTintBackdrop();
            id filter = bdv ? dt_createColorMatrixFilter(effectiveTint, effectiveStrength) : nil;
            if (!bdv || !filter) {
                dt_detachTintBackdrop();
            } else {
                CALayer *bd = bdv.layer;
                SEL selEnabled = sel_registerName("setEnabled:");
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                bd.filters = @[filter];
                bdv.hidden = NO;
                bdv.frame = gOverlayWindow.bounds;
                if ([bd respondsToSelector:selEnabled]) {
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(bd, selEnabled, YES);
                }
                [CATransaction commit];
                gAppliedTintMode = effectiveTint;
                gAppliedTintStrength = effectiveStrength;
            }
        }
    }

    if (gAppliedPattern != gMeshPattern) {
        UIImage *tile = (gMeshPattern == DTMeshPatternNone) ? nil : dt_createMeshTileImage(gMeshPattern);
        BOOL animatePattern = (gAppliedPattern >= 0 && tile != nil && !gOverlayWindow.hidden && !UIAccessibilityIsReduceMotionEnabled());
        gAppliedPattern = gMeshPattern;
        gShiftStep = 0;
        if (animatePattern) {
            CATransition *fade = [CATransition animation];
            fade.type = kCATransitionFade;
            fade.duration = 0.3;
            [gMeshView.layer addAnimation:fade forKey:dt_str("dtMeshFade")];
        }
        gMeshView.hidden = (tile == nil);
        gMeshView.backgroundColor = tile ? [UIColor colorWithPatternImage:tile] : [UIColor clearColor];
    }

    dt_applyPixelShiftTransform();

    // Native CoreAnimation capture exclusion mask: 0x2 excludes from screenshots/recordings
    // while keeping CABackdropLayer active on the display (0x10 breaks backdrop capture)
    uint32_t mask = gCleanScreenshots ? 0x2u : 0x0u;
    if (mask != gAppliedUpdateMask) {
        gAppliedUpdateMask = mask;
        dt_ensureBoundContextSecure(gOverlayWindow);
        SEL selMask = sel_registerName("setDisableUpdateMask:");
        CALayer *maskLayers[5] = {
            gOverlayWindow.layer,
            gOverlayWindow.rootViewController.view.layer,
            gTintBackdropView ? gTintBackdropView.layer : nil,
            gDimView.layer,
            gMeshView.layer,
        };
        for (size_t i = 0; i < 5; i++) {
            CALayer *layer = maskLayers[i];
            if (layer && [layer respondsToSelector:selMask]) {
                ((void (*)(id, SEL, uint32_t))objc_msgSend)(layer, selMask, mask);
            }
        }
    }

    // Cancel any pending fade-out hide, then show immediately on wake/Reduce Motion or fade in smoothly
    gFadeGen++;
    CALayer *root = gOverlayWindow.rootViewController.view.layer;
    BOOL instantShow = (gSkipNextFadeIn || UIAccessibilityIsReduceMotionEnabled());
    if (gOverlayWindow.hidden) {
        if (instantShow) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if (root) {
                [root removeAnimationForKey:dt_str("dtFade")];
                root.opacity = 1.0f;
            }
            gOverlayWindow.hidden = NO;
            [CATransaction commit];
        } else {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            if (root) {
                [root removeAnimationForKey:dt_str("dtFade")];
                root.opacity = 0.0f;
            }
            gOverlayWindow.hidden = NO;
            [CATransaction commit];
            if (root) dt_animateOverlayOpacity(1.0f);
        }
        dt_ensureBoundContextSecure(gOverlayWindow);
    } else if (root && root.opacity < 1.0f) {
        if (instantShow) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            [root removeAnimationForKey:dt_str("dtFade")];
            root.opacity = 1.0f;
            [CATransaction commit];
        } else {
            dt_animateOverlayOpacity(1.0f);
        }
    }
}

#pragma mark - Timers & State Synchronization (Pure C dispatch sources)

static void dt_publishActiveState(BOOL active) {
    if (gStateNotifyToken >= 0) {
        notify_set_state(gStateNotifyToken, active ? 1 : 0);
    }
    notify_post(kDTNotifyStateChanged);
}

static void dt_publishMeshState(void) {
    notify_post(kDTNotifyMeshChanged);
    notify_post(kDTNotifyPrefsChanged);
}

static void dt_pixelShiftTimerFired(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gIsActive || !gPixelShiftEnabled || gMeshPattern == DTMeshPatternNone) return;
        gShiftStep++;
        dt_applyPixelShiftTransform();
    }
}

static void dt_triggerTimerFired(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        dt_updateStateAndOverlay();
    }
}

static void dt_scheduleTimerFired(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (gScheduleTimer) {
            dispatch_source_cancel(gScheduleTimer);
            gScheduleTimer = nil;
            gScheduleTimerStart = -1;
            gScheduleTimerEnd = -1;
        }
        dt_updateStateAndOverlay();
    }
}

static void dt_mainShakeDisable(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gIsActive || !gShakeToDisable || gScreenBlanked) return;
        AudioServicesPlaySystemSound(1519);
        dt_handleSetActiveRequest(NO);
    }
}

static void dt_shakeTimerFired(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        CMMotionManager *mm = gMotionManager;
        if (!mm) return;
        double spikeX = 0.0;
        double spikeY = 0.0;
        double spikeZ = 0.0;
        double threshold = 2.35;
        double reversalDot = -2.0;
        if (mm.isDeviceMotionActive) {
            CMDeviceMotion *motion = mm.deviceMotion;
            if (!motion) return;
            CMAcceleration ua = motion.userAcceleration;
            spikeX = ua.x;
            spikeY = ua.y;
            spikeZ = ua.z;
            // Gravity is removed, so vertical and horizontal shakes are symmetric
            threshold = 1.35;
            reversalDot = -1.0;
        } else if (mm.isAccelerometerActive) {
            CMAccelerometerData *data = mm.accelerometerData;
            if (!data) return;
            CMAcceleration a = data.acceleration;
            spikeX = a.x;
            spikeY = a.y;
            spikeZ = a.z;
        } else {
            return;
        }
        double dot = spikeX * gShakeLastSignX + spikeY * gShakeLastSignY + spikeZ * gShakeLastSignZ;
        double mag2 = spikeX * spikeX + spikeY * spikeY + spikeZ * spikeZ;
        if (mag2 > (threshold * threshold)) {
            CFTimeInterval now = CACurrentMediaTime();
            if (now - gLastShakeSpikeTime > 0.12) {
                BOOL accepted = NO;
                BOOL reversal = (gShakeSpikeCount > 0 && dot < reversalDot);
                if (now - gLastShakeSpikeTime <= 0.75 && reversal) {
                    gShakeSpikeCount++;
                    accepted = YES;
                } else if (gShakeSpikeCount == 0 || now - gLastShakeSpikeTime > 0.75) {
                    gShakeSpikeCount = 1;
                    accepted = YES;
                }
                if (accepted) {
                    gShakeLastSignX = spikeX;
                    gShakeLastSignY = spikeY;
                    gShakeLastSignZ = spikeZ;
                    gLastShakeSpikeTime = now;
                }
                if (gShakeSpikeCount >= 2) {
                    gShakeSpikeCount = 0;
                    gLastShakeSpikeTime = 0.0;
                    gShakeLastSignX = 0.0;
                    gShakeLastSignY = 0.0;
                    gShakeLastSignZ = 0.0;
                    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainShakeDisable);
                }
            }
        }
    }
}

static void dt_shakeStartOnQueue(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gMotionManager) {
            gMotionManager = [[CMMotionManager alloc] init];
        }
        if (gMotionManager.isDeviceMotionAvailable) {
            if (!gMotionManager.isDeviceMotionActive) {
                gMotionManager.deviceMotionUpdateInterval = 1.0 / 25.0;
                [gMotionManager startDeviceMotionUpdates];
            }
        } else if (gMotionManager.isAccelerometerAvailable && !gMotionManager.isAccelerometerActive) {
            gMotionManager.accelerometerUpdateInterval = 1.0 / 25.0;
            [gMotionManager startAccelerometerUpdates];
        }
        gShakeSpikeCount = 0;
        gLastShakeSpikeTime = 0.0;
        gShakeLastSignX = 0.0;
        gShakeLastSignY = 0.0;
        gShakeLastSignZ = 0.0;
    }
}

static void dt_shakeStopOnQueue(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (gMotionManager) {
            if (gMotionManager.isDeviceMotionActive) {
                [gMotionManager stopDeviceMotionUpdates];
            }
            if (gMotionManager.isAccelerometerActive) {
                [gMotionManager stopAccelerometerUpdates];
            }
        }
        gShakeSpikeCount = 0;
        gLastShakeSpikeTime = 0.0;
        gShakeLastSignX = 0.0;
        gShakeLastSignY = 0.0;
        gShakeLastSignZ = 0.0;
    }
}

static void dt_updateTimers(void) {
    BOOL needPixelShift = (gIsActive && !gScreenBlanked && gPixelShiftEnabled && gMeshPattern != DTMeshPatternNone);
    if (needPixelShift) {
        NSInteger sec = gPixelShiftInterval;
        if (sec < 10) sec = 15;
        if (sec > 300) sec = 300;
        if (!gPixelShiftTimer || gPixelShiftTimerInterval != sec) {
            if (gPixelShiftTimer) {
                dispatch_source_cancel(gPixelShiftTimer);
                gPixelShiftTimer = nil;
            }
            dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            if (t) {
                uint64_t nsec = (uint64_t)sec * NSEC_PER_SEC;
                uint64_t leeway = (sec >= 60 ? 5ULL : 2ULL) * NSEC_PER_SEC;
                dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)nsec), nsec, leeway);
                dispatch_source_set_event_handler_f(t, dt_pixelShiftTimerFired);
                dispatch_resume(t);
                gPixelShiftTimer = t;
                gPixelShiftTimerInterval = sec;
            }
        }
    } else if (gPixelShiftTimer) {
        dispatch_source_cancel(gPixelShiftTimer);
        gPixelShiftTimer = nil;
        gPixelShiftTimerInterval = 0;
    }

    // Exact one-shot for the next schedule start/end boundary while awake. Re-armed by
    // dt_updateStateAndOverlay after it fires, so the schedule flips on time instead of lagging.
    BOOL needScheduleTimer = (!gScreenBlanked && gScheduleEnabled && gScheduleStartMinutes != gScheduleEndMinutes);
    if (needScheduleTimer) {
        if (!gScheduleTimer || gScheduleTimerStart != gScheduleStartMinutes || gScheduleTimerEnd != gScheduleEndMinutes) {
            if (gScheduleTimer) {
                dispatch_source_cancel(gScheduleTimer);
                gScheduleTimer = nil;
                gScheduleTimerStart = -1;
                gScheduleTimerEnd = -1;
            }
            NSTimeInterval delay = dt_secondsUntilNextScheduleBoundary();
            if (delay > 0.0) {
                dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
                if (t) {
                    uint64_t nsec = (uint64_t)(delay * (NSTimeInterval)NSEC_PER_SEC);
                    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)nsec), DISPATCH_TIME_FOREVER, 2ULL * NSEC_PER_SEC);
                    dispatch_source_set_event_handler_f(t, dt_scheduleTimerFired);
                    dispatch_resume(t);
                    gScheduleTimer = t;
                    gScheduleTimerStart = gScheduleStartMinutes;
                    gScheduleTimerEnd = gScheduleEndMinutes;
                }
            }
        }
    } else if (gScheduleTimer) {
        dispatch_source_cancel(gScheduleTimer);
        gScheduleTimer = nil;
        gScheduleTimerStart = -1;
        gScheduleTimerEnd = -1;
    }

    // Fallback trigger poll while awake: 3s when Auto Brightness is enabled (ambient auto-brightness
    // may change _backlightLevel without UIScreenBrightnessDidChangeNotification), 60s otherwise
    // for Night Shift and external Reduce White Point changes.
    BOOL needTriggerTimer = (!gScreenBlanked && (gAutoNightShift || gAutoBrightnessEnabled || gAutoReduceWhitePoint));
    if (needTriggerTimer) {
        NSInteger sec = gAutoBrightnessEnabled ? 3 : 60;
        if (!gTriggerTimer || gTriggerTimerInterval != sec) {
            if (gTriggerTimer) {
                dispatch_source_cancel(gTriggerTimer);
                gTriggerTimer = nil;
            }
            dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            if (t) {
                uint64_t nsec = (uint64_t)sec * NSEC_PER_SEC;
                uint64_t leeway = (sec >= 60 ? 10ULL : 1ULL) * NSEC_PER_SEC;
                dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)nsec), nsec, leeway);
                dispatch_source_set_event_handler_f(t, dt_triggerTimerFired);
                dispatch_resume(t);
                gTriggerTimer = t;
                gTriggerTimerInterval = sec;
            }
        }
    } else if (gTriggerTimer) {
        dispatch_source_cancel(gTriggerTimer);
        gTriggerTimer = nil;
        gTriggerTimerInterval = 0;
    }

    // CoreMotion shake-to-disable: ONLY active while DimTarsier is ON and screen is awake.
    // Start, stop and 25 Hz polling all run on gShakeQueue so CMMotionManager stays single-threaded.
    BOOL needShake = (gIsActive && !gScreenBlanked && gShakeToDisable);
    if (needShake) {
        if (!gShakeQueue) {
            dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
            gShakeQueue = dispatch_queue_create("com.tb.dimtarsier.shake", attr);
        }
        if (gShakeQueue) {
            if (!gShakeTimer) {
                gShakeRunning = YES;
                dispatch_async_f(gShakeQueue, NULL, dt_shakeStartOnQueue);
                dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gShakeQueue);
                if (t) {
                    uint64_t nsec = 40ULL * NSEC_PER_MSEC; // 25 Hz matching sensor rate, 10 ms coalescing leeway
                    dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, (int64_t)nsec), nsec, 10ULL * NSEC_PER_MSEC);
                    dispatch_source_set_event_handler_f(t, dt_shakeTimerFired);
                    dispatch_resume(t);
                    gShakeTimer = t;
                }
            }
        }
    } else {
        if (gShakeTimer) {
            dispatch_source_cancel(gShakeTimer);
            gShakeTimer = nil;
        }
        if (gShakeRunning && gShakeQueue) {
            gShakeRunning = NO;
            dispatch_async_f(gShakeQueue, NULL, dt_shakeStopOnQueue);
        }
    }
}

static void dt_updateStateAndOverlay(void) {
    // While the display is blanked, keep the last auto-trigger state so off-screen
    // brightness/CoreBrightness transitions do not drop the overlay before wake
    BOOL autoNow = gScreenBlanked ? gLastAutoTriggered : dt_evaluateAutoTriggers();

    if (!autoNow && gLastAutoTriggered) {
        gAutoSuppressedByUser = NO;
    }
    gLastAutoTriggered = autoNow;

    BOOL inCall = gDisableDuringCalls ? dt_isInCall() : NO;
    if (!inCall) gCallOverridden = NO;

    BOOL baseActive = gManualEnabled || (autoNow && !gAutoSuppressedByUser);
    NSInteger rule = gAppRuleOverridden ? DTAppRuleDefault : dt_currentAppRule();
    BOOL newActive = (rule == DTAppRuleOff) ? NO : ((rule == DTAppRuleOn) ? YES : baseActive);
    if (gDisableDuringCalls && inCall && !gCallOverridden) {
        newActive = NO;
    }
    BOOL changed = (newActive != gIsActive);
    gIsActive = newActive;

    dt_applyVisualSettings();
    dt_updateTimers();

    if (changed) {
        dt_publishActiveState(gIsActive);
    }
}

static void dt_reloadPreferences(void) {
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (!domain) return;
    CFPreferencesAppSynchronize(domain);

    BOOL prevManual = gManualEnabled;
    NSInteger prevMeshPattern = gMeshPattern;
    NSInteger prevAppRule = dt_currentAppRule();
    BOOL prevTriggerBrightness = gAutoBrightnessEnabled;
    BOOL prevTriggerRWP = gAutoReduceWhitePoint;
    BOOL prevTriggerSchedule = gScheduleEnabled;
    BOOL prevTriggerNightShift = gAutoNightShift;
    BOOL prevDisableDuringCalls = gDisableDuringCalls;
    gManualEnabled          = dt_readBool(domain, kDTKeyEnabled, NO);
    gMeshPattern            = dt_readInt(domain, kDTKeyMeshPattern, DTMeshPatternCheckerboard50);
    gPixelShiftEnabled      = dt_readBool(domain, kDTKeyPixelShiftEnabled, YES);
    gPixelShiftInterval     = dt_readInt(domain, kDTKeyPixelShiftInterval, 60);
    gExtraDimAmount         = dt_readDouble(domain, kDTKeyExtraDimAmount, 0.0);
    gTintMode               = dt_readInt(domain, kDTKeyTintMode, DTTintModeOff);
    gTintIntensity          = dt_readDouble(domain, kDTKeyTintIntensity, 0.50);
    gAutoBrightnessEnabled  = dt_readBool(domain, kDTKeyAutoBrightness, NO);
    gBrightnessThreshold    = dt_readDouble(domain, kDTKeyBrightnessThreshold, 0.15);
    gAutoReduceWhitePoint   = dt_readBool(domain, kDTKeyAutoReduceWhitePoint, NO);
    gScheduleEnabled        = dt_readBool(domain, kDTKeyScheduleEnabled, NO);
    gScheduleStartMinutes   = dt_readInt(domain, kDTKeyScheduleStartMinutes, 22 * 60);
    gScheduleEndMinutes     = dt_readInt(domain, kDTKeyScheduleEndMinutes, 7 * 60);
    gCleanScreenshots       = dt_readBool(domain, kDTKeyCleanScreenshots, YES);
    gShakeToDisable         = dt_readBool(domain, kDTKeyShakeToDisable, YES);
    gDisableDuringCalls     = dt_readBool(domain, kDTKeyDisableDuringCalls, YES);
    gAutoNightShift         = dt_readBool(domain, kDTKeyAutoNightShift, NO);
    gCCMeshCycleMask        = dt_sanitizeCCMeshCycleMask(dt_readInt(domain, kDTKeyCCMeshCycleMask, dt_defaultCCMeshCycleMask()));

    if (!dt_isValidMeshPattern(gMeshPattern)) gMeshPattern = DTMeshPatternCheckerboard50;
    if (gPixelShiftInterval < 10) gPixelShiftInterval = 15;
    if (gPixelShiftInterval > 300) gPixelShiftInterval = 300;
    if (gTintMode < DTTintModeOff || gTintMode > DTTintModeRed) gTintMode = DTTintModeOff;
    if (!isfinite(gExtraDimAmount) || gExtraDimAmount < 0.0) gExtraDimAmount = 0.0;
    if (gExtraDimAmount > 0.85) gExtraDimAmount = 0.85;
    if (!isfinite(gTintIntensity) || gTintIntensity < 0.0) gTintIntensity = 0.50;
    if (gTintIntensity > 1.0) gTintIntensity = 1.0;
    if (!isfinite(gBrightnessThreshold) || gBrightnessThreshold < 0.0) gBrightnessThreshold = 0.15;
    if (gBrightnessThreshold > 0.50) gBrightnessThreshold = 0.50;
    if (gScheduleStartMinutes < 0 || gScheduleStartMinutes >= 24 * 60) gScheduleStartMinutes = 22 * 60;
    if (gScheduleEndMinutes < 0 || gScheduleEndMinutes >= 24 * 60) gScheduleEndMinutes = 7 * 60;

    CFStringRef rulesKey = CFStringCreateWithCString(kCFAllocatorDefault, kDTKeyAppRules, kCFStringEncodingUTF8);
    if (rulesKey) {
        CFPropertyListRef rules = CFPreferencesCopyAppValue(rulesKey, domain);
        CFRelease(rulesKey);
        if (rules && CFGetTypeID(rules) == CFDictionaryGetTypeID()) {
            gAppRules = (__bridge_transfer NSDictionary *)rules;
        } else {
            if (rules) CFRelease(rules);
            gAppRules = nil;
        }
    }

    CFRelease(domain);

    if (dt_currentAppRule() != prevAppRule) {
        gAppRuleOverridden = NO;
    }

    // Switching a trigger on is an explicit request for it to take effect now,
    // so it clears any earlier "turned off while a trigger was active" suppression
    if ((gAutoBrightnessEnabled && !prevTriggerBrightness) ||
        (gAutoReduceWhitePoint && !prevTriggerRWP) ||
        (gScheduleEnabled && !prevTriggerSchedule) ||
        (gAutoNightShift && !prevTriggerNightShift)) {
        gAutoSuppressedByUser = NO;
    }
    if (gDisableDuringCalls && !prevDisableDuringCalls) {
        gCallOverridden = NO;
    }

    if (gManualEnabled != prevManual) {
        BOOL autoNow = gScreenBlanked ? gLastAutoTriggered : dt_evaluateAutoTriggers();
        if (gManualEnabled) {
            gAutoSuppressedByUser = NO;
        } else if (autoNow) {
            gAutoSuppressedByUser = YES;
        }
    }

    dt_updateStateAndOverlay();
    if (gSpringBoardReady && gMeshPattern != prevMeshPattern) {
        notify_post(kDTNotifyMeshChanged);
    }
}

static void dt_handleSetActiveRequest(BOOL targetActive) {
    BOOL autoNow = gScreenBlanked ? gLastAutoTriggered : dt_evaluateAutoTriggers();
    gManualEnabled = targetActive;
    if (targetActive) {
        gAutoSuppressedByUser = NO;
    } else if (autoNow) {
        gAutoSuppressedByUser = YES;
    }

    // A manual request that contradicts the frontmost app's rule wins until the app changes
    NSInteger rule = dt_currentAppRule();
    if ((rule == DTAppRuleOff && targetActive) || (rule == DTAppRuleOn && !targetActive)) {
        gAppRuleOverridden = YES;
    } else if (rule != DTAppRuleDefault) {
        gAppRuleOverridden = NO;
    }
    if (gDisableDuringCalls && dt_isInCall()) {
        gCallOverridden = targetActive;
    }

    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (domain) {
        dt_writeBool(domain, kDTKeyEnabled, targetActive);
        CFPreferencesAppSynchronize(domain);
        CFRelease(domain);
    }

    BOOL wasActive = gIsActive;
    dt_updateStateAndOverlay();
    if (gIsActive == wasActive) {
        dt_publishActiveState(gIsActive);
    }
}

static void dt_handleToggleRequest(void) {
    dt_handleSetActiveRequest(!gIsActive);
}

static void dt_handleCycleMeshRequest(void) {
    NSInteger next = dt_nextCCMeshPattern(gMeshPattern, gCCMeshCycleMask);
    if (next == gMeshPattern) return;
    gMeshPattern = next;
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (domain) {
        dt_writeInt(domain, kDTKeyMeshPattern, next);
        CFPreferencesAppSynchronize(domain);
        CFRelease(domain);
    }
    dt_publishMeshState();
    dt_updateStateAndOverlay();
}

#pragma mark - Pure C Dispatch & Notification Callbacks

static void dt_mainReloadPrefs(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gSpringBoardReady) return;
        dt_reloadPreferences();
    }
}

static void dt_mainHandleToggle(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gSpringBoardReady) return;
        dt_handleToggleRequest();
    }
}

static void dt_mainHandleEnable(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gSpringBoardReady) return;
        dt_handleSetActiveRequest(YES);
    }
}

static void dt_mainHandleDisable(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gSpringBoardReady) return;
        dt_handleSetActiveRequest(NO);
    }
}

static void dt_mainHandleCycleMesh(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gSpringBoardReady) return;
        dt_handleCycleMeshRequest();
    }
}

static void dt_mainUpdateState(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gSpringBoardReady) return;
        dt_updateStateAndOverlay();
    }
}

static void dt_mainLayoutFrames(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (gOverlayWindow && !gOverlayWindow.hidden) {
            dt_layoutOverlayFrames(NO);
        }
    }
}

static void dt_mainSignificantTimeChanged(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gSpringBoardReady) return;
        if (gScheduleTimer) {
            dispatch_source_cancel(gScheduleTimer);
            gScheduleTimer = nil;
            gScheduleTimerStart = -1;
            gScheduleTimerEnd = -1;
        }
        dt_updateStateAndOverlay();
    }
}

static void dt_readScreenBlankedState(void) {
    if (gBlankedNotifyToken >= 0) {
        uint64_t st = 0;
        if (notify_get_state(gBlankedNotifyToken, &st) == NOTIFY_STATUS_OK) {
            gScreenBlanked = (st != 0);
        }
    }
}

static void dt_mainWakeBrightnessRecheck(void *ctx) {
    uint64_t gen = (uint64_t)(uintptr_t)ctx;
    @autoreleasepool {
        if (gen != gWakeRecheckGen) return;
        if (!gScreenBlanked && gAutoBrightnessEnabled && gSpringBoardReady) {
            dt_updateStateAndOverlay();
        }
    }
}

static void dt_mainScreenBlankedChanged(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        BOOL prevBlanked = gScreenBlanked;
        dt_readScreenBlankedState();
        if (!gSpringBoardReady || gScreenBlanked == prevBlanked) return;
        if (gScreenBlanked) {
            gWakeRecheckGen++;
            dt_updateTimers();
        } else {
            // Timers do not fire while asleep: re-check schedule, brightness and Night Shift on wake,
            // applying the overlay immediately with no fade-in so the screen never flashes bright
            gSkipNextFadeIn = YES;
            gWakeBrightnessGuard = YES;
            dt_updateStateAndOverlay();
            gWakeBrightnessGuard = NO;
            gSkipNextFadeIn = NO;
        }
    }
}

static void dt_callStateChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainUpdateState);
}

static void dt_callObserverCallChanged(id self, SEL _cmd, id observer, id call) {
    (void)self; (void)_cmd; (void)observer; (void)call;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainUpdateState);
}

static void dt_setupCallMonitoring(void) {
    dlopen("/System/Library/PrivateFrameworks/TelephonyUtilities.framework/TelephonyUtilities", RTLD_LAZY);
    dlopen("/System/Library/Frameworks/CallKit.framework/CallKit", RTLD_LAZY);

    // Initialize TUCallCenter so it delivers status change notifications
    Class tuCls = objc_getClass("TUCallCenter");
    if (tuCls) {
        SEL sharedSel = sel_registerName("sharedInstance");
        if ([tuCls respondsToSelector:sharedSel]) {
            (void)((id (*)(id, SEL))objc_msgSend)(tuCls, sharedSel);
        }
    }

    CFNotificationCenterRef local = CFNotificationCenterGetLocalCenter();
    CFStringRef tuCallNote = CFStringCreateWithCString(kCFAllocatorDefault, "TUCallCenterCallStatusChangedNotification", kCFStringEncodingUTF8);
    if (tuCallNote) {
        CFNotificationCenterAddObserver(local, NULL, dt_callStateChangedCallback, tuCallNote, NULL, CFNotificationSuspensionBehaviorCoalesce);
        CFRelease(tuCallNote);
    }
    CFStringRef tuVideoNote = CFStringCreateWithCString(kCFAllocatorDefault, "TUCallCenterVideoCallStatusChangedNotification", kCFStringEncodingUTF8);
    if (tuVideoNote) {
        CFNotificationCenterAddObserver(local, NULL, dt_callStateChangedCallback, tuVideoNote, NULL, CFNotificationSuspensionBehaviorCoalesce);
        CFRelease(tuVideoNote);
    }

    // Also observe CallKit calls (WhatsApp, Telegram, Discord, Signal, etc.)
    Class cxCls = objc_getClass("CXCallObserver");
    if (cxCls && !gCallObserver) {
        if (!gCallObserverDelegateClass) {
            Class existing = objc_getClass("DimTarsierCallObserverDelegate");
            if (existing) {
                gCallObserverDelegateClass = existing;
            } else {
                Class cls = objc_allocateClassPair([NSObject class], "DimTarsierCallObserverDelegate", 0);
                if (cls) {
                    class_addMethod(cls, sel_registerName("callObserver:callChanged:"), (IMP)dt_callObserverCallChanged, "v@:@@");
                    objc_registerClassPair(cls);
                    gCallObserverDelegateClass = cls;
                }
            }
        }
        if (gCallObserverDelegateClass) {
            gCallObserverDelegate = [[gCallObserverDelegateClass alloc] init];
            gCallObserver = [[cxCls alloc] init];
            SEL setDelSel = sel_registerName("setDelegate:queue:");
            if (gCallObserver && gCallObserverDelegate && [gCallObserver respondsToSelector:setDelSel]) {
                ((void (*)(id, SEL, id, dispatch_queue_t))objc_msgSend)(gCallObserver, setDelSel, gCallObserverDelegate, dispatch_get_main_queue());
            }
        }
    }
}

static void dt_enableCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainHandleEnable);
}

static void dt_disableCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainHandleDisable);
}

static void dt_prefsChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainReloadPrefs);
}

static void dt_toggleCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainHandleToggle);
}

static void dt_cycleMeshCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainHandleCycleMesh);
}

static void dt_rwpChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainUpdateState);
}

static void dt_brightnessChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainUpdateState);
}

static void dt_orientationChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainLayoutFrames);
}

static void dt_significantTimeChangedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainSignificantTimeChanged);
}

static void dt_screenBlankedCallback(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainScreenBlankedChanged);
}

static void dt_mainFinishLaunching(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        gSpringBoardReady = YES;
        dt_setupCallMonitoring();
        dt_readScreenBlankedState();
        BOOL wasActive = gIsActive;
        dt_reloadPreferences();
        if (gIsActive == wasActive) {
            dt_publishActiveState(gIsActive);
        }

        CFNotificationCenterRef local = CFNotificationCenterGetLocalCenter();
        CFNotificationCenterAddObserver(
            local,
            NULL,
            dt_brightnessChangedCallback,
            (__bridge CFStringRef)UIScreenBrightnessDidChangeNotification,
            NULL,
            CFNotificationSuspensionBehaviorCoalesce
        );
        CFNotificationCenterAddObserver(
            local,
            NULL,
            dt_orientationChangedCallback,
            (__bridge CFStringRef)UIDeviceOrientationDidChangeNotification,
            NULL,
            CFNotificationSuspensionBehaviorCoalesce
        );
        CFNotificationCenterAddObserver(
            local,
            NULL,
            dt_orientationChangedCallback,
            (__bridge CFStringRef)dt_str("UIApplicationDidChangeStatusBarOrientationNotification"),
            NULL,
            CFNotificationSuspensionBehaviorCoalesce
        );
        CFNotificationCenterAddObserver(
            local,
            NULL,
            dt_significantTimeChangedCallback,
            (__bridge CFStringRef)UIApplicationSignificantTimeChangeNotification,
            NULL,
            CFNotificationSuspensionBehaviorCoalesce
        );
        CFNotificationCenterAddObserver(
            local,
            NULL,
            dt_significantTimeChangedCallback,
            (__bridge CFStringRef)NSSystemTimeZoneDidChangeNotification,
            NULL,
            CFNotificationSuspensionBehaviorCoalesce
        );
    }
}

static void dt_didFinishLaunching(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainFinishLaunching);
}

#pragma mark - Per-App Rules (frontmost app tracking)

%hook SpringBoard

- (void)frontDisplayDidChange:(id)display {
    %orig;
    NSString *bundleID = nil;
    Class appCls = objc_getClass("SBApplication");
    if (display && appCls && [display isKindOfClass:appCls] && [display respondsToSelector:@selector(bundleIdentifier)]) {
        bundleID = [(SBApplication *)display bundleIdentifier];
    }
    BOOL same = (bundleID == gFrontAppID) || (bundleID && gFrontAppID && [bundleID isEqualToString:gFrontAppID]);
    if (!same) {
        gFrontAppID = [bundleID copy];
        gAppRuleOverridden = NO;
        if (gSpringBoardReady) dt_updateStateAndOverlay();
    }
}

%end

#pragma mark - Night Shift change detection

static void dt_mainNightShiftChanged(void *ctx) {
    uint64_t gen = (uint64_t)(uintptr_t)ctx;
    @autoreleasepool {
        if (gen != gNightShiftRecheckGen) return;
        if (gAutoNightShift && gSpringBoardReady) dt_updateStateAndOverlay();
    }
}

static void dt_mainArmNightShiftRecheck(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (!gAutoNightShift || !gSpringBoardReady) return;
        gNightShiftRecheckGen++;
        uint64_t gen = gNightShiftRecheckGen;
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                         dispatch_get_main_queue(), (void *)(uintptr_t)gen, dt_mainNightShiftChanged);
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                         dispatch_get_main_queue(), (void *)(uintptr_t)gen, dt_mainNightShiftChanged);
    }
}

// CoreBrightness applies changes asynchronously; coalesce burst setter calls on the main queue
static void dt_scheduleNightShiftRecheck(void) {
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_mainArmNightShiftRecheck);
}

%group DTNightShift

// Catches Night Shift changes made inside SpringBoard (Control Center brightness module);
// changes made elsewhere are picked up by the trigger poll and the wake re-check
%hook CBBlueLightClient

- (BOOL)setActive:(BOOL)active {
    BOOL r = %orig;
    dt_scheduleNightShiftRecheck();
    return r;
}

- (BOOL)setEnabled:(BOOL)enabled {
    BOOL r = %orig;
    dt_scheduleNightShiftRecheck();
    return r;
}

- (BOOL)setEnabled:(BOOL)enabled withOption:(int)option {
    BOOL r = %orig;
    dt_scheduleNightShiftRecheck();
    return r;
}

- (BOOL)setMode:(int)mode {
    BOOL r = %orig;
    dt_scheduleNightShiftRecheck();
    return r;
}

%end

%end

#pragma mark - Constructor

%ctor {
    %init;
    dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY);
    if (objc_getClass("CBBlueLightClient")) {
        %init(DTNightShift);
    }
    notify_register_check(kDTNotifyStateChanged, &gStateNotifyToken);
    notify_register_check("com.apple.springboard.hasBlankedScreen", &gBlankedNotifyToken);
    notify_register_check("com.apple.springboard.lockstate", &gLockNotifyToken);

    CFNotificationCenterRef darwin = CFNotificationCenterGetDarwinNotifyCenter();

    CFStringRef prefsNote = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyPrefsChanged, kCFStringEncodingUTF8);
    if (prefsNote) {
        CFNotificationCenterAddObserver(darwin, NULL, dt_prefsChangedCallback, prefsNote, NULL, CFNotificationSuspensionBehaviorCoalesce);
        CFRelease(prefsNote);
    }

    CFStringRef toggleNote = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyToggle, kCFStringEncodingUTF8);
    if (toggleNote) {
        CFNotificationCenterAddObserver(darwin, NULL, dt_toggleCallback, toggleNote, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFRelease(toggleNote);
    }

    CFStringRef enableNote = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyEnable, kCFStringEncodingUTF8);
    if (enableNote) {
        CFNotificationCenterAddObserver(darwin, NULL, dt_enableCallback, enableNote, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFRelease(enableNote);
    }

    CFStringRef disableNote = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyDisable, kCFStringEncodingUTF8);
    if (disableNote) {
        CFNotificationCenterAddObserver(darwin, NULL, dt_disableCallback, disableNote, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFRelease(disableNote);
    }

    CFStringRef cycleMeshNote = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyCycleMesh, kCFStringEncodingUTF8);
    if (cycleMeshNote) {
        CFNotificationCenterAddObserver(darwin, NULL, dt_cycleMeshCallback, cycleMeshNote, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFRelease(cycleMeshNote);
    }

    // Lock / unlock changes whether per-app rules apply
    CFStringRef lockNote = CFStringCreateWithCString(kCFAllocatorDefault, "com.apple.springboard.lockstate", kCFStringEncodingUTF8);
    if (lockNote) {
        CFNotificationCenterAddObserver(darwin, NULL, dt_rwpChangedCallback, lockNote, NULL, CFNotificationSuspensionBehaviorCoalesce);
        CFRelease(lockNote);
    }

    CFStringRef rwpNote = CFStringCreateWithCString(kCFAllocatorDefault, "com.apple.accessibility.reduce.white.point.status", kCFStringEncodingUTF8);
    if (rwpNote) {
        CFNotificationCenterAddObserver(darwin, NULL, dt_rwpChangedCallback, rwpNote, NULL, CFNotificationSuspensionBehaviorCoalesce);
        CFRelease(rwpNote);
    }

    CFStringRef blankedNote = CFStringCreateWithCString(kCFAllocatorDefault, "com.apple.springboard.hasBlankedScreen", kCFStringEncodingUTF8);
    if (blankedNote) {
        CFNotificationCenterAddObserver(darwin, NULL, dt_screenBlankedCallback, blankedNote, NULL, CFNotificationSuspensionBehaviorCoalesce);
        CFRelease(blankedNote);
    }

    CFNotificationCenterAddObserver(
        CFNotificationCenterGetLocalCenter(),
        NULL,
        dt_didFinishLaunching,
        (__bridge CFStringRef)UIApplicationDidFinishLaunchingNotification,
        NULL,
        CFNotificationSuspensionBehaviorDrop
    );
}
