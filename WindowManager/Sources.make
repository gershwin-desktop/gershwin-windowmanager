# The sources of the window manager and the libraries they link against,
# shared with the tests that link its classes, so that a file or library
# added, renamed or removed here reaches every one of them.  Paths are
# relative to this directory.
#
# SPDX-License-Identifier: BSD-2-Clause

WINDOWMANAGER_OBJC_FILES = \
		main.m \
		UROSWMApplication.m \
		URSHybridEventHandler.m \
		URSFrameOffsets.m \
		URSFocusManager.m \
		URSKeyboardManager.m \
		URSWorkareaManager.m \
		URSMonitorGeometry.m \
		URSOutputScale.m \
		URSOutputScales.m \
		URSCursorSize.m \
		URSCursorTheme.m \
		URSPointerCursor.m \
		URSDisplayController.m \
		URSDocumentWindow.m \
		URSConnectorWatcher.m \
		URSTitlebarController.m \
		URSTitlebarButtonPress.m \
		URSGrowBoxZone.m \
		URSSnappingMenuController.m \
		URSCompositingManager.m \
		URSAttentionHopEffect.m \
		URSOverviewLayout.m \
		URSOverviewController.m \
		URSWindowListFilter.m \
		URSWindowFindFilter.m \
		URSSwitcherKeys.m \
		URSSwitcherActionPlan.m \
		URSSwitcherListLayout.m \
		URSAttachedWindowPresentation.m \
		URSOverviewFindField.m \
		URSOverviewTitleLabel.m \
		URSGlobalKey.m \
		URSHotCorner.m \
		URSPresentationTransition.m \
		URSScreenWindow.m \
		URSShowDesktopLayout.m \
		URSShowDesktopController.m \
		URSLiveMiniatureLayout.m \
		URSSequenceWatch.m \
		URSTransparencyProbe.m \
		URSCompositorSelection.m \
		URSLiveMiniatureController.m \
		URSSheetLayout.m \
		URSAttachmentSlideEffect.m \
		URSHoldLastFrameEffect.m \
		URSSheetSlideEffect.m \
		URSAttachmentController.m \
		URSSheetController.m \
		URSDrawerController.m \
		URSPopoverController.m \
		URSDrawerLayout.m \
		URSAttachedDeformation.m \
		URSAttachmentRegistry.m \
		URSWindowRole.m \
		URSWobblyModel.m \
		URSTriangleSpans.m \
		URSWobblyWindowsController.m \
		URSRenderingContext.m \
		URSWindowSwitcher.m \
		URSWorkspaceIsolation.m \
		URSWindowSwitcherOverlay.m \
		URSFlowLayout.m \
		URSDeckLayout.m \
		URSFrameMove.m \
		URSShadowSize.m \
		URSSourceDirectory.m \
		URSPreviousWindowManager.m \
		URSCommandLine.m \
		URSWindowFlowController.m \
		URSSnapPreviewOverlay.m \
		URSThemeIntegration.m \
		URSWindowOutline.m \
		URSProfiler.m \
		URSImageUpload.m \
		URSBackgroundRender.m \
		URSShapePath.m \
		URSCompositorLookup.m \
		URSShadowOverrides.m \
		URSUtilityRestackOrder.m \
		URSConfigureRequestPolicy.m \
		URSFramePacer.m \
		URSDamagePolicy.m \
		URSTitlebarRegistry.m \
		URSProjection.m \
		URSFlipGeometry.m \
		URSWindowFlipEffect.m \
		URSCompositingManager+WindowFlip.m \
		URSFlipSideGeometry.m \
		URSFlipSidePlan.m \
		URSCloseRequestPlan.m \
		URSZoomPlan.m \
		URSWindowAnimation.m \
		URSFlipSideOrphans.m \
		URSFlipSideController.m \
		GSThemeTitleBar.m \
		xcb/XCBConnection.m \
		xcb/XCBWindow.m \
		xcb/XCBFrame.m \
		xcb/XCBTitleBar.m \
		xcb/XCBScreen.m \
		xcb/XCBVisual.m \
		xcb/XCBCursor.m \
		xcb/XCBRegion.m \
		xcb/XCBShape.m \
		xcb/URSSnapZone.m \
		xcb/XCBReply.m \
		xcb/XCBAttributesReply.m \
		xcb/XCBGeometryReply.m \
		xcb/XCBQueryTreeReply.m \
		xcb/services/EWMHService.m \
		xcb/services/ICCCMService.m \
		xcb/services/XCBAtomService.m \
		xcb/services/TitleBarSettingsService.m \
		xcb/utils/XCBCreateWindowTypeRequest.m \
		xcb/utils/XCBWindowTypeResponse.m \
		xcb/utils/Comparators.m \
		xcb/utils/Transformers.m

WINDOWMANAGER_LIBS = \
		$(shell pkg-config --libs xcb xcb-icccm xcb-xfixes xcb-aux xcb-cursor xcb-shape xcb-randr) \
		$(shell pkg-config --libs xcursor) \
		-lxcb-util -lX11 -lXext \
		-lxcb-composite -lxcb-render -lxcb-damage -lxcb-shm -lxcb-present
