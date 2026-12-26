//
//  URSFocusManager.m
//  uroswm - Focus Tracking and Window Resolution
//
//  Manages which window has focus, resolves window/frame/titlebar/client
//  relationships, checks focusability, and reassigns focus after window removal.
//

#import "URSFocusManager.h"
#import "URSDocumentWindow.h"
#import "URSInputFocusPolicy.h"
#import "URSProfiler.h"
#import "XCBScreen.h"
#import "XCBAttributesReply.h"
#import "EWMHService.h"
#import "URSThemeIntegration.h"
#import <AppKit/AppKit.h>

@interface URSFocusManager ()
@property (strong, nonatomic) NSMutableSet *recentlyAutoFocusedWindowIds;
@property (strong, nonatomic) NSMutableSet *desktopWindowIdsThatHadFocus;
@property (assign, nonatomic) BOOL userInputSeen;
@end

@implementation URSFocusManager

- (void)refreshAppKitActivationState
{
    if (!NSApp) {
        return;
    }

    // The WindowManager is not a user-facing application and must NOT take
    // part in the cross-app activation protocol.  Calling
    // -activateIgnoringOtherApps: here broadcasts a distributed
    // NSApplicationDidBecomeActiveNotification (NSWorkspace's
    // _GSWorkspaceCenter forwards it to the distributed notification center,
    // gdnc).  Every other GNUstep app then resigns and broadcasts
    // NSApplicationDidResignActiveNotification, and the resulting
    // resign/become pair ping-pongs through gdnc forever - the "two active
    // states never resolved" problem described further below.  The newly
    // focused app activates itself through the backend as soon as it gains
    // X11 input focus, so the WM has no reason to activate itself at all.
    [NSApp updateWindows];

    NSMenu *menu = [NSApp mainMenu];
    if (menu) {
        [menu update];
    }
}

- (instancetype)initWithConnection:(XCBConnection *)aConnection
                   selectionWindow:(XCBWindow *)aSelectionWindow
{
    self = [super init];
    if (!self) return nil;

    _connection = aConnection;
    _selectionManagerWindow = aSelectionWindow;
    _lastFocusedWindowId = XCB_NONE;
    _previousFocusedWindowId = XCB_NONE;
    _recentlyAutoFocusedWindowIds = [[NSMutableSet alloc] init];

    return self;
}

#pragma mark - Focus Tracking

- (void)trackFocusGain:(xcb_window_t)clientWindowId
{
    if (clientWindowId != XCB_NONE && clientWindowId != self.lastFocusedWindowId) {
        self.previousFocusedWindowId = self.lastFocusedWindowId;
        self.lastFocusedWindowId = clientWindowId;
    }
}

- (uint32_t)recordedPidForClientWindowId:(xcb_window_t)clientId
{
    return [[self windowForClientWindowId:clientId] pid];
}

- (void)ensureFocusAfterWindowRemoval:(xcb_window_t)removedClientId pid:(uint32_t)removedPid
{
    // If the xcb connection is wedged, every xcb_*_reply we'd issue here
    // returns NULL and trips an unguarded deref somewhere downstream. Bail
    // early — there is no useful focus rebuild to do against a dead server.
    if (xcb_connection_has_error([self.connection connection])) {
        return;
    }

    URS_PROFILE_BEGIN(focusResolve);
    if (removedClientId != self.lastFocusedWindowId) {
        if (self.lastFocusedWindowId == XCB_NONE) {
            URS_PROFILE_END(focusResolve);
            return;
        }
        XCBWindow *currentFocus = [self windowForClientWindowId:self.lastFocusedWindowId];
        if (currentFocus && [self isWindowFocusable:currentFocus allowDesktop:NO]) {
            URS_PROFILE_END(focusResolve);
            return;
        }
        self.lastFocusedWindowId = XCB_NONE;
    }

    xcb_window_t targetId = XCB_NONE;

    // First, try to find a focusable window from the same application (PID)
    // This ensures that when a window closes, another window from the same app
    // gets focus if available (and not minimized).
    targetId = [self focusableWindowWithPid:removedPid excluding:removedClientId];

    if (targetId == XCB_NONE && self.previousFocusedWindowId != XCB_NONE &&
        self.previousFocusedWindowId != removedClientId) {
        XCBWindow *previousWindow = [self windowForClientWindowId:self.previousFocusedWindowId];
        if (previousWindow && [self isWindowFocusable:previousWindow allowDesktop:NO]) {
            targetId = self.previousFocusedWindowId;
        }
    }

    if (targetId == XCB_NONE) {
        targetId = [self desktopWindowCandidateExcluding:removedClientId];
    }

    if (targetId == XCB_NONE) {
        targetId = [self anyFocusableWindowExcluding:removedClientId];
    }

    XCBWindow *targetWindow = targetId != XCB_NONE ? [self windowForClientWindowId:targetId] : nil;
    if (!targetWindow) {
        /* The closed window was the last one: the X server reverted the
           focus to None, where every key is lost, the desktop's global
           shortcuts included. */
        xcb_set_input_focus([self.connection connection], XCB_INPUT_FOCUS_POINTER_ROOT,
                            URSFallbackFocusTarget(XCB_NONE), XCB_CURRENT_TIME);
        [self.connection flush];
        self.lastFocusedWindowId = XCB_NONE;
        [self refreshAppKitActivationState];
        URS_PROFILE_END(focusResolve);
        return;
    }

    [targetWindow focus];
    [self refreshAppKitActivationState];

    self.previousFocusedWindowId = self.lastFocusedWindowId;
    self.lastFocusedWindowId = targetId;
    URS_PROFILE_END(focusResolve);
}

