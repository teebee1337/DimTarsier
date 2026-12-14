TARGET := iphone:clang:15.6:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME = rootless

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

after-stage::
	find "$(THEOS_STAGING_DIR)" -type d -exec chmod 755 {} +
	find "$(THEOS_STAGING_DIR)" -type f \( -name '*.plist' -o -name '*.png' \) -exec chmod 644 {} +

