//
//  XCBConnection.h
//  XCBKit
//
//  Created by alex on 27/04/19.
//  Copyright (c) 2019 alex. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "XCBScreen.h"
#import "XCBVisual.h"
#import "XCBCreateWindowTypeRequest.h"
#import "XCBWindowTypeResponse.h"
#import "XCBReply.h"
#import "URSSnapZone.h"
#include <xcb/xcb.h>

#define FRAMEMASK   XCB_EVENT_MASK_EXPOSURE | XCB_EVENT_MASK_BUTTON_PRESS | \
                    XCB_EVENT_MASK_STRUCTURE_NOTIFY | XCB_EVENT_MASK_BUTTON_RELEASE | XCB_EVENT_MASK_KEY_PRESS |\
                    XCB_EVENT_MASK_BUTTON_MOTION | XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY |\
                    XCB_EVENT_MASK_FOCUS_CHANGE | XCB_EVENT_MASK_ENTER_WINDOW | XCB_EVENT_MASK_LEAVE_WINDOW |\
                    XCB_EVENT_MASK_VISIBILITY_CHANGE | XCB_EVENT_MASK_PROPERTY_CHANGE | XCB_EVENT_MASK_POINTER_MOTION |       \
                    XCB_CW_CURSOR

#define CLIENTLISTSIZE 1000
#define WINDOWSMAPUPDATED @"windowsMapUpdated"

@class XCBWindow;
@class EWMHService;
@class XCBAtomService;

/* Set by an application on a window it orders itself on click (see
 * -clientOrdersItselfOnClick:). */
#define URSOrdersOnClickProperty @"_GW_ORDERS_ON_CLICK"
/* CARDINAL, rows a client asks to hide at its top (AGENTS.md, "Hidden top
   rows"). */
#define URSCropTopProperty @"_GERSHWIN_CROP_TOP"
@class XCBRegion;
@class URSLiveMiniatureController;

// What only the window manager above XCBKit knows about closing a client:
// whether another window stands in for it, and whether it shows a sheet.
@protocol XCBCloseRequestRouting <NSObject>
// YES when the request was dealt with by closing another window shown in
// the client's place (the terminal on the back of a turned window).
- (BOOL)closeRequestTakenOverForClient:(XCBWindow *)client;
// YES when the client shows a sheet, which is the client asking the user.
- (BOOL)clientShowsSheet:(XCBWindow *)client;
@end

// Per-monitor areas, provided by the window manager layer above, which
// knows the lit monitors and the panels' struts.
@protocol XCBMonitorAreas <NSObject>
// The usable rect (struts removed) of the monitor `rect` belongs to.
- (NSRect)usableRectForRect:(NSRect)rect;
// The whole monitor `rect` belongs to.
- (NSRect)monitorRectForRect:(NSRect)rect;
// The RandR primary monitor, whole and with the struts removed.
- (NSRect)primaryMonitorRect;
- (NSRect)usableRectOfPrimaryMonitor;
@end

@interface XCBConnection : NSObject
{
    xcb_connection_t *connection;
    NSString *displayName;
    NSMutableDictionary *windowsMap;
	NSMutableArray *screens;
	BOOL needFlush;
    xcb_timestamp_t currentTime;
    xcb_window_t clientList[CLIENTLISTSIZE];
}

@property (nonatomic, assign) BOOL dragState;
@property (strong, nonatomic) XCBRegion* damagedRegions;
@property (nonatomic, assign) BOOL xfixesInitialized;
@property (nonatomic, assign) BOOL resizeState;
@property (nonatomic, assign) NSInteger clientListIndex;
@property (nonatomic, assign, readonly) BOOL isAWindowManager;
@property (nonatomic, assign) BOOL isWindowsMapUpdated;

// Cached workarea for drag performance
@property (nonatomic, assign) BOOL workareaValid;
@property (nonatomic, weak) id<XCBMonitorAreas> monitorAreas;
// What maximize fills for a frame at `rect`: its monitor's usable area, or
// _NET_WORKAREA (else the screen) while no monitor areas are known.
- (XCBRect)maximizedAreaForRect:(XCBRect)rect;
// What fullscreen fills for a frame at `rect`: its whole monitor, or the
// screen while no monitor areas are known.
- (XCBRect)fullscreenAreaForRect:(XCBRect)rect;
@property (nonatomic, assign) int32_t cachedWorkareaX;
@property (nonatomic, assign) int32_t cachedWorkareaY;
@property (nonatomic, assign) uint32_t cachedWorkareaWidth;
@property (nonatomic, assign) uint32_t cachedWorkareaHeight;

// Expected focus tracking to prevent race conditions
@property (nonatomic, assign) xcb_window_t expectedFocusWindow;
@property (nonatomic, assign) xcb_timestamp_t expectedFocusTimestamp;

