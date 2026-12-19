// DimTarsierCCModule.m
// Expandable Control Center Toggle + Vertical Extra Dimming Slider & Tint Button
// Pure C functions + CFStringCreateWithCString (-fno-constant-cfstrings):
// ZERO Objective-C block literals and ZERO __CFConstantString literals
// for 100% arm64e PAC safety inside SpringBoard.

#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <notify.h>
#include <stdint.h>
#include <math.h>
#import "../DimTarsierShared.h"

static Class gCCButtonVCClass = Nil;
static Class gDTCCViewControllerClass = Nil;
static __weak id gActiveCCModuleInstance = nil;
static __weak UIViewController *gActiveCCViewController = nil;
static int gStateToken = -1;
static BOOL gCachedActive = NO;
static BOOL gStateInitialized = NO;
static BOOL gCCSliderFlushPending = NO;
static uint64_t gCCSliderFlushGen = 0;
static double gCCPendingDim = 0.0;
static void dtcc_flushSliderDim(void *ctx);

static char kSliderContainerKey;
static char kSliderKey;
static char kDimReadoutLblKey;
static char kTintColKey;
static char kTintBtnKey;
static char kTintLblKey;
static char kMeshBtnKey;
static char kMeshLblKey;
static char kIsExpandedKey;

static NSBundle *dtcc_moduleBundle(void) {
    static NSBundle *bundle = nil;
    if (!bundle) {
        // Static data address (no arm64e PAC signature bits) so dladdr() always resolves
        Dl_info info;
        if (dladdr((const void *)&kSliderKey, &info) && info.dli_fname) {
            NSString *path = [dt_str(info.dli_fname) stringByDeletingLastPathComponent];
            if (path.length > 0) {
                bundle = [NSBundle bundleWithPath:path];
            }
        }
        if (!bundle) {
            bundle = [NSBundle bundleWithPath:dt_str("/var/jb/Library/ControlCenter/Bundles/DimTarsierCCModule.bundle")];
        }
        if (!bundle) {
            bundle = [NSBundle bundleWithPath:dt_str("/Library/ControlCenter/Bundles/DimTarsierCCModule.bundle")];
        }
    }
    return bundle;
}

static UIColor *dtcc_accentColor(void) {
    // Warm amber-gold matching DimTarsier mascot (no teal)
    return [UIColor colorWithRed:0.91 green:0.63 blue:0.21 alpha:1.0];
}

static UIColor *dtcc_tintAccentColor(NSInteger tintMode) {
    switch (tintMode) {
        case DTTintModeWarm:  return [UIColor colorWithRed:0.96 green:0.68 blue:0.28 alpha:1.0];
        case DTTintModeAmber: return [UIColor colorWithRed:0.94 green:0.48 blue:0.10 alpha:1.0];
        case DTTintModeRed:   return [UIColor colorWithRed:0.86 green:0.22 blue:0.18 alpha:1.0];
        default:              return [UIColor colorWithWhite:0.10 alpha:0.58];
    }
}

static const char *dtcc_tintShortLabel(NSInteger tintMode) {
    switch (tintMode) {
        case DTTintModeWarm:  return "Warm";
        case DTTintModeAmber: return "Amber";
        case DTTintModeRed:   return "Red";
        default:              return "Tint Off";
    }
}

static UIImage *dtcc_loadTemplateIcon(void) {
    static UIImage *cached = nil;
    if (cached) return cached;

    NSBundle *bundle = dtcc_moduleBundle();
    UIImage *img = nil;
    if (bundle) {
        img = [UIImage imageNamed:dt_str("Icon") inBundle:bundle compatibleWithTraitCollection:nil];
        if (!img) {
            NSString *p3 = [bundle.bundlePath stringByAppendingPathComponent:dt_str("Icon@3x.png")];
            NSData *d3 = [NSData dataWithContentsOfFile:p3];
            if (d3) img = [UIImage imageWithData:d3 scale:3.0];
        }
        if (!img) {
            NSString *p2 = [bundle.bundlePath stringByAppendingPathComponent:dt_str("Icon@2x.png")];
            NSData *d2 = [NSData dataWithContentsOfFile:p2];
            if (d2) img = [UIImage imageWithData:d2 scale:2.0];
        }
    }
    if (img) {
        SEL selRender = sel_registerName("imageWithRenderingMode:");
        if ([img respondsToSelector:selRender]) {
            img = ((id (*)(id, SEL, NSInteger))objc_msgSend)(img, selRender, 2); // UIImageRenderingModeAlwaysTemplate
        }
        cached = img;
    }
    return img;
}

