#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <notify.h>
#include <math.h>
#include <objc/message.h>
#include <objc/runtime.h>
#import "../DimTarsierShared.h"

static Class gPSViewControllerClass = Nil;
static __weak UIViewController *gActivePrefsController = nil;
static __weak UIViewController *gActiveMeshPickerController = nil;
static int gPrefsStateToken = -1;

static char kTableViewKey;
static char kSubtitleLabelKey;
static char kStatusDotKey;
static char kMeshPickTableKey;
static char kMeshPickDidScrollKey;
static NSInteger gResetConfirmState = 0; // 0 = idle, 1 = confirm, 2 = restored
static uint64_t gResetGen = 0;

// Local prefs mirror stored on controller via associated dictionary/values
typedef struct {
    BOOL enabled;
    NSInteger meshPattern;
    BOOL pixelShiftEnabled;
    NSInteger pixelShiftInterval;
    double extraDimAmount;
    NSInteger tintMode;
    double tintIntensity;
    BOOL autoBrightnessEnabled;
    double brightnessThreshold;
    BOOL autoReduceWhitePoint;
    BOOL scheduleEnabled;
    NSInteger scheduleStartMinutes;
    NSInteger scheduleEndMinutes;
    BOOL cleanScreenshots;
    BOOL shakeToDisable;
    BOOL disableDuringCalls;
    BOOL autoNightShift;
    NSInteger appRuleCount;
    NSInteger ccMeshCycleMask;
} DTPrefsModel;

static DTPrefsModel gModel;
static BOOL gPrefsFlushPending = NO;
static uint64_t gPrefsFlushGen = 0;
static CFAbsoluteTime gLastSliderTouchTime = 0.0;
static NSInteger gLastSliderTag = 0;
static BOOL gDeferredFooterResize = NO;
static dispatch_queue_t gAppIconQueue = nil;
static Class gAppRulesVCClass = Nil;
static Class gMeshPickerVCClass = Nil;
static Class gCCPatternsVCClass = Nil;

static inline UIColor *dt_accentColor(void) {
    // Warm amber-gold matching the DimTarsier mascot (no teal)
    return [UIColor colorWithRed:0.91 green:0.63 blue:0.21 alpha:1.0];
}

static NSBundle *dt_prefsBundle(void) {
    static NSBundle *bundle = nil;
    if (!bundle) {
        // Use static data address (no arm64e PAC bits) so dladdr() always resolves
        Dl_info info;
        if (dladdr((const void *)&kTableViewKey, &info) && info.dli_fname) {
            NSString *path = [dt_str(info.dli_fname) stringByDeletingLastPathComponent];
            if (path.length > 0) bundle = [NSBundle bundleWithPath:path];
        }
        if (!bundle) {
            bundle = [NSBundle bundleWithPath:dt_str("/var/jb/Library/PreferenceBundles/DimTarsierPrefs.bundle")];
        }
        if (!bundle) {
            bundle = [NSBundle bundleWithPath:dt_str("/Library/PreferenceBundles/DimTarsierPrefs.bundle")];
        }
    }
    return bundle;
}

// 4 tidy mesh categories ordered strictly by percentage
static NSInteger dt_meshCategoryCount(void) { return 4; }

static NSInteger dt_meshCategoryRowCount(NSInteger section) {
    switch (section) {
        case 0: return 1; // 0%
        case 1: return 4; // 12.5% - 37.5%
        case 2: return 5; // 44% - 50%
        case 3: return 3; // 67% - 88%
        default: return 0;
    }
}

static NSString *dt_meshCategoryTitle(NSInteger section) {
    switch (section) {
        case 0: return dt_str("Off");
        case 1: return dt_str("Light (12.5% - 37.5%)");
        case 2: return dt_str("Medium (44% - 50%)");
        case 3: return dt_str("Dark (67% - 88%)");
        default: return nil;
    }
}

static NSInteger dt_meshPatternAtSectionRow(NSInteger section, NSInteger row) {
    static const NSInteger kOffsets[4] = { 0, 1, 5, 10 };
    if (section < 0 || section >= 4) return DTMeshPatternCheckerboard50;
    NSInteger count = dt_meshCategoryRowCount(section);
    if (row < 0 || row >= count) return DTMeshPatternCheckerboard50;
    return dt_meshPatternAtDensityIndex(kOffsets[section] + row);
}

static NSIndexPath *dt_indexPathForMeshPattern(NSInteger pattern) {
    for (NSInteger s = 0; s < dt_meshCategoryCount(); s++) {
        NSInteger rows = dt_meshCategoryRowCount(s);
        for (NSInteger r = 0; r < rows; r++) {
            if (dt_meshPatternAtSectionRow(s, r) == pattern) {
                return [NSIndexPath indexPathForRow:r inSection:s];
            }
        }
    }
    return nil;
}

static UIColor *dt_tintColorForMode(NSInteger mode) {
    switch (mode) {
        case DTTintModeWarm:  return [UIColor colorWithRed:0.93 green:0.65 blue:0.25 alpha:1.0];
        case DTTintModeAmber: return [UIColor colorWithRed:0.92 green:0.46 blue:0.09 alpha:1.0];
        case DTTintModeRed:   return [UIColor colorWithRed:0.82 green:0.18 blue:0.15 alpha:1.0];
        default:              return nil;
    }
}

static BOOL dt_swatchPixelOff(NSInteger pattern, int x, int y) {
    return dt_isMeshPixelOff(pattern, (NSInteger)x, (NSInteger)y);
}

static UIImage *dt_swatchImageForPattern(NSInteger pattern) {
    static NSMutableDictionary *cache = nil;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSNumber *key = @(pattern);
    UIImage *existing = cache[key];
    if (existing) return existing;

    CGFloat ptSize = 30.0;
    CGFloat scale = [UIScreen mainScreen].scale;
    if (scale < 1.0) scale = 2.0;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(ptSize, ptSize), NO, scale);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) {
        UIGraphicsEndImageContext();
        return nil;
    }

    CGRect r = CGRectMake(0.5, 0.5, ptSize - 1.0, ptSize - 1.0);
    UIBezierPath *clip = [UIBezierPath bezierPathWithRoundedRect:r cornerRadius:7.0];
    CGContextSaveGState(ctx);
    [clip addClip];

    // Warm cream lit pixels vs pure #000000 OLED off pixels, 12x12 grid (exact multiple of 2, 3, 4)
    [[UIColor colorWithRed:0.93 green:0.84 blue:0.70 alpha:1.0] setFill];
    CGContextFillRect(ctx, r);

    const int cells = 12;
    CGFloat step = ptSize / (CGFloat)cells;
    [[UIColor blackColor] setFill];
    for (int y = 0; y < cells; y++) {
        for (int x = 0; x < cells; x++) {
            if (dt_swatchPixelOff(pattern, x, y)) {
                CGContextFillRect(ctx, CGRectMake(x * step, y * step, step + 0.15, step + 0.15));
            }
        }
    }
    CGContextRestoreGState(ctx);

    [[UIColor colorWithWhite:0.5 alpha:0.35] setStroke];
    clip.lineWidth = 1.0;
    [clip stroke];

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (img) cache[key] = img;
    return img;
}

static const char *dt_patternShortName(NSInteger pattern) {
    return dt_meshPatternShortName(pattern);
}

static const char *dt_patternDetail(NSInteger pattern) {
    switch (pattern) {
        case DTMeshPatternNone:           return "Use extra dimming or warm tint only";
        case DTMeshPatternStagger12:      return "2 of 16 pixels off - smooth staggered diamond";
        case DTMeshPatternFine25:         return "1 of 4 pixels off - sharp for small text";
        case DTMeshPatternDiagonal33:     return "3x3 stepped diagonal (33% pixels off)";
        case DTMeshPatternBayer37:        return "4x4 ordered Bayer dither - most uniform texture";
        case DTMeshPatternCrosshatch44:   return "7 of 16 pixels off - crisp 1px OLED grid";
        case DTMeshPatternCheckerboard50: return "Alternating OLED pixels off (50% light cut)";
        case DTMeshPatternBlockChecker50: return "2x2 pixel blocks - reduces PenTile fringing";
        case DTMeshPatternDiagonal67:     return "6 of 9 pixels off - dark-room reading";
        case DTMeshPatternDeep75:         return "3 of 4 pixels off - ultra-dark night reading";
        case DTMeshPatternUltra88:        return "14 of 16 pixels off - pitch-black bedroom mode";
        case DTMeshPatternScanlinesH:     return "Alternating horizontal rows off (50%)";
        case DTMeshPatternScanlinesV:     return "Alternating vertical columns off (50%)";
        default:                          return "";
    }
}

static NSDate *dt_dateFromMinutes(NSInteger totalMinutes) {
    NSCalendar *cal = [NSCalendar autoupdatingCurrentCalendar];
    NSInteger h = (totalMinutes / 60) % 24;
    NSInteger m = totalMinutes % 60;
    NSDate *now = [NSDate date];
    NSDate *d = [cal dateBySettingHour:h minute:m second:0 ofDate:now options:NSCalendarMatchNextTime];
    if (d) return d;
    NSDateComponents *comps = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:now];
    comps.hour = h;
    comps.minute = m;
    return [cal dateFromComponents:comps] ?: now;
}

static NSString *dt_formatMinutes(NSInteger totalMinutes) {
    static NSDateFormatter *fmt = nil;
    if (!fmt) {
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale autoupdatingCurrentLocale];
        fmt.calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
        fmt.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        fmt.dateStyle = NSDateFormatterNoStyle;
        fmt.timeStyle = NSDateFormatterShortStyle;
    }
    NSInteger h = (totalMinutes / 60) % 24;
    NSInteger m = totalMinutes % 60;
    NSDate *wallDate = [NSDate dateWithTimeIntervalSince1970:(double)(h * 3600 + m * 60)];
    NSString *s = [fmt stringFromDate:wallDate];
    if (s.length > 0) return s;
    return [NSString stringWithFormat:dt_str("%02ld:%02ld"), (long)h, (long)m];
}

static NSInteger dt_minutesFromDate(NSDate *date) {
    if (!date) return 0;
    NSCalendar *cal = [NSCalendar autoupdatingCurrentCalendar];
    NSDateComponents *comps = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:date];
    return comps.hour * 60 + comps.minute;
}

static void dt_loadDefaultsIntoModel(void) {
    gModel.enabled               = NO;
    gModel.meshPattern           = DTMeshPatternCheckerboard50;
    gModel.pixelShiftEnabled     = YES;
    gModel.pixelShiftInterval    = 60;
    gModel.extraDimAmount        = 0.0;
    gModel.tintMode              = DTTintModeOff;
    gModel.tintIntensity         = 0.50;
    gModel.autoBrightnessEnabled = NO;
    gModel.brightnessThreshold   = 0.15;
    gModel.autoReduceWhitePoint  = NO;
    gModel.scheduleEnabled       = NO;
    gModel.scheduleStartMinutes  = 22 * 60;
    gModel.scheduleEndMinutes    = 7 * 60;
    gModel.cleanScreenshots      = YES;
    gModel.shakeToDisable        = YES;
    gModel.disableDuringCalls    = YES;
    gModel.autoNightShift        = NO;
    gModel.appRuleCount          = 0;
    gModel.ccMeshCycleMask       = dt_defaultCCMeshCycleMask();
}

static NSDictionary *dt_readAppRules(CFStringRef domain) {
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, kDTKeyAppRules, kCFStringEncodingUTF8);
    if (!key) return nil;
    CFPropertyListRef val = CFPreferencesCopyAppValue(key, domain);
    CFRelease(key);
    if (!val) return nil;
    if (CFGetTypeID(val) != CFDictionaryGetTypeID()) {
        CFRelease(val);
        return nil;
    }
    NSDictionary *raw = (__bridge_transfer NSDictionary *)val;
    NSMutableDictionary *clean = [NSMutableDictionary dictionaryWithCapacity:raw.count];
    for (id k in raw) {
        if (![k isKindOfClass:[NSString class]] || [(NSString *)k length] == 0) continue;
        id v = raw[k];
        if (![v isKindOfClass:[NSNumber class]]) continue;
        NSInteger r = [(NSNumber *)v integerValue];
        if (r == DTAppRuleOff || r == DTAppRuleOn) {
            clean[k] = @(r);
        }
    }
    return clean;
}

