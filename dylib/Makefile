ARCHS = arm64
TARGET = iphone:clang:latest:15.0
INSTALL_TARGET_PROCESSES = pool

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = EightBallOffsetDump
EightBallOffsetDump_FILES = Probe.mm AimControlOverlay.mm
EightBallOffsetDump_CFLAGS = -fobjc-arc -O2
EightBallOffsetDump_FRAMEWORKS = Foundation UIKit

include $(THEOS_MAKE_PATH)/tweak.mk