static UIImage *dtcc_loadSymbol(const char *symName, CGFloat ptSize) {
    SEL selSysImgCfg = sel_registerName("systemImageNamed:withConfiguration:");
    Class cfgCls = objc_getClass("UIImageSymbolConfiguration");
    SEL selCfg = sel_registerName("configurationWithPointSize:weight:");
    id cfg = nil;
    if (cfgCls && [cfgCls respondsToSelector:selCfg]) {
        cfg = ((id (*)(id, SEL, CGFloat, NSInteger))objc_msgSend)(cfgCls, selCfg, ptSize, 5);
    }
    UIImage *img = nil;
    if ([UIImage respondsToSelector:selSysImgCfg] && cfg) {
        img = ((id (*)(id, SEL, id, id))objc_msgSend)([UIImage class], selSysImgCfg, dt_str(symName), cfg);
    }
    if (!img) {
        SEL selSysImg = sel_registerName("systemImageNamed:");
        if ([UIImage respondsToSelector:selSysImg]) {
            img = ((id (*)(id, SEL, id))objc_msgSend)([UIImage class], selSysImg, dt_str(symName));
        }
    }
    if (img) {
        SEL selRender = sel_registerName("imageWithRenderingMode:");
        if ([img respondsToSelector:selRender]) {
            img = ((id (*)(id, SEL, NSInteger))objc_msgSend)(img, selRender, 2);
        }
    }
    return img;
}

static BOOL dtcc_readActiveState(void) {
    if (gStateToken >= 0) {
        uint64_t state = 0;
        if (notify_get_state(gStateToken, &state) == NOTIFY_STATUS_OK) {
            gCachedActive = (state != 0);
            gStateInitialized = YES;
            return gCachedActive;
        }
    }
    if (!gStateInitialized) {
        CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
        if (domain) {
            CFPreferencesAppSynchronize(domain);
            gCachedActive = dt_readBool(domain, kDTKeyEnabled, NO);
            CFRelease(domain);
        }
        gStateInitialized = YES;
    }
    return gCachedActive;
}

static const char *dtcc_meshShortLabel(NSInteger pattern) {
    return dt_meshPatternCompactLabel(pattern);
}

// Explicit target state: idempotent, so repeated requests never flip the state back
static void dtcc_requestActive(BOOL target) {
    gCachedActive = target;
    gStateInitialized = YES;
    if (gStateToken >= 0) {
        notify_set_state(gStateToken, target ? 1 : 0);
    }
    notify_post(target ? kDTNotifyEnable : kDTNotifyDisable);
}

static void dtcc_styleQuickButton(UIButton *btn, BOOL active, UIColor *activeBg) {
    if (!btn) return;
    if (active) {
        btn.backgroundColor = activeBg;
        btn.tintColor = [UIColor whiteColor];
        btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.28].CGColor;
    } else {
        btn.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.58];
        btn.tintColor = [UIColor colorWithWhite:1.0 alpha:0.88];
        btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    }
}

static void dtcc_lightHaptic(void) {
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [gen impactOccurred];
}

static NSString *dtcc_dimReadoutText(double dimAmount) {
    int pct = (int)llround(dimAmount * 100.0);
    if (pct <= 0) return dt_str("Dim Off");
    return [NSString stringWithFormat:dt_str("Dim %d%%"), pct];
}

static void dtcc_applyTintButtonUI(UIViewController *vc, NSInteger tint) {
    UIButton *tintBtn = objc_getAssociatedObject(vc, &kTintBtnKey);
    UILabel *tintLbl = objc_getAssociatedObject(vc, &kTintLblKey);
    NSString *tintText = dt_str(dtcc_tintShortLabel(tint));
    dtcc_styleQuickButton(tintBtn, (tint != DTTintModeOff), dtcc_tintAccentColor(tint));
    if (tintLbl) tintLbl.text = tintText;
    if (tintBtn) tintBtn.accessibilityValue = tintText;
}

static void dtcc_applyMeshButtonUI(UIViewController *vc, NSInteger mesh) {
    UIButton *meshBtn = objc_getAssociatedObject(vc, &kMeshBtnKey);
    UILabel *meshLbl = objc_getAssociatedObject(vc, &kMeshLblKey);
    NSString *meshText = dt_str(dtcc_meshShortLabel(mesh));
    dtcc_styleQuickButton(meshBtn, (mesh != DTMeshPatternNone), dtcc_accentColor());
    if (meshLbl) meshLbl.text = meshText;
    if (meshBtn) meshBtn.accessibilityValue = meshText;
}

static void dtcc_syncSelectedState(UIViewController *vc) {
    if (!vc) return;
    BOOL active = dtcc_readActiveState();
    SEL selSetSelected = sel_registerName("setSelected:");
    if ([vc respondsToSelector:selSetSelected]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(vc, selSetSelected, active);
    }
}