static void dt_loadPrefsModel(void) {
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (!domain) return;
    CFPreferencesAppSynchronize(domain);

    gModel.enabled               = dt_readBool(domain, kDTKeyEnabled, NO);
    gModel.meshPattern           = dt_readInt(domain, kDTKeyMeshPattern, DTMeshPatternCheckerboard50);
    gModel.pixelShiftEnabled     = dt_readBool(domain, kDTKeyPixelShiftEnabled, YES);
    gModel.pixelShiftInterval    = dt_readInt(domain, kDTKeyPixelShiftInterval, 60);
    gModel.extraDimAmount        = dt_readDouble(domain, kDTKeyExtraDimAmount, 0.0);
    gModel.tintMode              = dt_readInt(domain, kDTKeyTintMode, DTTintModeOff);
    gModel.tintIntensity         = dt_readDouble(domain, kDTKeyTintIntensity, 0.50);
    gModel.autoBrightnessEnabled = dt_readBool(domain, kDTKeyAutoBrightness, NO);
    gModel.brightnessThreshold   = dt_readDouble(domain, kDTKeyBrightnessThreshold, 0.15);
    gModel.autoReduceWhitePoint  = dt_readBool(domain, kDTKeyAutoReduceWhitePoint, NO);
    gModel.scheduleEnabled       = dt_readBool(domain, kDTKeyScheduleEnabled, NO);
    gModel.scheduleStartMinutes  = dt_readInt(domain, kDTKeyScheduleStartMinutes, 22 * 60);
    gModel.scheduleEndMinutes    = dt_readInt(domain, kDTKeyScheduleEndMinutes, 7 * 60);
    gModel.cleanScreenshots      = dt_readBool(domain, kDTKeyCleanScreenshots, YES);
    gModel.shakeToDisable        = dt_readBool(domain, kDTKeyShakeToDisable, YES);
    gModel.disableDuringCalls    = dt_readBool(domain, kDTKeyDisableDuringCalls, YES);
    gModel.autoNightShift        = dt_readBool(domain, kDTKeyAutoNightShift, NO);
    if (!dt_isValidMeshPattern(gModel.meshPattern)) gModel.meshPattern = DTMeshPatternCheckerboard50;
    if (gModel.pixelShiftInterval < 10) gModel.pixelShiftInterval = 15;
    if (gModel.pixelShiftInterval > 300) gModel.pixelShiftInterval = 300;
    if (gModel.tintMode < DTTintModeOff || gModel.tintMode > DTTintModeRed) gModel.tintMode = DTTintModeOff;
    if (!isfinite(gModel.extraDimAmount) || gModel.extraDimAmount < 0.0) gModel.extraDimAmount = 0.0;
    if (gModel.extraDimAmount > 0.85) gModel.extraDimAmount = 0.85;
    if (!isfinite(gModel.tintIntensity) || gModel.tintIntensity < 0.0) gModel.tintIntensity = 0.50;
    if (gModel.tintIntensity > 1.0) gModel.tintIntensity = 1.0;
    if (!isfinite(gModel.brightnessThreshold) || gModel.brightnessThreshold < 0.0) gModel.brightnessThreshold = 0.15;
    if (gModel.brightnessThreshold > 0.50) gModel.brightnessThreshold = 0.50;
    if (gModel.scheduleStartMinutes < 0 || gModel.scheduleStartMinutes >= 24 * 60) gModel.scheduleStartMinutes = 22 * 60;
    if (gModel.scheduleEndMinutes < 0 || gModel.scheduleEndMinutes >= 24 * 60) gModel.scheduleEndMinutes = 7 * 60;
    gModel.appRuleCount          = (NSInteger)dt_readAppRules(domain).count;
    gModel.ccMeshCycleMask       = dt_sanitizeCCMeshCycleMask(dt_readInt(domain, kDTKeyCCMeshCycleMask, dt_defaultCCMeshCycleMask()));

    CFRelease(domain);
}

static void dt_flushPrefs(void *ctx) {
    uint64_t gen = (uint64_t)(uintptr_t)ctx;
    if (gen != gPrefsFlushGen) return;
    gPrefsFlushPending = NO;
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (!domain) return;
    CFPreferencesAppSynchronize(domain);
    CFRelease(domain);
    notify_post(kDTNotifyPrefsChanged);
}

// Immediate for discrete controls; coalesced (~8 Hz) for continuous slider drags
static void dt_requestPrefsFlush(BOOL immediate) {
    if (immediate) {
        gPrefsFlushGen++;
        dt_flushPrefs((void *)(uintptr_t)gPrefsFlushGen);
        return;
    }
    if (gPrefsFlushPending) return;
    gPrefsFlushPending = YES;
    gPrefsFlushGen++;
    uint64_t gen = gPrefsFlushGen;
    dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                     dispatch_get_main_queue(), (void *)(uintptr_t)gen, dt_flushPrefs);
}

static void dt_saveBoolKey(const char *key, BOOL value) {
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (!domain) return;
    dt_writeBool(domain, key, value);
    CFRelease(domain);
    dt_requestPrefsFlush(YES);
}

static void dt_saveIntKey(const char *key, NSInteger value) {
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (!domain) return;
    dt_writeInt(domain, key, value);
    CFRelease(domain);
    dt_requestPrefsFlush(YES);
}

static void dt_saveDoubleKey(const char *key, double value) {
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (!domain) return;
    dt_writeDouble(domain, key, value);
    CFRelease(domain);
    dt_requestPrefsFlush(NO);
}

// Full write, used only by Reset to Defaults
static void dt_savePrefsModel(void) {
    gPrefsFlushPending = NO;
    gPrefsFlushGen++;
    gDeferredFooterResize = NO;
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (!domain) return;

    dt_writeBool(domain, kDTKeyEnabled, gModel.enabled);
    dt_writeInt(domain, kDTKeyMeshPattern, gModel.meshPattern);
    dt_writeBool(domain, kDTKeyPixelShiftEnabled, gModel.pixelShiftEnabled);
    dt_writeInt(domain, kDTKeyPixelShiftInterval, gModel.pixelShiftInterval);
    dt_writeDouble(domain, kDTKeyExtraDimAmount, gModel.extraDimAmount);
    dt_writeInt(domain, kDTKeyTintMode, gModel.tintMode);
    dt_writeDouble(domain, kDTKeyTintIntensity, gModel.tintIntensity);
    dt_writeBool(domain, kDTKeyAutoBrightness, gModel.autoBrightnessEnabled);
    dt_writeDouble(domain, kDTKeyBrightnessThreshold, gModel.brightnessThreshold);
    dt_writeBool(domain, kDTKeyAutoReduceWhitePoint, gModel.autoReduceWhitePoint);
    dt_writeBool(domain, kDTKeyScheduleEnabled, gModel.scheduleEnabled);
    dt_writeInt(domain, kDTKeyScheduleStartMinutes, gModel.scheduleStartMinutes);
    dt_writeInt(domain, kDTKeyScheduleEndMinutes, gModel.scheduleEndMinutes);
    dt_writeBool(domain, kDTKeyCleanScreenshots, gModel.cleanScreenshots);
    dt_writeBool(domain, kDTKeyShakeToDisable, gModel.shakeToDisable);
    dt_writeBool(domain, kDTKeyDisableDuringCalls, gModel.disableDuringCalls);
    dt_writeBool(domain, kDTKeyAutoNightShift, gModel.autoNightShift);
    dt_writeInt(domain, kDTKeyCCMeshCycleMask, gModel.ccMeshCycleMask);
    CFStringRef rulesKey = CFStringCreateWithCString(kCFAllocatorDefault, kDTKeyAppRules, kCFStringEncodingUTF8);
    if (rulesKey) {
        CFPreferencesSetAppValue(rulesKey, NULL, domain);
        CFRelease(rulesKey);
    }

    CFPreferencesAppSynchronize(domain);
    CFRelease(domain);

    notify_post(kDTNotifyPrefsChanged);
}

static BOOL dt_readLiveActive(void) {
    if (gPrefsStateToken >= 0) {
        uint64_t st = 0;
        if (notify_get_state(gPrefsStateToken, &st) == NOTIFY_STATUS_OK) {
            return (st != 0);
        }
    }
    return gModel.enabled;
}

static NSString *dt_scheduleDetailText(void) {
    if (!gModel.scheduleEnabled) return dt_str("");
    if (gModel.scheduleStartMinutes == gModel.scheduleEndMinutes) {
        return dt_str("Same start & end (inactive)");
    }
    return [NSString stringWithFormat:dt_str("%@ to %@"),
            dt_formatMinutes(gModel.scheduleStartMinutes),
            dt_formatMinutes(gModel.scheduleEndMinutes)];
}

static void dt_updateHeaderSubtitle(id self) {
    UILabel *subtitle = objc_getAssociatedObject(self, &kSubtitleLabelKey);
    if (!subtitle) return;

    BOOL liveActive = dt_readLiveActive();
    UIView *dot = objc_getAssociatedObject(self, &kStatusDotKey);
    if (dot) {
        dot.backgroundColor = liveActive ? dt_accentColor() : [UIColor tertiaryLabelColor];
    }

    NSString *pat = dt_str(dt_patternShortName(gModel.meshPattern));
    if (liveActive) {
        if (gModel.pixelShiftEnabled && gModel.meshPattern != DTMeshPatternNone) {
            subtitle.text = [NSString stringWithFormat:dt_str("Active - %@ (Shift %lds)"), pat, (long)gModel.pixelShiftInterval];
        } else {
            subtitle.text = [NSString stringWithFormat:dt_str("Active - %@"), pat];
        }
    } else {
        NSMutableArray<NSString *> *triggers = [NSMutableArray array];
        BOOL schedActive = (gModel.scheduleEnabled && gModel.scheduleStartMinutes != gModel.scheduleEndMinutes);
        if (schedActive) {
            [triggers addObject:[NSString stringWithFormat:dt_str("Schedule %@-%@"),
                                 dt_formatMinutes(gModel.scheduleStartMinutes),
                                 dt_formatMinutes(gModel.scheduleEndMinutes)]];
        }
        if (gModel.autoReduceWhitePoint) {
            [triggers addObject:dt_str("Reduce White Point")];
        }
        if (gModel.autoNightShift) {
            [triggers addObject:dt_str("Night Shift")];
        }
        if (gModel.autoBrightnessEnabled) {
            [triggers addObject:[NSString stringWithFormat:dt_str("Below %d%%"), (int)llround(gModel.brightnessThreshold * 100.0)]];
        }
        if (triggers.count == 1 && schedActive) {
            subtitle.text = [NSString stringWithFormat:dt_str("Standby - Schedule %@ to %@"),
                             dt_formatMinutes(gModel.scheduleStartMinutes),
                             dt_formatMinutes(gModel.scheduleEndMinutes)];
        } else if (triggers.count > 0) {
            subtitle.text = [NSString stringWithFormat:dt_str("Standby - %@"), [triggers componentsJoinedByString:dt_str(", ")]];
        } else {
            subtitle.text = [NSString stringWithFormat:dt_str("Off - %@ ready"), pat];
        }
    }
}

static void dt_applyCellEnabledState(UITableViewCell *cell, BOOL enabled);
static NSString *dt_titleForFooter(id self, SEL _cmd, UITableView *tv, NSInteger section);

static void dt_applyTintSegmentStyle(UISegmentedControl *seg, NSInteger mode) {
    if (!seg) return;
    UIColor *tintClr = dt_tintColorForMode(mode);
    seg.selectedSegmentTintColor = tintClr;
    if (tintClr) {
        [seg setTitleTextAttributes:@{ NSForegroundColorAttributeName : [UIColor whiteColor] }
                           forState:UIControlStateSelected];
    } else {
        [seg setTitleTextAttributes:nil forState:UIControlStateSelected];
    }
}

