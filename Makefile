# FilterKit 0.0.4-F1
# Xcode builds the iOS application; Theos only stages and packages the DEB.
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/null.mk
