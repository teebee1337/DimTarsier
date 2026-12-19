TARGET := iphone:clang:15.6:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = DimTarsier
DimTarsier_FILES = Tweak.x
DimTarsier_CFLAGS = -fobjc-arc -fno-constant-cfstrings -Wall -Wextra -Werror
DimTarsier_FRAMEWORKS = UIKit Foundation CoreFoundation QuartzCore CoreMotion AudioToolbox
DimTarsier_LDFLAGS = -Wl,-fixup_chains
DimTarsier_CODESIGN_FLAGS = -S -Cadhoc -Icom.tb.dimtarsier

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += Preferences CCModule
include $(THEOS_MAKE_PATH)/aggregate.mk

PKG_VERSION := $(shell awk -F': ' '/^Version:/{print $$2; exit}' control)

after-stage::
	for plist in \
		"$(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Library/PreferenceBundles/DimTarsierPrefs.bundle/Info.plist" \
		"$(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Library/ControlCenter/Bundles/DimTarsierCCModule.bundle/Info.plist"; do \
		if [ -f "$$plist" ] && [ -n "$(PKG_VERSION)" ]; then \
			python3 -c 'import plistlib,sys; p=sys.argv[1]; v=sys.argv[2]; d=plistlib.load(open(p,"rb")); d["CFBundleShortVersionString"]=v; d["CFBundleVersion"]=v; plistlib.dump(d,open(p,"wb"))' "$$plist" "$(PKG_VERSION)"; \
		fi; \
	done
	find "$(THEOS_STAGING_DIR)" -type d -exec chmod 755 {} +
	find "$(THEOS_STAGING_DIR)" -type f \( -name '*.plist' -o -name '*.png' \) -exec chmod 644 {} +

