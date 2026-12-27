//
//  EWMH.h
//  XCBKit
//
//  Created by Alessandro Sangiuliano on 07/01/20.
//  Copyright (c) 2020 alex. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "XCBConnection.h"
#import "XCBWindow.h"
#import "XCBAtomService.h"

/*** define motif stuff in this class ***/

#define MWM_HINTS_FUNCTIONS   (1L << 0)
#define MWM_HINTS_DECORATIONS (1L << 1)
#define MWM_HINTS_INPUT_MODE  (1L << 2)
#define MWM_HINTS_STATUS      (1L << 3)

/* functions */
#define MWM_FUNC_ALL          (1L << 0)
#define MWM_FUNC_RESIZE       (1L << 1)
#define MWM_FUNC_MOVE         (1L << 2)
#define MWM_FUNC_MINIMIZE     (1L << 3)
#define MWM_FUNC_MAXIMIZE     (1L << 4)
#define MWM_FUNC_CLOSE        (1L << 5)

/* decorations */
#define MWM_DECOR_ALL         (1L << 0)
#define MWM_DECOR_BORDER      (1L << 1)
#define MWM_DECOR_RESIZEH     (1L << 2)
#define MWM_DECOR_TITLE       (1L << 3)
#define MWM_DECOR_MENU        (1L << 4)
#define MWM_DECOR_MINIMIZE    (1L << 5)
#define MWM_DECOR_MAXIMIZE    (1L << 6)



//Actually it is a singleton

@interface EWMHService : NSObject
{
    // The window last published as active, so that an application whose
    // own window has the focus is not left without an active window
    xcb_window_t lastActiveWindowId;

}

@property (strong, nonatomic) NSArray *atoms;
@property (strong, nonatomic) XCBConnection *connection;
@property (strong, nonatomic) XCBAtomService *atomService;


// Root window properties (some are also messages too)
@property (strong, nonatomic)NSString* EWMHSupported;
@property (strong, nonatomic)NSString* EWMHClientList;
@property (strong, nonatomic)NSString* EWMHClientListStacking;
@property (strong, nonatomic)NSString* EWMHNumberOfDesktops;
@property (strong, nonatomic)NSString* EWMHDesktopGeometry;
@property (strong, nonatomic)NSString* EWMHDesktopViewport;
@property (strong, nonatomic)NSString* EWMHCurrentDesktop;
@property (strong, nonatomic)NSString* EWMHDesktopNames;
@property (strong, nonatomic)NSString* EWMHActiveWindow;
@property (strong, nonatomic)NSString* EWMHWorkarea;
@property (strong, nonatomic)NSString* EWMHSupportingWMCheck;
@property (strong, nonatomic)NSString* EWMHVirtualRoots;
@property (strong, nonatomic)NSString* EWMHDesktopLayout;
@property (strong, nonatomic)NSString* EWMHShowingDesktop;

// Root Window Messages
@property (strong, nonatomic)NSString* EWMHCloseWindow;
@property (strong, nonatomic)NSString* EWMHMoveresizeWindow;
@property (strong, nonatomic)NSString* EWMHWMMoveresize;
@property (strong, nonatomic)NSString* EWMHRestackWindow;
@property (strong, nonatomic)NSString* EWMHRequestFrameExtents;

// Application window properties
@property (strong, nonatomic)NSString* EWMHWMName;
@property (strong, nonatomic)NSString* EWMHWMVisibleName;
@property (strong, nonatomic)NSString* EWMHWMIconName;
@property (strong, nonatomic)NSString* EWMHWMVisibleIconName;
@property (strong, nonatomic)NSString* EWMHWMDesktop;
@property (strong, nonatomic)NSString* EWMHWMWindowType;
@property (strong, nonatomic)NSString* EWMHWMState;
@property (strong, nonatomic)NSString* EWMHWMAllowedActions;
@property (strong, nonatomic)NSString* EWMHWMStrut;
@property (strong, nonatomic)NSString* EWMHWMStrutPartial;
@property (strong, nonatomic)NSString* EWMHWMIconGeometry;
@property (strong, nonatomic)NSString* EWMHWMIcon;
@property (strong, nonatomic)NSString* EWMHWMPid;
@property (strong, nonatomic)NSString* EWMHWMHandledIcons;
@property (strong, nonatomic)NSString* EWMHWMUserTime;
@property (strong, nonatomic)NSString* EWMHWMUserTimeWindow;
@property (strong, nonatomic)NSString* EWMHWMFrameExtents;

// The window types (used with EWMH_WMWindowType)
@property (strong, nonatomic)NSString* EWMHWMWindowTypeDesktop;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeDock;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeToolbar;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeMenu;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeUtility;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeSplash;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeDialog;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeDropdownMenu;
@property (strong, nonatomic)NSString* EWMHWMWindowTypePopupMenu;

@property (strong, nonatomic)NSString* EWMHWMWindowTypeTooltip;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeNotification;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeCombo;
@property (strong, nonatomic)NSString* EWMHWMWindowTypeDnd;

