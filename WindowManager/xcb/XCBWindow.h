//
//  XCBWindow.h
//  XCBKit
//
//  Created by alex on 28/04/19.
//  Copyright (c) 2019 alex. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "XCBTypes.h"
#import "XCBGeometryReply.h"
#include <xcb/xcb.h>
#import "XCBQueryTreeReply.h"
#import "XCBScreen.h"
#import "XCBAttributesReply.h"
#import "XCBVisual.h"
#import "XCBCursor.h"
#import "XCBShape.h"

#define CLIENT_SELECT_INPUT_EVENT_MASK XCB_EVENT_MASK_STRUCTURE_NOTIFY \
                                        | XCB_EVENT_MASK_PROPERTY_CHANGE \
                                        | XCB_EVENT_MASK_FOCUS_CHANGE

#define ROOT_WINDOW_EVENT_MASK \
XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT \
| XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY \
| XCB_EVENT_MASK_ENTER_WINDOW \
| XCB_EVENT_MASK_LEAVE_WINDOW \
| XCB_EVENT_MASK_STRUCTURE_NOTIFY \
| XCB_EVENT_MASK_BUTTON_PRESS \
| XCB_EVENT_MASK_BUTTON_RELEASE \
| XCB_EVENT_MASK_FOCUS_CHANGE \
| XCB_EVENT_MASK_PROPERTY_CHANGE

@class XCBConnection;

@interface XCBWindow : NSObject
{
	xcb_window_t window;
	XCBWindow *parentWindow;
	XCBWindow *aboveWindow;
	BOOL isMapped;
    uint32_t windowMask;
}


typedef NS_ENUM(NSInteger, WindowState)
{
    ICCCM_WM_STATE_WITHDRAWN = 0,
    ICCCM_WM_STATE_NORMAL = 1,
    ICCCM_WM_STATE_ICONIC = 3
};

@property (nonatomic, assign) xcb_gcontext_t graphicContextId;
@property (nonatomic, assign) XCBRect windowRect;
@property (nonatomic, assign) XCBRect oldRect;
@property (nonatomic, assign) XCBRect originalRect;
@property (nonatomic, assign) BOOL decorated;
@property (nonatomic, assign) BOOL isCloseButton;
@property (nonatomic, assign) BOOL isMinimizeButton;
@property (nonatomic, assign) BOOL isMaximizeButton;
@property (nonatomic) XCBConnection* connection;
@property (nonatomic, assign) BOOL needDestroy;
@property (nonatomic, assign) xcb_pixmap_t pixmap;
@property (nonatomic, assign) xcb_pixmap_t dPixmap;
@property (nonatomic, assign) BOOL firstRun; //find a better solution
@property (nonatomic, assign) BOOL pointerGrabbed;
@property (strong, nonatomic) NSMutableArray* allowedActions;
@property (nonatomic, assign) XCBSize pixmapSize;
@property (strong, nonatomic) NSMutableArray *icons;
@property (strong, nonatomic) XCBScreen *screen;
@property (strong, nonatomic) XCBAttributesReply *attributes;
@property (nonatomic, assign) BOOL isFocused;
// Number of synthetic UnmapNotify events to silently absorb (from reparenting a mapped client).
@property (nonatomic, assign) int ignoreUnmapCount;
@property (strong, nonatomic) NSMutableDictionary *cachedWMHints;
@property (assign, nonatomic) BOOL hasInputHint;
/* NO for ICCCM's No Input model, which must never be given the focus. */
- (BOOL) acceptsInputFocus;
@property (strong, nonatomic) XCBCursor *cursor;
@property (strong, nonatomic) NSMutableArray *windowClass;
@property (strong, nonatomic) NSString *windowType;
// YES while the window's document has unsaved changes (extra_flags of the
// client's _GNUSTEP_WM_ATTR); the close button shows a dot then.
@property (nonatomic, assign) BOOL documentEdited;
// YES for a GNUstep NSPanel created with NSUtilityWindowMask.  Set once at
// MapRequest time (XCBConnection) from the client's _GNUSTEP_WM_ATTR
// window_style bits - NOT from _NET_WM_WINDOW_TYPE: the active Eau theme
// swizzles -setwindowlevel:: (GSDisplayServer+Eau.m) and republishes EVERY
// NSPanel's _NET_WM_WINDOW_TYPE as _NET_WM_WINDOW_TYPE_DIALOG (its own fix
// for popup-menu misclassification), so that EWMH property can no longer
// tell a utility panel from an ordinary dialog once Eau has touched it.
// Utility panels get a fixed-height titlebar, are exempt from
// WM_MIN_CLIENT_WIDTH/HEIGHT, and never show minimize/maximize controls -
// see XCBFrame.h and TitleBarSettingsService.
@property (nonatomic, assign) BOOL isUtilityPanel;
@property (strong, nonatomic) XCBWindow *leaderWindow;
@property (strong, nonatomic) XCBShape* shape;