static void dtcc_syncVCState(UIViewController *vc) {
    if (!vc) return;
    dtcc_syncSelectedState(vc);

    NSNumber *exp = objc_getAssociatedObject(vc, &kIsExpandedKey);
    if (![exp boolValue]) return;

    // Single synchronized read for dim, tint and mesh while expanded
    double dim = 0.0;
    NSInteger tint = DTTintModeOff;
    NSInteger mesh = DTMeshPatternCheckerboard50;
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (domain) {
        CFPreferencesAppSynchronize(domain);
        dim = dt_readDouble(domain, kDTKeyExtraDimAmount, 0.0);
        tint = dt_readInt(domain, kDTKeyTintMode, DTTintModeOff);
        mesh = dt_readInt(domain, kDTKeyMeshPattern, DTMeshPatternCheckerboard50);
        CFRelease(domain);
    }
    if (!isfinite(dim) || dim < 0.0) dim = 0.0;
    if (dim > 0.85) dim = 0.85;
    if (tint < DTTintModeOff || tint > DTTintModeRed) tint = DTTintModeOff;
    if (!dt_isValidMeshPattern(mesh)) mesh = DTMeshPatternCheckerboard50;

    UIControl *slider = objc_getAssociatedObject(vc, &kSliderKey);
    BOOL sliderBusy = (slider && slider.tracking) || gCCSliderFlushPending;
    if (slider && !sliderBusy) {
        float norm = (float)(dim / 0.85);
        if (norm < 0.0f) norm = 0.0f;
        if (norm > 1.0f) norm = 1.0f;
        SEL selSetVal = sel_registerName("setValue:");
        if ([slider respondsToSelector:selSetVal]) {
            ((void (*)(id, SEL, float))objc_msgSend)(slider, selSetVal, norm);
        }
    }

    UILabel *dimLbl = objc_getAssociatedObject(vc, &kDimReadoutLblKey);
    NSString *dimText = dtcc_dimReadoutText(dim);
    if (dimLbl && !sliderBusy) {
        dimLbl.text = dimText;
    }
    if (slider && !sliderBusy) {
        slider.accessibilityValue = dimText;
    }

    dtcc_applyTintButtonUI(vc, tint);
    dtcc_applyMeshButtonUI(vc, mesh);
}

static void dtcc_refreshOnMain(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        (void)dtcc_readActiveState();
        UIViewController *vc = gActiveCCViewController;
        if (vc) {
            dtcc_syncVCState(vc);
        }
        id inst = gActiveCCModuleInstance;
        if (inst) {
            SEL selReconfigure = sel_registerName("reconfigureView");
            if ([inst respondsToSelector:selReconfigure]) {
                ((void (*)(id, SEL))objc_msgSend)(inst, selReconfigure);
            }
            SEL selRefresh = sel_registerName("refreshState");
            if ([inst respondsToSelector:selRefresh]) {
                ((void (*)(id, SEL))objc_msgSend)(inst, selRefresh);
            }
        }
    }
}

static void dtcc_stateChangedCallback(CFNotificationCenterRef center,
                                      void *observer,
                                      CFStringRef name,
                                      const void *object,
                                      CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dtcc_refreshOnMain);
}

static void dtcc_refreshExpandedOnMain(void *ctx) {
    (void)ctx;
    @autoreleasepool {
        UIViewController *vc = gActiveCCViewController;
        if (!vc) return;
        NSNumber *exp = objc_getAssociatedObject(vc, &kIsExpandedKey);
        if (![exp boolValue]) return;
        dtcc_syncVCState(vc);
    }
}

static void dtcc_prefsChangedCallback(CFNotificationCenterRef center,
                                      void *observer,
                                      CFStringRef name,
                                      const void *object,
                                      CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async_f(dispatch_get_main_queue(), NULL, dtcc_refreshExpandedOnMain);
}

#pragma mark - DimTarsierCCViewController (CCUIButtonModuleViewController subclass)

