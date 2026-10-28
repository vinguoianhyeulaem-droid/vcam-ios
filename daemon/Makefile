include $(THEOS)/makefiles/common.mk
TOOL_NAME = vcamiosd
vcamiosd_FILES = main.m ../shared/VCStore.m
vcamiosd_CFLAGS = -fobjc-arc
vcamiosd_FRAMEWORKS = Foundation
vcamiosd_PRIVATE_FRAMEWORKS = AppSupport
vcamiosd_LIBRARIES = rocketbootstrap
vcamiosd_INSTALL_PATH = /usr/libexec
vcamiosd_CODESIGN_FLAGS = -S../entitlements.plist
include $(THEOS_MAKE_PATH)/tool.mk