- (void)focusWindowDelayed:(XCBWindow *)clientWindow
{
    if (!clientWindow) {
        return;
    }

    xcb_window_t windowId = [clientWindow window];
    NSNumber *windowIdNum = @(windowId);

    if ([self.recentlyAutoFocusedWindowIds containsObject:windowIdNum]) {
        //NSLog(@"[Focus] Window %u already auto-focused recently, skipping", windowId);
        return;
    }

    //NSLog(@"[Focus] Focusing window %u after theme applied", windowId);
    if ([self isWindowFocusable:clientWindow allowDesktop:NO]) {
        [clientWindow focus];
        [self refreshAppKitActivationState];
        [self.recentlyAutoFocusedWindowIds addObject:windowIdNum];
        //NSLog(@"[Focus] Successfully focused window %u", windowId);

        [self performSelector:@selector(removeWindowFromRecentlyFocused:)
                   withObject:windowIdNum
                   afterDelay:1.0];
    }
}

- (void)focusWindowAfterThemeApplied:(XCBWindow *)clientWindow
{
    [self focusWindowDelayed:clientWindow];
}

- (void)focusNewlyMappedWindow:(XCBWindow *)clientWindow
{
    if (!clientWindow) {
        return;
    }

    xcb_window_t windowId = [clientWindow window];
    NSNumber *windowIdNum = @(windowId);

    // Don't steal focus from an already-focused window.  A window that maps
    // while another is focused (e.g. a background app finishing startup, or
    // an automation-driven launch) must not yank focus - that is what kept
    // xterm's titlebar "active" while Processes stole focus a moment after
    // activate had focused xterm, and the two active states never resolved.
    // Exceptions: the newly mapped window IS the focused window, or it is a
    // sibling of the focused one (same app - a dialog/alert/sheet of the
    // frontmost app may still grab focus).
    if (self.lastFocusedWindowId != XCB_NONE
        && self.lastFocusedWindowId != windowId)
      {
        XCBWindow *focused = [self windowForClientWindowId:self.lastFocusedWindowId];
        BOOL sameApp = NO;
        /* The desktop holds the focus only as the place where keys go when
         * no window can take them (URSFallbackFocusTarget), so an
         * application window mapping while it has it is not stealing: at
         * login the first window (Setup Assistant) came up with the focus
         * still on the desktop and took no key until clicked. */
        if (focused && [self isDesktopWindow:focused])
          {
            sameApp = YES;
          }
        else if (focused && [focused respondsToSelector: @selector(window)])
          {
            EWMHService *ewmh = [EWMHService sharedInstanceWithConnection:self.connection];
            uint32_t newPid = [ewmh netWMPidForWindow:clientWindow];
            uint32_t curPid = [ewmh netWMPidForWindow:focused];
            sameApp = (newPid != (uint32_t)-1 && newPid == curPid);
          }
        if (!sameApp)
          {
            return;
          }
      }

    //NSLog(@"[Focus] Focusing newly mapped window %u", windowId);
    if ([self isWindowFocusable:clientWindow allowDesktop:NO]) {
        [clientWindow focus];
        [self refreshAppKitActivationState];
        [self.recentlyAutoFocusedWindowIds addObject:windowIdNum];
        [self trackFocusGain:windowId];
        //NSLog(@"[Focus] Successfully focused newly mapped window %u", windowId);

        // Remove from anti-spam set after 1 second to allow other windows to be focused
        [self performSelector:@selector(removeWindowFromRecentlyFocused:)
                   withObject:windowIdNum
                   afterDelay:1.0];
    }
}

- (void)removeWindowFromRecentlyFocused:(NSNumber *)windowIdNum
{
    [self.recentlyAutoFocusedWindowIds removeObject:windowIdNum];
}

#pragma mark - Focusability Queries

- (void)noteUserInput
{
    self.userInputSeen = YES;
}

