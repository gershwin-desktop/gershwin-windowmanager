PACKAGE_NAME = uroswm

include $(GNUSTEP_MAKEFILES)/common.make
GNUSTEP_INSTALLATION_DOMAIN = SYSTEM
WindowManager_INSTALL_DIR = /System/Library/CoreServices/Applications
WindowManager_PRINCIPAL_CLASS = UROSWMApplication

VERSION = 0.1.0

APP_NAME = WindowManager
$(APP_NAME)_APPLICATION_ICON = WindowManager.png
$(APP_NAME)_RESOURCE_FILES = WindowManager.png
export APP_NAME

# Include paths for the xcb abstraction layer
$(APP_NAME)_INCLUDE_DIRS = -Ixcb -Ixcb/services -Ixcb/enums -Ixcb/utils

include Sources.make
$(APP_NAME)_OBJC_FILES = $(WINDOWMANAGER_OBJC_FILES)

$(APP_NAME)_HEADER_FILES = \
		UROSWMApplication.h \
		URSHybridEventHandler.h \
		URSFocusManager.h \
		URSKeyboardManager.h \
		URSWorkareaManager.h \
		URSTitlebarController.h \
		URSSnappingMenuController.h \
		URSCompositingManager.h \
		URSRenderingContext.h \
		URSWindowSwitcher.h \
		URSWorkspaceIsolation.h \
		URSWindowSwitcherOverlay.h \
		URSSnapPreviewOverlay.h \
		URSSnapPreviewFrame.h \
		URSThemeIntegration.h \
		URSProfiler.h \
		URSImageUpload.h \
		URSBackgroundRender.h \
		GSThemeTitleBar.h \
		xcb/XCBConnection.h \
		xcb/XCBWindow.h \
		xcb/XCBFrame.h \
		xcb/XCBTitleBar.h \
		xcb/XCBScreen.h \
		xcb/XCBVisual.h \
		xcb/XCBCursor.h \
		xcb/XCBRegion.h \
		xcb/XCBShape.h \
		xcb/XCBReply.h \
		xcb/XCBAttributesReply.h \
		xcb/XCBGeometryReply.h \
		xcb/XCBQueryTreeReply.h \
		xcb/XCBTypes.h \
		xcb/enums/EEwmh.h \
		xcb/enums/EIcccm.h \
		xcb/enums/EMousePosition.h \
		xcb/enums/EResizeDirection.h \
		xcb/enums/ETitleBarColor.h \
		xcb/enums/EXErrorMessages.h \
		xcb/services/EWMHService.h \
		xcb/services/ICCCMService.h \
		xcb/services/XCBAtomService.h \
		xcb/services/TitleBarSettingsService.h \
		xcb/utils/XCBCreateWindowTypeRequest.h \
		xcb/utils/XCBWindowTypeResponse.h \
		xcb/utils/Comparators.h \
		xcb/utils/Transformers.h

$(APP_NAME)_GUI_LIBS = $(WINDOWMANAGER_LIBS)

ADDITIONAL_OBJCFLAGS = -std=c99 -g -O0 -fobjc-arc -fblocks -Wall -Wno-typedef-redefinition -D_GNU_SOURCE

# Profiling: build with  make PROFILE=1  to enable CPU instrumentation.
# When enabled, a summary is printed every 10s and on SIGUSR1.
ifeq ($(PROFILE),1)
ADDITIONAL_OBJCFLAGS += -DURS_PROFILING=1
endif

include $(GNUSTEP_MAKEFILES)/application.make


