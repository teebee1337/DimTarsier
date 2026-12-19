TARGET := iphone:clang:15.6:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = DimTarsierPrefs
DimTarsierPrefs_FILES = DimTarsierRootListController.m
DimTarsierPrefs_FRAMEWORKS = UIKit Foundation CoreFoundation
DimTarsierPrefs_CFLAGS = -fobjc-arc -fno-constant-cfstrings -Wall -Wextra -Werror
DimTarsierPrefs_LDFLAGS = -Wl,-no_fixup_chains
DimTarsierPrefs_CODESIGN_FLAGS = -S -Cadhoc -Icom.tb.dimtarsier.prefs
DimTarsierPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS_MAKE_PATH)/bundle.mk
