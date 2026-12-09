# FilterKit is compiled by XcodeGen/xcodebuild. Theos is used for jailbreak-
# specific DEB staging and packaging only; this null target intentionally
# produces no second executable.
THEOS_PACKAGE_SCHEME ?= rootless
NULL_NAME = filterkit-layout
TARGET = iphone:clang:latest:15.0

include $(THEOS)/makefiles/common.mk

# FAKEROOT calls through a pass-through wrapper that execs the real command without
# inserting any fakeroot dylib. The Homebrew fakeroot dylib on the runner is arm64
# and cannot be loaded into an arm64e process; theos common.mk already exported
# FAKEROOT, and this reassignment replaces the wrapper after common.mk is included.
FAKEROOT := bash "$(CURDIR)/Build/Scripts/fakeroot-pass-through.sh"

include $(THEOS_MAKE_PATH)/null.mk
