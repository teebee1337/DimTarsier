#ifndef DIMTARSIER_SHARED_H
#define DIMTARSIER_SHARED_H

#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>

static const char *const kDTPrefsDomainC       = "com.tb.dimtarsier";
static const char *const kDTNotifyPrefsChanged = "com.tb.dimtarsier/prefsChanged";
static const char *const kDTNotifyToggle       = "com.tb.dimtarsier/toggle";
static const char *const kDTNotifyStateChanged = "com.tb.dimtarsier/stateChanged";
// Explicit, idempotent state requests (safe to post repeatedly)
static const char *const kDTNotifyEnable       = "com.tb.dimtarsier/enable";
static const char *const kDTNotifyDisable      = "com.tb.dimtarsier/disable";

typedef NS_ENUM(NSInteger, DTMeshPattern) {
    DTMeshPatternNone             = 0,
    DTMeshPatternFine25           = 1, // 1 of 4 pixels off (2x2)
    DTMeshPatternCheckerboard50   = 2, // 2 of 4 pixels off (2x2)
    DTMeshPatternDeep75           = 3, // 3 of 4 pixels off (2x2)
    DTMeshPatternScanlinesH       = 4, // Horizontal alternating rows (50%)
    DTMeshPatternScanlinesV       = 5, // Vertical alternating columns (50%)
    DTMeshPatternDiagonal33       = 6, // 3 of 9 pixels off (3x3 diagonal)
    // 7 reserved (formerly Sparse11)
    DTMeshPatternDiagonal67       = 8,  // 6 of 9 pixels off (3x3 deep diagonal)
    DTMeshPatternBlockChecker50   = 9,  // 50% in 2x2 physical blocks (4x4)
    // 10 reserved (formerly Micro6)
    DTMeshPatternStagger12        = 11, // 2 of 16 pixels off (4x4 staggered diamond)
    DTMeshPatternBayer37          = 12, // 6 of 16 pixels off (4x4 ordered Bayer dither)
    DTMeshPatternCrosshatch44     = 13, // 7 of 16 pixels off (4x4 micro grid)
    DTMeshPatternUltra88          = 14, // 14 of 16 pixels off (4x4 pitch night)
};

#define DT_MESH_PATTERN_COUNT 13

// Patterns sorted from lightest to darkest (used by Settings and the CC cycle button)
static inline NSInteger dt_meshPatternAtDensityIndex(NSInteger idx) {
    static const NSInteger kOrder[DT_MESH_PATTERN_COUNT] = {
        DTMeshPatternNone, DTMeshPatternStagger12, DTMeshPatternFine25, DTMeshPatternDiagonal33,
        DTMeshPatternBayer37, DTMeshPatternCrosshatch44, DTMeshPatternCheckerboard50,
        DTMeshPatternBlockChecker50, DTMeshPatternScanlinesH, DTMeshPatternScanlinesV,
        DTMeshPatternDiagonal67, DTMeshPatternDeep75, DTMeshPatternUltra88,
    };
    if (idx < 0 || idx >= DT_MESH_PATTERN_COUNT) return DTMeshPatternCheckerboard50;
    return kOrder[idx];
}

static inline NSInteger dt_densityIndexOfMeshPattern(NSInteger pattern) {
    for (NSInteger i = 0; i < DT_MESH_PATTERN_COUNT; i++) {
        if (dt_meshPatternAtDensityIndex(i) == pattern) return i;
    }
    return -1;
}

static inline BOOL dt_isValidMeshPattern(NSInteger p) {
    return dt_densityIndexOfMeshPattern(p) >= 0;
}

static inline NSInteger dt_defaultCCMeshCycleMask(void) {
    NSInteger mask = 0;
    for (NSInteger i = 0; i < DT_MESH_PATTERN_COUNT; i++) {
        mask |= ((NSInteger)1 << dt_meshPatternAtDensityIndex(i));
    }
    return mask;
}

static inline NSInteger dt_sanitizeCCMeshCycleMask(NSInteger mask) {
    NSInteger valid = dt_defaultCCMeshCycleMask();
    NSInteger cleaned = mask & valid;
    return (cleaned != 0) ? cleaned : valid;
}

static inline NSInteger dt_countCCMeshCycleMask(NSInteger mask) {
    NSInteger cleaned = dt_sanitizeCCMeshCycleMask(mask);
    NSInteger count = 0;
    for (NSInteger i = 0; i < DT_MESH_PATTERN_COUNT; i++) {
        if (cleaned & ((NSInteger)1 << dt_meshPatternAtDensityIndex(i))) count++;
    }
    return count;
}

static inline NSInteger dt_nextCCMeshPattern(NSInteger currentPattern, NSInteger mask) {
    NSInteger cleaned = dt_sanitizeCCMeshCycleMask(mask);
    NSInteger startIdx = dt_densityIndexOfMeshPattern(currentPattern);
    if (startIdx < 0) startIdx = -1;
    for (NSInteger step = 1; step <= DT_MESH_PATTERN_COUNT; step++) {
        NSInteger p = dt_meshPatternAtDensityIndex((startIdx + step) % DT_MESH_PATTERN_COUNT);
        if (cleaned & ((NSInteger)1 << p)) return p;
    }
    return DTMeshPatternCheckerboard50;
}

