THEOS_PACKAGE_SCHEME ?= rootless
TARGET := iphone:clang:latest:15.0
ARCHS := arm64
include $(THEOS)/makefiles/common.mk

# XcodeGen/xcodebuild compiles the SwiftUI application. Theos is used for
# jailbreak layout and DEB packaging only; it does not pretend to grant root.
include $(THEOS_MAKE_PATH)/null.mk

.PHONY: stage-app
stage-app:
	@test -d build/Derived/Build/Products/Release-iphoneos/FilterKit.app || (echo "Missing Xcode-built FilterKit.app"; exit 1)
	@mkdir -p layout/Applications
	@rm -rf layout/Applications/FilterKit.app
	@ditto build/Derived/Build/Products/Release-iphoneos/FilterKit.app layout/Applications/FilterKit.app

