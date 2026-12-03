TARGET ?= iphone:clang:16.5
export TARGET_OS_DEPLOYMENT_VERSION ?= 13.0
export TARGET_OS_DEPLOYMENT_VERSION_arm64e ?= 14.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = Music Preferences

THEOS_PACKAGE_SCHEME ?= roothide
include $(THEOS)/makefiles/common.mk
TransLyrics_FRAMEWORKS = AVFoundation MediaPlayer Foundation StoreKit UIKit
TransLyrics_PRIVATE_FRAMEWORKS = MediaServices
TransLyrics_LIBRARIES = xml2
TWEAK_NAME = TransLyrics

TransLyrics_FILES = Tweak.xm TLLyrics.m TLProviders.m
TransLyrics_CFLAGS = -fobjc-arc -isystem $(SYSROOT)/usr/include/libxml2
ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
TransLyrics_CFLAGS += -DTL_ROOT_HIDE=1
else ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
TransLyrics_CFLAGS += -DTL_ROOTLESS=1
endif

include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += TransLyricPref
include $(THEOS_MAKE_PATH)/aggregate.mk

ifeq ($(THEOS_PACKAGE_SCHEME),rootless)
before-package::
	sed '1s|/bin/sh|$(THEOS_PACKAGE_INSTALL_PREFIX)/bin/sh|' "$(THEOS_LAYOUT_DIR)/DEBIAN/postinst" > "$(THEOS_STAGING_DIR)/DEBIAN/postinst"
endif