static void dt_syncVisibleCellsInPlace(UIViewController *vc) {
    UITableView *tv = objc_getAssociatedObject(vc, &kTableViewKey);
    if (!tv) return;

    // Sec 0, row 0: Enable DimTarsier switch
    UITableViewCell *enCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    if (enCell && [enCell.accessoryView isKindOfClass:[UISwitch class]]) {
        UISwitch *sw = (UISwitch *)enCell.accessoryView;
        BOOL live = dt_readLiveActive();
        if (sw.isOn != live) [sw setOn:live animated:YES];
    }

    // Sec 1: Mesh Pattern & CC Cycle Patterns disclosure rows
    UITableViewCell *meshCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:1]];
    if (meshCell) {
        meshCell.detailTextLabel.text = dt_str(dt_patternShortName(gModel.meshPattern));
    }
    UITableViewCell *ccCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:1]];
    if (ccCell) {
        NSInteger count = dt_countCCMeshCycleMask(gModel.ccMeshCycleMask);
        ccCell.detailTextLabel.text = (count == DT_MESH_PATTERN_COUNT)
            ? [NSString stringWithFormat:dt_str("All (%ld)"), (long)count]
            : [NSString stringWithFormat:dt_str("%ld selected"), (long)count];
    }

    // Sec 2, row 1: Pixel Shift interval enabled state
    UITableViewCell *shiftCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:2]];
    if (shiftCell) {
        dt_applyCellEnabledState(shiftCell, gModel.pixelShiftEnabled && gModel.meshPattern != DTMeshPatternNone);
    }

    // Sec 3: Extra Dimming & Color Filter (guard each slider individually against active drags)
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    UITableViewCell *dimCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:3]];
    if (dimCell) {
        UISlider *sl = nil;
        for (UIView *sub in dimCell.contentView.subviews) {
            if ([sub isKindOfClass:[UISlider class]]) {
                sl = (UISlider *)sub;
                break;
            }
        }
        BOOL dimBusy = (sl && (sl.tracking || (gLastSliderTag == sl.tag && now - gLastSliderTouchTime <= 0.4)));
        if (!dimBusy) {
            UILabel *vLbl = [dimCell.contentView viewWithTag:901];
            NSString *pct = [NSString stringWithFormat:dt_str("%d%%"), (int)llround(gModel.extraDimAmount * 100.0)];
            if (vLbl) vLbl.text = pct;
            if (sl) {
                sl.value = (float)gModel.extraDimAmount;
                sl.accessibilityValue = pct;
            }
        }
    }
    UITableViewCell *tintCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:3]];
    if (tintCell) {
        NSInteger idx = (gModel.tintMode >= 0 && gModel.tintMode <= 3) ? gModel.tintMode : 0;
        for (UIView *sub in tintCell.contentView.subviews) {
            if ([sub isKindOfClass:[UISegmentedControl class]]) {
                UISegmentedControl *seg = (UISegmentedControl *)sub;
                if (seg.selectedSegmentIndex != idx) seg.selectedSegmentIndex = idx;
                dt_applyTintSegmentStyle(seg, idx);
                break;
            }
        }
    }
    UITableViewCell *tintStrCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:3]];
    if (tintStrCell) {
        UISlider *sl = nil;
        for (UIView *sub in tintStrCell.contentView.subviews) {
            if ([sub isKindOfClass:[UISlider class]]) {
                sl = (UISlider *)sub;
                break;
            }
        }
        BOOL tintBusy = (sl && (sl.tracking || (gLastSliderTag == sl.tag && now - gLastSliderTouchTime <= 0.4)));
        if (!tintBusy) {
            UILabel *vLbl = [tintStrCell.contentView viewWithTag:901];
            NSString *pct = [NSString stringWithFormat:dt_str("%d%%"), (int)llround(gModel.tintIntensity * 100.0)];
            if (vLbl) vLbl.text = pct;
            if (sl) {
                sl.value = (float)gModel.tintIntensity;
                sl.accessibilityValue = pct;
            }
        }
        dt_applyCellEnabledState(tintStrCell, gModel.tintMode != DTTintModeOff);
    }

    // Sec 1 footer: keep live-active hint synced when toggled
    UITableViewHeaderFooterView *meshFooter = [tv footerViewForSection:1];
    if (meshFooter) {
        NSString *want = dt_titleForFooter(vc, NULL, tv, 1);
        NSString *have = meshFooter.textLabel.text;
        BOOL textChanged = ((want && !have) || (!want && have) || (want && have && ![want isEqualToString:have]));
        if (textChanged) {
            meshFooter.textLabel.text = want;
            [meshFooter setNeedsLayout];
        }
        if ((textChanged || gDeferredFooterResize) && tv.window) {
            if (CFAbsoluteTimeGetCurrent() - gLastSliderTouchTime <= 0.4) {
                gDeferredFooterResize = YES;
            } else {
                gDeferredFooterResize = NO;
                [tv beginUpdates];
                [tv endUpdates];
            }
        }
    }

    // Sec 5: Scheduled range subtitle (keeps 12h/24h locale formatting in sync)
    UITableViewCell *schedCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:5]];
    if (schedCell && schedCell.detailTextLabel) {
        schedCell.detailTextLabel.text = dt_scheduleDetailText();
    }

    // Sec 6: App Rules count
    UITableViewCell *appsCell = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:6]];
    if (appsCell) {
        appsCell.detailTextLabel.text = (gModel.appRuleCount > 0)
            ? [NSString stringWithFormat:dt_str("%ld configured"), (long)gModel.appRuleCount]
            : dt_str("None");
    }
}

static void dt_prefsRefreshOnMain(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        UIViewController *vc = gActivePrefsController;
        UIViewController *mp = gActiveMeshPickerController;
        if (!vc && !mp) return;
        dt_loadPrefsModel();
        if (vc) {
            dt_updateHeaderSubtitle(vc);
            dt_syncVisibleCellsInPlace(vc);
        }
        if (mp) {
            UITableView *mpTable = objc_getAssociatedObject(mp, &kMeshPickTableKey);
            for (NSIndexPath *vis in mpTable.indexPathsForVisibleRows) {
                UITableViewCell *cell = [mpTable cellForRowAtIndexPath:vis];
                if (!cell) continue;
                NSInteger p = dt_meshPatternAtSectionRow(vis.section, vis.row);
                cell.accessoryType = (p == gModel.meshPattern) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
            }
        }
    }
}

static void dt_prefsExternalStateChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info) {
    (void)center; (void)observer; (void)name; (void)object; (void)info;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dt_prefsRefreshOnMain);
}

#pragma mark - Header View

static UIView *dt_buildHeaderView(UIViewController *self) {
    UIView *container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 114)];
    container.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    container.backgroundColor = [UIColor clearColor];

    UIImageView *iconView = [[UIImageView alloc] init];
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    iconView.contentMode = UIViewContentModeScaleAspectFill;
    iconView.layer.cornerRadius = 15.0;
    iconView.layer.masksToBounds = YES;

    NSBundle *bundle = dt_prefsBundle();
    UIImage *headerIcon = [UIImage imageNamed:dt_str("DimTarsierHeader") inBundle:bundle compatibleWithTraitCollection:nil];
    if (!headerIcon) {
        headerIcon = [UIImage imageNamed:dt_str("DimTarsierIcon") inBundle:bundle compatibleWithTraitCollection:nil];
    }
    iconView.image = headerIcon;

    UIView *iconShadow = [[UIView alloc] init];
    iconShadow.translatesAutoresizingMaskIntoConstraints = NO;
    iconShadow.backgroundColor = [UIColor clearColor];
    iconShadow.layer.shadowColor = [UIColor blackColor].CGColor;
    iconShadow.layer.shadowOpacity = 0.25f;
    iconShadow.layer.shadowOffset = CGSizeMake(0, 4);
    iconShadow.layer.shadowRadius = 8.0f;
    [iconShadow addSubview:iconView];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.text = dt_str("DimTarsier");
    titleLabel.font = [UIFont systemFontOfSize:24 weight:UIFontWeightBold];
    titleLabel.textColor = [UIColor labelColor];

    UILabel *subtitleLabel = [[UILabel alloc] init];
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    subtitleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    subtitleLabel.textColor = [UIColor secondaryLabelColor];
    subtitleLabel.numberOfLines = 2;
    subtitleLabel.adjustsFontSizeToFitWidth = YES;
    subtitleLabel.minimumScaleFactor = 0.85;
    objc_setAssociatedObject(self, &kSubtitleLabelKey, subtitleLabel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIView *statusDot = [[UIView alloc] init];
    statusDot.translatesAutoresizingMaskIntoConstraints = NO;
    statusDot.layer.cornerRadius = 4.0;
    statusDot.backgroundColor = [UIColor tertiaryLabelColor];
    [NSLayoutConstraint activateConstraints:@[
        [statusDot.widthAnchor constraintEqualToConstant:8.0],
        [statusDot.heightAnchor constraintEqualToConstant:8.0],
    ]];
    objc_setAssociatedObject(self, &kStatusDotKey, statusDot, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UIStackView *subRow = [[UIStackView alloc] initWithArrangedSubviews:@[statusDot, subtitleLabel]];
    subRow.translatesAutoresizingMaskIntoConstraints = NO;
    subRow.axis = UILayoutConstraintAxisHorizontal;
    subRow.spacing = 6.0;
    subRow.alignment = UIStackViewAlignmentCenter;

    UIStackView *textStack = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, subRow]];
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 4.0;
    textStack.alignment = UIStackViewAlignmentLeading;

    [container addSubview:iconShadow];
    [container addSubview:textStack];

    [NSLayoutConstraint activateConstraints:@[
        [iconShadow.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:24],
        [iconShadow.topAnchor constraintEqualToAnchor:container.topAnchor constant:22],
        [iconShadow.widthAnchor constraintEqualToConstant:68],
        [iconShadow.heightAnchor constraintEqualToConstant:68],

        [iconView.topAnchor constraintEqualToAnchor:iconShadow.topAnchor],
        [iconView.bottomAnchor constraintEqualToAnchor:iconShadow.bottomAnchor],
        [iconView.leadingAnchor constraintEqualToAnchor:iconShadow.leadingAnchor],
        [iconView.trailingAnchor constraintEqualToAnchor:iconShadow.trailingAnchor],

        [textStack.leadingAnchor constraintEqualToAnchor:iconShadow.trailingAnchor constant:16],
        [textStack.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-24],
        [textStack.centerYAnchor constraintEqualToAnchor:iconShadow.centerYAnchor],
    ]];

    return container;
}

#pragma mark - Control Handlers

enum {
    kTagSwitchEnabled = 100,
    kTagSwitchCleanScreenshots = 101,
    kTagSwitchPixelShift = 102,
    kTagSwitchAutoBrightness = 103,
    kTagSwitchAutoRWP = 104,
    kTagSwitchSchedule = 105,
    kTagSwitchShakeToDisable = 106,
    kTagSwitchNightShift = 107,
    kTagSwitchDisableDuringCalls = 108,

    kTagSegShiftInterval = 200,
    kTagSegTintMode = 201,

    kTagSliderExtraDim = 300,
    kTagSliderTintIntensity = 301,
    kTagSliderBrightnessThresh = 302,

    kTagPickerStart = 400,
    kTagPickerEnd = 401,
};