// Edge snap detection state
@property (nonatomic, assign) SnapZone pendingSnapZone;
// Frame being moved by its titlebar while dragState is set
@property (nonatomic, strong) XCBFrame *draggedFrame;
@property (nonatomic, assign) BOOL snapPreviewShown;
@property (nonatomic, assign) BOOL adoptingExistingWindows;
@property (nonatomic, weak) id<XCBCloseRequestRouting> closeRequestRouter;
@property (nonatomic, strong) URSLiveMiniatureController *liveMiniatures;

+ (XCBConnection *) sharedConnectionAsWindowManager:(BOOL)asWindowManager;
- (xcb_connection_t *) connection;
/**
 * init with DISPLAY and screeen to NULL
 */
- (id) initAsWindowManager:(BOOL)isWindowManager;
- (id) initWithXcbConnection:(xcb_connection_t*)aConnection andDisplay:(NSString*)aDisplay asWindowManager:(BOOL)isWindowManager;
- (id) initWithDisplay:(NSString *) aDisplay asWindowManager:(BOOL)isWindowManager;
- (void) registerWindow:(XCBWindow*) aWindow;
- (void) unregisterWindow:(XCBWindow *) aWindow;
- (void) restackDockWindowsAbove;
/** The lowest dock on screen: ordinary windows are raised to right below it. */
- (XCBWindow *) lowestMappedDock;
- (void) reassertAboveFramesForPid:(uint32_t)pid;
/** The highest of a frame and the palettes of its application: what stops the
 * whole application (a sheet) goes directly above it. */
- (XCBFrame *) topmostFrameOfFrameAndPalettes:(XCBFrame *)aFrame;
- (void) keepTransientFramesAboveTheirOwners;
- (void) lowerNormalWindowBeneathAllPeers:(XCBWindow *)aWindow;
- (void) lowerNormalWindowAboveDesktop:(XCBWindow *)aWindow;
- (void) noteClientContentDamage:(xcb_window_t)windowId
                          area:(xcb_rectangle_t)area;
- (NSMutableDictionary *) windowsMap;
- (void) setWindowsMap:(NSMutableDictionary *)aWindowsMap;
- (void) closeConnection;
- (XCBWindow*) windowForXCBId:(xcb_window_t)anId;
/* NO once the window was destroyed and unregistered.  An animation that
 * ends after its window was destroyed still runs its completion, which must
 * then leave the gone window alone. */
- (BOOL)stillManages:(XCBWindow *)aWindow;
/* YES when the client window carries _GW_ORDERS_ON_CLICK (CARDINAL, nonzero):
 * its application brings the window forward and activates it itself when its
 * content is clicked - on the press, or on the release when the view under
 * the pointer asks to delay it, or not at all when a drag starts there. */
- (BOOL)clientOrdersItselfOnClick:(XCBWindow *)clientWindow;
- (int) flush;
- (void) setNeedFlush:(BOOL) aNeedFlushChoice;
- (XCBWindow *) createWindowWithDepth: (uint8_t) depth
			  withParentWindow: (XCBWindow *) aParentWindow
				 withXPosition: (int16_t) xPosition
				 withYPosition: (int16_t) yPosition
					 withWidth: (int16_t) width
					withHeight: (int16_t) height
			  withBorrderWidth: (uint16_t) borderWidth
				  withXCBClass: (uint16_t) xcbClass
				  withVisualId: (XCBVisual*) aVisual
				 withValueMask: (uint32_t) valueMask
				 withValueList: (const uint32_t *) valueList
                registerWindow:(BOOL)reg;

- (XCBWindowTypeResponse*) createWindowForRequest:(XCBCreateWindowTypeRequest*) aRequest registerWindow:(BOOL) reg;
- (void) checkScreens;
- (NSMutableArray*) screens;
- (void) grabServer;
- (void) ungrabServer;

/*** HANDLE EVENTS ***/