- (XCBWindow *)windowToRestoreAfterDesktopGrab:(xcb_window_t)focusedId
{
    XCBWindow *desktop = [self windowForClientWindowId:focusedId];
    if (!desktop || ![self isDesktopWindow:desktop]) {
        return nil;
    }
    if (!self.desktopWindowIdsThatHadFocus) {
        self.desktopWindowIdsThatHadFocus = [NSMutableSet set];
    }
    NSNumber *key = @(focusedId);
    BOOL hadFocus = [self.desktopWindowIdsThatHadFocus containsObject:key];
    [self.desktopWindowIdsThatHadFocus addObject:key];

    XCBWindow *previous = self.lastFocusedWindowId != XCB_NONE
        ? [self windowForClientWindowId:self.lastFocusedWindowId] : nil;
    BOOL previousUsable = previous && ![self isDesktopWindow:previous]
        && [self isWindowFocusable:previous allowDesktop:NO];
    if (!URSDesktopGrabIsStartupActivation(hadFocus, self.userInputSeen, previousUsable)) {
        return nil;
    }
    return previous;
}

- (BOOL)isDesktopWindow:(XCBWindow *)window
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self.connection];
    return [[window windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]];
}

- (BOOL)isWindowFocusable:(XCBWindow *)window allowDesktop:(BOOL)allowDesktop
{
    if (!window) {
        return NO;
    }

    if (self.selectionManagerWindow &&
        [window window] == [self.selectionManagerWindow window]) {
        return NO;
    }

    if ([window needDestroy]) {
        return NO;
    }

    if ([window isMinimized]) {
        return NO;
    }

    [window updateAttributes];
    XCBAttributesReply *attrs = [window attributes];
    if (attrs && attrs.mapState != XCB_MAP_STATE_VIEWABLE) {
        return NO;
    }

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self.connection];
    NSString *windowType = [window windowType];

    BOOL isMenuWindow =
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeMenu]] ||
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypePopupMenu]] ||
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeDropdownMenu]];

    if (isMenuWindow) {
        return NO;
    }

    BOOL isOtherNonFocusType =
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeTooltip]] ||
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeNotification]] ||
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeDock]] ||
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeToolbar]] ||
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeSplash]];

    if (isOtherNonFocusType) {
        return NO;
    }

    BOOL isDesktopWindow =
        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]];
    if (isDesktopWindow && !allowDesktop) {
        return NO;
    }

    return YES;
}

- (xcb_window_t)desktopWindowCandidateExcluding:(xcb_window_t)excludedId
{
    NSDictionary *windowsMap = [self.connection windowsMap];
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self.connection];

    for (NSString *mapWindowId in windowsMap) {
        XCBWindow *mapWindow = [windowsMap objectForKey:mapWindowId];
        if (!mapWindow) continue;

        XCBWindow *clientWindow = [self clientWindowForWindow:mapWindow fallbackFrame:nil];
        if (!clientWindow) continue;

        xcb_window_t clientId = [clientWindow window];
        if (clientId == excludedId) continue;

        if ([self isWindowFocusable:clientWindow allowDesktop:YES]) {
            NSString *windowType = [clientWindow windowType];
            if ([windowType isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]]) {
                return clientId;
            }
        }
    }

    return XCB_NONE;
}

- (xcb_window_t)anyFocusableWindowExcluding:(xcb_window_t)excludedId
{
    NSDictionary *windowsMap = [self.connection windowsMap];

    for (NSString *mapWindowId in windowsMap) {
        XCBWindow *mapWindow = [windowsMap objectForKey:mapWindowId];
        if (!mapWindow) continue;

        XCBWindow *clientWindow = [self clientWindowForWindow:mapWindow fallbackFrame:nil];
        if (!clientWindow) continue;

        xcb_window_t clientId = [clientWindow window];
        if (clientId == excludedId) continue;

        if ([self isWindowFocusable:clientWindow allowDesktop:NO]) {
            return clientId;
        }
    }

    return XCB_NONE;
}

- (xcb_window_t)focusableWindowWithPid:(uint32_t)pid excluding:(xcb_window_t)excludedId
{
    // 0 is what a window without _NET_WM_PID records.
    if (pid == 0) {
        return XCB_NONE;
    }

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self.connection];
    XCBWindow *root = [self.connection rootWindowForScreenNumber:0];
    if (!root) {
        return XCB_NONE;
    }

    // The window in front, not the first one some dictionary lists: a
    // window replaced by a new one closes after the new one has opened on
    // top of it, and an application makes key whichever of its windows is
    // offered the focus, if only for a moment.
    xcb_connection_t *conn = [self.connection connection];
    xcb_query_tree_reply_t *tree =
        xcb_query_tree_reply(conn, xcb_query_tree(conn, [root window]), NULL);
    if (!tree) {
        return XCB_NONE;
    }

    xcb_window_t found = XCB_NONE;
    xcb_window_t *children = xcb_query_tree_children(tree);
    // Bottom to top, so the walk starts from the end.
    for (int i = xcb_query_tree_children_length(tree) - 1; i >= 0; i--) {
        XCBWindow *child = [self.connection windowForXCBId:children[i]];
        XCBWindow *clientWindow = [self clientWindowForWindow:child fallbackFrame:nil];
        if (!clientWindow || [clientWindow window] == excludedId) {
            continue;
        }
        if ([ewmhService netWMPidForWindow:clientWindow] != pid) {
            continue;
        }
        if ([self isWindowFocusable:clientWindow allowDesktop:NO]) {
            found = [clientWindow window];
            break;
        }
    }
    free(tree);
    return found;
}