@property (strong, nonatomic)NSString* EWMHWMWindowTypeNormal;

// The application window states (used with EWMH_WMWindowState)
@property (strong, nonatomic)NSString* EWMHWMStateModal;
@property (strong, nonatomic)NSString* EWMHWMStateSticky;
@property (strong, nonatomic)NSString* EWMHWMStateMaximizedVert;
@property (strong, nonatomic)NSString* EWMHWMStateMaximizedHorz;
@property (strong, nonatomic)NSString* EWMHWMStateShaded;
@property (strong, nonatomic)NSString* EWMHWMStateSkipTaskbar;
@property (strong, nonatomic)NSString* EWMHWMStateSkipPager;
@property (strong, nonatomic)NSString* EWMHWMStateHidden;
@property (strong, nonatomic)NSString* EWMHWMStateFullscreen;
@property (strong, nonatomic)NSString* EWMHWMStateAbove;
@property (strong, nonatomic)NSString* EWMHWMStateBelow;
@property (strong, nonatomic)NSString* EWMHWMStateDemandsAttention;

// The application window allowed actions (used with EWMH_WMAllowedActions)
@property (strong, nonatomic)NSString* EWMHWMActionMove;
@property (strong, nonatomic)NSString* EWMHWMActionResize;
@property (strong, nonatomic)NSString* EWMHWMActionMinimize;
@property (strong, nonatomic)NSString* EWMHWMActionShade;
@property (strong, nonatomic)NSString* EWMHWMActionStick;
@property (strong, nonatomic)NSString* EWMHWMActionMaximizeHorz;
@property (strong, nonatomic)NSString* EWMHWMActionMaximizeVert;
@property (strong, nonatomic)NSString* EWMHWMActionFullscreen;
@property (strong, nonatomic)NSString* EWMHWMActionChangeDesktop;
@property (strong, nonatomic)NSString* EWMHWMActionClose;
@property (strong, nonatomic)NSString* EWMHWMActionAbove;
@property (strong, nonatomic)NSString* EWMHWMActionBelow;

// Window Manager Protocols
@property (strong, nonatomic)NSString* EWMHWMPing;
@property (strong, nonatomic)NSString* EWMHWMSyncRequest;
@property (strong, nonatomic)NSString* EWMHWMFullscreenMonitors;

// Other properties
@property (strong, nonatomic)NSString* EWMHWMFullPlacement;
@property (strong, nonatomic)NSString* UTF8_STRING;
@property (strong, nonatomic)NSString* MANAGER;
@property (strong, nonatomic)NSString* KdeNetWFrameStrut;
@property (strong, nonatomic)NSString* MotifWMHints;
// _ACTIVE_APPLICATION (root, CARDINAL): the PID of the frontmost
// application, also when it has no window.  Written by the WM, read by
// Menu.app, which then shows that application's own menu.
@property (strong, nonatomic)NSString* GershwinActiveApp;

//GNUstep properties
@property (strong, nonatomic)NSString *GNUStepMiniaturizeWindow;
@property (strong, nonatomic)NSString *GNUStepHideApp;
@property (strong, nonatomic)NSString *GNUStepWmAttr;
@property (strong, nonatomic)NSString *GNUStepTitleBarState;
@property (strong, nonatomic)NSString *GNUStepFrameOffset;

//Added EWMH properties

@property (strong, nonatomic)NSString *EWMHStartupId;
@property (strong, nonatomic)NSString *EWMHFrameExtents;
@property (strong, nonatomic)NSString *EWMHStrutPartial;
@property (strong, nonatomic)NSString *EWMHVisibleIconName;

// Custom window properties for debugging
@property (strong, nonatomic)NSString *WindowId;

// Gershwin spatial path atoms (Workspace <-> WM communication)
@property (strong, nonatomic)NSString *GWSpatialPath;
@property (strong, nonatomic)NSString *GWSpatialNavigate;


+ (id) sharedInstanceWithConnection:(XCBConnection*)aConnection;

- (id) initWithConnection:(XCBConnection*)aConnection;

- (void) putPropertiesForRootWindow:(XCBWindow*) rootWindow andWmWindow:(XCBWindow*) wmWindow;

- (void) changePropertiesForWindow:(XCBWindow*) aWindow
                          withMode:(uint8_t) mode
                      withProperty:(NSString*) propertyKey
                          withType:(xcb_atom_t) type
                        withFormat:(uint8_t) format
                    withDataLength:(uint32_t) dataLength
                          withData:(const void *) data;

- (void *) getProperty:(NSString*) aPropertyName
          propertyType:(xcb_atom_t) propertyType
             forWindow:(XCBWindow*)aWindow
                delete:(BOOL)deleteProperty
                length:(uint32_t)len;

// Value of a UTF8_STRING property, or nil if it is absent or of another type.
- (NSString *) utf8StringProperty:(NSString *)aPropertyName forWindow:(XCBWindow *)aWindow;

- (void) updateNetFrameExtentsForWindow:(XCBWindow*)aWindow;
- (void) updateNetFrameExtentsForWindow:(XCBWindow*)aWindow andExtents:(uint32_t[])extents;

