//
//  URSFocusManager.h
//  uroswm - Focus Tracking and Window Resolution
//
//  Manages which window has focus, resolves window/frame/titlebar/client
//  relationships, checks focusability, and reassigns focus after window removal.
//

#import <Foundation/Foundation.h>
#import "XCBConnection.h"
#import "XCBWindow.h"
#import "XCBFrame.h"
#import "XCBTitleBar.h"

@interface URSFocusManager : NSObject

@property (weak, nonatomic) XCBConnection *connection;
@property (weak, nonatomic) XCBWindow *selectionManagerWindow;
@property (assign, nonatomic) xcb_window_t lastFocusedWindowId;
@property (assign, nonatomic) xcb_window_t previousFocusedWindowId;

- (instancetype)initWithConnection:(XCBConnection *)connection
                   selectionWindow:(XCBWindow *)selectionWindow;

// Focus tracking
- (void)trackFocusGain:(xcb_window_t)clientWindowId;
// Bring the window forward and give it focus, as a click on its titlebar
// does.
- (void)activateFrame:(XCBWindow *)frame;
// removedPid is the window's _NET_WM_PID as recorded when it was mapped:
// take it with -recordedPidForClientWindowId: before the connection forgets
// the window, because a client may destroy it before its unmap is handled.
- (void)ensureFocusAfterWindowRemoval:(xcb_window_t)removedClientId pid:(uint32_t)removedPid;
- (uint32_t)recordedPidForClientWindowId:(xcb_window_t)clientId;
- (void)focusWindowDelayed:(XCBWindow *)clientWindow;
- (void)focusWindowAfterThemeApplied:(XCBWindow *)clientWindow;
- (void)focusNewlyMappedWindow:(XCBWindow *)clientWindow;
- (void)refreshAppKitActivationState;
- (void)removeWindowFromRecentlyFocused:(NSNumber *)windowIdNum;

// Focusability queries
- (BOOL)isWindowFocusable:(XCBWindow *)window allowDesktop:(BOOL)allowDesktop;
// A mouse click was seen, so a desktop taking the focus is the user's doing.
- (void)noteUserInput;
// The window that must get the focus back when the desktop window (focused
// id) took it as its startup activation, else nil.  The grab is counted as
// used up, so only the first one is undone.
- (XCBWindow *)windowToRestoreAfterDesktopGrab:(xcb_window_t)focusedId;
- (xcb_window_t)anyFocusableWindowExcluding:(xcb_window_t)excludedId;
- (xcb_window_t)desktopWindowCandidateExcluding:(xcb_window_t)excludedId;
- (xcb_window_t)focusableWindowWithPid:(uint32_t)pid excluding:(xcb_window_t)excludedId;

// Window resolution utilities (frame/titlebar/client lookups)
- (XCBWindow *)clientWindowForWindow:(XCBWindow *)window
                       fallbackFrame:(XCBFrame *)frame;
- (xcb_window_t)clientWindowIdForWindowId:(xcb_window_t)windowId;
- (XCBWindow *)windowForClientWindowId:(xcb_window_t)clientId;

@end
