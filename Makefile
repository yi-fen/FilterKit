# FilterKit 0.0.4-F1
# Xcode builds the iOS application; Theos only stages and packages the DEB.
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

# FAKEROOT calls through a pass-through wrapper that execs the real command
# without inserting any fakeroot dylib. The Homebrew fakeroot dylib on the
# runner is arm64 and cannot be loaded into an arm64e process; theos common.mk
# already exports FAKEROOT, and this reassignment replaces the wrapper after
# common.mk is included.
FAKEROOT := bash "$(CURDIR)/Build/Scripts/fakeroot-pass-through.sh"

include $(THEOS_MAKE_PATH)/null.mk