/*** _NET_WM_STATE ***/

@property (nonatomic, assign) BOOL skipTaskBar;
@property (nonatomic, assign) BOOL skipPager;
@property (nonatomic, assign) BOOL isAbove;
@property (nonatomic, assign) BOOL isBelow;
// A window kept directly below another one, which every restack must leave
// it under (a drawer below its parent's frame); nil for most windows.
@property (weak, nonatomic) XCBWindow *stackedBelowWindow;
@property (nonatomic, assign) BOOL maximizedVertically;
@property (nonatomic, assign) BOOL maximizedHorizontally;
@property (nonatomic, assign) BOOL shaded;

// Pixel snapshot of the client's bitmap for real-change detection: damage
// events report REDRAWS, not differences - this snapshot is what tells an
// identical repaint apart from an actual pixel change.
@property (nonatomic, assign) void *contentSnapshot;
@property (nonatomic, assign) NSUInteger contentSnapshotSize;
@property (nonatomic, assign) uint16_t contentSnapshotW;
@property (nonatomic, assign) uint16_t contentSnapshotH;
@property (nonatomic, assign) BOOL isMaximized;
@property (nonatomic, assign) BOOL isMinimized;
@property (nonatomic, assign) BOOL fullScreen;
@property (nonatomic, assign) BOOL gotAttention;

/*** ALLOWED ACTIONS ***/

@property (nonatomic, assign) BOOL canMove;
@property (nonatomic, assign) BOOL canResize;
@property (nonatomic, assign) BOOL canMinimize;
@property (nonatomic, assign) BOOL canMaximizeVert;
@property (nonatomic, assign) BOOL canMaximizeHorz;
@property (nonatomic, assign) BOOL canFullscreen;
@property (nonatomic, assign) BOOL canChangeDesktop;
@property (nonatomic, assign) BOOL canClose;
@property (nonatomic, assign) BOOL canShade;
@property (nonatomic, assign) BOOL canStick;
@property (nonatomic, assign) BOOL alwaysOnTop;

/*** _NET_WM_PID ***/

@property (nonatomic, assign) u_int32_t pid;

// ARGB visual support for compositor alpha transparency
@property (nonatomic, assign) BOOL use32BitDepth;           // Use 32-bit depth for pixmaps (compositor mode)
@property (nonatomic, assign) xcb_visualid_t argbVisualId;  // 32-bit ARGB visual ID (0 = not set)

// Close-tracking: timer that fires a force-quit dialog if the window doesn't
// respond to WM_DELETE_WINDOW within the timeout.
@property (nonatomic, strong) NSTimer *closeTimer;

// A client the window manager shows as an ordinary window although its
// hints ask for no decoration and a fixed size (an orphaned flip side, see
// URSFlipSideController): it is framed, and may be resized, whatever they
// say.  Set before it is framed.
@property (nonatomic, assign) BOOL framedAsOrdinary;
// Run by -close instead of sending WM_DELETE_WINDOW, for a client that
// offers no close of its own; the window manager ends it some other way.
@property (nonatomic, copy) void (^closeHandler)(void);

- (void) cancelCloseTimer;
// YES when -close can ask the client to close: it takes WM_DELETE_WINDOW,
// or the window manager closes it through closeHandler.
- (BOOL) supportsCloseRequest;

- (xcb_window_t) window;
- (void) setWindow:(xcb_window_t) aWindow;
- (NSString*) windowIdStringValue;

// Title of this client window: the EWMH UTF-8 names, else ICCCM WM_NAME.
// Empty if none can be read; never nil.
- (NSString*) title;

- (id) initWithXCBWindow:(xcb_window_t) aWindow
           andConnection:(XCBConnection*)aConnection;