static void dtvc_viewDidLoad(UIViewController *self, SEL _cmd) {
    struct objc_super sup = { self, gCCButtonVCClass };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, _cmd);

    gActiveCCViewController = self;

    UIImage *icon = dtcc_loadTemplateIcon();
    SEL selSetGlyph = sel_registerName("setGlyphImage:");
    SEL selSetSelGlyph = sel_registerName("setSelectedGlyphImage:");
    SEL selSetGlyphColor = sel_registerName("setGlyphColor:");
    SEL selSetSelGlyphColor = sel_registerName("setSelectedGlyphColor:");

    if (icon) {
        if ([self respondsToSelector:selSetGlyph]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self, selSetGlyph, icon);
        }
        if ([self respondsToSelector:selSetSelGlyph]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self, selSetSelGlyph, icon);
        }
    }
    if ([self respondsToSelector:selSetGlyphColor]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self, selSetGlyphColor, [UIColor whiteColor]);
    }
    if ([self respondsToSelector:selSetSelGlyphColor]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self, selSetSelGlyphColor, dtcc_accentColor());
    }

    SEL selBtnView = sel_registerName("buttonView");
    if ([self respondsToSelector:selBtnView]) {
        id btnView = ((id (*)(id, SEL))objc_msgSend)(self, selBtnView);
        if (btnView && icon && [btnView respondsToSelector:selSetGlyph]) {
            ((void (*)(id, SEL, id))objc_msgSend)(btnView, selSetGlyph, icon);
        }
        if (btnView && icon && [btnView respondsToSelector:selSetSelGlyph]) {
            ((void (*)(id, SEL, id))objc_msgSend)(btnView, selSetSelGlyph, icon);
        }
        if (btnView && [btnView respondsToSelector:selSetGlyphColor]) {
            ((void (*)(id, SEL, id))objc_msgSend)(btnView, selSetGlyphColor, [UIColor whiteColor]);
        }
        if (btnView && [btnView respondsToSelector:selSetSelGlyphColor]) {
            ((void (*)(id, SEL, id))objc_msgSend)(btnView, selSetSelGlyphColor, dtcc_accentColor());
        }
    }

    // Live Extra Dim percentage readout above the vertical slider
    UILabel *dimLbl = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 0, 0)];
    dimLbl.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightSemibold];
    dimLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    dimLbl.textAlignment = NSTextAlignmentCenter;
    dimLbl.layer.shadowColor = [UIColor blackColor].CGColor;
    dimLbl.layer.shadowOpacity = 0.55f;
    dimLbl.layer.shadowOffset = CGSizeMake(0, 1);
    dimLbl.layer.shadowRadius = 2.0f;
    dimLbl.hidden = YES;
    dimLbl.alpha = 0.0;
    dimLbl.isAccessibilityElement = NO;
    [self.view addSubview:dimLbl];
    objc_setAssociatedObject(self, &kDimReadoutLblKey, dimLbl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Smoked-glass track container so vertical slider has crisp contrast in both Light and Dark Mode
    UIView *sliderContainer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0, 0)];
    sliderContainer.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.64];
    sliderContainer.layer.cornerRadius = 36.0;
    sliderContainer.layer.borderWidth = 1.0;
    sliderContainer.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    sliderContainer.clipsToBounds = YES;
    sliderContainer.hidden = YES;
    sliderContainer.alpha = 0.0;
    [self.view addSubview:sliderContainer];
    objc_setAssociatedObject(self, &kSliderContainerKey, sliderContainer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    // Native vertical continuous slider with bigger, fuller tarsier mascot
    Class sliderCls = objc_getClass("CCUIContinuousSliderView");
    if (sliderCls) {
        UIControl *slider = [[sliderCls alloc] initWithFrame:sliderContainer.bounds];
        if (slider) {
            SEL selSetAxis = sel_registerName("setAxis:");
            SEL selSetRadius = sel_registerName("setContinuousSliderCornerRadius:");
            SEL selSetGlyphVis = sel_registerName("setGlyphVisible:");
            SEL selSetGlyphScale = sel_registerName("setGlyphScale:");
            SEL selSetInteractive = sel_registerName("setInteractiveWhenUnexpanded:");

            if ([slider respondsToSelector:selSetAxis]) {
                ((void (*)(id, SEL, NSUInteger))objc_msgSend)(slider, selSetAxis, 0); // 0 = Vertical
            }
            if ([slider respondsToSelector:selSetRadius]) {
                ((void (*)(id, SEL, double))objc_msgSend)(slider, selSetRadius, 36.0);
            }
            if (icon && [slider respondsToSelector:selSetGlyph]) {
                ((void (*)(id, SEL, id))objc_msgSend)(slider, selSetGlyph, icon);
            }
            if ([slider respondsToSelector:selSetGlyphVis]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(slider, selSetGlyphVis, YES);
            }
            if ([slider respondsToSelector:selSetGlyphScale]) {
                ((void (*)(id, SEL, double))objc_msgSend)(slider, selSetGlyphScale, 1.35);
            }
            if ([slider respondsToSelector:selSetInteractive]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(slider, selSetInteractive, NO);
            }

            slider.accessibilityLabel = dt_str("Extra Dimming");
            [slider addTarget:self action:sel_registerName("dtSliderValueChanged:") forControlEvents:UIControlEventValueChanged];
            [slider addTarget:self
                       action:sel_registerName("dtSliderTouchEnded:")
             forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel)];
            [sliderContainer addSubview:slider];
            objc_setAssociatedObject(self, &kSliderKey, slider, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    // Two quick buttons below the vertical slider: Color Tint (left) and Mesh Density (right)
    UIView *tintCol = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0, 0)];
    tintCol.backgroundColor = [UIColor clearColor];
    tintCol.clipsToBounds = NO;
    tintCol.hidden = YES;
    tintCol.alpha = 0.0;

    UIButton *tintBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    tintBtn.accessibilityLabel = dt_str("Color Filter");
    tintBtn.accessibilityHint = dt_str("Cycles color filter");
    tintBtn.translatesAutoresizingMaskIntoConstraints = NO;
    tintBtn.layer.cornerRadius = 26.0;
    tintBtn.layer.borderWidth = 1.0;
    tintBtn.clipsToBounds = YES;
    UIImage *sym = dtcc_loadSymbol("sun.max.fill", 20.0);
    if (sym) {
        [tintBtn setImage:sym forState:UIControlStateNormal];
    }
    [tintBtn addTarget:self action:sel_registerName("dtTintBtnTapped:") forControlEvents:UIControlEventTouchUpInside];

    UILabel *tintLbl = [[UILabel alloc] init];
    tintLbl.translatesAutoresizingMaskIntoConstraints = NO;
    tintLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    tintLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.94];
    tintLbl.textAlignment = NSTextAlignmentCenter;
    tintLbl.layer.shadowColor = [UIColor blackColor].CGColor;
    tintLbl.layer.shadowOpacity = 0.55f;
    tintLbl.layer.shadowOffset = CGSizeMake(0, 1);
    tintLbl.layer.shadowRadius = 2.0f;
    tintLbl.isAccessibilityElement = NO;

    [tintCol addSubview:tintBtn];
    [tintCol addSubview:tintLbl];

    UIButton *meshBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    meshBtn.accessibilityLabel = dt_str("Pixel Mesh");
    meshBtn.accessibilityHint = dt_str("Cycles OLED pixel mesh pattern");
    meshBtn.translatesAutoresizingMaskIntoConstraints = NO;
    meshBtn.layer.cornerRadius = 26.0;
    meshBtn.layer.borderWidth = 1.0;
    meshBtn.clipsToBounds = YES;
    UIImage *meshSym = dtcc_loadSymbol("circle.grid.3x3.fill", 19.0);
    if (meshSym) {
        [meshBtn setImage:meshSym forState:UIControlStateNormal];
    }
    [meshBtn addTarget:self action:sel_registerName("dtMeshBtnTapped:") forControlEvents:UIControlEventTouchUpInside];

    UILabel *meshLbl = [[UILabel alloc] init];
    meshLbl.translatesAutoresizingMaskIntoConstraints = NO;
    meshLbl.font = tintLbl.font;
    meshLbl.textColor = tintLbl.textColor;
    meshLbl.textAlignment = NSTextAlignmentCenter;
    meshLbl.adjustsFontSizeToFitWidth = YES;
    meshLbl.minimumScaleFactor = 0.8;
    meshLbl.layer.shadowColor = [UIColor blackColor].CGColor;
    meshLbl.layer.shadowOpacity = 0.55f;
    meshLbl.layer.shadowOffset = CGSizeMake(0, 1);
    meshLbl.layer.shadowRadius = 2.0f;
    meshLbl.isAccessibilityElement = NO;
    tintLbl.adjustsFontSizeToFitWidth = YES;
    tintLbl.minimumScaleFactor = 0.8;

    [tintCol addSubview:meshBtn];
    [tintCol addSubview:meshLbl];

    [NSLayoutConstraint activateConstraints:@[
        [tintBtn.topAnchor constraintEqualToAnchor:tintCol.topAnchor],
        [tintBtn.leadingAnchor constraintEqualToAnchor:tintCol.leadingAnchor constant:4.0],
        [tintBtn.widthAnchor constraintEqualToConstant:52.0],
        [tintBtn.heightAnchor constraintEqualToConstant:52.0],

        [tintLbl.topAnchor constraintEqualToAnchor:tintBtn.bottomAnchor constant:7.0],
        [tintLbl.centerXAnchor constraintEqualToAnchor:tintBtn.centerXAnchor],
        [tintLbl.widthAnchor constraintEqualToConstant:62.0],
        [tintLbl.heightAnchor constraintEqualToConstant:16.0],

        [meshBtn.topAnchor constraintEqualToAnchor:tintCol.topAnchor],
        [meshBtn.trailingAnchor constraintEqualToAnchor:tintCol.trailingAnchor constant:-4.0],
        [meshBtn.widthAnchor constraintEqualToConstant:52.0],
        [meshBtn.heightAnchor constraintEqualToConstant:52.0],

        [meshLbl.topAnchor constraintEqualToAnchor:meshBtn.bottomAnchor constant:7.0],
        [meshLbl.centerXAnchor constraintEqualToAnchor:meshBtn.centerXAnchor],
        [meshLbl.widthAnchor constraintEqualToConstant:62.0],
        [meshLbl.heightAnchor constraintEqualToConstant:16.0],
    ]];

    [self.view addSubview:tintCol];
    objc_setAssociatedObject(self, &kTintColKey, tintCol, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, &kTintBtnKey, tintBtn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, &kTintLblKey, tintLbl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, &kMeshBtnKey, meshBtn, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self, &kMeshLblKey, meshLbl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    dtcc_syncVCState(self);
}

