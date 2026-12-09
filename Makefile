# FilterKit is compiled by XcodeGen/xcodebuild. Theos is used for jailbreak-
# specific DEB staging and packaging only; this null target intentionally
# produces no second executable.
THEOS_PACKAGE_SCHEME ?= rootless
NULL_NAME = filterkit-layout
TARGET = iphone:clang:latest:15.0

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/null.mk