// YES when the client's own _GNUSTEP_WM_ATTR window_style carries
// NSUtilityWindowMask (16).  Read this instead of _NET_WM_WINDOW_TYPE: the
// active Eau theme republishes every NSPanel's _NET_WM_WINDOW_TYPE as
// _NET_WM_WINDOW_TYPE_DIALOG (GSDisplayServer+Eau.m's popup-menu-type fix),
// so that EWMH property no longer distinguishes a utility panel from an
// ordinary dialog once Eau has touched it.
- (BOOL) clientDeclaresUtilityWindowStyle:(XCBWindow*)aWindow;

// YES while the client's _GNUSTEP_WM_ATTR extra_flags say that the document
// of the window has unsaved changes.
- (BOOL) clientDeclaresEditedDocument:(XCBWindow*)aWindow;

// YES when the client's _GNUSTEP_WM_ATTR window_level is
// NSFloatingWindowLevel (2) or higher - a broader check than
// clientDeclaresUtilityWindowStyle: (which looks at the style mask, not
// the level): catches a floating panel that never set
// NSUtilityWindowMask too.
- (BOOL) clientDeclaresFloatingOrAboveLevel:(XCBWindow*)aWindow;

// The client's _GNUSTEP_WM_ATTR window_level (NSWindow.h levels); NO when
// the client published none.
- (BOOL) clientWindowLevel:(int32_t *)level forWindow:(XCBWindow*)aWindow;

// YES when the window's own _NET_WM_STATE property lists
// _NET_WM_STATE_MODAL.  A modal dialog must end up above every other
// window of its application, including its utility/floating panels, no
// matter which of them last asked to be raised - reading the live
// property (rather than caching the flag from a ClientMessage) keeps this
// correct whether MODAL was set before the first map or added afterwards.
- (BOOL) windowDeclaresModalState:(XCBWindow*)aWindow;
- (void) updateNetWmWindowTypeDockForWindow:(XCBWindow*)aWindow;
- (BOOL) ewmhClientMessage:(NSString*)anAtomMessageName;
- (void) handleClientMessage:(NSString*)anAtomMessageName forWindow:(XCBWindow*)aWindow data:(xcb_client_message_data_t)someData;
- (xcb_get_property_reply_t *) netWmIconFromWindow:(XCBWindow*)aWindow;
- (void) updateNetClientList;
- (void) updateNetActiveWindow:(XCBWindow*)aWindow;
- (void) updateNetActiveWindow:(XCBWindow*)aWindow requestedByPager:(BOOL)byPager;
// Says that no window is active (None) when `window` is the active window:
// it is going away, and a client must not be left naming it.
- (void) clearNetActiveWindowIfItIs:(xcb_window_t)window;
- (void) updateGershwinActiveAppForPid:(pid_t)pid;
/* Makes an application the frontmost one without focusing a window of it:
 * an application without a window (the active window is cleared), or the
 * one whose desktop was clicked. */
- (void) activateGershwinAppForPid:(pid_t)pid;
- (void) updateNetSupported:(NSArray*)atomsArray forRootWindow:(XCBWindow*)aRootWindow;
- (void) updateGNUStepFrameOffsetsForRootWindow:(XCBWindow*)aRootWindow;
/* The same with the compositor's state given, for the time before it is
 * known whether the compositor runs. */
- (void) updateGNUStepFrameOffsetsForRootWindow:(XCBWindow*)aRootWindow
                               compositorActive:(BOOL)compositorActive;
- (void) updateNetWmState:(XCBWindow*) aWindow;
- (uint32_t) netWMPidForWindow:(XCBWindow *)aWindow;
- (void) toggleFullscreenForWindow:(XCBWindow *)aWindow;

// ICCCM/EWMH Strut and Workarea support
- (BOOL) readStrutForWindow:(XCBWindow*)aWindow strut:(uint32_t[4])outStrut;
- (BOOL) readStrutPartialForWindow:(XCBWindow*)aWindow strut:(uint32_t[12])outStrut;
- (void) updateWorkareaForRootWindow:(XCBWindow*)rootWindow 
                                   x:(int32_t)x 
                                   y:(int32_t)y 
                               width:(uint32_t)width 
                              height:(uint32_t)height;
- (BOOL) isWindowTypeDock:(XCBWindow*)aWindow;
- (BOOL) readWorkareaForRootWindow:(XCBWindow*)rootWindow x:(int32_t*)outX y:(int32_t*)outY width:(uint32_t*)outWidth height:(uint32_t*)outHeight;

// EWMH Client Window Properties (atoms management)
- (void) setNetWmDesktopForWindow:(XCBWindow*)aWindow desktop:(uint32_t)desktopIndex;
- (void) setNetWmAllowedActionsForWindow:(XCBWindow*)aWindow;
- (void) setWindowIdAtomForWindow:(XCBWindow*)aWindow;
- (void) initializeClientWindowAtomsForWindow:(XCBWindow*)aWindow;

- (void) dealloc;

@end