static void dt_switchChanged(id self, SEL _cmd, UISwitch *sender) {
    (void)_cmd;
    BOOL on = sender.isOn;
    UITableView *tv = objc_getAssociatedObject(self, &kTableViewKey);
    switch (sender.tag) {
        case kTagSwitchEnabled:
            gModel.enabled = on;
            if (gPrefsStateToken >= 0) notify_set_state(gPrefsStateToken, on ? 1 : 0);
            notify_post(on ? kDTNotifyEnable : kDTNotifyDisable);
            dt_syncVisibleCellsInPlace(self);
            break;
        case kTagSwitchCleanScreenshots:
            gModel.cleanScreenshots = on;
            dt_saveBoolKey(kDTKeyCleanScreenshots, on);
            break;
        case kTagSwitchPixelShift: {
            gModel.pixelShiftEnabled = on;
            dt_saveBoolKey(kDTKeyPixelShiftEnabled, on);
            UITableViewCell *c = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:2]];
            if (c) dt_applyCellEnabledState(c, gModel.pixelShiftEnabled && gModel.meshPattern != DTMeshPatternNone);
            break;
        }
        case kTagSwitchAutoBrightness: {
            gModel.autoBrightnessEnabled = on;
            dt_saveBoolKey(kDTKeyAutoBrightness, on);
            UITableViewCell *c = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:4]];
            if (c) dt_applyCellEnabledState(c, gModel.autoBrightnessEnabled);
            break;
        }
        case kTagSwitchAutoRWP:
            gModel.autoReduceWhitePoint = on;
            dt_saveBoolKey(kDTKeyAutoReduceWhitePoint, on);
            break;
        case kTagSwitchSchedule: {
            BOOL wasOn = gModel.scheduleEnabled;
            gModel.scheduleEnabled = on;
            dt_saveBoolKey(kDTKeyScheduleEnabled, on);
            if (tv && wasOn != on) {
                UITableViewCell *hdr = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:5]];
                if (hdr && hdr.detailTextLabel) {
                    hdr.detailTextLabel.text = dt_scheduleDetailText();
                }
                NSArray *paths = @[
                    [NSIndexPath indexPathForRow:1 inSection:5],
                    [NSIndexPath indexPathForRow:2 inSection:5],
                ];
                [tv beginUpdates];
                if (on) {
                    [tv insertRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
                } else {
                    [tv deleteRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationFade];
                }
                [tv endUpdates];
            }
            break;
        }
        case kTagSwitchShakeToDisable:
            gModel.shakeToDisable = on;
            dt_saveBoolKey(kDTKeyShakeToDisable, on);
            break;
        case kTagSwitchDisableDuringCalls:
            gModel.disableDuringCalls = on;
            dt_saveBoolKey(kDTKeyDisableDuringCalls, on);
            break;
        case kTagSwitchNightShift:
            gModel.autoNightShift = on;
            dt_saveBoolKey(kDTKeyAutoNightShift, on);
            break;
        default: break;
    }
    dt_updateHeaderSubtitle(self);
}

static void dt_autoEnableFromPrefs(id self) {
    if (dt_readLiveActive()) return;
    gModel.enabled = YES;
    if (gPrefsStateToken >= 0) notify_set_state(gPrefsStateToken, 1);
    notify_post(kDTNotifyEnable);
    dt_syncVisibleCellsInPlace(self);
}

static void dt_segmentChanged(id self, SEL _cmd, UISegmentedControl *sender) {
    (void)_cmd;
    if (sender.tag == kTagSegShiftInterval) {
        static const NSInteger kIntervals[4] = {15, 30, 60, 120};
        NSInteger idx = sender.selectedSegmentIndex;
        if (idx >= 0 && idx < 4) {
            gModel.pixelShiftInterval = kIntervals[idx];
            dt_saveIntKey(kDTKeyPixelShiftInterval, gModel.pixelShiftInterval);
        }
    } else if (sender.tag == kTagSegTintMode) {
        gModel.tintMode = sender.selectedSegmentIndex;
        BOOL restoredIntensity = NO;
        if (gModel.tintMode != DTTintModeOff && (!isfinite(gModel.tintIntensity) || gModel.tintIntensity <= 0.001)) {
            gModel.tintIntensity = 0.50;
            restoredIntensity = YES;
        }
        CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
        if (domain) {
            dt_writeInt(domain, kDTKeyTintMode, gModel.tintMode);
            if (restoredIntensity) {
                dt_writeDouble(domain, kDTKeyTintIntensity, gModel.tintIntensity);
            }
            CFRelease(domain);
            dt_requestPrefsFlush(YES);
        }
        if (gModel.tintMode != DTTintModeOff) {
            dt_autoEnableFromPrefs(self);
        }
        dt_applyTintSegmentStyle(sender, gModel.tintMode);
        UITableView *tv = objc_getAssociatedObject(self, &kTableViewKey);
        UITableViewCell *c = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:3]];
        if (c) {
            if (restoredIntensity) {
                NSString *pct = [NSString stringWithFormat:dt_str("%d%%"), (int)llround(gModel.tintIntensity * 100.0)];
                UILabel *vLbl = [c.contentView viewWithTag:901];
                if (vLbl) vLbl.text = pct;
                for (UIView *sub in c.contentView.subviews) {
                    if ([sub isKindOfClass:[UISlider class]]) {
                        UISlider *sl = (UISlider *)sub;
                        sl.value = (float)gModel.tintIntensity;
                        sl.accessibilityValue = pct;
                        break;
                    }
                }
            }
            dt_applyCellEnabledState(c, gModel.tintMode != DTTintModeOff);
        }
    }
    dt_updateHeaderSubtitle(self);
}

static void dt_sliderChanged(id self, SEL _cmd, UISlider *sender) {
    (void)_cmd;
    gLastSliderTouchTime = CFAbsoluteTimeGetCurrent();
    gLastSliderTag = sender.tag;
    UITableViewCell *cell = nil;
    UIView *v = sender.superview;
    while (v && ![v isKindOfClass:[UITableViewCell class]]) v = v.superview;
    if ([v isKindOfClass:[UITableViewCell class]]) cell = (UITableViewCell *)v;
    UILabel *valLabel = [cell.contentView viewWithTag:901];

    if (sender.tag == kTagSliderExtraDim) {
        gModel.extraDimAmount = (double)sender.value;
        BOOL willAutoEnable = (gModel.extraDimAmount > 0.01 && !dt_readLiveActive());
        if (willAutoEnable) {
            CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
            if (domain) {
                dt_writeDouble(domain, kDTKeyExtraDimAmount, gModel.extraDimAmount);
                CFRelease(domain);
            }
            dt_requestPrefsFlush(YES);
            dt_autoEnableFromPrefs(self);
        } else {
            dt_saveDoubleKey(kDTKeyExtraDimAmount, gModel.extraDimAmount);
        }
        NSString *pct = [NSString stringWithFormat:dt_str("%d%%"), (int)llround(gModel.extraDimAmount * 100.0)];
        if (valLabel) valLabel.text = pct;
        sender.accessibilityValue = pct;
    } else if (sender.tag == kTagSliderTintIntensity) {
        gModel.tintIntensity = (double)sender.value;
        dt_saveDoubleKey(kDTKeyTintIntensity, gModel.tintIntensity);
        NSString *pct = [NSString stringWithFormat:dt_str("%d%%"), (int)llround(gModel.tintIntensity * 100.0)];
        if (valLabel) valLabel.text = pct;
        sender.accessibilityValue = pct;
    } else if (sender.tag == kTagSliderBrightnessThresh) {
        gModel.brightnessThreshold = (double)sender.value;
        dt_saveDoubleKey(kDTKeyBrightnessThreshold, gModel.brightnessThreshold);
        NSString *pct = [NSString stringWithFormat:dt_str("%d%%"), (int)llround(gModel.brightnessThreshold * 100.0)];
        if (valLabel) valLabel.text = pct;
        sender.accessibilityValue = pct;
    }
    dt_updateHeaderSubtitle(self);
}

static void dt_sliderTouchEnded(id self, SEL _cmd, UISlider *sender) {
    (void)_cmd;
    gLastSliderTouchTime = CFAbsoluteTimeGetCurrent();
    gLastSliderTag = sender.tag;
    dt_requestPrefsFlush(YES);
    if (gDeferredFooterResize) {
        gDeferredFooterResize = NO;
        UITableView *tv = objc_getAssociatedObject(self, &kTableViewKey);
        if (tv.window) {
            [tv beginUpdates];
            [tv endUpdates];
        }
    }
}

static void dt_datePickerChanged(id self, SEL _cmd, UIDatePicker *sender) {
    (void)_cmd;
    NSInteger mins = dt_minutesFromDate(sender.date);
    if (sender.tag == kTagPickerStart) {
        gModel.scheduleStartMinutes = mins;
        dt_saveIntKey(kDTKeyScheduleStartMinutes, mins);
    } else if (sender.tag == kTagPickerEnd) {
        gModel.scheduleEndMinutes = mins;
        dt_saveIntKey(kDTKeyScheduleEndMinutes, mins);
    }
    dt_updateHeaderSubtitle(self);
    UITableView *tv = objc_getAssociatedObject(self, &kTableViewKey);
    UITableViewCell *hdr = [tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:5]];
    if (hdr && hdr.detailTextLabel) {
        hdr.detailTextLabel.text = dt_scheduleDetailText();
    }
}

#pragma mark - UITableViewDataSource / Delegate

enum {
    kSecQuick = 0,
    kSecMesh,
    kSecShift,
    kSecDimTint,
    kSecTriggers,
    kSecSchedule,
    kSecApps,
    kSecReset,
    kSecCount
};

static BOOL dt_isDisplayZoomed(void) {
    UIScreen *screen = [UIScreen mainScreen];
    return fabs(screen.nativeScale - screen.scale) > 0.01;
}

static NSInteger dt_numberOfSections(id self, SEL _cmd, UITableView *tv) {
    (void)self; (void)_cmd; (void)tv;
    return kSecCount;
}

static NSInteger dt_numberOfRows(id self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    switch (section) {
        case kSecQuick:    return 4;
        case kSecMesh:     return 2;
        case kSecShift:    return 2;
        case kSecDimTint:  return 3;
        case kSecTriggers: return 4;
        case kSecSchedule: return gModel.scheduleEnabled ? 3 : 1;
        case kSecApps:     return 1;
        case kSecReset:    return 1;
        default:           return 0;
    }
}

static NSString *dt_titleForHeader(id self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    switch (section) {
        case kSecQuick:    return dt_str("Quick Control");
        case kSecMesh:     return dt_str("OLED Pixel Mesh");
        case kSecShift:    return dt_str("Pixel Shifting");
        case kSecDimTint:  return dt_str("Extra Dimming & Tint");
        case kSecTriggers: return dt_str("Auto Triggers");
        case kSecSchedule: return dt_str("Night Schedule");
        case kSecApps:     return dt_str("Per-App Rules");
        default:           return nil;
    }
}

static NSString *dt_titleForFooter(id self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    switch (section) {
        case kSecQuick:
            return dt_str("All changes apply live without respringing. Shake your iPhone twice to turn DimTarsier off immediately if the screen becomes too dark to read.");
        case kSecMesh: {
            NSString *base = dt_isDisplayZoomed()
                ? dt_str("Display Zoom is on, so iOS scales the screen and the mesh can no longer line up 1:1 with physical pixels. Expect moire or uneven texture. Switch to Standard in Settings > Display & Brightness > Display Zoom for the cleanest result.")
                : dt_str("Pure #000000 pixels switch off at 1:1 native OLED resolution while keeping colors accurate.");
            if (!dt_readLiveActive()) {
                return [base stringByAppendingString:dt_str(" DimTarsier is currently off; enable it above to preview mesh changes.")];
            }
            return base;
        }
        case kSecShift:
            return dt_str("Periodically shifts the pixel mesh by 1 physical pixel so the same OLED subpixels do not stay lit.");
        case kSecDimTint:
            return dt_str("Layers optional alpha dimming and a hardware RGB color filter beneath the pixel mesh. Pure black pixels stay completely off with no haze.");
        case kSecTriggers:
            return dt_str("Follow Night Shift uses its sunset to sunrise or custom schedule. Stacks cleanly with AdvancedBrightnessSlider when lowering brightness into Reduce White Point.");
        case kSecSchedule:
            return dt_str("Automatically enables DimTarsier during the selected hours, including overnight schedules.");
        case kSecApps:
            return dt_str("Off hides DimTarsier while an app is open. On forces it on. Toggling from Control Center or shaking overrides the rule until you leave the app. Rules pause on the Lock Screen.");
        case kSecReset: {
            NSString *ver = [dt_prefsBundle().infoDictionary objectForKey:dt_str("CFBundleShortVersionString")];
            if ([ver isKindOfClass:[NSString class]] && ver.length > 0) {
                return [NSString stringWithFormat:dt_str("DimTarsier v%@"), ver];
            }
            return dt_str("DimTarsier");
        }
        default:
            return nil;
    }
}

