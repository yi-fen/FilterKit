include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/package.mk

.PHONY: print-prefix
print-prefix:
	@printf '%s\n' '$(THEOS_PACKAGE_INSTALL_PREFIX)'