typedef NS_ENUM(NSInteger, DTAppRule) {
    DTAppRuleDefault = 0,
    DTAppRuleOff     = 1, // Hide DimTarsier while this app is frontmost
    DTAppRuleOn      = 2, // Force DimTarsier on while this app is frontmost
};

typedef NS_ENUM(NSInteger, DTTintMode) {
    DTTintModeOff   = 0,
    DTTintModeWarm  = 1,
    DTTintModeAmber = 2,
    DTTintModeRed   = 3,
};

// Preference keys (C strings for -fno-constant-cfstrings safety)
static const char *const kDTKeyEnabled              = "enabled";
static const char *const kDTKeyMeshPattern          = "meshPattern";
static const char *const kDTKeyPixelShiftEnabled    = "pixelShiftEnabled";
static const char *const kDTKeyPixelShiftInterval   = "pixelShiftInterval";
static const char *const kDTKeyExtraDimAmount       = "extraDimAmount";
static const char *const kDTKeyTintMode             = "tintMode";
static const char *const kDTKeyTintIntensity        = "tintIntensity";
static const char *const kDTKeyAutoBrightness       = "autoBrightnessEnabled";
static const char *const kDTKeyBrightnessThreshold  = "brightnessThreshold";
static const char *const kDTKeyAutoReduceWhitePoint = "autoReduceWhitePoint";
static const char *const kDTKeyScheduleEnabled      = "scheduleEnabled";
static const char *const kDTKeyScheduleStartMinutes = "scheduleStartMinutes";
static const char *const kDTKeyScheduleEndMinutes   = "scheduleEndMinutes";
static const char *const kDTKeyCleanScreenshots     = "cleanScreenshots";
static const char *const kDTKeyShakeToDisable       = "shakeToDisable";
static const char *const kDTKeyAutoNightShift       = "autoNightShift";
static const char *const kDTKeyAppRules             = "appRules"; // { bundleID : DTAppRule }
static const char *const kDTKeyCCMeshCycleMask      = "ccMeshCycleMask"; // bitmask of DTMeshPattern values
static const char *const kDTKeyDisableDuringCalls   = "disableDuringCalls";

static inline NSString *dt_str(const char *cstr) {
    if (!cstr) return nil;
    CFStringRef cf = CFStringCreateWithCString(kCFAllocatorDefault, cstr, kCFStringEncodingUTF8);
    return (__bridge_transfer NSString *)cf;
}

static inline BOOL dt_readBool(CFStringRef domain, const char *keyC, BOOL defaultVal) {
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, keyC, kCFStringEncodingUTF8);
    if (!key) return defaultVal;
    CFPropertyListRef val = CFPreferencesCopyAppValue(key, domain);
    CFRelease(key);
    if (!val) return defaultVal;
    BOOL out = defaultVal;
    if (CFGetTypeID(val) == CFBooleanGetTypeID()) {
        out = CFBooleanGetValue((CFBooleanRef)val);
    } else if (CFGetTypeID(val) == CFNumberGetTypeID()) {
        int n = 0;
        if (CFNumberGetValue((CFNumberRef)val, kCFNumberIntType, &n)) {
            out = (n != 0);
        }
    }
    CFRelease(val);
    return out;
}

static inline NSInteger dt_readInt(CFStringRef domain, const char *keyC, NSInteger defaultVal) {
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, keyC, kCFStringEncodingUTF8);
    if (!key) return defaultVal;
    CFPropertyListRef val = CFPreferencesCopyAppValue(key, domain);
    CFRelease(key);
    if (!val) return defaultVal;
    NSInteger out = defaultVal;
    if (CFGetTypeID(val) == CFNumberGetTypeID()) {
        long long n = 0;
        if (CFNumberGetValue((CFNumberRef)val, kCFNumberLongLongType, &n)) {
            out = (NSInteger)n;
        }
    }
    CFRelease(val);
    return out;
}

static inline double dt_readDouble(CFStringRef domain, const char *keyC, double defaultVal) {
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, keyC, kCFStringEncodingUTF8);
    if (!key) return defaultVal;
    CFPropertyListRef val = CFPreferencesCopyAppValue(key, domain);
    CFRelease(key);
    if (!val) return defaultVal;
    double out = defaultVal;
    if (CFGetTypeID(val) == CFNumberGetTypeID()) {
        double d = 0.0;
        if (CFNumberGetValue((CFNumberRef)val, kCFNumberDoubleType, &d)) {
            out = d;
        }
    }
    CFRelease(val);
    return out;
}

static inline void dt_writeBool(CFStringRef domain, const char *keyC, BOOL value) {
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, keyC, kCFStringEncodingUTF8);
    if (!key) return;
    CFPreferencesSetAppValue(key, value ? kCFBooleanTrue : kCFBooleanFalse, domain);
    CFRelease(key);
}

static inline void dt_writeInt(CFStringRef domain, const char *keyC, NSInteger value) {
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, keyC, kCFStringEncodingUTF8);
    if (!key) return;
    long long v = (long long)value;
    CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberLongLongType, &v);
    if (num) {
        CFPreferencesSetAppValue(key, num, domain);
        CFRelease(num);
    }
    CFRelease(key);
}

static inline void dt_writeDouble(CFStringRef domain, const char *keyC, double value) {
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, keyC, kCFStringEncodingUTF8);
    if (!key) return;
    CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberDoubleType, &value);
    if (num) {
        CFPreferencesSetAppValue(key, num, domain);
        CFRelease(num);
    }
    CFRelease(key);
}

#endif