static UITableViewCell *dt_makeSwitchCell(id self, UITableView *tv, NSString *title, NSString *subtitle, NSInteger tag, BOOL isOn) {
    NSString *cid = subtitle ? dt_str("DTSwitchSubCell") : dt_str("DTSwitchCell");
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        UITableViewCellStyle st = subtitle ? UITableViewCellStyleSubtitle : UITableViewCellStyleDefault;
        cell = [[UITableViewCell alloc] initWithStyle:st reuseIdentifier:cid];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISwitch *sw = [[UISwitch alloc] init];
        sw.onTintColor = dt_accentColor();
        [sw addTarget:self action:sel_registerName("dtSwitchChanged:") forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
    }
    cell.textLabel.text = title;
    if (subtitle) {
        cell.detailTextLabel.text = subtitle;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    }
    UISwitch *sw = (UISwitch *)cell.accessoryView;
    sw.tag = tag;
    sw.on = isOn;
    return cell;
}

static void dt_applyCellEnabledState(UITableViewCell *cell, BOOL enabled) {
    cell.userInteractionEnabled = enabled;
    cell.contentView.alpha = enabled ? 1.0 : 0.42;
    for (UIView *sub in cell.contentView.subviews) {
        if ([sub isKindOfClass:[UIControl class]]) {
            ((UIControl *)sub).enabled = enabled;
        }
    }
    if (cell.accessoryView) {
        cell.accessoryView.alpha = enabled ? 1.0 : 0.42;
        if ([cell.accessoryView isKindOfClass:[UIControl class]]) {
            ((UIControl *)cell.accessoryView).enabled = enabled;
        }
    }
}

static UITableViewCell *dt_makeSliderCell(id self, UITableView *tv, NSString *title, NSInteger tag, float minV, float maxV, float val) {
    NSString *cid = dt_str("DTSliderCell");
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        UILabel *tLbl = [[UILabel alloc] init];
        tLbl.tag = 900;
        tLbl.translatesAutoresizingMaskIntoConstraints = NO;
        tLbl.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
        tLbl.textColor = [UIColor labelColor];
        tLbl.isAccessibilityElement = NO;

        UILabel *vLbl = [[UILabel alloc] init];
        vLbl.tag = 901;
        vLbl.translatesAutoresizingMaskIntoConstraints = NO;
        vLbl.font = [UIFont monospacedDigitSystemFontOfSize:15 weight:UIFontWeightMedium];
        vLbl.textColor = [UIColor secondaryLabelColor];
        vLbl.textAlignment = NSTextAlignmentRight;
        vLbl.isAccessibilityElement = NO;

        UISlider *sl = [[UISlider alloc] init];
        sl.translatesAutoresizingMaskIntoConstraints = NO;
        sl.minimumTrackTintColor = dt_accentColor();
        [sl addTarget:self action:sel_registerName("dtSliderChanged:") forControlEvents:UIControlEventValueChanged];
        [sl addTarget:self
               action:sel_registerName("dtSliderTouchEnded:")
     forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];

        [cell.contentView addSubview:tLbl];
        [cell.contentView addSubview:vLbl];
        [cell.contentView addSubview:sl];

        [NSLayoutConstraint activateConstraints:@[
            [tLbl.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:11],
            [tLbl.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],

            [vLbl.centerYAnchor constraintEqualToAnchor:tLbl.centerYAnchor],
            [vLbl.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [vLbl.leadingAnchor constraintGreaterThanOrEqualToAnchor:tLbl.trailingAnchor constant:8],

            [sl.topAnchor constraintEqualToAnchor:tLbl.bottomAnchor constant:6],
            [sl.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [sl.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [sl.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        ]];
    }
    UILabel *tLbl = [cell.contentView viewWithTag:900];
    UILabel *vLbl = [cell.contentView viewWithTag:901];
    UISlider *sl = nil;
    for (UIView *sub in cell.contentView.subviews) {
        if ([sub isKindOfClass:[UISlider class]]) {
            sl = (UISlider *)sub;
            break;
        }
    }
    tLbl.text = title;
    NSString *pct = [NSString stringWithFormat:dt_str("%d%%"), (int)llround((double)val * 100.0)];
    vLbl.text = pct;
    if (sl) {
        sl.tag = tag;
        sl.minimumValue = minV;
        sl.maximumValue = maxV;
        sl.value = val;
        sl.accessibilityLabel = title;
        sl.accessibilityValue = pct;
    }
    return cell;
}

static UITableViewCell *dt_makeSegmentCell(id self, UITableView *tv, NSString *title, NSArray<NSString *> *items, NSInteger tag, NSInteger selectedIdx) {
    NSString *cid = [NSString stringWithFormat:dt_str("DTSegCell_%ld"), (long)tag];
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        UILabel *tLbl = [[UILabel alloc] init];
        tLbl.tag = 910;
        tLbl.translatesAutoresizingMaskIntoConstraints = NO;
        tLbl.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
        tLbl.textColor = [UIColor secondaryLabelColor];
        tLbl.isAccessibilityElement = NO;

        UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:items];
        seg.translatesAutoresizingMaskIntoConstraints = NO;
        seg.tag = tag;
        [seg addTarget:self action:sel_registerName("dtSegmentChanged:") forControlEvents:UIControlEventValueChanged];

        [cell.contentView addSubview:tLbl];
        [cell.contentView addSubview:seg];

        [NSLayoutConstraint activateConstraints:@[
            [tLbl.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
            [tLbl.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [tLbl.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],

            [seg.topAnchor constraintEqualToAnchor:tLbl.bottomAnchor constant:8],
            [seg.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [seg.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [seg.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12],
            [seg.heightAnchor constraintEqualToConstant:32],
        ]];
    }
    UILabel *tLbl = [cell.contentView viewWithTag:910];
    if (tLbl) tLbl.text = title;
    for (UIView *sub in cell.contentView.subviews) {
        if ([sub isKindOfClass:[UISegmentedControl class]]) {
            UISegmentedControl *seg = (UISegmentedControl *)sub;
            seg.tag = tag;
            seg.selectedSegmentIndex = selectedIdx;
            seg.accessibilityLabel = title;
            break;
        }
    }
    return cell;
}

static UITableViewCell *dt_makeTimePickerCell(id self, UITableView *tv, NSString *title, NSInteger tag, NSInteger minutes) {
    NSString *cid = dt_str("DTTimePickerCell");
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;

        UILabel *lbl = [[UILabel alloc] init];
        lbl.tag = 920;
        lbl.translatesAutoresizingMaskIntoConstraints = NO;
        lbl.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
        lbl.textColor = [UIColor labelColor];
        lbl.isAccessibilityElement = NO;

        UIDatePicker *picker = [[UIDatePicker alloc] init];
        picker.translatesAutoresizingMaskIntoConstraints = NO;
        picker.datePickerMode = UIDatePickerModeTime;
        if (@available(iOS 14.0, *)) {
            picker.preferredDatePickerStyle = UIDatePickerStyleCompact;
        }
        picker.tintColor = dt_accentColor();
        [picker addTarget:self action:sel_registerName("dtDatePickerChanged:") forControlEvents:UIControlEventValueChanged];

        [cell.contentView addSubview:lbl];
        [cell.contentView addSubview:picker];

        [NSLayoutConstraint activateConstraints:@[
            [cell.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:48.0],
            [lbl.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16.0],
            [lbl.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [picker.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16.0],
            [picker.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [picker.leadingAnchor constraintGreaterThanOrEqualToAnchor:lbl.trailingAnchor constant:12.0],
        ]];
    }
    UILabel *lbl = [cell.contentView viewWithTag:920];
    if (lbl) lbl.text = title;
    for (UIView *sub in cell.contentView.subviews) {
        if ([sub isKindOfClass:[UIDatePicker class]]) {
            UIDatePicker *picker = (UIDatePicker *)sub;
            picker.tag = tag;
            picker.date = dt_dateFromMinutes(minutes);
            picker.accessibilityLabel = title;
            break;
        }
    }
    return cell;
}

static UITableViewCell *dt_cellForRow(id self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath) {
    (void)_cmd;
    NSInteger sec = indexPath.section;
    NSInteger row = indexPath.row;

    if (sec == kSecQuick) {
        if (row == 0) return dt_makeSwitchCell(self, tv, dt_str("Enable DimTarsier"), nil, kTagSwitchEnabled, dt_readLiveActive());
        if (row == 1) return dt_makeSwitchCell(self, tv, dt_str("Clean Screenshots"), nil, kTagSwitchCleanScreenshots, gModel.cleanScreenshots);
        if (row == 2) return dt_makeSwitchCell(self, tv, dt_str("Disable During Calls"), nil, kTagSwitchDisableDuringCalls, gModel.disableDuringCalls);
        return dt_makeSwitchCell(self, tv, dt_str("Shake to Disable"), nil, kTagSwitchShakeToDisable, gModel.shakeToDisable);
    }

    if (sec == kSecMesh) {
        NSString *cid = dt_str("DTDisclosureCell");
        UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cid];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        if (row == 0) {
            cell.textLabel.text = dt_str("Mesh Pattern");
            cell.detailTextLabel.text = dt_str(dt_patternShortName(gModel.meshPattern));
        } else {
            cell.textLabel.text = dt_str("CC Cycle Patterns");
            NSInteger count = dt_countCCMeshCycleMask(gModel.ccMeshCycleMask);
            cell.detailTextLabel.text = (count == DT_MESH_PATTERN_COUNT)
                ? [NSString stringWithFormat:dt_str("All (%ld)"), (long)count]
                : [NSString stringWithFormat:dt_str("%ld selected"), (long)count];
        }
        return cell;
    }

    if (sec == kSecShift) {
        if (row == 0) return dt_makeSwitchCell(self, tv, dt_str("Enable Pixel Shift"), nil, kTagSwitchPixelShift, gModel.pixelShiftEnabled);
        NSInteger idx = 2;
        if (gModel.pixelShiftInterval <= 15) idx = 0;
        else if (gModel.pixelShiftInterval <= 30) idx = 1;
        else if (gModel.pixelShiftInterval <= 60) idx = 2;
        else idx = 3;
        UITableViewCell *c = dt_makeSegmentCell(self, tv, dt_str("Shift Interval"),
                                                @[dt_str("15s"), dt_str("30s"), dt_str("60s"), dt_str("120s")],
                                                kTagSegShiftInterval, idx);
        dt_applyCellEnabledState(c, gModel.pixelShiftEnabled && gModel.meshPattern != DTMeshPatternNone);
        return c;
    }

    if (sec == kSecDimTint) {
        if (row == 0) {
            UITableViewCell *c = dt_makeSliderCell(self, tv, dt_str("Extra Dimming"), kTagSliderExtraDim, 0.0f, 0.85f, (float)gModel.extraDimAmount);
            dt_applyCellEnabledState(c, YES);
            return c;
        }
        if (row == 1) {
            NSInteger idx = gModel.tintMode;
            if (idx < 0 || idx > 3) idx = 0;
            UITableViewCell *c = dt_makeSegmentCell(self, tv, dt_str("Color Filter"),
                                                    @[dt_str("Off"), dt_str("Warm"), dt_str("Amber"), dt_str("Red")],
                                                    kTagSegTintMode, idx);
            for (UIView *sub in c.contentView.subviews) {
                if ([sub isKindOfClass:[UISegmentedControl class]]) {
                    dt_applyTintSegmentStyle((UISegmentedControl *)sub, idx);
                    break;
                }
            }
            return c;
        }
        UITableViewCell *c = dt_makeSliderCell(self, tv, dt_str("Tint Strength"), kTagSliderTintIntensity, 0.0f, 1.0f, (float)gModel.tintIntensity);
        dt_applyCellEnabledState(c, gModel.tintMode != DTTintModeOff);
        return c;
    }

    if (sec == kSecTriggers) {
        switch (row) {
            case 0: return dt_makeSwitchCell(self, tv, dt_str("Auto on Low Brightness"), nil, kTagSwitchAutoBrightness, gModel.autoBrightnessEnabled);
            case 1: {
                UITableViewCell *c = dt_makeSliderCell(self, tv, dt_str("Brightness Threshold"), kTagSliderBrightnessThresh, 0.0f, 0.50f, (float)gModel.brightnessThreshold);
                dt_applyCellEnabledState(c, gModel.autoBrightnessEnabled);
                return c;
            }
            case 2:
                return dt_makeSwitchCell(self, tv, dt_str("Auto with Reduce White Point"), dt_str("Compatible with AdvancedBrightnessSlider"), kTagSwitchAutoRWP, gModel.autoReduceWhitePoint);
            default:
                return dt_makeSwitchCell(self, tv, dt_str("Follow Night Shift"), dt_str("On whenever Night Shift is active"), kTagSwitchNightShift, gModel.autoNightShift);
        }
    }

    if (sec == kSecApps) {
        NSString *cid = dt_str("DTDisclosureCell");
        UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cid];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        }
        cell.textLabel.text = dt_str("App Rules");
        cell.detailTextLabel.text = (gModel.appRuleCount > 0)
            ? [NSString stringWithFormat:dt_str("%ld configured"), (long)gModel.appRuleCount]
            : dt_str("None");
        return cell;
    }

    if (sec == kSecSchedule) {
        if (row == 0) {
            return dt_makeSwitchCell(self, tv, dt_str("Scheduled"), dt_scheduleDetailText(), kTagSwitchSchedule, gModel.scheduleEnabled);
        }
        if (row == 1) {
            return dt_makeTimePickerCell(self, tv, dt_str("From"), kTagPickerStart, gModel.scheduleStartMinutes);
        }
        return dt_makeTimePickerCell(self, tv, dt_str("To"), kTagPickerEnd, gModel.scheduleEndMinutes);
    }

    // kSecReset
    NSString *rcid = dt_str("DTResetCell");
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:rcid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:rcid];
        cell.textLabel.textAlignment = NSTextAlignmentCenter;
    }
    if (gResetConfirmState == 1) {
        cell.textLabel.text = dt_str("Tap Again to Confirm Reset");
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    } else if (gResetConfirmState == 2) {
        cell.textLabel.text = dt_str("Defaults Restored");
        cell.textLabel.textColor = dt_accentColor();
        cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    } else {
        cell.textLabel.text = dt_str("Reset to Defaults");
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    }
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    return cell;
}

static void dt_resetTimeoutOnMain(void *ctx) {
    uint64_t gen = (uint64_t)(uintptr_t)ctx;
    @autoreleasepool {
        if (gen != gResetGen) return;
        gResetConfirmState = 0;
        UIViewController *vc = gActivePrefsController;
        if (!vc) return;
        UITableView *tv = objc_getAssociatedObject(vc, &kTableViewKey);
        [tv reloadSections:[NSIndexSet indexSetWithIndex:kSecReset] withRowAnimation:UITableViewRowAnimationNone];
    }
}

static void dt_didSelectRow(UIViewController *self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath) {
    (void)_cmd;
    [tv deselectRowAtIndexPath:indexPath animated:YES];

    if (indexPath.section == kSecMesh) {
        Class targetCls = (indexPath.row == 0) ? gMeshPickerVCClass : gCCPatternsVCClass;
        if (targetCls && self.navigationController) {
            UIViewController *vc = [[targetCls alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
        return;
    }

    if (indexPath.section == kSecApps) {
        if (gAppRulesVCClass && self.navigationController) {
            UIViewController *vc = [[gAppRulesVCClass alloc] init];
            [self.navigationController pushViewController:vc animated:YES];
        }
        return;
    }

    if (indexPath.section == kSecReset) {
        if (gResetConfirmState != 1) {
            gResetConfirmState = 1;
            gResetGen++;
            uint64_t gen = gResetGen;
            [tv reloadSections:[NSIndexSet indexSetWithIndex:kSecReset] withRowAnimation:UITableViewRowAnimationNone];
            dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                             dispatch_get_main_queue(),
                             (void *)(uintptr_t)gen,
                             dt_resetTimeoutOnMain);
        } else {
            gResetConfirmState = 2;
            gResetGen++;
            uint64_t gen = gResetGen;
            dt_loadDefaultsIntoModel();
            if (gPrefsStateToken >= 0) notify_set_state(gPrefsStateToken, 0);
            dt_savePrefsModel();
            dt_updateHeaderSubtitle(self);
            [tv reloadData];
            dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)),
                             dispatch_get_main_queue(),
                             (void *)(uintptr_t)gen,
                             dt_resetTimeoutOnMain);
        }
    }
}

