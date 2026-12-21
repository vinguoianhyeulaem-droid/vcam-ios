include $(THEOS)/makefiles/common.mk
APPLICATION_NAME = VCAMIOS
VCAMIOS_FILES = main.m VCController.m VCCropController.m ../shared/VCStore.m
VCAMIOS_CFLAGS = -fobjc-arc
VCAMIOS_FRAMEWORKS = UIKit Foundation PhotosUI Photos UniformTypeIdentifiers ImageIO CoreGraphics
VCAMIOS_CODESIGN_FLAGS = -S../entitlements.plist
include $(THEOS_MAKE_PATH)/application.mk
