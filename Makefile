TARGET := iphone:clang:latest:14.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = Setlog

TWEAK_NAME = SetlogMedia
SetlogMedia_FILES = SLGHooks.m SLGMediaSource.m SLGFileWriter.m SLGUI.m
SetlogMedia_CFLAGS = -fobjc-arc
SetlogMedia_FRAMEWORKS = Foundation UIKit AVFoundation PhotosUI CoreMedia CoreVideo VideoToolbox
SetlogMedia_LDFLAGS = -undefined dynamic_lookup

ifeq ($(DEBUG),1)
SetlogMedia_CFLAGS += -DSLG_DEBUG=1 -g
endif

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/tweak.mk