static void dtvc_viewWillLayoutSubviews(UIViewController *self, SEL _cmd) {
    struct objc_super sup = { self, gCCButtonVCClass };
    ((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, _cmd);

    NSNumber *exp = objc_getAssociatedObject(self, &kIsExpandedKey);
    if (![exp boolValue]) return;

    CGRect b = self.view.bounds;
    UILabel *dimLbl = objc_getAssociatedObject(self, &kDimReadoutLblKey);
    UIView *sliderContainer = objc_getAssociatedObject(self, &kSliderContainerKey);
    UIControl *slider = objc_getAssociatedObject(self, &kSliderKey);
    UIView *tintCol = objc_getAssociatedObject(self, &kTintColKey);

    CGFloat sliderW = MAX(64.0, MIN(128.0, b.size.width - 24.0));
    CGFloat colH = 76.0;
    CGFloat topPad = 12.0;
    CGFloat lblH = 18.0;
    CGFloat lblGap = 8.0;
    CGFloat gap = 14.0;
    CGFloat bottomPad = 14.0;
    CGFloat sliderTop = topPad + lblH + lblGap;
    CGFloat sliderH = MAX(96.0, b.size.height - sliderTop - gap - colH - bottomPad);

    if (dimLbl) {
        dimLbl.frame = CGRectMake(12.0, topPad, b.size.width - 24.0, lblH);
    }
    if (sliderContainer) {
        sliderContainer.frame = CGRectMake(floor((b.size.width - sliderW) * 0.5), sliderTop, sliderW, sliderH);
    }
    if (slider && sliderContainer) {
        slider.frame = sliderContainer.bounds;
    }
    if (tintCol) {
        tintCol.frame = CGRectMake(12.0, sliderTop + sliderH + gap, b.size.width - 24.0, colH);
    }
}

static double dtvc_preferredExpandedHeight(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return 408.0;
}

static double dtvc_preferredExpandedWidth(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return 152.0;
}

static BOOL dtvc_shouldBeginTransitionToExpanded(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return YES;
}

static void dtvc_willTransitionToExpanded(UIViewController *self, SEL _cmd, BOOL expanded) {
    struct objc_super sup = { self, gCCButtonVCClass };
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, _cmd, expanded);

    objc_setAssociatedObject(self, &kIsExpandedKey, @(expanded), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!expanded && gCCSliderFlushPending) {
        gCCSliderFlushGen++;
        dtcc_flushSliderDim((void *)(uintptr_t)gCCSliderFlushGen);
    }
    dtcc_syncVCState(self);
    if (expanded) {
        [self.view setNeedsLayout];
    }

    UILabel *dimLbl = objc_getAssociatedObject(self, &kDimReadoutLblKey);
    UIView *sliderContainer = objc_getAssociatedObject(self, &kSliderContainerKey);
    UIView *tintCol = objc_getAssociatedObject(self, &kTintColKey);

    SEL selBtnView = sel_registerName("buttonView");
    UIView *btnView = [self respondsToSelector:selBtnView]
        ? ((UIView *(*)(id, SEL))objc_msgSend)(self, selBtnView)
        : nil;

    if (expanded) {
        if (btnView) {
            btnView.alpha = 0.0;
            btnView.hidden = YES;
        }
        if (dimLbl) {
            dimLbl.hidden = NO;
            dimLbl.alpha = 1.0;
        }
        if (sliderContainer) {
            sliderContainer.hidden = NO;
            sliderContainer.alpha = 1.0;
        }
        if (tintCol) {
            tintCol.hidden = NO;
            tintCol.alpha = 1.0;
        }
    } else {
        if (dimLbl) {
            dimLbl.alpha = 0.0;
            dimLbl.hidden = YES;
        }
        if (sliderContainer) {
            sliderContainer.alpha = 0.0;
            sliderContainer.hidden = YES;
        }
        if (tintCol) {
            tintCol.alpha = 0.0;
            tintCol.hidden = YES;
        }
        if (btnView) {
            btnView.hidden = NO;
            btnView.alpha = 1.0;
        }
    }
}

