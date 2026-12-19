TARGET := iphone:clang:15.6:15.0
ARCHS = arm64 arm64e
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = DimTarsierCCModule
DimTarsierCCModule_FILES = DimTarsierCCModule.m
DimTarsierCCModule_FRAMEWORKS = UIKit Foundation CoreFoundation
DimTarsierCCModule_CFLAGS = -fobjc-arc -fno-constant-cfstrings -Wall -Wextra -Werror
DimTarsierCCModule_LDFLAGS = -Wl,-no_fixup_chains
DimTarsierCCModule_CODESIGN_FLAGS = -S -Cadhoc -Icom.tb.dimtarsier.ccmodule
DimTarsierCCModule_INSTALL_PATH = /Library/ControlCenter/Bundles

include $(THEOS_MAKE_PATH)/bundle.mk