static void dt_viewDidLoad(UIViewController *self, SEL _cmd) {
    struct objc_super sup = { self, gPSViewControllerClass };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, _cmd);

    gActivePrefsController = self;
    self.title = dt_str("DimTarsier");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    dt_loadPrefsModel();

    UITableView *tv = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.dataSource = (id<UITableViewDataSource>)self;
    tv.delegate = (id<UITableViewDelegate>)self;
    tv.tableHeaderView = dt_buildHeaderView(self);
    [self.view addSubview:tv];
    objc_setAssociatedObject(self, &kTableViewKey, tv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    dt_updateHeaderSubtitle(self);
}

static void dt_viewWillAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    struct objc_super sup = { self, gPSViewControllerClass };
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, _cmd, animated);
    gActivePrefsController = self;
    dt_loadPrefsModel();
    dt_updateHeaderSubtitle(self);
    dt_syncVisibleCellsInPlace(self);
}

static void dt_viewWillDisappear(UIViewController *self, SEL _cmd, BOOL animated) {
    struct objc_super sup = { self, gPSViewControllerClass };
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, _cmd, animated);
    if (gPrefsFlushPending) {
        dt_requestPrefsFlush(YES);
    }
    if (gResetConfirmState != 0) {
        gResetConfirmState = 0;
        gResetGen++;
        UITableView *tv = objc_getAssociatedObject(self, &kTableViewKey);
        [tv reloadSections:[NSIndexSet indexSetWithIndex:kSecReset] withRowAnimation:UITableViewRowAnimationNone];
    }
}

#pragma mark - Per-App Rules Controller

static char kAppsAllKey;
static char kAppsFilteredKey;
static char kAppsTableKey;
static char kAppsIconCacheKey;
static char kAppsIconLoadingKey;
static char kAppsRulesKey;
static char kSegBundleIDKey;

// Entries are @[displayName, bundleID]
static NSInteger dt_appEntryCompare(id a, id b, void *ctx) {
    NSDictionary *rules = (__bridge NSDictionary *)ctx;
    NSArray *ea = (NSArray *)a;
    NSArray *eb = (NSArray *)b;
    BOOL ra = (rules[ea[1]] != nil);
    BOOL rb = (rules[eb[1]] != nil);
    if (ra != rb) return ra ? NSOrderedAscending : NSOrderedDescending;
    return [(NSString *)ea[0] localizedCaseInsensitiveCompare:(NSString *)eb[0]];
}

static NSArray *dt_loadInstalledApps(NSDictionary *rules) {
    Class wsCls = objc_getClass("LSApplicationWorkspace");
    SEL selDefault = sel_registerName("defaultWorkspace");
    if (!wsCls || ![wsCls respondsToSelector:selDefault]) return @[];
    id ws = ((id (*)(id, SEL))objc_msgSend)(wsCls, selDefault);
    SEL selAll = sel_registerName("allInstalledApplications");
    if (![ws respondsToSelector:selAll]) selAll = sel_registerName("allApplications");
    if (![ws respondsToSelector:selAll]) return @[];
    NSArray *proxies = ((id (*)(id, SEL))objc_msgSend)(ws, selAll);

    NSString *kUser = dt_str("User");
    NSString *kSystem = dt_str("System");
    NSString *kHidden = dt_str("hidden");
    SEL selType = sel_registerName("applicationType");
    SEL selTags = sel_registerName("appTags");
    SEL selProhibited = sel_registerName("isLaunchProhibited");
    SEL selBundleID = sel_registerName("bundleIdentifier");
    SEL selName = sel_registerName("localizedName");

    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (id proxy in proxies) {
        if (![proxy respondsToSelector:selBundleID]) continue;
        NSString *bid = ((id (*)(id, SEL))objc_msgSend)(proxy, selBundleID);
        if (bid.length == 0 || [seen containsObject:bid]) continue;
        if ([proxy respondsToSelector:selType]) {
            NSString *type = ((id (*)(id, SEL))objc_msgSend)(proxy, selType);
            if (![type isEqualToString:kUser] && ![type isEqualToString:kSystem]) continue;
        }
        if ([proxy respondsToSelector:selTags]) {
            NSArray *tags = ((id (*)(id, SEL))objc_msgSend)(proxy, selTags);
            if ([tags isKindOfClass:[NSArray class]] && [tags containsObject:kHidden]) continue;
        }
        if ([proxy respondsToSelector:selProhibited] && ((BOOL (*)(id, SEL))objc_msgSend)(proxy, selProhibited)) continue;
        NSString *name = [proxy respondsToSelector:selName] ? ((id (*)(id, SEL))objc_msgSend)(proxy, selName) : nil;
        if (name.length == 0) name = bid;
        [seen addObject:bid];
        [out addObject:@[name, bid]];
    }
    // Preserve rules for uninstalled or offloaded apps so every configured rule remains visible
    for (id key in rules) {
        if (![key isKindOfClass:[NSString class]]) continue;
        NSString *bid = (NSString *)key;
        if (bid.length == 0 || [seen containsObject:bid]) continue;
        id val = rules[bid];
        if (![val isKindOfClass:[NSNumber class]]) continue;
        NSInteger r = [(NSNumber *)val integerValue];
        if (r != DTAppRuleOff && r != DTAppRuleOn) continue;
        [seen addObject:bid];
        [out addObject:@[bid, bid]];
    }
    return [out sortedArrayUsingFunction:dt_appEntryCompare context:(__bridge void *)rules];
}

static UIImage *dt_appIconPlaceholder(void) {
    static UIImage *placeholder = nil;
    if (placeholder) return placeholder;
    CGFloat pt = 29.0;
    CGFloat scale = [UIScreen mainScreen].scale;
    if (scale < 1.0) scale = 2.0;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(pt, pt), NO, scale);
    UIBezierPath *p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, pt, pt) cornerRadius:6.5];
    [[UIColor colorWithWhite:0.5 alpha:0.12] setFill];
    [p fill];
    placeholder = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return placeholder;
}

static void dt_requestIconForBundleID(UIViewController *self, NSString *bid) {
    if (bid.length == 0) return;
    NSMutableSet *loading = objc_getAssociatedObject(self, &kAppsIconLoadingKey);
    if (!loading || [loading containsObject:bid]) return;
    [loading addObject:bid];

    if (!gAppIconQueue) {
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
        gAppIconQueue = dispatch_queue_create("com.tb.dimtarsier.appicons", attr);
    }
    CGFloat scale = [UIScreen mainScreen].scale;
    if (scale < 1.0) scale = 2.0;
    __weak UIViewController *weakSelf = self;
    NSString *bidCopy = [bid copy];
    dispatch_async(gAppIconQueue ?: dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (!weakSelf) return;
        UIImage *decoded = nil;
        SEL sel = sel_registerName("_applicationIconImageForBundleIdentifier:format:scale:");
        if ([UIImage respondsToSelector:sel]) {
            decoded = ((id (*)(id, SEL, id, int, CGFloat))objc_msgSend)([UIImage class], sel, bidCopy, 0, scale);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSMutableSet *inFlight = objc_getAssociatedObject(strongSelf, &kAppsIconLoadingKey);
            [inFlight removeObject:bidCopy];
            NSMutableDictionary *cache = objc_getAssociatedObject(strongSelf, &kAppsIconCacheKey);
            if (cache) {
                cache[bidCopy] = decoded ? (id)decoded : (id)[NSNull null];
            }
            if (!decoded) return;
            UITableView *tv = objc_getAssociatedObject(strongSelf, &kAppsTableKey);
            for (UITableViewCell *visCell in tv.visibleCells) {
                UIView *acc = visCell.accessoryView;
                NSString *cellBid = acc ? objc_getAssociatedObject(acc, &kSegBundleIDKey) : nil;
                if (cellBid && [cellBid isEqualToString:bidCopy]) {
                    visCell.imageView.image = decoded;
                    [visCell setNeedsLayout];
                    break;
                }
            }
        });
    });
}

static void dt_saveAppRules(NSDictionary *rules) {
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, kDTKeyAppRules, kCFStringEncodingUTF8);
    if (domain && key) {
        CFPreferencesSetAppValue(key, (__bridge CFDictionaryRef)rules, domain);
    }
    if (key) CFRelease(key);
    if (domain) CFRelease(domain);
    gModel.appRuleCount = (NSInteger)rules.count;
    dt_requestPrefsFlush(YES);
}