- (id) initWithXCBWindow:(xcb_window_t) aWindow
		withParentWindow:(XCBWindow*) aParent
           andConnection:(XCBConnection*) aConnection;

- (id) initWithXCBWindow:(xcb_window_t) aWindow
		withParentWindow:(XCBWindow*) aParent
		 withAboveWindow:(XCBWindow*) anAbove
          withConnection:(XCBConnection*) aConnection;

- (xcb_void_cookie_t) createGraphicContextWithMask:(uint32_t) aMask andValues:(uint32_t*) values;
- (void) destroyGraphicsContext;
- (void) createPixmap;
- (void) destroyPixmap;
- (void) clearArea:(XCBRect)aRect generatesExposure:(BOOL)aValue;
- (void) drawArea:(XCBRect)aRect;

- (XCBWindow*) parentWindow;
- (XCBWindow*) aboveWindow;
- (void) setParentWindow:(XCBWindow*) aParent;
- (void) setAboveWindow:(XCBWindow*) anAbove;
- (void) setIsMapped:(BOOL) mapped;
- (BOOL) isMapped;
- (void) updateAttributes;
- (BOOL) changeAttributes:(uint32_t[])values withMask:(uint32_t)aMask checked:(BOOL)check;
- (void) setWindowMask:(uint32_t) aMask;
- (uint32_t) windowMask;
- (void) setWindowBorderWidth:(uint32_t)border;
- (void) checkNetWMAllowedActions;
- (XCBQueryTreeReply*) queryTree;
- (XCBScreen*) onScreen;
- (XCBVisual*) visual;

- (void) maximizeToSize:(XCBSize)aSize andPosition:(XCBPoint)aPosition;
- (void) minimize;
- (void) hide;
// Asks the client to close.  YES when this window was asked and is expected
// to go (its frame may be marked as going); NO when another window was
// closed in its place or the client is busy asking the user in a sheet.
- (BOOL) close;
// YES when the client zooms its window itself from the title bar button
// (it lists _GNUSTEP_WM_ZOOM_WINDOW in WM_PROTOCOLS).
- (BOOL) zoomsItself;
// Asks the client to zoom its window, as its own zoom button would.
- (void) askClientToZoom;
- (void) restoreDimensionAndPosition;
- (void) restoreFromIconified;
- (void) destroy;
- (void) stackAbove;
- (void) stackBelow;
- (void) grabButton;
- (void) ungrabButton;
- (BOOL) grabPointer;
- (void) ungrabPointer;
- (XCBGeometryReply*) geometries;
- (XCBRect) rectFromGeometries;
- (void) updateRectsFromGeometries;
- (void) configureForEvent:(xcb_configure_request_event_t *)anEvent;
- (void) focus;
- (void) setIconicState;
- (void) setNormalState;
- (void) refreshCachedWMHints;
- (void) setInputFocus:(uint8_t)revertTo time:(xcb_timestamp_t)timestamp;
- (void) initCursor;
// The same with the cursors at `pixelSize` (0 = the theme's default size).
- (void) initCursorWithPixelSize:(uint32_t)pixelSize;
- (void) showLeftPointerCursor;
- (void) showResizeCursorForPosition:(MousePosition)position;
- (void) putWindowBackgroundWithPixmap:(xcb_pixmap_t)aPixmap;
- (void) refreshBorder;
- (void) reframeForDecorationChange;
// Title bar height of this window as decorated now: at the scale factor of
// its frame's monitor when the monitors' factors are mixed, else the global
// height.  Also right for a window that is not framed (yet).
- (uint16_t) decorationTitleHeight;
- (BOOL) updatePid;
- (BOOL) updateLeaderWindow;

/* Rows of the client the frame hides at the top, 0 for none.  Every rect of
 * the window manager is that of the visible part. */
@property (nonatomic, assign) uint16_t cropTop;
/* Reads URSCropTopProperty and applies it.  With keepFrame the frame stays as
 * it is and the client grows by the hidden rows; without, the client's size
 * is already the whole one, as when it is framed, and the frame shrinks. */
- (void)readCropTopKeepingFrame:(BOOL)keepFrame;
@end

/* xcb_configure_window for a framed client; values tell the visible part. */
void XCBConfigureClient(XCBWindow *client, uint16_t mask, const uint32_t *values);