#pragma mark - Window Resolution Utilities

- (XCBWindow *)clientWindowForWindow:(XCBWindow *)window
                       fallbackFrame:(XCBFrame *)frame
{
    if (!window) {
        if (frame && [frame isKindOfClass:[XCBFrame class]]) {
            return [frame childWindowForKey:ClientWindow];
        }
        return nil;
    }

    if ([window isKindOfClass:[XCBFrame class]]) {
        return [(XCBFrame *)window childWindowForKey:ClientWindow];
    }

    if ([window isKindOfClass:[XCBTitleBar class]]) {
        XCBFrame *parentFrame = (XCBFrame *)[window parentWindow];
        if (parentFrame) {
            return [parentFrame childWindowForKey:ClientWindow];
        }
    }

    if ([window parentWindow] &&
        [[window parentWindow] isKindOfClass:[XCBFrame class]]) {
        return window;
    }

    if ([window parentWindow] &&
        [[window parentWindow] isKindOfClass:[XCBTitleBar class]]) {
        XCBFrame *parentFrame = (XCBFrame *)[[window parentWindow] parentWindow];
        if (parentFrame) {
            return [parentFrame childWindowForKey:ClientWindow];
        }
    }

    if (frame && [frame isKindOfClass:[XCBFrame class]]) {
        return [frame childWindowForKey:ClientWindow];
    }

    return window;
}

- (xcb_window_t)clientWindowIdForWindowId:(xcb_window_t)windowId
{
    if (windowId == XCB_NONE) {
        return XCB_NONE;
    }

    XCBWindow *window = [self.connection windowForXCBId:windowId];
    XCBWindow *clientWindow = [self clientWindowForWindow:window fallbackFrame:nil];
    if (clientWindow) {
        return [clientWindow window];
    }

    NSDictionary *windowsMap = [self.connection windowsMap];
    for (NSString *mapWindowId in windowsMap) {
        XCBWindow *mapWindow = [windowsMap objectForKey:mapWindowId];
        if (mapWindow && [mapWindow isKindOfClass:[XCBFrame class]]) {
            XCBFrame *frame = (XCBFrame *)mapWindow;
            XCBWindow *client = [frame childWindowForKey:ClientWindow];
            if (client && [client window] == windowId) {
                return windowId;
            }
        }
    }

    return windowId;
}

- (XCBWindow *)windowForClientWindowId:(xcb_window_t)clientId
{
    if (clientId == XCB_NONE) {
        return nil;
    }

    XCBWindow *window = [self.connection windowForXCBId:clientId];
    if (window) {
        return window;
    }

    NSDictionary *windowsMap = [self.connection windowsMap];
    for (NSString *mapWindowId in windowsMap) {
        XCBWindow *mapWindow = [windowsMap objectForKey:mapWindowId];
        if (mapWindow && [mapWindow isKindOfClass:[XCBFrame class]]) {
            XCBFrame *frame = (XCBFrame *)mapWindow;
            XCBWindow *client = [frame childWindowForKey:ClientWindow];
            if (client && [client window] == clientId) {
                return client;
            }
        }
    }

    return nil;
}

- (void)activateFrame:(XCBWindow *)frame {
    XCBWindow *clientWindow = [frame documentClient];
    XCBTitleBar *titleBar = [frame documentTitleBar];
    if (!clientWindow) {
        NSLog(@"[FocusManager] WARNING: frame %u has no client window to activate", [frame window]);
        return;
    }

    [clientWindow focus];
    [frame raiseAsDocument];
    [self.connection restackDockWindowsAbove];

    if (titleBar) {
        [titleBar setIsAbove:YES];
        [titleBar setButtonsAbove:YES];
        if (![titleBar isGSThemeActive]) {
            [titleBar drawTitleBarComponents];
            [self.connection drawAllTitleBarsExcept:titleBar];
        } else {
            // The raised window must not show up with its old inactive
            // titlebar until the client has taken focus and its FocusIn
            // arrives, a few frames later.
            [URSThemeIntegration showTitlebarsWithActiveFrame:(XCBFrame *)frame
                                                   connection:self.connection];
        }
    }
}

@end