static void dt_apps_applyFilter(UIViewController *self, NSString *query) {
    NSArray *all = objc_getAssociatedObject(self, &kAppsAllKey);
    NSString *trimmed = query ? [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
    NSArray *filtered = all;
    if (trimmed.length > 0 && all) {
        NSMutableArray *m = [NSMutableArray array];
        for (NSArray *entry in all) {
            NSString *name = entry[0];
            NSString *bid = entry[1];
            if ([name localizedCaseInsensitiveContainsString:trimmed] || [bid localizedCaseInsensitiveContainsString:trimmed]) {
                [m addObject:entry];
            }
        }
        filtered = m;
    }
    objc_setAssociatedObject(self, &kAppsFilteredKey, filtered, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UITableView *tv = objc_getAssociatedObject(self, &kAppsTableKey);
    if (all && filtered.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = (trimmed.length > 0) ? dt_str("No Matching Apps") : dt_str("No Apps Found");
        empty.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
        empty.textColor = [UIColor secondaryLabelColor];
        empty.textAlignment = NSTextAlignmentCenter;
        tv.backgroundView = empty;
    } else if (all) {
        tv.backgroundView = nil;
    }
    [tv reloadData];
}

static void dt_apps_updateClearButton(UIViewController *self) {
    NSDictionary *rules = objc_getAssociatedObject(self, &kAppsRulesKey);
    self.navigationItem.rightBarButtonItem.enabled = (rules.count > 0);
}

static void dt_apps_clearAll(UIViewController *self, SEL _cmd, id sender) {
    (void)_cmd; (void)sender;
    NSMutableDictionary *rules = objc_getAssociatedObject(self, &kAppsRulesKey);
    if (!rules || rules.count == 0) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:dt_str("Clear All App Rules?")
                                                                   message:dt_str("This resets every per-app override back to Auto.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:dt_str("Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:dt_str("Clear All")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        [rules removeAllObjects];
        dt_saveAppRules(rules);
        dt_apps_updateClearButton(self);
        NSArray *all = objc_getAssociatedObject(self, &kAppsAllKey);
        if (all) {
            NSArray *resorted = [all sortedArrayUsingFunction:dt_appEntryCompare context:(__bridge void *)rules];
            objc_setAssociatedObject(self, &kAppsAllKey, resorted, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        UITableView *tv = objc_getAssociatedObject(self, &kAppsTableKey);
        UISearchBar *search = [tv.tableHeaderView isKindOfClass:[UISearchBar class]] ? (UISearchBar *)tv.tableHeaderView : nil;
        dt_apps_applyFilter(self, search.text);
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

static void dt_apps_viewDidLoad(UIViewController *self, SEL _cmd) {
    struct objc_super sup = { self, gPSViewControllerClass };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, _cmd);

    self.title = dt_str("App Rules");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:dt_str("Clear All")
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:sel_registerName("dtAppsClearAll:")];

    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    NSDictionary *stored = nil;
    if (domain) {
        CFPreferencesAppSynchronize(domain);
        stored = dt_readAppRules(domain);
        CFRelease(domain);
    }
    NSMutableDictionary *rules = stored ? [stored mutableCopy] : [NSMutableDictionary dictionary];
    objc_setAssociatedObject(self, &kAppsRulesKey, rules, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, &kAppsIconCacheKey, [NSMutableDictionary dictionary], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, &kAppsIconLoadingKey, [NSMutableSet set], OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    UITableView *tv = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.dataSource = (id<UITableViewDataSource>)self;
    tv.delegate = (id<UITableViewDelegate>)self;
    tv.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    tv.backgroundView = spinner;

    UISearchBar *search = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 56)];
    search.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    search.searchBarStyle = UISearchBarStyleMinimal;
    search.placeholder = dt_str("Search Apps");
    search.delegate = (id<UISearchBarDelegate>)self;
    search.autocapitalizationType = UITextAutocapitalizationTypeNone;
    search.autocorrectionType = UITextAutocorrectionTypeNo;
    tv.tableHeaderView = search;

    [self.view addSubview:tv];
    objc_setAssociatedObject(self, &kAppsTableKey, tv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dt_apps_updateClearButton(self);

    NSDictionary *rulesSnapshot = [rules copy];
    __weak UIViewController *weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *loaded = dt_loadInstalledApps(rulesSnapshot);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSArray *finalApps = loaded;
            NSDictionary *currentRules = objc_getAssociatedObject(strongSelf, &kAppsRulesKey);
            if (currentRules && ![currentRules isEqualToDictionary:rulesSnapshot]) {
                finalApps = [loaded sortedArrayUsingFunction:dt_appEntryCompare context:(__bridge void *)currentRules];
            }
            objc_setAssociatedObject(strongSelf, &kAppsAllKey, finalApps, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            UITableView *t = objc_getAssociatedObject(strongSelf, &kAppsTableKey);
            UISearchBar *sb = [t.tableHeaderView isKindOfClass:[UISearchBar class]] ? (UISearchBar *)t.tableHeaderView : nil;
            dt_apps_applyFilter(strongSelf, sb.text);
        });
    });
}

static NSInteger dt_apps_numberOfRows(UIViewController *self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)_cmd; (void)tv; (void)section;
    NSArray *filtered = objc_getAssociatedObject(self, &kAppsFilteredKey);
    return (NSInteger)filtered.count;
}

static NSString *dt_apps_titleForFooter(UIViewController *self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv; (void)section;
    return dt_str("Auto follows your normal settings and triggers. Off hides DimTarsier in that app. On forces it on.");
}

static UITableViewCell *dt_apps_cellForRow(UIViewController *self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath) {
    (void)_cmd;
    NSString *cid = dt_str("DTAppRuleCell");
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cid];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISegmentedControl *seg = [[UISegmentedControl alloc] initWithItems:@[dt_str("Auto"), dt_str("Off"), dt_str("On")]];
        seg.selectedSegmentTintColor = dt_accentColor();
        UIFont *segFont = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
        [seg setTitleTextAttributes:@{ NSFontAttributeName : segFont } forState:UIControlStateNormal];
        [seg setTitleTextAttributes:@{ NSFontAttributeName : segFont, NSForegroundColorAttributeName : [UIColor whiteColor] }
                           forState:UIControlStateSelected];
        seg.frame = CGRectMake(0, 0, 134.0, 28.0);
        [seg addTarget:self action:sel_registerName("dtAppRuleChanged:") forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = seg;
        cell.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }

    NSArray *filtered = objc_getAssociatedObject(self, &kAppsFilteredKey);
    NSArray *entry = (indexPath.row < (NSInteger)filtered.count) ? filtered[(NSUInteger)indexPath.row] : nil;
    NSString *name = entry[0];
    NSString *bid = entry[1];
    NSDictionary *rules = objc_getAssociatedObject(self, &kAppsRulesKey);
    id rawRule = bid ? rules[bid] : nil;
    NSInteger rule = [rawRule isKindOfClass:[NSNumber class]] ? [(NSNumber *)rawRule integerValue] : DTAppRuleDefault;
    if (rule != DTAppRuleOff && rule != DTAppRuleOn) rule = DTAppRuleDefault;

    cell.textLabel.text = name;
    cell.detailTextLabel.text = bid;
    NSMutableDictionary *iconCache = objc_getAssociatedObject(self, &kAppsIconCacheKey);
    id cachedIcon = bid ? iconCache[bid] : nil;
    if ([cachedIcon isKindOfClass:[UIImage class]]) {
        cell.imageView.image = (UIImage *)cachedIcon;
    } else {
        cell.imageView.image = dt_appIconPlaceholder();
        if (bid && !cachedIcon) {
            dt_requestIconForBundleID(self, bid);
        }
    }

    UISegmentedControl *seg = (UISegmentedControl *)cell.accessoryView;
    seg.selectedSegmentIndex = rule;
    seg.accessibilityLabel = name;
    objc_setAssociatedObject(seg, &kSegBundleIDKey, bid, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return cell;
}

static void dt_apps_ruleChanged(UIViewController *self, SEL _cmd, UISegmentedControl *sender) {
    (void)_cmd;
    NSString *bid = objc_getAssociatedObject(sender, &kSegBundleIDKey);
    NSMutableDictionary *rules = objc_getAssociatedObject(self, &kAppsRulesKey);
    if (bid.length == 0 || !rules) return;
    NSInteger rule = sender.selectedSegmentIndex;
    if (rule == DTAppRuleOff || rule == DTAppRuleOn) {
        rules[bid] = @(rule);
    } else {
        [rules removeObjectForKey:bid];
    }
    dt_saveAppRules(rules);
    dt_apps_updateClearButton(self);
}

static void dt_apps_searchTextChanged(UIViewController *self, SEL _cmd, UISearchBar *bar, NSString *text) {
    (void)_cmd; (void)bar;
    dt_apps_applyFilter(self, text);
}

static void dt_apps_searchButtonClicked(UIViewController *self, SEL _cmd, UISearchBar *bar) {
    (void)self; (void)_cmd;
    [bar resignFirstResponder];
}

static void dt_registerAppRulesController(void) {
    if (!gPSViewControllerClass || objc_getClass("DimTarsierAppRulesController")) return;
    Class cls = objc_allocateClassPair(gPSViewControllerClass, "DimTarsierAppRulesController", 0);
    if (!cls) return;
    class_addMethod(cls, @selector(viewDidLoad), (IMP)dt_apps_viewDidLoad, "v@:");
    class_addMethod(cls, @selector(tableView:numberOfRowsInSection:), (IMP)dt_apps_numberOfRows, "q@:@q");
    class_addMethod(cls, @selector(tableView:titleForFooterInSection:), (IMP)dt_apps_titleForFooter, "@@:@q");
    class_addMethod(cls, @selector(tableView:cellForRowAtIndexPath:), (IMP)dt_apps_cellForRow, "@@:@@");
    class_addMethod(cls, sel_registerName("dtAppRuleChanged:"), (IMP)dt_apps_ruleChanged, "v@:@");
    class_addMethod(cls, sel_registerName("dtAppsClearAll:"), (IMP)dt_apps_clearAll, "v@:@");
    class_addMethod(cls, @selector(searchBar:textDidChange:), (IMP)dt_apps_searchTextChanged, "v@:@@");
    class_addMethod(cls, @selector(searchBarSearchButtonClicked:), (IMP)dt_apps_searchButtonClicked, "v@:@");
    objc_registerClassPair(cls);
    gAppRulesVCClass = cls;
}

#pragma mark - Categorized Mesh Pattern Picker Controller

static void dt_meshpick_viewDidLoad(UIViewController *self, SEL _cmd) {
    struct objc_super sup = { self, gPSViewControllerClass };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, _cmd);

    self.title = dt_str("Mesh Pattern");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    gActiveMeshPickerController = self;
    dt_loadPrefsModel();

    UITableView *tv = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.dataSource = (id<UITableViewDataSource>)self;
    tv.delegate = (id<UITableViewDelegate>)self;
    [self.view addSubview:tv];
    objc_setAssociatedObject(self, &kMeshPickTableKey, tv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void dt_meshpick_viewWillAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    struct objc_super sup = { self, gPSViewControllerClass };
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, _cmd, animated);
    if ([objc_getAssociatedObject(self, &kMeshPickDidScrollKey) boolValue]) return;
    objc_setAssociatedObject(self, &kMeshPickDidScrollKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UITableView *tv = objc_getAssociatedObject(self, &kMeshPickTableKey);
    NSIndexPath *ip = dt_indexPathForMeshPattern(gModel.meshPattern);
    if (tv && ip) {
        [tv layoutIfNeeded];
        [tv scrollToRowAtIndexPath:ip atScrollPosition:UITableViewScrollPositionMiddle animated:NO];
    }
}

static NSInteger dt_meshpick_numberOfSections(UIViewController *self, SEL _cmd, UITableView *tv) {
    (void)self; (void)_cmd; (void)tv;
    return dt_meshCategoryCount();
}

static NSInteger dt_meshpick_numberOfRows(UIViewController *self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    return dt_meshCategoryRowCount(section);
}