- (void) handleMapNotify: (xcb_map_notify_event_t*)anEvent;
- (void) handleUnMapNotify:(xcb_unmap_notify_event_t *) anEvent;
- (void) handleMapRequest: (xcb_map_request_event_t*)anEvent;
- (void) handleUnmapRequest:(xcb_unmap_window_request_t*)anEvent;
- (void) handleCreateNotify: (xcb_create_notify_event_t*)anEvent;
- (void) handleButtonPress: (xcb_button_press_event_t*)anEvent;
- (void) handleButtonRelease: (xcb_button_release_event_t*)anEvent;
- (void) handleKeyPress: (xcb_key_press_event_t*)anEvent;
- (void) handleKeyRelease: (xcb_key_release_event_t*)anEvent;
- (void) handleMotionNotify: (xcb_motion_notify_event_t*)anEvent;
- (void) handleEnterNotify: (xcb_enter_notify_event_t*)anEvent;
- (void) handleLeaveNotify: (xcb_leave_notify_event_t*)anEvent;
- (void) handleExpose: (xcb_expose_event_t*)anEvent;
- (void) handleCirculateRequest: (xcb_circulate_request_event_t*)anEvent;
- (void) handleConfigureWindowRequest: (xcb_configure_request_event_t*)anEvent;
- (void) handleConfigureNotify: (xcb_configure_notify_event_t*)anEvent;
- (void) handleReparentNotify: (xcb_reparent_notify_event_t*)anEvent;
- (void) handlePropertyNotify: (xcb_property_notify_event_t*)anEvent;
- (void) handleClientMessage: (xcb_client_message_event_t*)anEvent;
- (void) handleDestroyNotify: (xcb_destroy_notify_event_t*)anEvent;
- (void) handleFocusOut: (xcb_focus_out_event_t*)anEvent;
- (void) handleFocusIn: (xcb_focus_in_event_t*)anEvent;
- (void) handleVisibilityEvent: (xcb_visibility_notify_event_t*)anEvent;

/*** SENDS EVENTS ***/

- (void) sendEvent:(const char*)anEvent toClient:(XCBWindow*)aWindow propagate:(BOOL)propagating;

/*** DEAL WITH WINDOW STUFFS ***/

- (void) reparentWindow: (XCBWindow*) aWindow toWindow:(XCBWindow*)parentWindow position:(XCBPoint)position;
- (void) releaseClientWindow:(XCBWindow*)aClient toRootAt:(XCBPoint)position;
/* Takes a framed client out of its frame onto the root window, where it is
 * on the screen now, destroys the frame and forgets the client, frame and
 * titlebar. */
- (void) unframeClientWindow:(XCBWindow *)aClient root:(XCBWindow *)rootWindow;
/* The next map request for this window (real or synthesized) frames it as
 * an ordinary window although its hints ask for none, with its client area
 * left where it is on the screen (XCBWindow framedAsOrdinary), and closing
 * it runs closeHandler: a client whose window has no decoration offers no
 * close of its own. */
- (void) frameNextMapOfWindow:(xcb_window_t)aWindow asOrdinaryClosedBy:(void (^)(void))closeHandler;
- (void) mapWindow: (XCBWindow*) aWindow;
- (void) unmapWindow:(XCBWindow*)aWindow;
- (void) addDamagedRegion:(XCBRegion*) damagedRegion;
- (void) borderClickedForFrameWindow:(XCBFrame*)aFrame withEvent:(xcb_button_press_event_t*)anEvent;
- (void)drawAllTitleBarsExcept:(XCBTitleBar *)aTitileBar;
// Takes the screen over from the window manager that has it, if any, by the
// ICCCM 2.8 manager selection WM_Sn, and redirects the root's children.
// NO when the screen could not be taken.
- (BOOL)becomeWindowManagerOfScreen:(uint32_t)screenId selectionWindow:(XCBWindow *)selectionWindow;
// An event read while the takeover waited, oldest first, or NULL.  The
// caller frees it.
- (xcb_generic_event_t *)nextDeferredEvent;

/*** ACCESSORS ***/

- (xcb_timestamp_t) currentTime;
- (void) setCurrentTime:(xcb_timestamp_t)time;
- (XCBWindow*) rootWindowForScreenNumber:(int)number;
- (xcb_window_t*) clientList;
- (XCBPoint) frameOriginConstrainedToWorkarea:(XCBPoint)origin size:(XCBSize)size;

/*** WINDOW TILING ***/

- (void)centerActiveWindow;
- (void)centerFrame:(XCBFrame *)frame;
- (void)tileActiveWindowLeft;
- (void)tileActiveWindowRight;
- (void)tileActiveWindowToZone:(SnapZone)zone;
- (void)maximizeFrameVertically:(XCBFrame *)frame;
- (void)maximizeFrameHorizontally:(XCBFrame *)frame;
- (void)showSnapPreviewForZone:(SnapZone)zone frame:(XCBFrame *)frame;
- (void)hideSnapPreview;
- (void)executeSnapForZone:(SnapZone)zone frame:(XCBFrame *)frame;

/*** STRUTS / WORKAREA ***/

// Clamps a proposed frame position (root coords) so the frame stays inside
// the cached _NET_WORKAREA - keeps x, only pushes y down when it would sit
// inside a top strut (menu bar), and keeps at least a sliver on every edge.
// A no-op when the workarea cache is not valid (no struts known yet).
- (XCBPoint)clampFramePosition:(XCBPoint)pos size:(XCBSize)size;

// Re-clamps every currently mapped frame against the (just refreshed)
// workarea - called after _NET_WORKAREA changes, so windows already
// sitting under a strut (or a strut that grew) get pushed back into view.
- (void)reclampAllFramesToWorkarea;

@end