static void dtvc_buttonTapped(UIViewController *self, SEL _cmd, id sender, id event) {
    (void)_cmd; (void)sender; (void)event;
    gActiveCCViewController = self;

    BOOL target = !dtcc_readActiveState();
    SEL selSetSelected = sel_registerName("setSelected:");
    if ([self respondsToSelector:selSetSelected]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(self, selSetSelected, target);
    }
    dtcc_requestActive(target);
}

static void dtcc_flushSliderDim(void *ctx) {
    uint64_t gen = (uint64_t)(uintptr_t)ctx;
    @autoreleasepool {
        if (gen != gCCSliderFlushGen) return;
        gCCSliderFlushPending = NO;
        double dimAmount = gCCPendingDim;
        BOOL autoEnable = (dimAmount > 0.01 && !dtcc_readActiveState());
        CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
        if (domain) {
            dt_writeDouble(domain, kDTKeyExtraDimAmount, dimAmount);
            CFPreferencesAppSynchronize(domain);
            CFRelease(domain);
        }
        notify_post(kDTNotifyPrefsChanged);
        if (autoEnable) {
            dtcc_requestActive(YES);
        }
    }
}

static void dtvc_sliderValueChanged(UIViewController *self, SEL _cmd, UIControl *slider) {
    (void)_cmd;
    if (!slider) return;
    SEL selVal = sel_registerName("value");
    if (![slider respondsToSelector:selVal]) return;

    float norm = ((float (*)(id, SEL))objc_msgSend)(slider, selVal);
    if (!isfinite(norm) || norm < 0.0f) norm = 0.0f;
    if (norm > 1.0f) norm = 1.0f;

    gCCPendingDim = (double)norm * 0.85;
    NSString *dimText = dtcc_dimReadoutText(gCCPendingDim);
    UILabel *dimLbl = objc_getAssociatedObject(self, &kDimReadoutLblKey);
    if (dimLbl) dimLbl.text = dimText;
    slider.accessibilityValue = dimText;
    if (!gCCSliderFlushPending) {
        gCCSliderFlushPending = YES;
        gCCSliderFlushGen++;
        uint64_t gen = gCCSliderFlushGen;
        dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                         dispatch_get_main_queue(), (void *)(uintptr_t)gen, dtcc_flushSliderDim);
    }
}