static NSString *dt_meshpick_titleForHeader(UIViewController *self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    return dt_meshCategoryTitle(section);
}

static NSString *dt_meshpick_titleForFooter(UIViewController *self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    if (section != dt_meshCategoryCount() - 1) return nil;
    return dt_str("Ordered from lightest to darkest by percentage of OLED pixels switched off. Changes apply live.");
}

static UITableViewCell *dt_meshpick_cellForRow(UIViewController *self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath) {
    (void)self; (void)_cmd;
    NSString *cid = dt_str("DTMeshPickCell");
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cid];
        cell.tintColor = dt_accentColor();
        cell.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }
    NSInteger pat = dt_meshPatternAtSectionRow(indexPath.section, indexPath.row);
    cell.textLabel.text = dt_str(dt_patternShortName(pat));
    cell.detailTextLabel.text = dt_str(dt_patternDetail(pat));
    cell.imageView.image = dt_swatchImageForPattern(pat);
    cell.accessoryType = (gModel.meshPattern == pat) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

static void dt_meshpick_didSelectRow(UIViewController *self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath) {
    (void)self; (void)_cmd;
    [tv deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger pat = dt_meshPatternAtSectionRow(indexPath.section, indexPath.row);
    if (pat == gModel.meshPattern) return;
    gModel.meshPattern = pat;
    dt_saveIntKey(kDTKeyMeshPattern, pat);
    for (NSIndexPath *vis in tv.indexPathsForVisibleRows) {
        UITableViewCell *cell = [tv cellForRowAtIndexPath:vis];
        if (!cell) continue;
        NSInteger p = dt_meshPatternAtSectionRow(vis.section, vis.row);
        cell.accessoryType = (p == pat) ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    }
}

static void dt_registerMeshPickerController(void) {
    if (!gPSViewControllerClass || objc_getClass("DimTarsierMeshPickerController")) return;
    Class cls = objc_allocateClassPair(gPSViewControllerClass, "DimTarsierMeshPickerController", 0);
    if (!cls) return;
    class_addMethod(cls, @selector(viewDidLoad), (IMP)dt_meshpick_viewDidLoad, "v@:");
    class_addMethod(cls, @selector(viewWillAppear:), (IMP)dt_meshpick_viewWillAppear, "v@:B");
    class_addMethod(cls, @selector(numberOfSectionsInTableView:), (IMP)dt_meshpick_numberOfSections, "q@:@");
    class_addMethod(cls, @selector(tableView:numberOfRowsInSection:), (IMP)dt_meshpick_numberOfRows, "q@:@q");
    class_addMethod(cls, @selector(tableView:titleForHeaderInSection:), (IMP)dt_meshpick_titleForHeader, "@@:@q");
    class_addMethod(cls, @selector(tableView:titleForFooterInSection:), (IMP)dt_meshpick_titleForFooter, "@@:@q");
    class_addMethod(cls, @selector(tableView:cellForRowAtIndexPath:), (IMP)dt_meshpick_cellForRow, "@@:@@");
    class_addMethod(cls, @selector(tableView:didSelectRowAtIndexPath:), (IMP)dt_meshpick_didSelectRow, "v@:@@");
    objc_registerClassPair(cls);
    gMeshPickerVCClass = cls;
}

#pragma mark - CC Cycle Patterns Controller

static char kCCPatTableKey;

static void dt_ccpat_updateSelectAllButton(UIViewController *self) {
    NSInteger count = dt_countCCMeshCycleMask(gModel.ccMeshCycleMask);
    self.navigationItem.rightBarButtonItem.enabled = (count < DT_MESH_PATTERN_COUNT);
}

static void dt_ccpat_selectAll(UIViewController *self, SEL _cmd, id sender) {
    (void)_cmd; (void)sender;
    gModel.ccMeshCycleMask = dt_defaultCCMeshCycleMask();
    dt_saveIntKey(kDTKeyCCMeshCycleMask, gModel.ccMeshCycleMask);
    dt_ccpat_updateSelectAllButton(self);
    UITableView *tv = objc_getAssociatedObject(self, &kCCPatTableKey);
    [tv reloadData];
}

static void dt_ccpat_viewDidLoad(UIViewController *self, SEL _cmd) {
    struct objc_super sup = { self, gPSViewControllerClass };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, _cmd);

    self.title = dt_str("CC Cycle Patterns");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:dt_str("Select All")
                                                                              style:UIBarButtonItemStylePlain
                                                                             target:self
                                                                             action:sel_registerName("dtCCPatSelectAll:")];

    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (domain) {
        CFPreferencesAppSynchronize(domain);
        gModel.ccMeshCycleMask = dt_sanitizeCCMeshCycleMask(dt_readInt(domain, kDTKeyCCMeshCycleMask, dt_defaultCCMeshCycleMask()));
        CFRelease(domain);
    }

    UITableView *tv = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleInsetGrouped];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.dataSource = (id<UITableViewDataSource>)self;
    tv.delegate = (id<UITableViewDelegate>)self;
    [self.view addSubview:tv];
    objc_setAssociatedObject(self, &kCCPatTableKey, tv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dt_ccpat_updateSelectAllButton(self);
}

static NSInteger dt_ccpat_numberOfSections(UIViewController *self, SEL _cmd, UITableView *tv) {
    (void)self; (void)_cmd; (void)tv;
    return dt_meshCategoryCount();
}

static NSInteger dt_ccpat_numberOfRows(UIViewController *self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    return dt_meshCategoryRowCount(section);
}

static NSString *dt_ccpat_titleForHeader(UIViewController *self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    return dt_meshCategoryTitle(section);
}

static NSString *dt_ccpat_titleForFooter(UIViewController *self, SEL _cmd, UITableView *tv, NSInteger section) {
    (void)self; (void)_cmd; (void)tv;
    if (section != dt_meshCategoryCount() - 1) return nil;
    return dt_str("Choose which mesh patterns the Control Center long-press button cycles through. At least one pattern must stay selected.");
}

static UITableViewCell *dt_ccpat_cellForRow(UIViewController *self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath) {
    (void)self; (void)_cmd;
    NSString *cid = dt_str("DTCCPatCell");
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:cid];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cid];
        cell.tintColor = dt_accentColor();
        cell.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }
    NSInteger pat = dt_meshPatternAtSectionRow(indexPath.section, indexPath.row);
    BOOL checked = (gModel.ccMeshCycleMask & ((NSInteger)1 << pat)) != 0;
    cell.textLabel.text = dt_str(dt_patternShortName(pat));
    cell.detailTextLabel.text = dt_str(dt_patternDetail(pat));
    cell.imageView.image = dt_swatchImageForPattern(pat);
    cell.accessoryType = checked ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

static void dt_ccpat_didSelectRow(UIViewController *self, SEL _cmd, UITableView *tv, NSIndexPath *indexPath) {
    (void)self; (void)_cmd;
    [tv deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger pat = dt_meshPatternAtSectionRow(indexPath.section, indexPath.row);
    NSInteger bit = ((NSInteger)1 << pat);
    NSInteger nextMask = gModel.ccMeshCycleMask ^ bit;
    // Keep at least one pattern enabled
    if ((nextMask & dt_defaultCCMeshCycleMask()) == 0) {
        UINotificationFeedbackGenerator *fb = [[UINotificationFeedbackGenerator alloc] init];
        [fb notificationOccurred:UINotificationFeedbackTypeWarning];
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:dt_str("Keep One Pattern")
                                                                       message:dt_str("At least one pattern must stay enabled for the Control Center cycle button.")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:dt_str("OK") style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    gModel.ccMeshCycleMask = nextMask;
    dt_saveIntKey(kDTKeyCCMeshCycleMask, gModel.ccMeshCycleMask);
    dt_ccpat_updateSelectAllButton(self);
    [tv reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
}

static void dt_registerCCPatternsController(void) {
    if (!gPSViewControllerClass || objc_getClass("DimTarsierCCPatternsController")) return;
    Class cls = objc_allocateClassPair(gPSViewControllerClass, "DimTarsierCCPatternsController", 0);
    if (!cls) return;
    class_addMethod(cls, @selector(viewDidLoad), (IMP)dt_ccpat_viewDidLoad, "v@:");
    class_addMethod(cls, @selector(numberOfSectionsInTableView:), (IMP)dt_ccpat_numberOfSections, "q@:@");
    class_addMethod(cls, @selector(tableView:numberOfRowsInSection:), (IMP)dt_ccpat_numberOfRows, "q@:@q");
    class_addMethod(cls, @selector(tableView:titleForHeaderInSection:), (IMP)dt_ccpat_titleForHeader, "@@:@q");
    class_addMethod(cls, @selector(tableView:titleForFooterInSection:), (IMP)dt_ccpat_titleForFooter, "@@:@q");
    class_addMethod(cls, @selector(tableView:cellForRowAtIndexPath:), (IMP)dt_ccpat_cellForRow, "@@:@@");
    class_addMethod(cls, @selector(tableView:didSelectRowAtIndexPath:), (IMP)dt_ccpat_didSelectRow, "v@:@@");
    class_addMethod(cls, sel_registerName("dtCCPatSelectAll:"), (IMP)dt_ccpat_selectAll, "v@:@");
    objc_registerClassPair(cls);
    gCCPatternsVCClass = cls;
}

__attribute__((constructor))
static void dt_registerPreferenceController(void) {
    notify_register_check(kDTNotifyStateChanged, &gPrefsStateToken);

    CFStringRef stateNote = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyStateChanged, kCFStringEncodingUTF8);
    if (stateNote) {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            dt_prefsExternalStateChanged,
            stateNote,
            NULL,
            CFNotificationSuspensionBehaviorCoalesce
        );
        CFRelease(stateNote);
    }

    CFStringRef prefsNote = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyPrefsChanged, kCFStringEncodingUTF8);
    if (prefsNote) {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            dt_prefsExternalStateChanged,
            prefsNote,
            NULL,
            CFNotificationSuspensionBehaviorCoalesce
        );
        CFRelease(prefsNote);
    }

    gPSViewControllerClass = objc_getClass("PSViewController");
    if (!gPSViewControllerClass) return;

    dt_registerAppRulesController();
    dt_registerMeshPickerController();
    dt_registerCCPatternsController();

    if (objc_getClass("DimTarsierRootListController")) return;
    Class cls = objc_allocateClassPair(gPSViewControllerClass, "DimTarsierRootListController", 0);
    if (!cls) return;

    class_addMethod(cls, @selector(viewDidLoad), (IMP)dt_viewDidLoad, "v@:");
    class_addMethod(cls, @selector(viewWillAppear:), (IMP)dt_viewWillAppear, "v@:B");
    class_addMethod(cls, @selector(viewWillDisappear:), (IMP)dt_viewWillDisappear, "v@:B");
    class_addMethod(cls, sel_registerName("dtSwitchChanged:"), (IMP)dt_switchChanged, "v@:@");
    class_addMethod(cls, sel_registerName("dtSegmentChanged:"), (IMP)dt_segmentChanged, "v@:@");
    class_addMethod(cls, sel_registerName("dtSliderChanged:"), (IMP)dt_sliderChanged, "v@:@");
    class_addMethod(cls, sel_registerName("dtSliderTouchEnded:"), (IMP)dt_sliderTouchEnded, "v@:@");
    class_addMethod(cls, sel_registerName("dtDatePickerChanged:"), (IMP)dt_datePickerChanged, "v@:@");
    class_addMethod(cls, @selector(numberOfSectionsInTableView:), (IMP)dt_numberOfSections, "q@:@");
    class_addMethod(cls, @selector(tableView:numberOfRowsInSection:), (IMP)dt_numberOfRows, "q@:@q");
    class_addMethod(cls, @selector(tableView:titleForHeaderInSection:), (IMP)dt_titleForHeader, "@@:@q");
    class_addMethod(cls, @selector(tableView:titleForFooterInSection:), (IMP)dt_titleForFooter, "@@:@q");
    class_addMethod(cls, @selector(tableView:cellForRowAtIndexPath:), (IMP)dt_cellForRow, "@@:@@");
    class_addMethod(cls, @selector(tableView:didSelectRowAtIndexPath:), (IMP)dt_didSelectRow, "v@:@@");

    objc_registerClassPair(cls);
}