static void dtvc_sliderTouchEnded(UIViewController *self, SEL _cmd, UIControl *slider) {
    (void)self; (void)_cmd; (void)slider;
    if (gCCSliderFlushPending) {
        gCCSliderFlushGen++;
        dtcc_flushSliderDim((void *)(uintptr_t)gCCSliderFlushGen);
    }
}

static void dtvc_tintBtnTapped(UIViewController *self, SEL _cmd, UIButton *sender) {
    (void)_cmd; (void)sender;
    dtcc_lightHaptic();

    NSInteger cur = DTTintModeOff;
    NSInteger nextTint = DTTintModeWarm;
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (domain) {
        CFPreferencesAppSynchronize(domain);
        cur = dt_readInt(domain, kDTKeyTintMode, DTTintModeOff);
        if (cur < DTTintModeOff || cur > DTTintModeRed) cur = DTTintModeOff;
        nextTint = (cur + 1) % 4;
        dt_writeInt(domain, kDTKeyTintMode, nextTint);
        if (nextTint != DTTintModeOff) {
            double intensity = dt_readDouble(domain, kDTKeyTintIntensity, 0.50);
            if (!isfinite(intensity) || intensity <= 0.001) {
                dt_writeDouble(domain, kDTKeyTintIntensity, 0.50);
            }
        }
        CFPreferencesAppSynchronize(domain);
        CFRelease(domain);
    }

    BOOL autoEnable = (nextTint != DTTintModeOff && !dtcc_readActiveState());
    notify_post(kDTNotifyPrefsChanged);
    if (autoEnable) {
        dtcc_requestActive(YES);
    }
    dtcc_syncSelectedState(self);
    dtcc_applyTintButtonUI(self, nextTint);
}

static void dtvc_meshBtnTapped(UIViewController *self, SEL _cmd, UIButton *sender) {
    (void)_cmd; (void)sender;
    dtcc_lightHaptic();

    NSInteger cur = DTMeshPatternCheckerboard50;
    NSInteger mask = dt_defaultCCMeshCycleMask();
    NSInteger next = cur;
    BOOL changed = NO;
    CFStringRef domain = CFStringCreateWithCString(kCFAllocatorDefault, kDTPrefsDomainC, kCFStringEncodingUTF8);
    if (domain) {
        CFPreferencesAppSynchronize(domain);
        cur = dt_readInt(domain, kDTKeyMeshPattern, DTMeshPatternCheckerboard50);
        if (!dt_isValidMeshPattern(cur)) cur = DTMeshPatternCheckerboard50;
        mask = dt_sanitizeCCMeshCycleMask(dt_readInt(domain, kDTKeyCCMeshCycleMask, mask));
        next = dt_nextCCMeshPattern(cur, mask);
        if (next != cur) {
            changed = YES;
            dt_writeInt(domain, kDTKeyMeshPattern, next);
            CFPreferencesAppSynchronize(domain);
        }
        CFRelease(domain);
    }

    BOOL autoEnable = (next != DTMeshPatternNone && !dtcc_readActiveState());
    if (!changed && !autoEnable) return;

    if (changed) {
        notify_post(kDTNotifyPrefsChanged);
    }
    if (autoEnable) {
        dtcc_requestActive(YES);
    }
    dtcc_syncSelectedState(self);
    dtcc_applyMeshButtonUI(self, next);
}

static BOOL dtvc_canShowWhileLocked(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return YES;
}

#pragma mark - DimTarsierCCModule (CCUIToggleModule subclass)

static UIViewController *DTCC_contentViewControllerForContext(id self, SEL _cmd, id ctx) {
    (void)_cmd; (void)ctx;
    gActiveCCModuleInstance = self;
    if (gDTCCViewControllerClass) {
        UIViewController *vc = [[gDTCCViewControllerClass alloc] init];
        gActiveCCViewController = vc;
        return vc;
    }
    return nil;
}

static UIImage *DTCC_iconGlyph(id self, SEL _cmd) {
    (void)_cmd;
    gActiveCCModuleInstance = self;
    return dtcc_loadTemplateIcon();
}

static UIImage *DTCC_selectedIconGlyph(id self, SEL _cmd) {
    (void)_cmd;
    gActiveCCModuleInstance = self;
    return dtcc_loadTemplateIcon();
}

static UIColor *DTCC_selectedColor(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return dtcc_accentColor();
}

static UIColor *DTCC_glyphColor(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return [UIColor whiteColor];
}

static UIColor *DTCC_selectedGlyphColor(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return dtcc_accentColor();
}

static BOOL DTCC_isSelected(id self, SEL _cmd) {
    (void)_cmd;
    gActiveCCModuleInstance = self;
    return dtcc_readActiveState();
}

static void DTCC_setSelected(id self, SEL _cmd, BOOL selected) {
    (void)_cmd;
    gActiveCCModuleInstance = self;

    // Only request a change when the state actually differs (CCUIKit may call this redundantly)
    if (selected != dtcc_readActiveState()) {
        dtcc_requestActive(selected);
    }

    SEL selReconfigure = sel_registerName("reconfigureView");
    if ([self respondsToSelector:selReconfigure]) {
        ((void (*)(id, SEL))objc_msgSend)(self, selReconfigure);
    }
    SEL selRefresh = sel_registerName("refreshState");
    if ([self respondsToSelector:selRefresh]) {
        ((void (*)(id, SEL))objc_msgSend)(self, selRefresh);
    }
}

__attribute__((constructor))
static void initDimTarsierCCModule(void) {
    notify_register_check(kDTNotifyStateChanged, &gStateToken);

    Class toggleSuper = objc_getClass("CCUIToggleModule");
    if (!toggleSuper) {
        dlopen("/System/Library/PrivateFrameworks/ControlCenterUIKit.framework/ControlCenterUIKit", RTLD_NOW);
        toggleSuper = objc_getClass("CCUIToggleModule");
    }

    gCCButtonVCClass = objc_getClass("CCUIButtonModuleViewController");
    if (gCCButtonVCClass && !objc_getClass("DimTarsierCCViewController")) {
        Class vcCls = objc_allocateClassPair(gCCButtonVCClass, "DimTarsierCCViewController", 0);
        if (vcCls) {
            class_addMethod(vcCls, @selector(viewDidLoad), (IMP)dtvc_viewDidLoad, "v@:");
            class_addMethod(vcCls, @selector(viewWillLayoutSubviews), (IMP)dtvc_viewWillLayoutSubviews, "v@:");
            class_addMethod(vcCls, sel_registerName("preferredExpandedContentHeight"), (IMP)dtvc_preferredExpandedHeight, "d@:");
            class_addMethod(vcCls, sel_registerName("preferredExpandedContentWidth"), (IMP)dtvc_preferredExpandedWidth, "d@:");
            class_addMethod(vcCls, sel_registerName("shouldBeginTransitionToExpandedContentModule"), (IMP)dtvc_shouldBeginTransitionToExpanded, "B@:");
            class_addMethod(vcCls, sel_registerName("willTransitionToExpandedContentMode:"), (IMP)dtvc_willTransitionToExpanded, "v@:B");
            class_addMethod(vcCls, sel_registerName("buttonTapped:forEvent:"), (IMP)dtvc_buttonTapped, "v@:@@");
            class_addMethod(vcCls, sel_registerName("dtSliderValueChanged:"), (IMP)dtvc_sliderValueChanged, "v@:@");
            class_addMethod(vcCls, sel_registerName("dtSliderTouchEnded:"), (IMP)dtvc_sliderTouchEnded, "v@:@");
            class_addMethod(vcCls, sel_registerName("dtTintBtnTapped:"), (IMP)dtvc_tintBtnTapped, "v@:@");
            class_addMethod(vcCls, sel_registerName("dtMeshBtnTapped:"), (IMP)dtvc_meshBtnTapped, "v@:@");
            class_addMethod(vcCls, sel_registerName("_canShowWhileLocked"), (IMP)dtvc_canShowWhileLocked, "B@:");
            objc_registerClassPair(vcCls);
            gDTCCViewControllerClass = vcCls;
        }
    }

    if (toggleSuper && !objc_getClass("DimTarsierCCModule")) {
        Class cls = objc_allocateClassPair(toggleSuper, "DimTarsierCCModule", 0);
        if (cls) {
            class_addMethod(cls, sel_registerName("contentViewControllerForContext:"), (IMP)DTCC_contentViewControllerForContext, "@@:@");
            class_addMethod(cls, sel_registerName("iconGlyph"), (IMP)DTCC_iconGlyph, "@@:");
            class_addMethod(cls, sel_registerName("selectedIconGlyph"), (IMP)DTCC_selectedIconGlyph, "@@:");
            class_addMethod(cls, sel_registerName("selectedColor"), (IMP)DTCC_selectedColor, "@@:");
            class_addMethod(cls, sel_registerName("glyphColor"), (IMP)DTCC_glyphColor, "@@:");
            class_addMethod(cls, sel_registerName("selectedGlyphColor"), (IMP)DTCC_selectedGlyphColor, "@@:");
            class_addMethod(cls, sel_registerName("isSelected"), (IMP)DTCC_isSelected, "B@:");
            class_addMethod(cls, sel_registerName("setSelected:"), (IMP)DTCC_setSelected, "v@:B");
            objc_registerClassPair(cls);

            CFStringRef noteName = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyStateChanged, kCFStringEncodingUTF8);
            if (noteName) {
                CFNotificationCenterAddObserver(
                    CFNotificationCenterGetDarwinNotifyCenter(),
                    NULL,
                    dtcc_stateChangedCallback,
                    noteName,
                    NULL,
                    CFNotificationSuspensionBehaviorCoalesce
                );
                CFRelease(noteName);
            }
            CFStringRef prefsNote = CFStringCreateWithCString(kCFAllocatorDefault, kDTNotifyPrefsChanged, kCFStringEncodingUTF8);
            if (prefsNote) {
                CFNotificationCenterAddObserver(
                    CFNotificationCenterGetDarwinNotifyCenter(),
                    NULL,
                    dtcc_prefsChangedCallback,
                    prefsNote,
                    NULL,
                    CFNotificationSuspensionBehaviorCoalesce
                );
                CFRelease(prefsNote);
            }
        }
    }
}
