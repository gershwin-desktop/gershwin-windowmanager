//
//  XCBConnection.m
//  XCBKit
//
//  Created by alex on 27/04/19.
//  Copyright (c) 2019 alex. All rights reserved.
//

#import "XCBConnection.h"
#import "URSDocumentWindow.h"
#import "URSTransientStacking.h"
#import "EWMHService.h"
#import "XCBFrame.h"
#import "URSPreviousWindowManager.h"
#import "XCBTitleBar.h"
#import "Transformers.h"
#import "ICCCMService.h"
#import "XCBRegion.h"
#import <xcb/xcb_aux.h>
#import <enums/EIcccm.h>
#import "URSOutputScales.h"
#import "URSPointerCursor.h"
#import "TitleBarSettingsService.h"
#import "XCBTypes.h"
#import "URSThemeIntegration.h"
#import "URSOutputScale.h"
#import "URSUtilityRestackOrder.h"
#import "URSWindowOutline.h"
#import "URSShapePath.h"
#import "URSShapePathCompositing.h"
#import "URSLiveMiniatureController.h"
#import "URSInputFocusPolicy.h"
#import <GNUstepGUI/GSTheme.h>
#import <AppKit/NSColor.h>
#import <AppKit/NSGraphics.h>
#import <AppKit/NSApplication.h>
#import <AppKit/NSWindow.h>
#import <GNUstepGUI/GSDisplayServer.h>
#import <unistd.h>
#import <poll.h>
#import <math.h>

#import <objc/message.h> // for dynamic messaging to compositor helper
#import "URSCompositorLookup.h"

@protocol URSCompositingManaging <NSObject>
+ (instancetype)sharedManager;
- (BOOL)compositingActive;
- (void)updateBypassCompositorForWindow:(xcb_window_t)windowId;
- (void)setCloseAnimating:(BOOL)closeAnimating forWindow:(xcb_window_t)windowId;
- (void)captureCloseSnapshotNowForWindow:(xcb_window_t)windowId;
- (void)animateWindowMinimize:(xcb_window_t)windowId
                                         fromRect:(XCBRect)startRect
                                             toRect:(XCBRect)endRect;
- (void)animateWindowMinimize:(xcb_window_t)windowId
                                         fromRect:(XCBRect)startRect
                                             toRect:(XCBRect)endRect
                                         completion:(void (^)(void))completion;
- (void)animateWindowRestore:(xcb_window_t)windowId
                                        fromRect:(XCBRect)startRect
                                            toRect:(XCBRect)endRect;
- (void)animateWindowTransition:(xcb_window_t)windowId
                                                fromRect:(XCBRect)startRect
                                                    toRect:(XCBRect)endRect
                                                duration:(NSTimeInterval)duration
                                                        fade:(BOOL)fade;
- (void)animateWindowTransition:(xcb_window_t)windowId
                                                fromRect:(XCBRect)startRect
                                                    toRect:(XCBRect)endRect
                                                duration:(NSTimeInterval)duration
                                                        fade:(BOOL)fade
                                                 completion:(void (^)(void))completion;
- (void)animateWindowShrink:(xcb_window_t)windowId
                   fromRect:(XCBRect)startRect
                     toRect:(XCBRect)endRect
                   duration:(NSTimeInterval)duration;
- (void)animateWindowShrink:(xcb_window_t)windowId
                   fromRect:(XCBRect)startRect
                     toRect:(XCBRect)endRect
                   duration:(NSTimeInterval)duration
                 completion:(void (^)(void))completion;
+ (void)animateZoomRectsFromRect:(XCBRect)startRect
                          toRect:(XCBRect)endRect
                      connection:(XCBConnection *)connection
                          screen:(xcb_screen_t *)screen
                        duration:(NSTimeInterval)duration;
- (void)setSkipShadowForWindow:(xcb_window_t)windowId;
- (void)invalidateWindowPixmap:(xcb_window_t)windowId;
- (void)markStackingOrderDirty;
- (void)markStackingOrderDirtyForWindow:(xcb_window_t)windowId;
@end

// Find 32-bit ARGB visual for alpha transparency support
// Returns visual ID and fills in visualType if found
static xcb_visualid_t findARGBVisual(xcb_screen_t *screen, xcb_visualtype_t **outVisualType) {
    if (!screen) return 0;

    xcb_depth_iterator_t depth_iter = xcb_screen_allowed_depths_iterator(screen);

    for (; depth_iter.rem; xcb_depth_next(&depth_iter)) {
        if (depth_iter.data->depth != 32) continue;

        xcb_visualtype_iterator_t visual_iter = xcb_depth_visuals_iterator(depth_iter.data);

        for (; visual_iter.rem; xcb_visualtype_next(&visual_iter)) {
            xcb_visualtype_t *visual = visual_iter.data;

            // Look for TrueColor with 8-bit alpha channel
            if (visual->_class == XCB_VISUAL_CLASS_TRUE_COLOR) {
                if (outVisualType) *outVisualType = visual;
                return visual->visual_id;
            }
        }
    }

    return 0;
}

// How long a window manager handing over gets to put its windows back and
// destroy its selection window, as ICCCM 2.8 asks of it.
static const NSTimeInterval URSHandoverTimeout = 5.0;
// How long the server takes to destroy the windows of a process it lost.
static const NSTimeInterval URSTerminatedOwnerTimeout = 2.0;

@interface XCBConnection ()
{
    // Last titlebar ButtonPress, for double-click (WindowShade toggle) detection.
    xcb_timestamp_t _lastTitlebarClickTime;
    xcb_window_t _lastTitlebarClickWindow;
    // Window -> its close handler; see -frameNextMapOfWindow:asOrdinaryClosedBy:.
    NSMutableDictionary<NSNumber *, id> *_windowsToFrameAsOrdinary;
    // Events read while waiting for one in particular during the takeover,
    // in the order they came; the event loop handles them first.
    NSMutableArray<NSValue *> *_deferredEvents;
}
- (NSSet *)dockOwnerLeaders;
- (pid_t)windowManagerPIDOwningSelectionOfScreen:(uint32_t)screenId;
- (xcb_atom_t)windowManagerSelectionOfScreen:(uint32_t)screenId;
- (xcb_window_t)ownerOfSelection:(xcb_atom_t)selection;
- (BOOL)isDockPopup:(XCBWindow *)aWindow forDockOwnerLeaders:(NSSet *)dockOwnerLeaders;
@end

@implementation XCBConnection

@synthesize dragState;
@synthesize damagedRegions;
@synthesize xfixesInitialized;
@synthesize resizeState;
@synthesize clientListIndex;
@synthesize isAWindowManager;
@synthesize isWindowsMapUpdated;

ICCCMService *icccmService;
static XCBConnection *sharedInstance;


- (id)initAsWindowManager:(BOOL)isWindowManager
{
    return [self initWithDisplay:NULL asWindowManager:isWindowManager];
}

- (id)initWithDisplay:(NSString*)aDisplay asWindowManager:(BOOL)isWindowManager
{
    return [self initWithXcbConnection:NULL andDisplay:aDisplay asWindowManager:isWindowManager];
}

- (id)initWithXcbConnection:(xcb_connection_t*)aConnection andDisplay:(NSString *)aDisplay asWindowManager:(BOOL)isWindowManager
{
    self = [super init];
    
    if (self == nil)
    {
        NSLog(@"Unable to init!");
        return nil;
    }
    
    const char *localDisplayName = NULL;
    needFlush = NO;
    dragState = NO;
    isAWindowManager = isWindowManager;

    if (aDisplay == NULL)
    {
        //NSLog(@"[XCBConnection] Connecting to the default display in env DISPLAY");
    } else
    {
        //NSLog(@"XCBConnection: Creating connection with display: %@", aDisplay);
        localDisplayName = [aDisplay UTF8String];
    }

    windowsMap = [[NSMutableDictionary alloc] initWithCapacity:1000];
    isWindowsMapUpdated = NO;

    screens = [NSMutableArray new];

    if (aConnection)
        connection = aConnection;
    else
        connection = xcb_connect(localDisplayName, NULL);

    if (connection == NULL)
    {
        NSLog(@"Connection FAILED");
        self = nil;
        return nil;
    }

    if (xcb_connection_has_error(connection))
    {
        NSLog(@"Connection has ERROR");
        self = nil;
        return nil;
    }

//    int fd = xcb_get_file_descriptor(connection);
//
//    NSLog(@"XCBConnection: Connection: %d", fd);

    /** save all screens **/

    [self checkScreens];

    [EWMHService sharedInstanceWithConnection:self];
    currentTime = XCB_CURRENT_TIME;
    icccmService = [ICCCMService sharedInstanceWithConnection:self];

    clientListIndex = 0;

    resizeState = NO;

    // Initialize expected focus tracking
    _expectedFocusWindow = 0;
    _expectedFocusTimestamp = 0;

    [self flush];
    return self;
}

+ (XCBConnection *)sharedConnectionAsWindowManager:(BOOL)asWindowManager
{
    if (sharedInstance == nil)
    {
        if (asWindowManager)
        {
            //NSLog(@"[XCBConnection]: Creating shared connection as window manager...");
            sharedInstance = [[self alloc] initAsWindowManager:asWindowManager];
        }
        else
        {
            //NSLog(@"[XCBConnection]: Creating shared connection...");
            sharedInstance = [[self alloc] initAsWindowManager:asWindowManager];
        }
    }

    return sharedInstance;
}

- (xcb_connection_t *)connection
{
    return connection;
}

- (NSMutableDictionary *)windowsMap
{
    return windowsMap;
}

- (void) setWindowsMap:(NSMutableDictionary *)aWindowsMap
{
    windowsMap = aWindowsMap;
}

static BOOL URSIsOwnAppKitWindow(xcb_window_t win)
{
    GSDisplayServer *server = GSCurrentServer();
    if (server == nil || NSApp == nil)
    {
        return NO;
    }
    for (NSWindow *window in [NSApp windows])
    {
        if ((xcb_window_t)(uintptr_t)[server windowDevice:[window windowNumber]] == win)
        {
            return YES;
        }
    }
    return NO;
}

- (void)registerWindow:(XCBWindow *)aWindow
{
    if (!isAWindowManager)
        return;

    if (aWindow == nil)
    {
        NSLog(@"[XCBConnection] WARNING: Attempted to register nil window!");
        return;
    }

    xcb_window_t win = [aWindow window];

    NSNumber *key = [[NSNumber alloc] initWithInt:win];
    XCBWindow *window = [windowsMap objectForKey:key];
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];

    if (window != nil)
    {
        // Window already registered - skip duplicate registration
        window = nil;
        key = nil;
        ewmhService = nil;
        return;
    }
    
    // Windows this connection created (frames, titlebars, their buttons and
    // resize handles, the supporting window) are the window manager's own,
    // never clients: telling them apart by class missed titlebars
    // registered before they became XCBTitleBars and every resize handle,
    // which then showed up in _NET_CLIENT_LIST with client properties.
    const xcb_setup_t *setup = xcb_get_setup(connection);
    if ((win & ~setup->resource_id_mask) == setup->resource_id_base)
    {
        win = 0;
    }
    // So are the windows it shows through AppKit (the Alt-Tab panel, the
    // overview's title and find field): they come from the GUI backend's
    // own connection, so the check above misses them, and the Dock and
    // pagers then listed them as applications' windows.
    else if (URSIsOwnAppKitWindow(win))
    {
        win = 0;
    }

    BOOL isRootWindow = NO;
    for (XCBScreen *screen in screens)
    {
        XCBWindow *screenRootWindow = [screen rootWindow];
        if (screenRootWindow && [screenRootWindow window] == win)
        {
            isRootWindow = YES;
            break;
        }
    }

    if (win != 0)
    {
        //NSLog(@"[XCBConnection] Adding the window %u in the windowsMap", win);
        clientList[clientListIndex++] = win;
        
        if (!isRootWindow)
        {
            // Initialize standard EWMH atoms for client windows
            [ewmhService initializeClientWindowAtomsForWindow:aWindow];
        }
    }

    [ewmhService updateNetClientList];
    [windowsMap setObject:aWindow forKey:key];
    isWindowsMapUpdated = YES;

    window = nil;
    key = nil;
    ewmhService = nil;
}

- (void)unregisterWindow:(XCBWindow *)aWindow
{
    if (!isAWindowManager)
        return;

    xcb_window_t win = [aWindow window];
    //if (win != 0)
    //    NSLog(@"[XCBConnection] Removing the window %u from the windowsMap", win);
    NSNumber *key = [[NSNumber alloc] initWithInt:win];
    [windowsMap removeObjectForKey:key];

    // Whatever was kept for this window's border goes with it.
    [URSThemeIntegration forgetFrameBorder:aWindow];
    
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    
    BOOL removed = FnRemoveWindowFromWindowsArray(clientList, clientListIndex, win);
    
    if (removed)
        clientListIndex--;

    [ewmhService updateNetClientList];

    ewmhService = nil;
    key = nil;
}

// The application owning a dock is identified by its ICCCM group leader, not
// by _NET_WM_PID: GNUstep only sets the PID when it saw the WM's EWMH support
// at startup, which an application launched together with the WM can miss.
- (NSSet *)dockOwnerLeaders
{
    NSString *dockType = [[EWMHService sharedInstanceWithConnection:self] EWMHWMWindowTypeDock];
    NSMutableSet *leaders = [NSMutableSet set];

    for (XCBWindow *aWindow in [windowsMap allValues])
    {
        xcb_window_t leader = [[aWindow leaderWindow] window];

        if (leader != XCB_NONE && [[aWindow windowType] isEqualToString:dockType])
            [leaders addObject:[NSNumber numberWithUnsignedInt:leader]];
    }
    return leaders;
}

// A dock never becomes the focused window, so the context menus and tooltips
// its own application opens from it never qualify for the focused-application
// raise and would end up beneath the very dock they belong to.  They only
// exist while the user interacts with the dock, so keeping them above it
// cannot cover the window the user is working with.
- (BOOL)isDockPopup:(XCBWindow *)aWindow forDockOwnerLeaders:(NSSet *)dockOwnerLeaders
{
    if ([aWindow decorated] || [aWindow isKindOfClass:[XCBFrame class]])
        return NO;
    if (![dockOwnerLeaders containsObject:
            [NSNumber numberWithUnsignedInt:[[aWindow leaderWindow] window]]])
        return NO;

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    NSString *type = [aWindow windowType];
    return !([type isEqualToString:[ewmhService EWMHWMWindowTypeDock]] ||
             [type isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]]);
}

// windowIds, reordered to match how the X server currently stacks them
// (bottom-most first), for feeding into URSUtilityRestackOrder.  A real,
// queried order - never NSDictionary/NSSet enumeration order - is the
// only way "keep the other siblings where they were" means anything.
// Any id not found as a root child (not expected for a mapped top-level
// window) is appended at the end, in the order it was given, so it is
// never silently dropped from the restack.
- (NSArray<NSNumber *> *)currentStackingOrderForWindowIds:(NSArray<NSNumber *> *)windowIds
{
    NSMutableSet<NSNumber *> *remaining = [NSMutableSet setWithArray:windowIds];
    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithCapacity:[windowIds count]];

    xcb_window_t rootWin = [[[[self screens] firstObject] rootWindow] window];
    xcb_query_tree_cookie_t treeCookie = xcb_query_tree(connection, rootWin);
    xcb_query_tree_reply_t *treeReply = xcb_query_tree_reply(connection, treeCookie, NULL);
    if (treeReply)
    {
        int n = xcb_query_tree_children_length(treeReply);
        xcb_window_t *kids = xcb_query_tree_children(treeReply);
        for (int i = 0; i < n; i++)
        {
            NSNumber *kidId = @(kids[i]);
            if ([remaining containsObject:kidId])
            {
                [order addObject:kidId];
                [remaining removeObject:kidId];
            }
        }
        free(treeReply);
    }

    for (NSNumber *windowId in windowIds)
    {
        if ([remaining containsObject:windowId])
            [order addObject:windowId];
    }

    return order;
}

// The managed windows of the given types, bottom first as the server
// stacks them now.
- (NSArray<XCBWindow *> *)windowsOfTypes:(NSSet<NSString *> *)types
{
    NSMutableArray<XCBWindow *> *windows = [NSMutableArray array];

    for (XCBWindow *aWindow in [windowsMap allValues])
    {
        if ([types containsObject:[aWindow windowType]])
            [windows addObject:aWindow];
    }
    return [self windowsInStackingOrder:windows];
}

- (NSArray<XCBWindow *> *)windowsInStackingOrder:(NSArray<XCBWindow *> *)windows
{
    NSMutableDictionary<NSNumber *, XCBWindow *> *byId = [NSMutableDictionary dictionary];
    for (XCBWindow *aWindow in windows)
        [byId setObject:aWindow forKey:@([aWindow window])];

    NSMutableArray<XCBWindow *> *ordered = [NSMutableArray arrayWithCapacity:[windows count]];
    for (NSNumber *windowId in [self currentStackingOrderForWindowIds:[byId allKeys]])
        [ordered addObject:[byId objectForKey:windowId]];
    return ordered;
}

// Raises windows to the top keeping the order they already have among
// themselves.  Windows already on top in that order do not move at all:
// the server reports nothing for a raise that changes nothing, so neither
// the compositor nor any client watching the stacking order wakes up.
- (void)raiseInStackingOrder:(NSArray<XCBWindow *> *)windows
{
    id<URSCompositingManaging> compositor = URSCompositor();

    for (XCBWindow *aWindow in [self windowsInStackingOrder:windows])
    {
        [aWindow stackAbove];
        if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)])
        {
            [compositor markStackingOrderDirtyForWindow:[aWindow window]];
        }
    }
}

- (XCBWindow *)lowestMappedDock
{
    NSString *dockType = [[EWMHService sharedInstanceWithConnection:self] EWMHWMWindowTypeDock];

    for (XCBWindow *aWindow in [self windowsOfTypes:[NSSet setWithObject:dockType]])
    {
        if ([aWindow isMapped])
            return aWindow;
    }
    return nil;
}

// Whether a frame that belongs below the docks is stacked above dock.
- (BOOL)ordinaryFrameCoversDock:(XCBWindow *)dock
{
    NSArray<XCBWindow *> *order = [self windowsInStackingOrder:[windowsMap allValues]];
    NSUInteger dockIndex = [order indexOfObjectIdenticalTo:dock];

    for (NSUInteger i = dockIndex + 1; i < [order count]; i++)
    {
        XCBWindow *aWindow = [order objectAtIndex:i];
        if (![aWindow isKindOfClass:[XCBFrame class]] || ![aWindow isMapped])
            continue;
        XCBWindow *client = [(XCBFrame *)aWindow childWindowForKey:ClientWindow];
        if (client && ![client isAbove] && ![client fullScreen])
            return YES;
    }
    return NO;
}

// Most callers have no particular window to favor - they just want the
// dock/above-state/transient invariants re-asserted after something else
// changed.  Only a raise ConfigureRequest (stack_mode=Above) knows which
// window the user actually asked to come out on top.
- (void)restackDockWindowsAbove
{
    [self restackDockWindowsAboveForRaisedWindow:0];
}

// raisedWindowId: the window whose own ConfigureRequest asked for
// stack_mode=Above, i.e. the window that must end up topmost among its
// same-application utility/transient siblings; 0 when this restack was
// not triggered by such a request, so those siblings just keep whatever
// order the server already has them in.
- (void)restackDockWindowsAboveForRaisedWindow:(uint32_t)raisedWindowId
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    NSString *dockType = [ewmhService EWMHWMWindowTypeDock];

    // PID of the currently focused application.  Auxiliary and transient
    // windows (dialogs, tooltips, notifications, menus) must stay above their
    // OWN application's windows, but must never be raised above a window of a
    // different application that the user just focused.  Without this guard a
    // leftover tooltip/notification/dialog from an unfocused app would pop on
    // top of the active window for no apparent reason whenever any window is
    // raised.
    uint32_t fpid = 0;
    {
        xcb_get_input_focus_cookie_t focC = xcb_get_input_focus(connection);
        xcb_get_input_focus_reply_t *focR = xcb_get_input_focus_reply(connection, focC, NULL);
        if (focR) {
            XCBWindow *fw = [self windowForXCBId:focR->focus];
            free(focR);
            if (fw) fpid = [fw pid];
        }
    }

    // Notify the compositor per restacked window: a raise only changes
    // pixels inside the raised window's extents, so the compositor can
    // repair just those instead of repainting the whole screen.
    id<URSCompositingManaging> compositor = URSCompositor();

    // Ordinary windows are raised to right below the docks, so the docks
    // usually are where they belong already and stay put.
    XCBWindow *lowestDock = [self lowestMappedDock];
    BOOL docksCovered = (lowestDock == nil || [self ordinaryFrameCoversDock:lowestDock]);
    if (docksCovered)
        [self raiseInStackingOrder:[self windowsOfTypes:[NSSet setWithObject:dockType]]];

    // Menu-type windows must remain above the dock so that context menus,
    // popup menus, and dropdown menus are always fully visible.
    // Stack them above the dock after the dock has been raised.
    NSSet<NSString *> *menuTypes = [NSSet setWithObjects:[ewmhService EWMHWMWindowTypeMenu],
                                                         [ewmhService EWMHWMWindowTypePopupMenu],
                                                         [ewmhService EWMHWMWindowTypeDropdownMenu],
                                                         nil];
    [self raiseInStackingOrder:[self windowsOfTypes:menuTypes]];

    // The docks were just raised above their own popups; put those back on top.
    if (docksCovered) {
        NSSet *dockOwnerLeaders = [self dockOwnerLeaders];
        NSMutableArray<XCBWindow *> *dockPopups = [NSMutableArray array];

        for (XCBWindow *aWindow in [windowsMap allValues])
        {
            if ([aWindow isMapped] &&
                [self isDockPopup:aWindow forDockOwnerLeaders:dockOwnerLeaders])
                [dockPopups addObject:aWindow];
        }
        [self raiseInStackingOrder:dockPopups];
    }

    // Fullscreen windows must stay above docks/panels even after restack.
    // This is why fullScreen may only ever mean _NET_WM_STATE_FULLSCREEN:
    // setting it for a merely maximized window pins that window above every
    // other window on each raise.
    for (XCBWindow *aWindow in [windowsMap allValues])
    {
        if ([aWindow fullScreen] && [[aWindow parentWindow] isKindOfClass:[XCBFrame class]])
        {
            XCBFrame *fsFrame = (XCBFrame *)[aWindow parentWindow];
            [fsFrame stackAbove];
            if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)])
            {
                [compositor markStackingOrderDirtyForWindow:[fsFrame window]];
            }
        }
    }

    // A window kept above (_NET_WM_STATE_ABOVE) stays above even a full
    // screen window: an application's controls floating over its own full
    // screen picture would be covered otherwise.
    // Titlebars and other children carry the flag for their own purposes,
    // so only windows of their own count here.
    for (XCBWindow *aWindow in [windowsMap allValues])
    {
        if (![aWindow isAbove] || ![aWindow isMapped] || [aWindow fullScreen])
            continue;
        if ([aWindow isKindOfClass:[XCBFrame class]] || [aWindow decorated]
            || [[aWindow parentWindow] isKindOfClass:[XCBFrame class]])
            continue;
        [aWindow stackAbove];
        if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)])
        {
            [compositor markStackingOrderDirtyForWindow:[aWindow window]];
        }
    }

    // All undecorated (auxiliary) windows of the focused application must
    // stay above their parent after any restack operation.  Broad check:
    // any window with the same PID that is not itself an XCBFrame.  This
    // loop runs on EVERY restack (not only a raise request), so several
    // same-app undecorated siblings (e.g. several Stickies notes) sitting
    // here too would otherwise have their order reshuffled by dictionary
    // order on every single focus change/map, undoing the deterministic
    // order the transient-window loop below works out - same fix, same
    // reason: never let windowsMap's enumeration order decide.
    if (fpid > 0) {
        NSMutableDictionary<NSNumber *, XCBWindow *> *auxCandidatesById =
            [NSMutableDictionary dictionary];
        for (XCBWindow *aWindow in [windowsMap allValues]) {
            if ([aWindow pid] != fpid) continue;
            if ([aWindow isKindOfClass:[XCBFrame class]]) continue;
            if ([aWindow decorated]) continue;
            // Kept below its parent, put back there at the end.
            if ([aWindow stackedBelowWindow]) continue;
            [auxCandidatesById setObject:aWindow forKey:@([aWindow window])];
        }

        if ([auxCandidatesById count] > 0) {
            NSMutableSet<NSNumber *> *auxModalIds = [NSMutableSet set];
            for (NSNumber *windowIdNumber in [auxCandidatesById allKeys]) {
                if ([ewmhService windowDeclaresModalState:[auxCandidatesById objectForKey:windowIdNumber]])
                    [auxModalIds addObject:windowIdNumber];
            }

            NSArray<NSNumber *> *auxServerOrder =
                [self currentStackingOrderForWindowIds:[auxCandidatesById allKeys]];
            NSArray<NSNumber *> *auxRaiseOrder =
                [URSUtilityRestackOrder raiseOrderForRequestedWindow:raisedWindowId
                                                 currentStackingOrder:auxServerOrder
                                                        modalWindowIds:auxModalIds];
            for (NSNumber *windowIdNumber in auxRaiseOrder) {
                XCBWindow *aWindow = [auxCandidatesById objectForKey:windowIdNumber];
                if (!aWindow) continue;
                [aWindow stackAbove];
                if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)])
                {
                    [compositor markStackingOrderDirtyForWindow:[aWindow window]];
                }
            }
        }
    }

    // Transient popup windows (dialog, tooltip, notification, utility, splash)
    // must stay above the dock so they are always visible.  Only transients of
    // the focused application are raised; transients belonging to other apps
    // must not cover the window the user is working with.
    {
        NSSet<NSString *> *transientTypes = [NSSet setWithObjects:
            [ewmhService EWMHWMWindowTypeDialog],
            [ewmhService EWMHWMWindowTypeTooltip],
            [ewmhService EWMHWMWindowTypeNotification],
            [ewmhService EWMHWMWindowTypeUtility],
            [ewmhService EWMHWMWindowTypeSplash],
            nil];
        [self flush];

        // Collect the candidates first rather than raising as we go: two
        // or more utility windows of the same app (e.g. several Stickies
        // notes) must come out in a deterministic order, not whatever
        // order -allValues happens to hand back.
        NSMutableDictionary<NSNumber *, XCBWindow *> *candidatesById =
            [NSMutableDictionary dictionary];
        for (XCBWindow *aWindow in [windowsMap allValues]) {
            if (![transientTypes containsObject:[aWindow windowType]]) continue;
            if (fpid == 0 || [aWindow pid] != fpid) continue;
            // Decorated transients already live inside a managed frame; there
            // is nothing to raise at the root level.
            if ([aWindow parentWindow] &&
                [[aWindow parentWindow] isKindOfClass:[XCBFrame class]]) continue;
            [candidatesById setObject:aWindow forKey:@([aWindow window])];
        }

        if ([candidatesById count] > 0) {
            // A modal dialog blocks the rest of its own application, so it
            // must never end up buried under a plain utility/floating panel
            // that happens to raise itself afterwards (found live in
            // Keychain: its password prompt is DIALOG+MODAL, and its own
            // utility panel kept stealing the top spot from it here).
            NSMutableSet<NSNumber *> *modalIds = [NSMutableSet set];
            for (NSNumber *windowIdNumber in [candidatesById allKeys]) {
                if ([ewmhService windowDeclaresModalState:[candidatesById objectForKey:windowIdNumber]])
                    [modalIds addObject:windowIdNumber];
            }

            NSArray<NSNumber *> *serverOrder =
                [self currentStackingOrderForWindowIds:[candidatesById allKeys]];
            NSArray<NSNumber *> *raiseOrder =
                [URSUtilityRestackOrder raiseOrderForRequestedWindow:raisedWindowId
                                                 currentStackingOrder:serverOrder
                                                        modalWindowIds:modalIds];
            for (NSNumber *windowIdNumber in raiseOrder) {
                XCBWindow *aWindow = [candidatesById objectForKey:windowIdNumber];
                if (!aWindow) continue;
                [aWindow stackAbove];
                if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)])
                {
                    [compositor markStackingOrderDirtyForWindow:[aWindow window]];
                }
            }
        }
        [self flush];
    }

    // Decorated floating/utility panels (isAbove, set at map time from
    // _GNUSTEP_WM_ATTR - see decorateWindow) are skipped by the transient
    // loop above ("nothing to raise at the root level"), but a real
    // reparenting frame IS something to raise: without this, a palette's
    // one-time stackAbove at creation gets undone the next time its own
    // document window is raised (every click into it calls this method),
    // since nothing re-asserts the panel's frame above it afterwards.
    // Only the focused application's own panels are re-raised, matching
    // the transient loop above.
    [self reassertAboveFramesForPid:fpid];

    [self keepTransientFramesAboveTheirOwners];

    // Windows kept directly below another (drawers below their parent's
    // frame) go back there after whatever the loops above raised.
    for (XCBWindow *aWindow in [windowsMap allValues])
    {
        XCBWindow *above = [aWindow stackedBelowWindow];
        if (!above || ![aWindow isMapped])
            continue;
        uint32_t values[2] = { [above window], XCB_STACK_MODE_BELOW };
        xcb_configure_window(connection, [aWindow window],
                             XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE, values);
        if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)])
        {
            [compositor markStackingOrderDirtyForWindow:[aWindow window]];
        }
    }

    ewmhService = nil;
}

// Re-raises every isAbove frame (utility/floating panel) belonging to
// application pid above wherever it now sits, and marks each one dirty for
// the compositor individually - same as every other loop in
// restackDockWindowsAbove, rather than the whole screen. Factored out so a
// window that maps before it holds input focus (a freshly launched app, or
// a second document from File>New racing ahead of the FocusIn that would
// otherwise trigger restackDockWindowsAbove) can re-assert its own
// application's palettes above itself immediately, using its own already
// known pid instead of waiting on focus.
// A framed window transient for another framed window (a dialog of a
// non-GNUstep program, QGIS's Measure tool) goes back above its owner's
// frame when it fell under it: the loops above raise only unframed
// transients, so a click into the owner buried the dialog.
- (void)keepTransientFramesAboveTheirOwners
{
    NSMutableDictionary<NSNumber *, XCBFrame *> *frameOfClient = [NSMutableDictionary dictionary];
    for (XCBWindow *aWindow in [windowsMap allValues]) {
        if (![aWindow isKindOfClass:[XCBFrame class]] || ![aWindow isMapped]) continue;
        XCBWindow *aClient = [(XCBFrame *)aWindow childWindowForKey:ClientWindow];
        if (aClient) [frameOfClient setObject:(XCBFrame *)aWindow forKey:@([aClient window])];
    }
    if ([frameOfClient count] < 2) return;

    // One round trip for all of them: this runs on every raise.
    NSArray<NSNumber *> *clients = [frameOfClient allKeys];
    xcb_get_property_cookie_t *cookies = calloc([clients count], sizeof(xcb_get_property_cookie_t));
    if (!cookies) return;
    for (NSUInteger i = 0; i < [clients count]; i++) {
        cookies[i] = xcb_get_property(connection, 0, [[clients objectAtIndex:i] unsignedIntValue],
                                      XCB_ATOM_WM_TRANSIENT_FOR, XCB_ATOM_WINDOW, 0, 1);
    }
    NSMutableDictionary<NSNumber *, NSNumber *> *ownerOf = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < [clients count]; i++) {
        xcb_get_property_reply_t *reply = xcb_get_property_reply(connection, cookies[i], NULL);
        if (!reply) continue;
        if (reply->type == XCB_ATOM_WINDOW && reply->format == 32
            && xcb_get_property_value_length(reply) >= 4) {
            xcb_window_t owner = *(xcb_window_t *)xcb_get_property_value(reply);
            NSNumber *client = [clients objectAtIndex:i];
            if (owner != XCB_NONE && owner != [client unsignedIntValue]
                && [frameOfClient objectForKey:@(owner)]) {
                [ownerOf setObject:@(owner) forKey:client];
            }
        }
        free(reply);
    }
    free(cookies);
    if ([ownerOf count] == 0) return;

    // Decide on frames, the windows the server stacks.
    NSMutableDictionary<NSNumber *, NSNumber *> *ownerFrameOf = [NSMutableDictionary dictionary];
    for (NSNumber *client in ownerOf) {
        [ownerFrameOf setObject:@([[frameOfClient objectForKey:[ownerOf objectForKey:client]] window])
                         forKey:@([[frameOfClient objectForKey:client] window])];
    }
    NSMutableSet<NSNumber *> *frameIds = [NSMutableSet setWithArray:[ownerFrameOf allKeys]];
    [frameIds addObjectsFromArray:[ownerFrameOf allValues]];
    NSArray<NSNumber *> *moves = URSTransientsToStackAboveOwners(
        ownerFrameOf, [self currentStackingOrderForWindowIds:[frameIds allObjects]]);
    if ([moves count] == 0) return;

    id<URSCompositingManaging> compositor = URSCompositor();
    for (NSNumber *frameId in moves) {
        uint32_t values[2] = { [[ownerFrameOf objectForKey:frameId] unsignedIntValue],
                               XCB_STACK_MODE_ABOVE };
        xcb_configure_window(connection, [frameId unsignedIntValue],
                             XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE, values);
        if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)]) {
            [compositor markStackingOrderDirtyForWindow:[frameId unsignedIntValue]];
        }
    }
    [self flush];
}

// The frames of an application that float over its ordinary windows
// (palettes, inspectors).
- (NSArray<XCBFrame *> *)framesKeptAboveForPid:(uint32_t)pid
{
    NSMutableArray<XCBFrame *> *frames = [NSMutableArray array];

    for (XCBWindow *aWindow in [windowsMap allValues]) {
        if (![aWindow isKindOfClass:[XCBFrame class]]) continue;
        XCBWindow *aClient = [(XCBFrame *)aWindow childWindowForKey:ClientWindow];
        if (!aClient || ![aClient isAbove]) continue;
        if ([aClient pid] != pid) continue;
        [frames addObject:(XCBFrame *)aWindow];
    }
    return frames;
}

- (XCBFrame *)topmostFrameOfFrameAndPalettes:(XCBFrame *)aFrame
{
    uint32_t pid = [[aFrame childWindowForKey:ClientWindow] pid];
    NSMutableArray<NSNumber *> *frameIds = [NSMutableArray array];

    if (pid == 0) return aFrame;
    for (XCBFrame *aPalette in [self framesKeptAboveForPid:pid]) {
        if (aPalette != aFrame && [aPalette isMapped])
            [frameIds addObject:@([aPalette window])];
    }
    if ([frameIds count] == 0) return aFrame;
    [frameIds addObject:@([aFrame window])];
    NSNumber *topmost = [[self currentStackingOrderForWindowIds:frameIds] lastObject];
    return (XCBFrame *)[self windowForXCBId:[topmost unsignedIntValue]];
}

- (void)reassertAboveFramesForPid:(uint32_t)pid
{
    if (pid == 0) return;

    id<URSCompositingManaging> compositor = URSCompositor();

    // Raised by their clients' levels, the highest last: a floating panel
    // and the alert it runs are both kept above, and in the order the
    // dictionary handed them out the panel could cover its own alert
    // (Force Quit Applications and its confirmation).
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    NSMutableDictionary<NSNumber *, NSNumber *> *frameLevels = [NSMutableDictionary dictionary];
    NSArray<XCBFrame *> *aboveFrames = [self framesKeptAboveForPid:pid];
    for (XCBFrame *aFrame in aboveFrames) {
        int32_t level = 0;
        [ewmhService clientWindowLevel:&level
                             forWindow:[aFrame childWindowForKey:ClientWindow]];
        [frameLevels setObject:@(level) forKey:@([aFrame window])];
    }
    NSArray<NSNumber *> *frameOrder = [URSUtilityRestackOrder
        idsInLevelOrder:[self currentStackingOrderForWindowIds:[frameLevels allKeys]]
                 levels:frameLevels];
    for (NSNumber *frameId in frameOrder) {
        XCBWindow *aFrame = [self windowForXCBId:[frameId unsignedIntValue]];
        [aFrame stackAbove];
        if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)])
        {
            [compositor markStackingOrderDirtyForWindow:[aFrame window]];
        }
    }

    // The palettes just went over everything of this application, including
    // its tooltips and popup menus, which are unframed and asked for a
    // higher level than the palettes: a tooltip of a palette's own control
    // showed behind that palette.  Unmapped ones count too: libs-back
    // raises a tooltip before it maps it, so this runs while it is unmapped.
    NSMutableDictionary<NSNumber *, NSNumber *> *levels = [NSMutableDictionary dictionary];
    for (XCBWindow *aWindow in [windowsMap allValues]) {
        if ([aWindow pid] != pid || [aWindow decorated]) continue;
        if ([aWindow isKindOfClass:[XCBFrame class]] ||
            [[aWindow parentWindow] isKindOfClass:[XCBFrame class]]) continue;
        int32_t level = 0;
        if ([ewmhService clientWindowLevel:&level forWindow:aWindow])
            [levels setObject:@(level) forKey:@([aWindow window])];
    }
    if ([levels count] > 0) {
        NSArray<NSNumber *> *raiseOrder = [URSUtilityRestackOrder
            idsAbovePalettesInStackingOrder:[self currentStackingOrderForWindowIds:[levels allKeys]]
                                     levels:levels];
        for (NSNumber *windowIdNumber in raiseOrder) {
            XCBWindow *aWindow = [self windowForXCBId:[windowIdNumber unsignedIntValue]];
            [aWindow stackAbove];
            if (compositor && [compositor respondsToSelector:@selector(markStackingOrderDirtyForWindow:)])
            {
                [compositor markStackingOrderDirtyForWindow:[aWindow window]];
            }
        }
    }
    [self flush];
}

// Called from the compositor damage path.  A dedicated Damage object is
// created on each managed client window (see URSCompositingManager
// -addWindow:), so a DamageNotify whose drawable IS that client window is an
// unambiguous, reliable signal that the application redrew its content.  The
// X server only emits damage when the client actually draws, so no pixel
// comparison is needed - the old snapshot-diff heuristic was fragile and
// missed redraws (e.g. Terminal.app output).
//
// This fires regardless of visibility: while WindowShaded the client window is
// deliberately left mapped and untouched, so it keeps drawing and its Damage
// object keeps reporting - the frame's own (clipped) Damage would be silent,
// which is exactly why the client-level object is what makes shaded-activity
// detection work.
- (void)noteClientContentDamage:(xcb_window_t)windowId
                           area:(xcb_rectangle_t)area
{
    // Resolve the owning managed frame by walking the tracked window
    // hierarchy (cheap, in-process - no X round-trips).  The drawable is
    // either the frame itself or, for the client-level Damage object, the
    // client child.
    XCBWindow *cur = [self windowForXCBId:windowId];
    XCBFrame *frame = nil;
    for (int i = 0; i < 16 && cur; i++) {
        if ([cur isKindOfClass:[XCBFrame class]]) {
            frame = (XCBFrame *)cur;
            break;
        }
        cur = [cur parentWindow];
    }
    if (!frame)
        return;

    // Only the client window's own drawable counts as content activity.
    // Titlebar/chrome redraws arrive on their own windows and are ignored.
    XCBWindow *client = [frame childWindowForKey:ClientWindow];
    if (!client || [client window] != windowId)
        return;

    [frame noteContentChanged];
}


// X window id of the LOWEST root-level child that belongs to another
// managed, decorated, ordinary window (frame).  Desktops, docks, menus and
// fullscreen frames never count as peers: removing keep-above must place a
// window among its normal siblings, not below (or above) special layers.
- (xcb_window_t)lowestManagedNormalFrameIdExcluding:(xcb_window_t)excludeWin
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    NSString *dockType = [ewmhService EWMHWMWindowTypeDock];
    NSString *desktopType = [ewmhService EWMHWMWindowTypeDesktop];
    NSString *menuType = [ewmhService EWMHWMWindowTypeMenu];
    NSString *popupMenuType = [ewmhService EWMHWMWindowTypePopupMenu];
    NSString *dropdownMenuType = [ewmhService EWMHWMWindowTypeDropdownMenu];

    xcb_window_t rootWin = [[[[self screens] firstObject] rootWindow] window];
    xcb_query_tree_cookie_t treeCookie = xcb_query_tree(connection, rootWin);
    xcb_query_tree_reply_t *treeReply = xcb_query_tree_reply(connection, treeCookie, NULL);
    xcb_window_t peer = 0;

    if (treeReply)
    {
        int n = xcb_query_tree_children_length(treeReply);
        xcb_window_t *kids = xcb_query_tree_children(treeReply);

        // Children are listed bottom-most first, so scan from the start.
        for (int i = 0; i < n && peer == 0; i++)
        {
            if (kids[i] == excludeWin)
                continue;

            XCBWindow *managed = [self windowForXCBId:kids[i]];
            if (![managed isKindOfClass:[XCBFrame class]])
                continue;

            XCBWindow *client = [(XCBFrame *)managed childWindowForKey:ClientWindow];
            if (!client)
                continue;

            // Fullscreen frames live above the dock layer, not in the
            // normal sibling order.
            if ([client fullScreen])
                continue;

            NSString *type = [client windowType];
            if ([type isEqualToString:dockType] ||
                [type isEqualToString:desktopType] ||
                [type isEqualToString:menuType] ||
                [type isEqualToString:popupMenuType] ||
                [type isEqualToString:dropdownMenuType])
                continue;

            peer = kids[i];
        }
        free(treeReply);
    }

    ewmhService = nil;
    return peer;
}

// Place aWindow directly beneath the LOWEST other managed normal frame,
// i.e. beneath ALL of them, so a removed keep-above (_NET_WM_STATE_ABOVE)
// or keep-below state returns the window to ordinary stacking instead of
// leaving it stuck above (or at the very bottom of) its peers.
- (void)lowerNormalWindowBeneathAllPeers:(XCBWindow *)aWindow
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    BOOL isDesktop = [aWindow windowType] &&
        [[aWindow windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]];
    ewmhService = nil;

    if (!aWindow || isDesktop)
        return;

    uint32_t selfWin = [aWindow window];
    xcb_window_t peer = [self lowestManagedNormalFrameIdExcluding:selfWin];

    if (peer != 0)
    {
        uint32_t values[2] = { peer, XCB_STACK_MODE_BELOW };
        xcb_configure_window(connection,
                             selfWin,
                             XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE,
                             values);
        [self flush];
    }

    [self restackDockWindowsAbove];
}

// Place aWindow directly above the lowest desktop window.  Used when
// _NET_WM_STATE_BELOW is added: "below" must not push a window underneath
// the desktop layer, where it would be invisible.
//
// The desktop surface cannot be looked up through windowsMap: Workspace's
// desktop window is kept UNMANAGED (a plain root child), so its type must
// be read straight off the tree.
- (void)lowerNormalWindowAboveDesktop:(XCBWindow *)aWindow
{
    if (!aWindow)
        return;

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:self];
    xcb_atom_t desktopTypeAtom = [atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeDesktop]];
    xcb_atom_t typePropertyAtom = [atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowType]];
    ewmhService = nil;
    atomService = nil;

    xcb_window_t rootWin = [[[[self screens] firstObject] rootWindow] window];
    xcb_query_tree_cookie_t treeCookie = xcb_query_tree(connection, rootWin);
    xcb_query_tree_reply_t *treeReply = xcb_query_tree_reply(connection, treeCookie, NULL);

    if (treeReply)
    {
        int n = xcb_query_tree_children_length(treeReply);
        xcb_window_t *kids = xcb_query_tree_children(treeReply);
        xcb_window_t desktopWin = 0;

        // Bottom-most root child carrying _NET_WM_WINDOW_TYPE_DESKTOP,
        // managed or not.
        for (int i = 0; i < n && desktopWin == 0; i++)
        {
            xcb_get_property_cookie_t pc = xcb_get_property(connection,
                                                            0,
                                                            kids[i],
                                                            typePropertyAtom,
                                                            XCB_ATOM_ATOM,
                                                            0,
                                                            32);
            xcb_get_property_reply_t *pr = xcb_get_property_reply(connection, pc, NULL);
            if (pr && xcb_get_property_value_length(pr) > 0
                && ((xcb_atom_t *)xcb_get_property_value(pr))[0] == desktopTypeAtom)
                desktopWin = kids[i];
            free(pr);
        }
        free(treeReply);

        if (desktopWin != 0 && desktopWin != [aWindow window])
        {
            uint32_t values[2] = { desktopWin, XCB_STACK_MODE_ABOVE };
            xcb_configure_window(connection,
                                 [aWindow window],
                                 XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE,
                                 values);
            [self flush];
        }
    }

    [self restackDockWindowsAbove];
}

- (void)closeConnection
{
    xcb_disconnect(connection);
}

- (XCBWindow *)windowForXCBId:(xcb_window_t)anId
{
    NSNumber *key = [NSNumber numberWithInt:anId];
    XCBWindow *window = [windowsMap objectForKey:key];
    key = nil;
    return window;
}

- (BOOL)clientOrdersItselfOnClick:(XCBWindow *)clientWindow
{
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:self];
    xcb_atom_t ordersAtom = [atomService atomFromCachedAtomsWithKey:URSOrdersOnClickProperty];
    if (ordersAtom == XCB_ATOM_NONE) {
        ordersAtom = [atomService cacheAtom:URSOrdersOnClickProperty];
    }
    if (ordersAtom == XCB_ATOM_NONE) {
        return NO;
    }
    xcb_get_property_cookie_t cookie = xcb_get_property(connection, 0, [clientWindow window],
                                                         ordersAtom, XCB_ATOM_CARDINAL, 0, 1);
    xcb_get_property_reply_t *reply = xcb_get_property_reply(connection, cookie, NULL);
    if (!reply) {
        return NO;
    }
    BOOL orders = NO;
    if (reply->format == 32 && xcb_get_property_value_length(reply) >= 4) {
        orders = *(uint32_t *)xcb_get_property_value(reply) != 0;
    }
    free(reply);
    return orders;
}

- (BOOL)stillManages:(XCBWindow *)aWindow
{
    return aWindow != nil && [self windowForXCBId:[aWindow window]] == aWindow;
}

- (int)flush
{
    int flushResult = xcb_flush(connection);
    needFlush = NO;
    return flushResult;
}

- (void)setNeedFlush:(BOOL)aNeedFlushChoice
{
    needFlush = aNeedFlushChoice;
}

- (void)checkScreens
{
    xcb_screen_iterator_t iterator = xcb_setup_roots_iterator(xcb_get_setup(connection));
    NSUInteger number = 0;
    

    while (iterator.rem)
    {
        isWindowsMapUpdated = NO;
        xcb_screen_t *scr = iterator.data;
        XCBWindow *rootWindow = [[XCBWindow alloc] initWithXCBWindow:scr->root withParentWindow:XCB_NONE andConnection:self];
        XCBScreen *screen = [XCBScreen screenWithXCBScreen:scr andRootWindow:rootWindow];
        [screen setScreenNumber:number++];
        [screens addObject:screen];

        //NSLog(@"[XCBConnection] Screen with root window: %d;\n\
//			  With width in pixels: %d;\n\
//			  With height in pixels: %d\n",
//              scr->root,
//              scr->width_in_pixels,
//              scr->height_in_pixels);

        [self registerWindow:rootWindow];

        [rootWindow setScreen:screen];
        [rootWindow initCursor];
        [rootWindow showLeftPointerCursor];

        xcb_screen_next(&iterator);
        rootWindow = nil;
        screen = nil;

    }

    //NSLog(@"Number of screens: %lu", (unsigned long) [screens count]);
}

- (NSMutableArray *)screens
{
    return screens;
}

- (XCBWindowTypeResponse *)createWindowForRequest:(XCBCreateWindowTypeRequest *)aRequest registerWindow:(BOOL)reg
{
    XCBWindow *window;
    XCBFrame *frame;
    XCBTitleBar *titleBar;
    XCBWindowTypeResponse *response;

    window = [self createWindowWithDepth:[aRequest depth]
                        withParentWindow:[aRequest parentWindow]
                           withXPosition:[aRequest xPosition]
                           withYPosition:[aRequest yPosition]
                               withWidth:[aRequest width]
                              withHeight:[aRequest height]
                        withBorrderWidth:[aRequest borderWidth]
                            withXCBClass:[aRequest xcbClass]
                            withVisualId:[aRequest visual]
                           withValueMask:[aRequest valueMask]
                           withValueList:[aRequest valueList]
                          registerWindow:NO];

    if ([aRequest windowType] == XCBWindowRequest)
    {
        response = [[XCBWindowTypeResponse alloc] initWithXCBWindow:window];
        isWindowsMapUpdated = NO;

        if (reg)
            [self registerWindow:window];
    }

    if ([aRequest windowType] == XCBFrameRequest)
    {
        frame = FnFromXCBWindowToXCBFrame(window, self, [aRequest clientWindow]);
        response = [[XCBWindowTypeResponse alloc] initWithXCBFrame:frame];
        isWindowsMapUpdated = NO;

        if (reg)
            [self registerWindow:frame];
    }

    if ([aRequest windowType] == XCBTitleBarRequest)
    {
        titleBar = FnFromXCBWindowToXCBTitleBar(window, self);
        response = [[XCBWindowTypeResponse alloc] initWithXCBTitleBar:titleBar];
        isWindowsMapUpdated = NO;

        if (reg)
            [self registerWindow:titleBar];
    }

    frame = nil;
    titleBar = nil;
    window = nil;

    return response;
}

- (XCBWindow *)createWindowWithDepth:(uint8_t)depth
               withParentWindow:(XCBWindow *)aParentWindow
               withXPosition:(int16_t)xPosition
               withYPosition:(int16_t)yPosition
               withWidth:(int16_t)width
               withHeight:(int16_t)height
               withBorrderWidth:(uint16_t)borderWidth
               withXCBClass:(uint16_t)xcbClass
               withVisualId:(XCBVisual *)aVisual
               withValueMask:(uint32_t)valueMask
               withValueList:(const uint32_t *)valueList
               registerWindow:(BOOL)reg
{
    xcb_window_t winId = xcb_generate_id(connection);
    XCBWindow *winToCreate = [[XCBWindow alloc] initWithXCBWindow:winId withParentWindow:aParentWindow andConnection:self];

    XCBPoint coordinates = XCBMakePoint(xPosition, yPosition);
    XCBSize windowSize = XCBMakeSize(width, height);
    XCBRect windowRect = XCBMakeRect(coordinates, windowSize);

    [winToCreate setWindowRect:windowRect];
    [winToCreate setOriginalRect:windowRect];
    
    isWindowsMapUpdated = NO;
    

    xcb_create_window(connection,
                      depth,
                      winId,
                      [aParentWindow window],
                      [winToCreate windowRect].position.x,
                      [winToCreate windowRect].position.y,
                      [winToCreate windowRect].size.width,
                      [winToCreate windowRect].size.height,
                      borderWidth,
                      xcbClass,
                      [aVisual visualId],
                      valueMask,
                      valueList);


    needFlush = YES;

    if (reg)
        [self registerWindow:winToCreate];

    return winToCreate;

}

- (void)mapWindow:(XCBWindow *)aWindow
{
    xcb_map_window(connection, [aWindow window]);
    [aWindow setIsMapped:YES];
}

- (void)unmapWindow:(XCBWindow *)aWindow
{
    xcb_unmap_window(connection, [aWindow window]);
    [aWindow setIsMapped:NO];
}

- (void)reparentWindow:(XCBWindow *)aWindow toWindow:(XCBWindow *)parentWindow position:(XCBPoint)position
{
    xcb_reparent_window(connection, [aWindow window], [parentWindow window], position.x, position.y);
    XCBRect newRect = XCBMakeRect(XCBMakePoint(position.x, position.y),
                                  XCBMakeSize([aWindow windowRect].size.width, [aWindow windowRect].size.height));

    [aWindow setWindowRect:newRect];
    [aWindow setOriginalRect:newRect];
    [aWindow setParentWindow:parentWindow];
}

/* Counterpart of framing in -[XCBFrame decorateClientWindow]: the client
 * also leaves the save-set there, because when this WM exits the X server
 * maps every unmapped save-set window, and a client that had withdrawn its
 * window would then find it back on the screen. */
- (void)releaseClientWindow:(XCBWindow *)aClient toRootAt:(XCBPoint)position
{
    XCBQueryTreeReply *tree = [aClient queryTree];

    /* No tree means the client is already gone; there is nothing to hand back
     * to the root window. */
    if (tree == nil)
        return;

    [self reparentWindow:aClient toWindow:[tree rootWindow] position:position];
    xcb_change_save_set(connection, XCB_SET_MODE_DELETE, [aClient window]);
    [aClient setDecorated:NO];
}

- (void)unframeClientWindow:(XCBWindow *)window root:(XCBWindow *)rootWindow
{
    XCBFrame *frameWindow = (XCBFrame *)[window parentWindow];

    // Reparent using root-relative coordinates. windowRect is frame-relative
    // for decorated clients and causes visible position drift if used directly.
    xcb_translate_coordinates_reply_t *translated =
        xcb_translate_coordinates_reply(connection,
                                       xcb_translate_coordinates(connection,
                                                                 [window window],
                                                                 [rootWindow window],
                                                                 0,
                                                                 0),
                                       NULL);

    XCBPoint reparentPos = XCBMakePoint(0, 0);
    if (translated) {
        reparentPos = XCBMakePoint(translated->dst_x, translated->dst_y);
        free(translated);
    } else {
        XCBRect frameRect = [frameWindow windowRect];
        XCBRect clientRect = [window windowRect];
        reparentPos = XCBMakePoint(frameRect.position.x + clientRect.position.x,
                                   frameRect.position.y + clientRect.position.y);
    }

    [self releaseClientWindow:window toRootAt:reparentPos];
    [self unregisterWindow:frameWindow];
    XCBTitleBar *titleBar = (XCBTitleBar *) [frameWindow childWindowForKey:TitleBar];
    if (titleBar != nil) {
        [self unregisterWindow:[titleBar hideWindowButton]];
        [self unregisterWindow:[titleBar minimizeWindowButton]];
        [self unregisterWindow:[titleBar maximizeWindowButton]];
        [self unregisterWindow:titleBar];
        // See the matching comment in -handleDestroyNotify:: without this,
        // the buttons' -parentWindow back-references keep titleBar (and
        // through it, frameWindow) retained forever.
        [titleBar releaseButtons];
    }
    [[frameWindow getChildren] removeAllObjects];
    [frameWindow destroy];
    [self unregisterWindow:window];
}

- (void)frameNextMapOfWindow:(xcb_window_t)aWindow asOrdinaryClosedBy:(void (^)(void))closeHandler
{
    if (_windowsToFrameAsOrdinary == nil)
        _windowsToFrameAsOrdinary = [NSMutableDictionary dictionary];
    _windowsToFrameAsOrdinary[@(aWindow)] = [closeHandler copy];
}

- (void)handleMapNotify:(xcb_map_notify_event_t *)anEvent
{
    XCBWindow *window = [self windowForXCBId:anEvent->window];
    //NSLog(@"[%@] The window %u is mapped!", NSStringFromClass([self class]), [window window]);
    [window setIsMapped:YES];

    window = nil;
}

/* Struts (EWMH _NET_WM_STRUT) reserve screen edges for docks such as the
 * menu bar, so no frame may cover them - not even one whose position the
 * application chose.  A frame larger than the workarea keeps its top-left
 * corner inside it so the titlebar stays reachable. */
- (XCBPoint)frameOriginConstrainedToWorkarea:(XCBPoint)origin size:(XCBSize)size
{
    EWMHService *ewmh = [EWMHService sharedInstanceWithConnection:self];
    int32_t waX, waY;
    uint32_t waW, waH;
    // No _NET_WORKAREA means no strut is registered, so nothing is reserved.
    if (![ewmh readWorkareaForRootWindow:[self rootWindowForScreenNumber:0]
                                       x:&waX y:&waY width:&waW height:&waH])
        return origin;

    int32_t x = origin.x;
    int32_t y = origin.y;
    int32_t maxX = waX + (int32_t)waW - (int32_t)size.width;
    int32_t maxY = waY + (int32_t)waH - (int32_t)size.height;
    if (x > maxX) x = maxX;
    if (y > maxY) y = maxY;
    if (x < waX) x = waX;
    if (y < waY) y = waY;
    return XCBMakePoint(x, y);
}

/* Find the first free cascade position by scanning existing managed windows.
 * Classic HIG: start at workarea origin + (22, 48), step 24px diagonally.
 * Returns the first position that doesn't overlap any existing managed
 * non-dialog/non-desktop frame. */
- (XCBPoint)nextCascadePositionForSize:(XCBSize)size
                             screenX:(int32_t)scrX
                             screenY:(int32_t)scrY
                        screenWidth:(uint32_t)scrW
                       screenHeight:(uint32_t)scrH
{
    const int step = 22;
    /* 22 = Eau theme menuBarHeight (Eau+Menu.m:33), 12 = padding.
       Must match at runtime; Menu.app may not be launched yet. */
    const int menuBarHeight = 22;
    const int padY = menuBarHeight + 12;
    const int padX = 12;
    EWMHService *ewmh = [EWMHService sharedInstanceWithConnection:self];
    NSString *dialogType = [ewmh EWMHWMWindowTypeDialog];
    NSString *desktopType = [ewmh EWMHWMWindowTypeDesktop];
    NSString *dockType = [ewmh EWMHWMWindowTypeDock];

    /* Count managed non-special decorated windows to determine cascade offset. */
    NSUInteger count = 0;
    for (XCBWindow *w in [windowsMap allValues])
    {
        if (![w isKindOfClass:[XCBFrame class]])
            continue;

        XCBFrame *frame = (XCBFrame *)w;
        XCBWindow *client = [frame childWindowForKey:ClientWindow];
        if (client == nil || ![client decorated])
            continue;

        NSString *wType = [client windowType];
        if (wType != nil)
        {
            if ([wType isEqualToString:dialogType] ||
                [wType isEqualToString:desktopType] ||
                [wType isEqualToString:dockType])
                continue;
        }

        count++;
    }

    /* Classic HIG: step diagonally by count, wrapping when past screen.
       No overlap avoidance - windows overlap but title bars stay visible. */
    int16_t x = scrX + padX + (int)(count % 20) * step;
    int16_t y = scrY + padY + (int)(count % 20) * step;

    /* Wrap within raw screen bounds. */
    if (x + (int32_t)size.width > scrX + (int32_t)scrW)
        x = scrX + padX;
    if (y + (int32_t)size.height > scrY + (int32_t)scrH)
        y = scrY + padY;

    return XCBMakePoint(x, y);
}

- (void)handleUnMapNotify:(xcb_unmap_notify_event_t *)anEvent
{
    /* A synthetic UnmapNotify is a client withdrawing its window (ICCCM
     * 4.1.4).  A window the client maps and withdraws again at once - a
     * menu passed over quickly - gets here while its map request is still
     * ahead of it: the client's own unmap found nothing mapped yet, and we
     * then mapped the window.  Only the withdrawal request is left to take
     * it down again, or it stays on the screen for good. */
    if (anEvent->response_type & 0x80)
    {
        xcb_get_window_attributes_reply_t *attr =
            xcb_get_window_attributes_reply(connection,
                xcb_get_window_attributes(connection, anEvent->window), NULL);

        if (attr && attr->map_state != XCB_MAP_STATE_UNMAPPED)
        {
            xcb_unmap_window(connection, anEvent->window);
            [self flush];
        }
        free(attr);
    }

    // If the window being dragged unmapped, cancel the drag: its button
    // release may never arrive and would leave dragState stuck.  Other
    // windows come and go during a drag - the snap preview itself is hidden
    // when the pointer leaves the edge - and must not end it.
    XCBWindow *unmapped = [self windowForXCBId:anEvent->window];
    BOOL draggedWindowGone = (self.draggedFrame == nil ||
                              unmapped == self.draggedFrame ||
                              [unmapped parentWindow] == self.draggedFrame);
    if (dragState && draggedWindowGone) {
        self.draggedFrame = nil;
        //NSLog(@"DRAG SAFETY: Window %u unmapped while dragState=YES — clearing drag state", anEvent->window);
        dragState = NO;
        resizeState = NO;
        xcb_ungrab_pointer(connection, XCB_CURRENT_TIME);
        [self flush];
    }

    XCBWindow *window = [self windowForXCBId:anEvent->window];

    // Absorb synthetic UnmapNotify events generated when the WM reparents an already-mapped
    // client into its decoration frame.  The X server issues one from root's SubstructureNotify
    // and one from the client's own StructureNotify (selected via CLIENT_SELECT_INPUT_EVENT_MASK).
    // Consuming them here prevents the frame-destruction path from running on these stale events.
    if (window.ignoreUnmapCount > 0) {
        window.ignoreUnmapCount--;
        //NSLog(@"[handleUnMapNotify] Absorbed synthetic unmap for window %u (remaining=%d)",
        //      anEvent->window, window.ignoreUnmapCount);
        return;
    }

    [window setIsMapped:NO];
    //NSLog(@"[%@] The window %u is unmapped!", NSStringFromClass([self class]), [window window]);

    XCBFrame *frameWindow = (XCBFrame *) [window parentWindow];

    XCBScreen *scr = [window onScreen];

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    XCBWindow *rootWindow = [scr rootWindow];
    [ewmhService clearNetActiveWindowIfItIs:[window window]];

    /* Close animation, unmap-driven: the Workspace close message (received
     * before the app's orderOut) only PREPARES the animation - it captures a
     * snapshot of the still-mapped window and stores the target rect.  The
     * app's UnmapNotify IS the close event; it triggers the shrink/fade, like
     * KDE fading every window on unmap.  Only windows carrying the close
     * atom get the animation; everything else tears down immediately.
     *
     * Note: the frame itself is never unmapped by the app - only the client
     * child is - so the frame stays viewable and in the paint list on its own;
     * the compositor's closeAnimating keeps its picture alive. */
    if (frameWindow && [frameWindow isKindOfClass:[XCBFrame class]])
    {
        XCBFrame *closeFrame = (XCBFrame *)frameWindow;
        if (closeFrame.closeAnimating)
        {
            frameWindow = nil;
            scr = nil;
            ewmhService = nil;
            rootWindow = nil;
            return;
        }
        if (closeFrame.closeAnimationPrepared)
        {
            /* This UnmapNotify is the close event: start the shrink/fade now
             * and defer the teardown until it completes. */
            [self startCloseAnimationForFrame:closeFrame];
            frameWindow = nil;
            scr = nil;
            ewmhService = nil;
            rootWindow = nil;
            return;
        }
    }

    if (frameWindow &&
        ![frameWindow isMinimized] &&
        [frameWindow window] != [[scr rootWindow] window])
    {
        // Damage the window and its decoration frame together so the client
        // content, titlebar, and any remaining shadow are repainted atomically.
        XCBRect frameRect = [frameWindow windowRect];
        XCBRect clientRect = [window windowRect];

        int16_t left = (frameRect.position.x < clientRect.position.x) ? frameRect.position.x : clientRect.position.x;
        int16_t top = (frameRect.position.y < clientRect.position.y) ? frameRect.position.y : clientRect.position.y;
        int16_t right = (frameRect.position.x + frameRect.size.width > clientRect.position.x + clientRect.size.width)
                           ? frameRect.position.x + frameRect.size.width
                           : clientRect.position.x + clientRect.size.width;
        int16_t bottom = (frameRect.position.y + frameRect.size.height > clientRect.position.y + clientRect.size.height)
                            ? frameRect.position.y + frameRect.size.height
                            : clientRect.position.y + clientRect.size.height;

        const int16_t padding = 10;
        left -= padding;
        top -= padding;
        right += padding;
        bottom += padding;

        xcb_rectangle_t frameDamage = { left, top, (uint16_t)(right - left), (uint16_t)(bottom - top) };
        XCBRegion *damageRegion = [[XCBRegion alloc] initWithConnection:self
                                                               rectagles:&frameDamage
                                                                   count:1];
        [self addDamagedRegion:damageRegion];
        damageRegion = nil;

        //NSLog(@"Destroying window %u", [frameWindow window]);

        [self unframeClientWindow:window root:rootWindow];
    }

    window = nil;
    frameWindow = nil;
    scr = nil;
    ewmhService = nil;
    rootWindow = nil;
}

// Fade in and grow slightly for a window that was just mapped.
// Desktop windows and windows adopted at startup are skipped.
// If the client carries a _WINDOW_BIRTH_ANIMATION property (set by the
// Workspace app) when it is mapped, animate from that source rect
// instead of the default 90% grow, and honour its animation type
// (type 1 = NoAnimation).  The property is present only when a folder was
// opened; a re-mapped window without a fresh property (e.g. unminimized)
// must not use it.
- (void)animateMappedWindow:(xcb_window_t)frameId
                   clientId:(xcb_window_t)clientId
                 windowRect:(XCBRect)windowRect
                  newWindow:(BOOL)newWindow
{
    if (self.adoptingExistingWindows)
    {
        return;
    }

    id<URSCompositingManaging> compositor = URSActiveCompositor();
    if (!compositor)
    {
        return;
    }

    // Desktop windows must not animate; they always sit at the bottom.
    XCBWindow *frame = [self windowForXCBId:frameId];
    if (frame && [frame isKindOfClass:[XCBFrame class]])
    {
        XCBWindow *client = [(XCBFrame *)frame childWindowForKey:ClientWindow];
        EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
        if (client && [[client windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]])
        {
            return;
        }
    }

    // Read _WINDOW_BIRTH_ANIMATION (source rect + animation type) from the
    // client window, if present.  Layout: 9 x int32 = src(x,y,w,h), dst(x,y,w,h),
    // animationType.  animationType == 1 means "NoAnimation" (suppress).
    // Read the birth rect whenever a fresh _WINDOW_BIRTH_ANIMATION property is present.
    // Workspace sets it only on a real folder open (never on unminimize), so
    // gating on newWindow would make the birth animation fire only once per
    // window: a reopened folder reuses the same X window id, and the re-map
    // (newWindow:NO) would skip the freshly-set property.  The property is
    // deleted below, so a plain re-map such as unminimize (no fresh property)
    // still gets its own separate restore animation, not a birth.
    XCBRect startRect = XCBInvalidRect;
    NSTimeInterval duration = 0.22;
    BOOL suppressAnimation = NO;
    BOOL foundBirthAtom = NO;

    if (clientId != XCB_NONE)
    {
        XCBAtomService *atomSvc = [XCBAtomService sharedInstanceWithConnection:self];
        xcb_atom_t birthAtom = [atomSvc cacheAtom: @"_WINDOW_BIRTH_ANIMATION"];
        if (birthAtom != XCB_NONE)
        {
            xcb_get_property_cookie_t cookie = xcb_get_property([self connection], 0, clientId,
                                                                  birthAtom, XCB_ATOM_CARDINAL, 0,
                                                                  WINDOW_BIRTH_NUM_INTS);
            xcb_generic_error_t *birthError = NULL;
            xcb_get_property_reply_t *reply = xcb_get_property_reply([self connection], cookie, &birthError);
            if (birthError) { free(birthError); reply = NULL; }

            if (reply)
            {
                int len = xcb_get_property_value_length(reply);
                if (len == WINDOW_BIRTH_BYTE_LEN)
                {
                    foundBirthAtom = YES;
                    int32_t *data = (int32_t *)xcb_get_property_value(reply);
                    int32_t animType = data[WINDOW_BIRTH_IDX_ANIM_TYPE];

                    if (animType == 1)
                    {
                        suppressAnimation = YES;
                    }
                    else
                    {
                        startRect.position.x = data[WINDOW_BIRTH_IDX_SRC_X];
                        startRect.position.y = data[WINDOW_BIRTH_IDX_SRC_Y];
                        startRect.size.width = data[WINDOW_BIRTH_IDX_SRC_W];
                        startRect.size.height = data[WINDOW_BIRTH_IDX_SRC_H];
                        // Expanding from a source rect is a more deliberate
                        // effect than the default 90% grow.
                        duration = 0.2;
                    }
                }
                // Delete the property so it doesn't persist past birth.
                xcb_delete_property([self connection], clientId, birthAtom);
                free(reply);
            }
        }
    }

    if (suppressAnimation)
    {
        return;
    }

    // Workspace is the producer of the birth-atom protocol.  Every Workspace
    // window that is mapped should carry a _WINDOW_BIRTH_ANIMATION property
    // describing where it should grow from.  If a Workspace window is missing
    // it, the producer side is broken (e.g. the atom was only written for
    // icon-driven folder opens, or not written at all on non-Linux builds) -
    // warn so it can be fixed.
    if (!foundBirthAtom)
    {
        XCBWindow *frame = [self windowForXCBId:frameId];
        XCBWindow *client = nil;
        if (frame && [frame isKindOfClass:[XCBFrame class]]) {
            client = [(XCBFrame *)frame childWindowForKey:ClientWindow];
        }
        if (client && [[client windowClass] count] >= 2)
        {
            NSString *cls = [[client windowClass] objectAtIndex:0];
            if ([cls isEqualToString:@"Workspace"])
            {
                NSLog(@"WARNING: Workspace window 0x%x (\"%@\") mapped without "
                      @"_WINDOW_BIRTH_ANIMATION atom - birth animation "
                      @"source rect missing",
                      clientId,
                      [[client windowClass] objectAtIndex:1]);
            }
        }
    }

    // If no valid birth source rect, grow from 90% of the final size,
    // anchored at the same center, while fading in from transparent.
    if (!FnCheckXCBRectIsValid(startRect) ||
        startRect.size.width <= 0 || startRect.size.height <= 0)
    {
        double w = fmax(1.0, (double)windowRect.size.width);
        double h = fmax(1.0, (double)windowRect.size.height);
        double cx = windowRect.position.x + w * 0.5;
        double cy = windowRect.position.y + h * 0.5;
        double startW = w * 0.9;
        double startH = h * 0.9;
        startRect = XCBMakeRect(
            XCBMakePoint((int16_t)(cx - startW * 0.5),
                         (int16_t)(cy - startH * 0.5)),
            XCBMakeSize((uint16_t)startW, (uint16_t)startH));
        duration = 0.11;
    }


    [compositor animateWindowTransition:frameId
                               fromRect:startRect
                                 toRect:windowRect
                               duration:duration
                                   fade:YES];
}

- (void)handleMapRequest:(xcb_map_request_event_t *)anEvent
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    // Ensure ICCCM service is initialized
    if (icccmService == nil) {
        icccmService = [ICCCMService sharedInstanceWithConnection:self];
    }

    BOOL isManaged = NO;
    XCBWindow *window = [self windowForXCBId:anEvent->window];
    void (^ordinaryCloseHandler)(void) = _windowsToFrameAsOrdinary[@(anEvent->window)];
    [_windowsToFrameAsOrdinary removeObjectForKey:@(anEvent->window)];
    
    isWindowsMapUpdated = NO;

    //NSLog(@"[%@] Map request for window %u", NSStringFromClass([self class]), anEvent->window);

    /** if already managed map it **/

    if (window != nil)
    {
        //NSLog(@"Window %u already managed by the window manager.", [window window]);
        isManaged = YES;

        // Check if this window has a frame parent (meaning it was decorated)
        if ([[window parentWindow] isKindOfClass:[XCBFrame class]])
        {
            XCBFrame *frame = (XCBFrame *)[window parentWindow];
            XCBTitleBar *titleBar = (XCBTitleBar *)[frame childWindowForKey:TitleBar];

            //NSLog(@"[MapRequest] Window has frame parent %u", [frame window]);

            // If the frame is minimized, this is a restoration request
            if ([frame isMinimized] || [window isMinimized])
            {
                //NSLog(@"[MapRequest] Restoring minimized window from GNUstep");

                // Check if this window belongs to a group (has a leader)
                XCBWindow *leader = [window leaderWindow];

                if (leader && [leader window] != XCB_NONE)
                {
                    //NSLog(@"[MapRequest] Window %u has leader %u, restoring all grouped windows",
                    //      [window window], [leader window]);

                    // Find and restore all windows with the same leader
                    NSArray *allWindows = [windowsMap allValues];
                    for (XCBWindow *groupedWindow in allWindows)
                    {
                        // Skip windows that aren't minimized or don't share the same leader
                        if (![groupedWindow isMinimized])
                            continue;

                        XCBWindow *groupedLeader = [groupedWindow leaderWindow];
                        if (!groupedLeader || [groupedLeader window] != [leader window])
                            continue;

                        // This window is part of the group and minimized - restore it
                        //NSLog(@"[MapRequest] Restoring grouped window %u", [groupedWindow window]);

                        XCBFrame *groupedFrame = nil;
                        XCBTitleBar *groupedTitleBar = nil;

                        if ([[groupedWindow parentWindow] isKindOfClass:[XCBFrame class]])
                        {
                            groupedFrame = (XCBFrame *)[groupedWindow parentWindow];
                            groupedTitleBar = (XCBTitleBar *)[groupedFrame childWindowForKey:TitleBar];

                            [self mapWindow:groupedFrame];

                            if (groupedTitleBar)
                            {
                                [self mapWindow:groupedTitleBar];
                            }
                        }

                        [self mapWindow:groupedWindow];

                        // Clear minimized state
                        if (groupedFrame)
                        {
                            [groupedFrame setIsMinimized:NO];
                            [groupedFrame setNormalState];
                            // Stack ALL grouped windows above other apps
                            [groupedFrame stackAbove];
                            [self restackDockWindowsAbove];
                        }
                        [groupedWindow setIsMinimized:NO];
                        [groupedWindow setNormalState];

                        if (groupedFrame) {
                            id<URSCompositingManaging> compositor = URSCompositor();
                            if (compositor && [compositor compositingActive]) {
                                XCBWindow *iconWindow = groupedWindow;
                                XCBRect iconRect = XCBInvalidRect;
                                [self resolveIconGeometryForWindow:iconWindow outRect:&iconRect];
                                XCBRect endRect = [groupedFrame windowRect];
                                [compositor animateWindowRestore:[groupedFrame window]
                                                       fromRect:iconRect
                                                         toRect:endRect];
                            }
                        }

                        // Focus only the originally requested window
                        if ([groupedWindow window] == [window window])
                        {
                            if (groupedTitleBar)
                            {
                                [groupedTitleBar setIsAbove:YES];
                                [groupedTitleBar drawTitleBarComponents];
                                [self drawAllTitleBarsExcept:groupedTitleBar];
                            }

                            [groupedWindow focus];
                        }
                    }
                }
                else
                {
                    // No leader/group - restore just this window
                    //NSLog(@"[MapRequest] No window group, restoring single window");

                    [self mapWindow:frame];

                    if (titleBar)
                    {
                        [self mapWindow:titleBar];
                    }

                    [self mapWindow:window];

                    // Clear minimized state
                    [frame setIsMinimized:NO];
                    [window setIsMinimized:NO];
                    [frame setNormalState];
                    [window setNormalState];

                    {
                        id<URSCompositingManaging> compositor = URSCompositor();
                        if (compositor && [compositor compositingActive]) {
                            XCBWindow *iconWindow = window;
                            XCBRect iconRect = XCBInvalidRect;
                            [self resolveIconGeometryForWindow:iconWindow outRect:&iconRect];
                            XCBRect endRect = [frame windowRect];
                            [compositor animateWindowRestore:[frame window]
                                                   fromRect:iconRect
                                                     toRect:endRect];
                        }
                    }

                    // Bring to front and focus
                    [frame stackAbove];
                    [frame raiseResizeHandle];
                    [self restackDockWindowsAbove];

                    if (titleBar)
                    {
                        [titleBar setIsAbove:YES];
                        [titleBar drawTitleBarComponents];
                        [self drawAllTitleBarsExcept:titleBar];
                    }

                    [window focus];
                }

                //NSLog(@"[MapRequest] Restoration complete");
            }
            else
            {
                // Normal map for non-minimized window
                
                // Map the window
                [self mapWindow:frame];

                if (titleBar)
                {
                    [self mapWindow:titleBar];
                }

                [self mapWindow:window];

                // Fade in + grow slightly whenever a window is (re)shown.
                // This is a re-map (e.g. unminimize/unmaximize), so no birth rect.
                [self animateMappedWindow:[frame window]
                                 clientId:[window window]
                               windowRect:[frame windowRect]
                                newWindow:NO];
            }
        }
        else
        {
            //NSLog(@"[MapRequest] Window has no frame parent, mapping directly");
            // No frame, reposition unless the application set the window's
            // screen coordinates itself (WM_NORMAL_HINTS USPosition /
            // PPosition) — those are mapped directly at the requested
            // location.
            XCBRect winRect = [window windowRect];
            uint16_t reqW = winRect.size.width;
            uint16_t reqH = winRect.size.height;

            XCBScreen *screenObj = nil;
            xcb_screen_t *screen = NULL;
            if ([[self screens] count] > 0) {
                screenObj = [[self screens] objectAtIndex:0];
                screen = [screenObj screen];
            }

            if (screen) {
                int16_t screenHeight = [screenObj height];
                int16_t screenWidth = [screenObj width];
                BOOL isFullWidth = (reqW >= screenWidth);

                BOOL appPositioned = [icccmService windowSpecifiesPosition:window];
                if (appPositioned) {
                    /* A requested position that hugs the screen's bottom-left
                       corner (its bottom-left corner at (0,0) in the app's
                       bottom-left-origin coordinate system) is what apps pass
                       when they have no real position — cascade instead,
                       unless the window spans the full width or height. */
                    BOOL fullSpan = (reqW >= (uint16_t)screenWidth) ||
                                    (reqH >= (uint16_t)screenHeight);
                    if (winRect.position.x <= 0 &&
                        ((int32_t)winRect.position.y + (int32_t)winRect.size.height) >= screenHeight &&
                        !fullSpan) {
                        appPositioned = NO;
                    }
                }

                if (!appPositioned && !isFullWidth) {
                    BOOL isDialog = NO;
                    if ([window windowType] != nil && ewmhService != nil) {
                        isDialog = [[window windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDialog]];
                    }

                    int16_t xPos, yPos;
                    if (isDialog) {
                        xPos = (screenWidth - reqW) / 2;
                        yPos = (screenHeight - reqH) * 0.381966;
                    } else {
                        XCBSize winSize = {reqW, reqH};
                        XCBPoint pos = [self nextCascadePositionForSize:winSize
                                                              screenX:0
                                                              screenY:0
                                                         screenWidth:screenWidth
                                                        screenHeight:screenHeight];
                        xPos = pos.x;
                        yPos = pos.y;
                    }
                    XCBRect newRect = winRect;
                    newRect.position.x = xPos;
                    newRect.position.y = yPos;
                    [window setWindowRect:newRect];
                }
            }

            // No frame, just map the window
            [self mapWindow:window];

            // A reused popup keeps the stacking position it had when it was
            // hidden, which is beneath the dock that has been raised since.
            if ([self isDockPopup:window forDockOwnerLeaders:[self dockOwnerLeaders]])
                [window stackAbove];
        }

        window = nil;
        ewmhService = nil;
        return;
    }

    /*** if already decorated and managed, map it. ***/

    if ([window decorated] && isManaged)
    {
        //NSLog(@"Window with id %u already decorated", [window window]);

        [self mapWindow:window];
        window = nil;

        ewmhService = nil;
        return;
    }

    if ([window decorated] == NO && !isManaged)
    {
        window = [[XCBWindow alloc] initWithXCBWindow:anEvent->window andConnection:self];
        [window setFramedAsOrdinary:ordinaryCloseHandler != nil];
        [window setCloseHandler:ordinaryCloseHandler];
        [window updateAttributes];

        uint32_t clientMask[] = {CLIENT_SELECT_INPUT_EVENT_MASK};
        xcb_change_window_attributes([self connection],
                                      [window window],
                                      XCB_CW_EVENT_MASK,
                                      clientMask);

        [window refreshCachedWMHints];

        xcb_window_t leader = [[[window cachedWMHints] valueForKey:FnFromNSIntegerToNSString(ICCCMWindowGroupHint)] unsignedIntValue];
        XCBWindow *leaderWindow = [[XCBWindow alloc] initWithXCBWindow:leader andConnection:self];
        [window setLeaderWindow:leaderWindow];
        leaderWindow = nil;

        XCBAttributesReply *reply = [window attributes];

        if ([reply isError])
        {
            [reply description];
            reply = nil;
            return;
        }

        /** check the ovveride redirect flag, if yes the WM must not handle the window **/

        if (![reply isError])
        {
            if ([reply overrideRedirect] == YES)
            {
                window = nil;
                reply = nil;
                ewmhService = nil;
                return;
            }
            reply = nil;
        }

        /** check allowed actions **/
        [window checkNetWMAllowedActions];


        //NSLog(@"Window Type %@ and window: %u", [ewmhService EWMHWMWindowType], [window window]);
        void *windowTypeReply = [ewmhService getProperty:[ewmhService EWMHWMWindowType]
                                            propertyType:XCB_ATOM_ATOM
                                               forWindow:window
                                                  delete:NO
                                                  length:UINT32_MAX];

        NSString *name;
        if (windowTypeReply)
        {
            xcb_atom_t *atom = (xcb_atom_t *) xcb_get_property_value(windowTypeReply);

            XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:self];

            name = [atomService atomNameFromAtom:*atom];
            //NSLog(@"Name: %@", name);

            if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeDock]])
            {
                //NSLog(@"Dock window %u to be registered", [window window]);
                
                // Select PropertyChange events on dock windows to track strut changes
                uint32_t dockMask[] = {XCB_EVENT_MASK_STRUCTURE_NOTIFY | XCB_EVENT_MASK_PROPERTY_CHANGE};
                xcb_change_window_attributes([self connection],
                                              [window window],
                                              XCB_CW_EVENT_MASK,
                                              dockMask);
                
                [self registerWindow:window];
                [self mapWindow:window];
                [window setDecorated:NO];
                XCBWindow *parentWindow = [[XCBWindow alloc] initWithXCBWindow:anEvent->parent andConnection:self];
                [window setParentWindow:parentWindow];
                [icccmService wmClassForWindow:window];
                [window setWindowType:[ewmhService EWMHWMWindowTypeDock]];
                if (!self.adoptingExistingWindows)
                    [window stackAbove];

                // Only skip drop shadow for the Dock panel (identified by _NET_WM_NAME "Dock"),
                // not all DOCK-type windows (some may be opaque panels that need shadows)
                {
                    xcb_atom_t utf8Atom = [atomService atomFromCachedAtomsWithKey:[ewmhService UTF8_STRING]];
                    void *nameReply = [ewmhService getProperty:[ewmhService EWMHWMName]
                                                  propertyType:utf8Atom
                                                     forWindow:window
                                                        delete:NO
                                                        length:256];
                    if (nameReply)
                    {
                        // Property values are not NUL-terminated
                        const char *name = (const char *)xcb_get_property_value(nameReply);
                        int nameLength = xcb_get_property_value_length(nameReply);
                        if (name && nameLength == 4 && memcmp(name, "Dock", 4) == 0)
                        {
                            id<URSCompositingManaging> compositor = URSCompositor();
                            if (compositor) {
                                [compositor setSkipShadowForWindow:[window window]];
                            }
                        }
                        free(nameReply);
                    }
                }

                window = nil;
                ewmhService = nil;
                name = nil;
                parentWindow = nil;
                free(windowTypeReply);
                return;
            }

            if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeMenu]])
            {
                [self registerWindow:window];
                [self mapWindow:window];
                [window setDecorated:NO];
                [window updatePid];
                XCBWindow *parentWindow = [[XCBWindow alloc] initWithXCBWindow:anEvent->parent andConnection:self];
                [window setParentWindow:parentWindow];
                [icccmService wmClassForWindow:window];
                [window setWindowType:[ewmhService EWMHWMWindowTypeMenu]];
                if (!self.adoptingExistingWindows)
                    [window stackAbove];

                window = nil;
                ewmhService = nil;
                name = nil;
                parentWindow = nil;
                free(windowTypeReply);
                return;
            }

            if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypePopupMenu]])
            {
                [self registerWindow:window];
                [self mapWindow:window];
                [window setDecorated:NO];
                [window updatePid];
                XCBWindow *parentWindow = [[XCBWindow alloc] initWithXCBWindow:anEvent->parent andConnection:self];
                [window setParentWindow:parentWindow];
                [icccmService wmClassForWindow:window];
                [window setWindowType:[ewmhService EWMHWMWindowTypePopupMenu]];
                if (!self.adoptingExistingWindows)
                    [window stackAbove];

                window = nil;
                ewmhService = nil;
                name = nil;
                parentWindow = nil;
                free(windowTypeReply);
                return;
            }

            if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeDropdownMenu]])
            {
                [self registerWindow:window];
                [self mapWindow:window];
                [window setDecorated:NO];
                [window updatePid];
                XCBWindow *parentWindow = [[XCBWindow alloc] initWithXCBWindow:anEvent->parent andConnection:self];
                [window setParentWindow:parentWindow];
                [icccmService wmClassForWindow:window];
                [window setWindowType:[ewmhService EWMHWMWindowTypeDropdownMenu]];
                if (!self.adoptingExistingWindows)
                    [window stackAbove];

                window = nil;
                ewmhService = nil;
                name = nil;
                parentWindow = nil;
                free(windowTypeReply);
                return;
            }

            if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeTooltip]])
            {
                [self registerWindow:window];
                [self mapWindow:window];
                [window setDecorated:NO];
                [window updatePid];
                XCBWindow *parentWindow = [[XCBWindow alloc] initWithXCBWindow:anEvent->parent andConnection:self];
                [window setParentWindow:parentWindow];
                [icccmService wmClassForWindow:window];
                [window setWindowType:[ewmhService EWMHWMWindowTypeTooltip]];
                if (!self.adoptingExistingWindows)
                    [window stackAbove];

                window = nil;
                ewmhService = nil;
                name = nil;
                parentWindow = nil;
                free(windowTypeReply);
                return;
            }

            if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeDesktop]])
            {
                //NSLog(@"Desktop window %u to be registered", [window window]);
                [self registerWindow:window];
                [self mapWindow:window];
                [window setDecorated:NO];
                if (!self.adoptingExistingWindows)
                    [window stackBelow];
                XCBWindow *parentWindow = [[XCBWindow alloc] initWithXCBWindow:anEvent->parent andConnection:self];
                [window setParentWindow:parentWindow];
                [icccmService wmClassForWindow:window];
                [window setWindowType:[ewmhService EWMHWMWindowTypeDesktop]];
                [window setSkipTaskBar:YES];
                [window setSkipPager:YES];
                [ewmhService updateNetWmState:window];
                
                // Grab button on desktop window so we can track focus changes
                // This ensures _NET_ACTIVE_WINDOW is updated when clicking on desktop
                [window grabButton];
                //NSLog(@"[MapRequest] Grabbed button on desktop window %u for focus tracking", [window window]);

                window = nil;
                ewmhService = nil;
                name = nil;
                parentWindow = nil;
                free(windowTypeReply);
                return;
            }

            if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeTooltip]] ||
                *atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeNotification]] ||
                *atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeSplash]])
            {
                [self registerWindow:window];
                [self mapWindow:window];
                [window setDecorated:NO];
                [window updatePid];
                XCBWindow *parentWindow = [[XCBWindow alloc] initWithXCBWindow:anEvent->parent andConnection:self];
                [window setParentWindow:parentWindow];
                [icccmService wmClassForWindow:window];
                [window setWindowType:[ewmhService EWMHWMWindowTypeDialog]];
                if (!self.adoptingExistingWindows)
                    [window stackAbove];

                window = nil;
                ewmhService = nil;
                name = nil;
                parentWindow = nil;
                free(windowTypeReply);
                return;
            }

            /* Dialogs (e.g. confirmation panels) are real windows and must be
               decorated with a title bar like any normal window.  Only the
               main menu bar (DOCK), dropdown menus (MENU) and the transient
               windows handled above stay undecorated. */

            atom = NULL; // atom points into windowTypeReply memory, cleared to avoid dangling pointer
            free(windowTypeReply);
            windowTypeReply = NULL;
        }

        /** check motif hints  **/

        void *motifHints = [ewmhService getProperty:[ewmhService MotifWMHints]
                                       propertyType:XCB_GET_PROPERTY_TYPE_ANY
                                          forWindow:window
                                             delete:NO
                                             length:5 * sizeof(uint64_t)];

        /*** this is much more for the GNUstep icon window ***/

        if (motifHints)
        {
            xcb_atom_t *atom = (xcb_atom_t *) xcb_get_property_value(motifHints);
            
            if (![window framedAsOrdinary] &&
                atom[0] == 3 && atom[1] == 0 && atom[2] == 0 && atom[3] == 0 && atom[4] == 0)
            {
                //NSLog(@"Motif undecorated window: %d", [window window]);
                free(motifHints);
                XCBGeometryReply *geometry = [window geometries];
                [window setWindowRect:[geometry rect]];  
                [window setDecorated:NO];
                [window onScreen];
                [window updateAttributes];
                [self mapWindow:window];
                [self registerWindow:window];
                // Borderless GNUstep windows (tooltips, NSPopUpMenuWindowLevel
                // popups) arrive here; without their pid no same-application
                // restack can find them, and the app's palettes bury them.
                [window updatePid];
                [icccmService wmClassForWindow:window];
                
                // Grab button on undecorated window so we can track focus changes
                // This is needed for _NET_ACTIVE_WINDOW to be updated when clicking
                [self applyShapePathOfUnframedWindow:window];
                [window grabButton];
                //NSLog(@"[MapRequest] Grabbed button on undecorated window %u for focus tracking", [window window]);

                if (!self.adoptingExistingWindows &&
                    [self isDockPopup:window forDockOwnerLeaders:[self dockOwnerLeaders]])
                    [window stackAbove];
                // libs-back raised this window before mapping it, while it
                // was still unknown here, and that raise put the app's
                // palettes back over it; its first tooltip would stay hidden.
                if (!self.adoptingExistingWindows)
                    [self reassertAboveFramesForPid:[window pid]];

                window = nil;
                ewmhService = nil;
                geometry = nil;
                name = nil;
                return;
            }
            free(motifHints);
        }
        else
        {
            /*** while here we are for the other apps class ***/
            
            [window onScreen];
            [window updateAttributes];
        }

        [window updateRectsFromGeometries];
        [window setFirstRun:YES];
        [window setWindowType:name];
        // NSPanel/NSUtilityWindowMask: read from _GNUSTEP_WM_ATTR, not the
        // _NET_WM_WINDOW_TYPE just recorded above - the active Eau theme
        // republishes it as DIALOG for every NSPanel (see
        // clientDeclaresUtilityWindowStyle:).
        [window setIsUtilityPanel:[ewmhService clientDeclaresUtilityWindowStyle:window]];
        [window setDocumentEdited:[ewmhService clientDeclaresEditedDocument:window]];
        // Record _NET_WM_PID so z-order/restack logic can tell which windows
        // belong to the focused application (see restackDockWindowsAbove).
        [window updatePid];
        // windowTypeReply already freed above if it was non-NULL
        name = nil;
    }

    [window onScreen]; // TODO: Just called in the else before this? really necessary?
    XCBScreen *screen = [window screen];
    if (screen == nil && [screens count] > 0) {
        screen = [screens objectAtIndex:0];
    }
    
    // Check if compositor is active for ARGB alpha transparency support
    BOOL compositorActive = URSActiveCompositor() != nil;

    // Query border color from theme (e.g. Eau's controlStrokeColor), with fallback
    uint32_t borderPixel = 0xC0C0C0;
    GSTheme *theme = [GSTheme theme];
    if ([theme respondsToSelector:@selector(windowFrameBorderColor)]) {
        NSColor *borderColor = [(id)theme performSelector:@selector(windowFrameBorderColor)];
        if (borderColor) {
            borderColor = [borderColor colorUsingColorSpaceName:NSCalibratedRGBColorSpace];
            CGFloat r, g, b, a;
            [borderColor getRed:&r green:&g blue:&b alpha:&a];
            borderPixel = ((uint8_t)(r * 255) << 16) | ((uint8_t)(g * 255) << 8) | (uint8_t)(b * 255);
        }
    }

    // Without a compositor the frame background showing through the
    // clientBorder strips around the client is the window's outline, and the
    // titlebar draws the same grey along its top and sides.  Theme stroke
    // colors are tuned for composited drop shadows and can be near-invisible
    // here.  With compositing on, drop shadows separate windows and the theme
    // color applies.
    if (!compositorActive) {
        borderPixel = URSWindowOutlinePixel();
    }

    XCBVisual *visual = nil;
    uint32_t values[4];  // May need up to 4 values for ARGB (back_pixel, border_pixel, colormap, event_mask)
    uint32_t valueMask = XCB_CW_BACK_PIXEL | XCB_CW_EVENT_MASK;
    uint8_t depth = 0;  // 0 = use root_depth
    xcb_colormap_t argbColormap = XCB_NONE;
    xcb_visualid_t argbVisualId = 0;

    if (screen) {
        visual = [[XCBVisual alloc] initWithVisualId:[screen screen]->root_visual];
        [visual setVisualTypeForScreen:screen];
        depth = [screen screen]->root_depth;

        // If compositor is active, try to use 32-bit ARGB visual for alpha transparency
        if (compositorActive) {
            xcb_visualtype_t *argbVisualType = NULL;
            argbVisualId = findARGBVisual([screen screen], &argbVisualType);

            if (argbVisualId != 0 && argbVisualType != NULL) {
                //NSLog(@"[XCBConnection] Creating frame with 32-bit ARGB visual (0x%x) for compositor alpha", argbVisualId);

                // Create colormap for ARGB visual (required for 32-bit windows)
                argbColormap = xcb_generate_id(connection);
                xcb_create_colormap(connection,
                                   XCB_COLORMAP_ALLOC_NONE,
                                   argbColormap,
                                   [screen screen]->root,
                                   argbVisualId);

                // Set up ARGB visual
                visual = [[XCBVisual alloc] initWithVisualId:argbVisualId];
                [visual setVisualType:argbVisualType];
                depth = 32;

                // For 32-bit windows: back_pixel, border_pixel, event_mask, colormap
                // XCB_CW values must be in ascending bit order: 2, 8, 2048, 8192
                valueMask = XCB_CW_BACK_PIXEL | XCB_CW_BORDER_PIXEL | XCB_CW_EVENT_MASK | XCB_CW_COLORMAP;
                values[0] = (0xFF << 24) | borderPixel;  // back_pixel = border color (opaque)
                values[1] = 0;  // border_pixel = transparent
                values[2] = FRAMEMASK;  // event_mask
                values[3] = argbColormap;  // colormap
            } else {
                //NSLog(@"[XCBConnection] No ARGB visual found, using standard 24-bit frame");
                values[0] = borderPixel;  // border color
                values[1] = FRAMEMASK;
            }
        } else {
            // Non-compositor mode: use border color background
            values[0] = borderPixel;  // border color
            values[1] = FRAMEMASK;
        }
    } else {
        values[0] = borderPixel;  // border color
        values[1] = FRAMEMASK;
    }

    TitleBarSettingsService *settings = [TitleBarSettingsService sharedInstance];

    int16_t reqX = [window windowRect].position.x;
    int16_t reqY = [window windowRect].position.y;
    uint16_t reqW = [window windowRect].size.width;
    uint16_t reqH = [window windowRect].size.height;

    /* With mixed monitor factors the frame is decorated for the monitor it
       is requested on; 0 (the global factor) otherwise.  Placement below may
       still move it to another one, which is checked once it is framed. */
    uint32_t decorationOutput = XCB_NONE;
    CGFloat decorationFactor =
        [[URSOutputScales sharedScales] factorForNewFrameRect:NSMakeRect(reqX, reqY, reqW, reqH)
                                                      utility:[window isUtilityPanel]
                                                       output:&decorationOutput];
    uint16_t titleHeight = [settings heightForUtility:[window isUtilityPanel]
                                          scaleFactor:decorationFactor];

    /* The server never reports a zero size, so a zero rect means the geometry
     * query failed: the client destroyed its window while its MapRequest was
     * still queued.  Framing it anyway asks for a frame of width 0, the server
     * refuses to create it, and the frame's cursor setup then crashes on the
     * missing screen. */
    if (reqW == 0 || reqH == 0)
        return;

    // In compositor mode (drop shadows), the client sits flush inside the frame
    // with no pixel-wide border strips, so cb=0.  Non-compositor uses cb=1.
    // Scale cb by GSScaleFactor for HiDPI displays.
    CGFloat cbScaleFactor = decorationFactor > 0 ? decorationFactor
                                                 : [[TitleBarSettingsService sharedInstance] scaleFactor];
    // The frame reads the same thing when it is built; a different answer here
    // would take the width of the theme's window frame out of the client.
    int cb = (int)URSClientBorderFor(cbScaleFactor, compositorActive,
                                     [URSThemeIntegration frameBorderWidthAtScaleFactor:decorationFactor]);

    // Determine if we should reposition the window.
    // When adopting pre-existing windows at startup, never reposition them.
    // Otherwise, reposition unless the application set the window's screen
    // coordinates itself (WM_NORMAL_HINTS USPosition / PPosition) — those
    // are mapped directly at the requested location.  Dialogs get centered
    // (golden ratio) placement; other windows get cascading.
    BOOL shouldReposition = NO;
    BOOL isDialog = NO;

    if (!self.adoptingExistingWindows && ![window framedAsOrdinary]) {
        // The WM is the authority on window placement.  Cascade all
        // newly mapped non-dialog, non-desktop, non-fullscreen windows
        // whose position the application did not set itself.
        BOOL isFullWidth = NO;
        if (screen && reqW >= [screen width]) {
            isFullWidth = YES;
        }

        BOOL appPositioned = [icccmService windowSpecifiesPosition:window];
        if (appPositioned && screen) {
            /* A requested position whose window — frame included — would
               hug the screen's bottom-left corner (its bottom-left corner
               at (0,0) in the app's bottom-left-origin coordinate system)
               is what apps pass when they have no real position.  Ignore
               it and cascade instead, unless the window spans the full
               width or height (docks, panels). */
            int32_t screenW = [screen width];
            int32_t screenH = [screen height];
            int32_t frameHeight = (int32_t)reqH + titleHeight + cb;
            int32_t frameBottom = (int32_t)reqY + frameHeight;
            BOOL fullSpan = ((int32_t)reqW >= screenW) || (frameHeight >= screenH);
            /* A window as tall as the work area (a document window using
               all the usable height, no Dock below it) reaches the
               screen's bottom because it was sized to, not by default. */
            EWMHService *workareaService = [EWMHService sharedInstanceWithConnection:self];
            int32_t waX, waY;
            uint32_t waW, waH;
            if ([workareaService readWorkareaForRootWindow:[self rootWindowForScreenNumber:0]
                                                         x:&waX y:&waY width:&waW height:&waH] &&
                frameHeight >= (int32_t)waH) {
                fullSpan = YES;
            }
            if (reqX <= 0 && frameBottom >= screenH && !fullSpan) {
                appPositioned = NO;
            }
        }

        if (!appPositioned && !isFullWidth) {
            shouldReposition = YES;
        }
    } else {
        //NSLog(@"[MapRequest] Skipping WM placement override for adopted window %u", [window window]);
    }

    // Determine if this window is a dialog via _NET_WM_WINDOW_TYPE.
    if (shouldReposition && [window windowType] != nil && ewmhService != nil) {
        isDialog = [[window windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDialog]];
    }

    // GNUstep's DPSplacewindow uses _XFrameToXHints which places the CLIENT at the
    // desired FRAME top-left position (not the content area position). So reqX/reqY
    // are already the frame coordinates — do NOT subtract cb or titleHeight.
    int16_t xPos = reqX;
    int16_t yPos = reqY;
    uint16_t winWidth = reqW + 2 * (uint16_t)cb;
    uint16_t winHeight = reqH + titleHeight + (uint16_t)cb;

    if ([window framedAsOrdinary]) {
        // It was on the screen without a frame until now; the frame goes
        // around it, so its content stays where the user saw it.
        xPos = reqX - cb;
        yPos = reqY - (int16_t)titleHeight;
    } else if (self.adoptingExistingWindows) {
        // When the previous window manager died, the X server left each
        // client where its content was, one titlebar below its frame.
        // Framing it at that point moved every window down by a titlebar on
        // each restart.  The _NET_FRAME_EXTENTS that window manager left on
        // the client tell where its frame was; a window without them was
        // never framed and stays where it is.
        EWMHService *extentsService = [EWMHService sharedInstanceWithConnection:self];
        xcb_get_property_reply_t *extentsReply =
            [extentsService getProperty:[extentsService EWMHWMFrameExtents]
                           propertyType:XCB_ATOM_CARDINAL
                              forWindow:window
                                 delete:NO
                                 length:4];
        if (extentsReply && extentsReply->format == 32 &&
            xcb_get_property_value_length(extentsReply) >= 4 * 4) {
            // left, right, top, bottom
            uint32_t *extents = xcb_get_property_value(extentsReply);
            xPos = reqX - (int16_t)extents[0];
            yPos = reqY - (int16_t)extents[2];
        }
        free(extentsReply);
    }

    //NSLog(@"[MapRequest] Requested position for window %u: %d, %d (size %ux%u)", [window window], xPos, yPos, winWidth, winHeight);

    if (shouldReposition && screen) {
        uint16_t screenWidth = [screen width];
        uint16_t screenHeight = [screen height];

        if (isDialog) {
            // Dialogs: centered horizontally, golden ratio vertically within raw screen
            xPos = (screenWidth - winWidth) / 2;
            yPos = (screenHeight - winHeight) * 0.381966;
        } else {
            // Classic HIG: step diagonally by window count.
            XCBSize winSize = {winWidth, winHeight};
            XCBPoint pos = [self nextCascadePositionForSize:winSize
                                                  screenX:0
                                                  screenY:0
                                             screenWidth:screenWidth
                                            screenHeight:screenHeight];
            xPos = pos.x;
            yPos = pos.y;
        }
    }

    if (![window fullScreen]) {
        XCBPoint origin = [self frameOriginConstrainedToWorkarea:XCBMakePoint(xPos, yPos)
                                                             size:XCBMakeSize(winWidth, winHeight)];
        xPos = origin.x;
        yPos = origin.y;
    }

    if (shouldReposition || xPos != reqX || yPos != reqY) {
        // Keep the client rect in root coordinates while frame uses xPos/yPos.
        XCBRect newRect = [window windowRect];
        newRect.position.x = xPos + cb;
        newRect.position.y = yPos + titleHeight;
        [window setWindowRect:newRect];
    }

    // Never let a client (including one that positions itself, e.g. a
    // GNUstep app's own palette placement, which skips shouldReposition
    // above) map its titlebar inside a strut (menu bar).  Applies
    // regardless of window type - utility panels and normal windows alike.
    {
        XCBPoint clamped = [self clampFramePosition:XCBMakePoint(xPos, yPos)
                                                size:XCBMakeSize(winWidth, winHeight)];
        if (clamped.y != yPos) {
            XCBRect newRect = [window windowRect];
            newRect.position.x += (clamped.x - xPos);
            newRect.position.y += (clamped.y - yPos);
            [window setWindowRect:newRect];
        }
        xPos = clamped.x;
        yPos = clamped.y;
    }

    XCBCreateWindowTypeRequest *request = [[XCBCreateWindowTypeRequest alloc] initForWindowType:XCBFrameRequest];
    [request setDepth:(depth > 0 ? depth : 24)];
    [request setParentWindow:(screen ? [screen rootWindow] : 0)];
    [request setXPosition:xPos];
    [request setYPosition:yPos];
    [request setWidth:winWidth];
    [request setHeight:winHeight];
    [request setBorderWidth:0];
    [request setXcbClass:XCB_WINDOW_CLASS_INPUT_OUTPUT];
    [request setVisual:visual];
    [request setValueMask:valueMask];
    [request setValueList:values];
    [request setClientWindow:window];

    XCBWindowTypeResponse *response = [self createWindowForRequest:request registerWindow:YES];

    XCBFrame *frame = [response frame];

    if (decorationFactor > 0) {
        [frame setDecorationOutput:decorationOutput];
        [frame setDecorationScaleFactor:decorationFactor];
        [frame setTitleHeight:titleHeight];
        [frame updateClientBorder];
    }

    // Prevent X server from clearing the frame to background_pixel (white) on
    // every resize.  Default ForgetGravity discards all pixels; NorthWestGravity
    // preserves existing content and only exposes truly new areas.
    uint32_t gravity = XCB_GRAVITY_NORTH_WEST;
    xcb_change_window_attributes(connection, [frame window], XCB_CW_BIT_GRAVITY, &gravity);

    // If using ARGB visual, configure frame for 32-bit rendering
    if (depth == 32 && argbColormap != XCB_NONE) {
        [frame setUse32BitDepth:YES];
        [frame setArgbVisualId:argbVisualId];
        //NSLog(@"[XCBConnection] Configured frame for 32-bit ARGB rendering");
    }

    // Ensure icccmService is valid
    if (icccmService == nil) {
        icccmService = [ICCCMService sharedInstanceWithConnection:self];
    }
    
    const xcb_atom_t atomProtocols[1] = {[[icccmService atomService] atomFromCachedAtomsWithKey:[icccmService WMDeleteWindow]]};

    [icccmService changePropertiesForWindow:frame
                                   withMode:XCB_PROP_MODE_REPLACE
                               withProperty:[icccmService WMProtocols]
                                   withType:XCB_ATOM_ATOM
                                 withFormat:32
                             withDataLength:1
                                   withData:atomProtocols];

    // EWMH spec: _NET_FRAME_EXTENTS must be set on the CLIENT window.
    {
        uint32_t extents[] = { (uint32_t)cb, (uint32_t)cb, (uint32_t)titleHeight, (uint32_t)cb };
        [ewmhService updateNetFrameExtentsForWindow:window andExtents:extents];
    }
    /*[self mapWindow:frame];
    [self registerWindow:window];*/

    //NSLog(@"Client window decorated with id %u at %d,%d", [window window], xPos, yPos);
    // Must init cursor BEFORE decorateClientWindow - resize zones need it
    [frame initCursorWithPixelSize:[[URSOutputScales sharedScales] cursorSizeForFrame:frame]];
    // Map the frame BEFORE decorating so that a pre-existing mapped client is reparented into
    // an already-mapped parent. Reparenting a mapped window into an *unmapped* frame causes the
    // X server to enqueue an XCB_UNMAP_NOTIFY for the client (frame has SubstructureNotify);
    // when the event loop later processes that event it would call handleUnMapNotify and destroy
    // the very frame we just created.  Mapping first prevents the UnmapNotify entirely.
    [self mapWindow:frame];
    [frame decorateClientWindow];
    [self registerWindow:window];
    [window setParentWindow:frame];
    [window updateAttributes];
    [frame setScreen:[window screen]];
    [window setNormalState];
    [frame setNormalState];

    {
        XCBRect placed = [frame windowRect];
        NSRect placedRect = NSMakeRect(placed.position.x, placed.position.y,
                                       placed.size.width, placed.size.height);
        if ([[URSOutputScales sharedScales] updateFrame:frame forRect:placedRect force:YES])
            [frame decorationScaleChanged];
    }

    if ([[window windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]]) {
        [window setSkipTaskBar:YES];
        [window setSkipPager:YES];
        [ewmhService updateNetWmState:window];
        if (!self.adoptingExistingWindows)
            [frame stackBelow];
    } else if ([window isUtilityPanel] ||
               [ewmhService clientDeclaresFloatingOrAboveLevel:window]) {
        // _NET_WM_WINDOW_TYPE_UTILITY can no longer be trusted here: the
        // active Eau theme rewrites every NSPanel's type to DIALOG (its
        // own popup-menu-type fix), so a real utility/floating panel is
        // identified from _GNUSTEP_WM_ATTR instead (isUtilityPanel; the
        // level check also catches a floating window that never set
        // NSUtilityWindowMask).  Without isAbove a raise of the document
        // window buries the palette permanently, since it gets no
        // persistent keep-above state at all.
        [window setSkipTaskBar:YES];
        [window setSkipPager:YES];
        [window setIsAbove:YES];
        [ewmhService updateNetWmState:window];
        if (!self.adoptingExistingWindows) {
            [frame stackAbove];
            [frame raiseResizeHandle];
            [self restackDockWindowsAbove];
        }
    } else {
        if (!self.adoptingExistingWindows) {
            [frame stackAbove];
            [frame raiseResizeHandle];
            [self restackDockWindowsAbove];
            // restackDockWindowsAbove re-raises palettes of the CURRENTLY
            // FOCUSED application, which at first map is not yet this one -
            // a freshly launched app, or a second document from File>New,
            // both map before the FocusIn that would give them focus. Use
            // this window's own already-known pid so its own palettes are
            // re-raised above the frame just stacked, instead of staying
            // buried until some later, unrelated focus change.
            [self reassertAboveFramesForPid:[window pid]];
        }
    }
    [[frame childWindowForKey:TitleBar] setIsAbove:YES];
    [self drawAllTitleBarsExcept:(XCBTitleBar*)[frame childWindowForKey:TitleBar]];
    [icccmService wmClassForWindow:window];
    [frame configureClient];

    // Fade in + grow slightly for the newly created window.
    // Brand-new window: the birth rect may apply.
    [self animateMappedWindow:[frame window]
                     clientId:[window window]
                   windowRect:[frame windowRect]
                    newWindow:YES];

    [self setNeedFlush:YES];
    window = nil;
    frame = nil;
    request = nil;
    response = nil;
    ewmhService = nil;
    screen = nil;
    visual = nil;
    settings = nil;
}

- (void)handleUnmapRequest:(xcb_unmap_window_request_t *)anEvent
{
    XCBWindow *window = [self windowForXCBId:anEvent->window];
    //NSLog(@"[%@] Unmap request for window %u", NSStringFromClass([self class]), [window window]);
    [self unmapWindow:window];
    [self setNeedFlush:YES];
    window = nil;
}

/* Finder-style close animation protocol.  The Workspace app sends a
 * _WINDOW_CLOSE_ANIMATION client message from windowWillClose: while the
 * window is still mapped.  data32: [0]=animationType, [1..4]=target x,y,w,h
 * (X11 root coords).  This only PREPARES the animation (captures a snapshot of
 * the still-mapped window and stores the target rect on the frame); the app's
 * subsequent orderOut / UnmapNotify triggers the actual shrink+fade.  The
 * message name is vendor-neutral (like the _WINDOW_BIRTH_ANIMATION atoms) so
 * the protocol could be standardized. */
- (void)prepareCloseAnimationForClient:(xcb_window_t)clientId
                          animationType:(int32_t)animationType
                             targetRect:(XCBRect)targetRect
{
    XCBWindow *window = [self windowForXCBId:clientId];
    if (window == nil) {
        return;
    }
    XCBWindow *frame = nil;
    if ([[window parentWindow] isKindOfClass:[XCBFrame class]]) {
        frame = (XCBFrame *)[window parentWindow];
    } else {
        return;
    }

    id<URSCompositingManaging> compositor = URSActiveCompositor();
    if (!compositor) {
        // No compositor: nothing to animate; the app's own orderOut closes it.
        return;
    }

    XCBWindow *target = (XCBWindow *)frame;
    /* The animation runs on the FRAME (the compositor only paints top-level
     * windows), so the snapshot and closeAnimating flag must target the frame,
     * not the client - the client is unmapped before the animation starts and
     * its picture would be empty anyway. */

    /* Store the parameters and mark the frame so the client's UnmapNotify
     * (the close event) starts the animation. */
    [(XCBFrame *)frame setCloseAnimationType: animationType];
    [(XCBFrame *)frame setCloseAnimationTargetRect: targetRect];
    [(XCBFrame *)frame setCloseAnimationPrepared: YES];

    /* Capture a snapshot of the still-mapped window NOW (the client has not
     * been ordered out yet) and keep the frame's picture alive across the
     * client's unmap.  The frame itself is never unmapped by the app - only
     * the client child is - so the frame stays in the paint list and viewable
     * while closeAnimating. */
    if ([compositor respondsToSelector:@selector(captureCloseSnapshotNowForWindow:)]) {
        [compositor captureCloseSnapshotNowForWindow:[target window]];
    }
}

/* Trigger the shrink/fade close animation for a frame whose close message was
 * prepared.  Called from handleUnMapNotify: when the client's UnmapNotify
 * arrives - that event IS the window close.  The animation completion performs
 * the frame teardown (reparent the already-unmapped client to root, undecorate,
 * unregister, destroy the frame). */
- (void)startCloseAnimationForFrame:(XCBFrame *)frame
{
    if (frame == nil) {
        return;
    }
    XCBRect targetRect = [frame closeAnimationTargetRect];
    int32_t animationType = [frame closeAnimationType];

    id<URSCompositingManaging> compositor = URSActiveCompositor();
    if (!compositor) {
        return;
    }

    XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];
    XCBWindow *titleBar = [frame childWindowForKey:TitleBar];
    /* Animate the frame, not the client: the compositor only paints top-level
     * windows (children of root), so animating the client's composite window
     * would never advance (no paintWindow calls, no finishAnimation).  Birth
     * and minimize animate the frame for the same reason. */
    XCBWindow *target = (XCBWindow *)frame;
    XCBRect startRect = [frame windowRect];

    [frame setCloseAnimating: YES];
    /* The frame itself is never unmapped by the app - only the client child
     * is - so it stays in the paint list and viewable while closeAnimating. */
    if ([compositor respondsToSelector:@selector(setCloseAnimating:forWindow:)]) {
        [compositor setCloseAnimating:YES forWindow:[target window]];
    }

    void (^hideWindows)(void) = ^{
        /* Full close teardown, mirroring handleUnMapNotify: - reparent the
         * already-unmapped client to the root, undecorate, unregister, and
         * destroy the frame. */
        if (frame != nil) {
            [frame setCloseAnimating: NO];
        }
        /* The client destroyed its window while the close played: then
         * handleDestroyNotify: has torn the frame down already. */
        if (frame != nil && ![self stillManages:frame]) {
            return;
        }
        if (clientWindow != nil) {
            [self releaseClientWindow:clientWindow toRootAt:[frame windowRect].position];
        }
        if (frame != nil) {
            [self unregisterWindow:frame];
            [[frame getChildren] removeAllObjects];
            [frame destroy];
        }
        if (titleBar != nil) {
            [self unregisterWindow:titleBar];
        }
        if (clientWindow != nil) {
            [self unregisterWindow:clientWindow];
        }
    };

    if (animationType == WindowCloseAnimationShrinkToIcon
        && FnCheckXCBRectIsValid(targetRect)
        && targetRect.size.width > 0 && targetRect.size.height > 0) {
        // Shrink+fade toward the folder icon's current position.
        if ([compositor respondsToSelector:@selector(animateWindowTransition:fromRect:toRect:duration:fade:completion:)]) {
            [compositor animateWindowTransition:[target window]
                                        fromRect:startRect
                                          toRect:targetRect
                                        duration:0.20
                                            fade:YES
                                      completion:hideWindows];
            return;
        }
    } else {
        // Plain fade when no valid target is available.
        XCBRect centerRect = startRect;
        centerRect.position.x += centerRect.size.width / 4;
        centerRect.position.y += centerRect.size.height / 4;
        centerRect.size.width /= 2;
        centerRect.size.height /= 2;
        if ([compositor respondsToSelector:@selector(animateWindowTransition:fromRect:toRect:duration:fade:completion:)]) {
            [compositor animateWindowTransition:[target window]
                                        fromRect:startRect
                                          toRect:centerRect
                                        duration:0.20
                                            fade:YES
                                      completion:hideWindows];
            return;
        }
    }

    // No usable compositor transition method - clear the flag so the normal
    // unmap teardown proceeds.
    [frame setCloseAnimating: NO];
}

- (void)handleConfigureWindowRequest:(xcb_configure_request_event_t *)anEvent
{
    uint16_t config_win_mask = 0;
    uint32_t config_win_vals[7];
    unsigned short i = 0;
    XCBWindow *window = [self windowForXCBId:anEvent->window];
    __block BOOL restackDocksAfterConfigure = NO;

    /*** Handle configure requests (has it is) for windows we don't manage ***/

    if (window == nil || ![window decorated])
    {
        // A client can send a second ConfigureRequest (move) for the same
        // window before our MapRequest handling has finished reparenting
        // it into a frame - e.g. Page's PGPalette -show calls
        // setFrameTopLeftPoint: again right after orderFront:.  That
        // request lands here, undecorated, with nothing else to clamp it
        // against the workarea later (decorateWindow's own clamp already
        // ran, or has not run yet, either way this raw move is never
        // revisited) - so clamp Y here too, using whatever size we know
        // for this window (its own current rect; a not-yet-decorated
        // window has no frame yet, so this is the closest approximation).
        // Windows that are undecorated BY DESIGN (Dock, Menu and its
        // popups, tooltips, the desktop) must never be clamped here - the
        // Dock/Menu strut windows are exactly what the workarea is
        // computed FROM, so clamping them against it would be circular
        // and would misplace the menu bar itself.
        BOOL isPermanentlyUndecorated = NO;
        if (window && [window windowType]) {
            EWMHService *typeCheckEwmh = [EWMHService sharedInstanceWithConnection:self];
            NSString *wt = [window windowType];
            isPermanentlyUndecorated =
                [wt isEqualToString:[typeCheckEwmh EWMHWMWindowTypeDock]] ||
                [wt isEqualToString:[typeCheckEwmh EWMHWMWindowTypeMenu]] ||
                [wt isEqualToString:[typeCheckEwmh EWMHWMWindowTypePopupMenu]] ||
                [wt isEqualToString:[typeCheckEwmh EWMHWMWindowTypeDropdownMenu]] ||
                [wt isEqualToString:[typeCheckEwmh EWMHWMWindowTypeTooltip]] ||
                [wt isEqualToString:[typeCheckEwmh EWMHWMWindowTypeDesktop]];
        }

        int16_t clampedX = anEvent->x;
        int16_t clampedY = anEvent->y;
        if (window && !isPermanentlyUndecorated &&
            (anEvent->value_mask & (XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y))) {
            XCBSize approxSize = [window windowRect].size;
            if (anEvent->value_mask & XCB_CONFIG_WINDOW_WIDTH)
                approxSize.width = anEvent->width;
            if (anEvent->value_mask & XCB_CONFIG_WINDOW_HEIGHT)
                approxSize.height = anEvent->height;
            XCBPoint clamped = [self clampFramePosition:XCBMakePoint(anEvent->x, anEvent->y)
                                                    size:approxSize];
            clampedX = clamped.x;
            clampedY = clamped.y;
        }

        if (anEvent->value_mask & XCB_CONFIG_WINDOW_X)
        {
            config_win_mask |= XCB_CONFIG_WINDOW_X;
            config_win_vals[i++] = (uint32_t)(int32_t)clampedX;
        }

        if (anEvent->value_mask & XCB_CONFIG_WINDOW_Y)
        {
            config_win_mask |= XCB_CONFIG_WINDOW_Y;
            config_win_vals[i++] = (uint32_t)(int32_t)clampedY;
        }

        if (anEvent->value_mask & XCB_CONFIG_WINDOW_WIDTH)
        {
            config_win_mask |= XCB_CONFIG_WINDOW_WIDTH;
            config_win_vals[i++] = anEvent->width;
        }

        if (anEvent->value_mask & XCB_CONFIG_WINDOW_HEIGHT)
        {
            config_win_mask |= XCB_CONFIG_WINDOW_HEIGHT;
            config_win_vals[i++] = anEvent->height;
        }

        if (anEvent->value_mask & XCB_CONFIG_WINDOW_BORDER_WIDTH)
        {
            config_win_mask |= XCB_CONFIG_WINDOW_BORDER_WIDTH;
            config_win_vals[i++] = anEvent->border_width;
        }

        if (anEvent->value_mask & XCB_CONFIG_WINDOW_SIBLING)
        {
            config_win_mask |= XCB_CONFIG_WINDOW_SIBLING;
            config_win_vals[i++] = anEvent->sibling;
        }

        if (anEvent->value_mask & XCB_CONFIG_WINDOW_STACK_MODE)
        {
            EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
            BOOL isDesktopWindow = window && [[window windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]];

            if (isDesktopWindow && anEvent->stack_mode == XCB_STACK_MODE_ABOVE) {
                NSLog(@"Desktop window %u attempted to stack above - forcing below", anEvent->window);
                config_win_vals[i++] = XCB_STACK_MODE_BELOW;
            } else {
                // A listed window without a frame raises itself as far as
                // any document window goes: right below the Dock.
                XCBWindow *dock = anEvent->stack_mode == XCB_STACK_MODE_ABOVE &&
                    !(anEvent->value_mask & XCB_CONFIG_WINDOW_SIBLING) &&
                    [window isDocumentWindow] ? [self lowestMappedDock] : nil;
                if (dock) {
                    config_win_mask |= XCB_CONFIG_WINDOW_SIBLING;
                    config_win_vals[i++] = [dock window];
                    config_win_vals[i++] = XCB_STACK_MODE_BELOW;
                } else {
                    config_win_vals[i++] = anEvent->stack_mode;
                }
                if (anEvent->stack_mode == XCB_STACK_MODE_ABOVE) {
                    restackDocksAfterConfigure = YES;
                }
            }
            config_win_mask |= XCB_CONFIG_WINDOW_STACK_MODE;
            ewmhService = nil;
        }

        xcb_configure_window(connection, anEvent->window, config_win_mask, config_win_vals);

        if (restackDocksAfterConfigure) {
            // anEvent->window itself asked for stack_mode=Above: it is the
            // one restackDockWindowsAbove must leave on top of its
            // same-application utility/transient siblings.
            [self restackDockWindowsAboveForRaisedWindow:anEvent->window];
        }

        /* Do NOT send a synthetic ConfigureNotify here.  The
           xcb_configure_window pass-through above is sufficient — the X
           server will generate a real ConfigureNotify when the position
           actually changes.

           Sending a synthetic ConfigureNotify with the raw hint
           coordinates (frame-level position, content-level size) causes
           GNUstep to overwrite its xframe with values that lack the
           styleoffset adjustment.  Because DPSplacewindow optimistically
           pre-sets xframe to {hint.x+l, hint.y+t, w, h}, a synthetic
           event carrying {hint.x, hint.y, w, h} looks like a position
           change, fires GSAppKitWindowMoved, and corrupts NSWindow's
           _frame — leading to cumulative drift on every open/close
           cycle. */

    }
    else
    {
        // An application brings back its own minimized window (deminiaturize,
        // its Window menu) by mapping and raising it.  A live miniature is
        // still mapped, so only the raise arrives.
        XCBFrame *liveFrame = (XCBFrame *)[window parentWindow];
        if ((anEvent->value_mask & XCB_CONFIG_WINDOW_STACK_MODE) &&
            anEvent->stack_mode == XCB_STACK_MODE_ABOVE &&
            [liveFrame isKindOfClass:[XCBFrame class]] &&
            [self.liveMiniatures isLiveMiniature:liveFrame])
        {
            [self restoreMinimizedFrame:liveFrame
                               titleBar:(XCBTitleBar *)[liveFrame childWindowForKey:TitleBar]
                                 client:window
                                 window:window];
        }
        [window configureForEvent:anEvent];
    }

    window = nil;
}

- (void)handleConfigureNotify:(xcb_configure_notify_event_t *)anEvent
{
    /* Every move or resize of a frame - a drag, a client request, a snap, a
     * rescue - may take it onto a monitor with another scale factor. */
    XCBWindow *window = [self windowForXCBId:anEvent->window];
    if (![window isKindOfClass:[XCBFrame class]])
        return;
    XCBFrame *frame = (XCBFrame *)window;
    if ([frame childWindowForKey:ClientWindow] == nil)
        return;
    NSRect rect = NSMakeRect(anEvent->x, anEvent->y, anEvent->width, anEvent->height);
    if ([[URSOutputScales sharedScales] updateFrame:frame forRect:rect])
        [frame decorationScaleChanged];
}

- (void)handleMotionNotify:(xcb_motion_notify_event_t *)anEvent
{
    XCBWindow *window = [self windowForXCBId:anEvent->event];
    XCBFrame *frame;

    if (dragState && [window isKindOfClass:[XCBTitleBar class]]
        /*([window window] != [rootWindow window]) &&
        ([[window parentWindow] window] != [rootWindow window])*/)
    {
        // Safety: verify mouse button 1 is actually pressed.
        // If dragState leaked from a prior interaction, cancel the drag.
        if (!(anEvent->state & XCB_KEY_BUT_MASK_BUTTON_1)) {
            //NSLog(@"DRAG SAFETY: dragState was YES but button 1 not pressed — cancelling phantom drag");
            dragState = NO;
            [window ungrabPointer];
            return;
        }

        frame = (XCBFrame *) [window parentWindow];
        // Only grab if not already grabbed (avoid redundant grabs every motion event)
        if (!window.pointerGrabbed) {
            [window grabPointer];
        }

        // Get the destination point from mouse position
        int16_t mouseX = anEvent->root_x;
        int16_t mouseY = anEvent->root_y;
        
        // A snapped window keeps its place until the pointer has really
        // moved, so a click on its titlebar does not undo the snap; dragged
        // away, it gets back the size it had before the snap.
        if ([frame isSnapped]) {
            XCBRect snappedRect = [frame windowRect];
            XCBPoint grab = [frame offset];
            int dx = mouseX - (snappedRect.position.x + grab.x);
            int dy = mouseY - (snappedRect.position.y + grab.y);
            if (abs(dx) + abs(dy) < SNAP_LEAVE_DISTANCE) {
                return;
            }
            [frame leaveSnapForDragAtPointerX:mouseX];
        }

        // Calculate frame position (mouse position minus offset)
        XCBPoint offset = [frame offset];
        int16_t frameX = mouseX - offset.x;
        int16_t frameY = mouseY - offset.y;
        
        // Constrain the destination against the workarea (struts, screen
        // edges) - same clamp used at map time and after a strut change,
        // so a dragged window can never end up under the menu bar either.
        {
            XCBRect frameRect = [frame windowRect];
            XCBPoint clamped = [self clampFramePosition:XCBMakePoint(frameX, frameY)
                                                    size:frameRect.size];
            frameX = clamped.x;
            frameY = clamped.y;
        }
        
        // Convert constrained frame position back to mouse coordinates for moveTo:
        // (moveTo will subtract the offset again to get the final frame position)
        int16_t destX = frameX + offset.x;
        int16_t destY = frameY + offset.y;
        XCBPoint destPoint = XCBMakePoint(destX, destY);
        [frame moveTo:destPoint];
        [frame configureClient];

        // Edge and corner snap detection - check if mouse is near screen edges/corners
        if (self.workareaValid && URSWindowSnapEnabled()) {
            SnapZone detectedZone =
                URSSnapZoneForPointer(mouseX, mouseY,
                                      _cachedWorkareaX, _cachedWorkareaY,
                                      _cachedWorkareaWidth, _cachedWorkareaHeight,
                                      [[frame childWindowForKey:ClientWindow] canResize]);

            // Entering a zone starts the linger time; the preview then comes
            // up on a timer.  Waiting for the next motion instead meant that a
            // pointer resting still at the edge never got a preview, and
            // without one the release did not snap either.
            if (detectedZone != self.pendingSnapZone) {
                self.pendingSnapZone = detectedZone;
                [NSObject cancelPreviousPerformRequestsWithTarget:self
                                                         selector:@selector(showPendingSnapPreview)
                                                           object:nil];
                if (self.snapPreviewShown) {
                    [self hideSnapPreview];
                    self.snapPreviewShown = NO;
                }
                if (detectedZone != SnapZoneNone) {
                    [self performSelector:@selector(showPendingSnapPreview)
                               withObject:nil
                               afterDelay:SNAP_LINGER_TIME / 1000.0];
                }
            }
        }

        window = nil;
        frame = nil;
        needFlush = YES;

        return;
    }

    if ([window isKindOfClass:[XCBFrame class]] && !dragState)
    {
        frame = (XCBFrame *)window;
        if ([frame shaded])
        {
            // Vertical resize is disabled while shaded, so never show a
            // resize cursor - the normal pointer is correct.
            [frame showLeftPointerCursor];
        }
        else
        {
        MousePosition  position = [frame mouseIsOnWindowBorderForEvent:anEvent];

        switch (position)
        {
            case RightBorder:
                if (![[frame cursor] resizeRightSelected])
                {
                    [frame showResizeCursorForPosition:position];
                }
                break;
            case LeftBorder:
                if (![[frame cursor] resizeLeftSelected])
                {
                    [frame showResizeCursorForPosition:position];
                }
                break;
            case BottomRightCorner:
                if (![[frame cursor] resizeBottomRightCornerSelected])
                {
                    [frame showResizeCursorForPosition:position];
                }
                break;
            case TopBorder:
                if (![[frame cursor] resizeTopSelected])
                {
                    [frame showResizeCursorForPosition:position];
                }
                break;
            case BottomBorder:
                if (![[frame cursor] resizeBottomSelected])
                {
                    [frame showResizeCursorForPosition:position];
                }
                break;
            case TopLeftCorner:
                if (![[frame cursor] resizeTopLeftCornerSelected])
                {
                    [frame showResizeCursorForPosition:position];
                }
                break;
            case TopRightCorner:
                if (![[frame cursor] resizeTopRightCornerSelected])
                {
                    [frame showResizeCursorForPosition:position];
                }
                break;
            case BottomLeftCorner:
                if (![[frame cursor] resizeBottomLeftCornerSelected])
                {
                    [frame showResizeCursorForPosition:position];
                }
                break;
            default:
                if (![[frame cursor] leftPointerSelected])
                {
                    [frame showLeftPointerCursor];
                }
                break;
        }

        }
    }
    else if (!dragState)
    {
        // Find the frame from window's parent chain
        XCBWindow *parent = [window parentWindow];
        if ([parent isKindOfClass:[XCBFrame class]])
        {
            frame = (XCBFrame *)parent;
        }

        if (frame)
        {
            // Don't reset cursor for resize zone children - they have
            // their own static cursors set at creation time
            BOOL isResizeChild = NO;
            childrenMask zoneKeys[] = {
                ResizeHandle, ResizeZoneNW, ResizeZoneN, ResizeZoneNE,
                ResizeZoneE, ResizeZoneSE, ResizeZoneS, ResizeZoneSW,
                ResizeZoneW, ResizeZoneGrowBox
            };
            xcb_window_t eventWindow = [window window];
            for (int i = 0; i < 10; i++)
            {
                XCBWindow *zone = [frame childWindowForKey:zoneKeys[i]];
                if (zone && [zone window] == eventWindow)
                {
                    isResizeChild = YES;
                    break;
                }
            }

            if (!isResizeChild && ![[frame cursor] leftPointerSelected])
            {
                [frame showLeftPointerCursor];
            }
        }
    }


    if (resizeState)
    {
        if ([window isKindOfClass:[XCBFrame class]])
            frame = (XCBFrame *) window;

        [frame resize:anEvent xcbConnection:connection];
        // Resized by hand, the window's size is the user's choice now and
        // stays when it is later dragged away from the edge it was snapped to.
        [frame setIsSnapped:NO];

        // Keep rounded corners visible during interactive resize in non-composited mode.
        // applyRoundedCornersShapeMask() uses cached geometry, so this avoids release-only updates.
        [frame applyRoundedCornersShapeMask];
        needFlush = YES;
    }

    window = nil;
    frame = nil;
}

- (void)handleButtonPress:(xcb_button_press_event_t *)anEvent
{
    XCBWindow *window = [self windowForXCBId:anEvent->event];
    XCBFrame *frame;
    XCBTitleBar *titleBar;
    XCBWindow *clientWindow;

    // CRITICAL: Always allow events to prevent frozen pointer/keyboard
    // This must be done EARLY before any logic that might return early
    xcb_allow_events(connection, XCB_ALLOW_REPLAY_POINTER, anEvent->time);

    if (!window) {
        return;
    }

    if ([window isCloseButton])
    {
        XCBFrame *frame = (XCBFrame *) [[window parentWindow] parentWindow];
        currentTime = anEvent->time;

        clientWindow = [frame childWindowForKey:ClientWindow];

        // Marked as going only when destroyed: the client may refuse.
        [clientWindow close];

        frame = nil;
        window = nil;
        clientWindow = nil;
        return;
    }

    if ([window isMinimizeButton])
    {
        frame = (XCBFrame*)[[window parentWindow] parentWindow];
        [frame minimize];
        frame = nil;
        window = nil;
        return;
    }

    if ([window isMaximizeButton])
    {
        frame = (XCBFrame*)[[window parentWindow] parentWindow];
        // Maximizing or restoring replaces whatever size the snap gave.
        [frame setIsSnapped:NO];
        titleBar = (XCBTitleBar*)[frame childWindowForKey:TitleBar];
        clientWindow = [frame childWindowForKey:ClientWindow];

        if ([frame isMaximized])
        {
            XCBRect startRect = [frame windowRect];
            XCBRect restoredRect = [frame oldRect];  // Get saved pre-maximize rect

            // Animate the shrink from the current (maximized) rect to the
            // restored rect while the window is still at its old position,
            // then actually move/resize the real window when the animation
            // finishes.  Resizing first would capture the picture at the new
            // (restored) size and the animation would scale the wrong content.
            id<URSCompositingManaging> compositor = URSCompositor();

            if (compositor && [compositor compositingActive] &&
                [compositor respondsToSelector:@selector(animateWindowShrink:fromRect:toRect:duration:completion:)]) {
                [compositor animateWindowShrink:[frame window]
                                       fromRect:startRect
                                         toRect:restoredRect
                                       duration:0.22
                                     completion:^{
                    // Destroyed while it shrank: nothing to resize.
                    if (![self stillManages:frame]) {
                        return;
                    }
                    [frame programmaticResizeToRect:restoredRect];
                    [frame setIsMaximized:NO];
                    [frame updateAllResizeZonePositions];
                    [frame applyRoundedCornersShapeMask];
                    if (compositor && [compositor respondsToSelector:@selector(invalidateWindowPixmap:)]) {
                        [compositor invalidateWindowPixmap:[frame window]];
                    }
                }];
            } else {
                // Use programmatic resize that follows the same code path as manual resize
                [frame programmaticResizeToRect:restoredRect];
                [frame setIsMaximized:NO];
                [frame updateAllResizeZonePositions];
                [frame applyRoundedCornersShapeMask];
                if (compositor && [compositor compositingActive] &&
                    [compositor respondsToSelector:@selector(invalidateWindowPixmap:)]) {
                    [compositor invalidateWindowPixmap:[frame window]];
                }
            }

            clientWindow = nil;
            titleBar = nil;
            frame = nil;
            return;
        }

        XCBRect startRect = [frame windowRect];
        // The monitor the window is on, below its menu bar and above its Dock.
        XCBRect area = [self maximizedAreaForRect:startRect];
        int32_t workareaX = area.position.x, workareaY = area.position.y;
        uint32_t workareaWidth = area.size.width, workareaHeight = area.size.height;
        /*** Save pre-maximize rect for restore ***/
        [frame setOldRect:startRect];
        [titleBar setOldRect:[titleBar windowRect]];
        [clientWindow setOldRect:[clientWindow windowRect]];

        /*** Use programmatic resize that follows the same code path as manual resize ***/
        XCBRect targetRect = XCBMakeRect(XCBMakePoint(workareaX, workareaY),
                                          XCBMakeSize(workareaWidth, workareaHeight));

        // Animate the grow from the current rect to the maximized rect while
        // the window is still at its old position, then actually move/resize
        // the real window when the animation finishes.
        id<URSCompositingManaging> compositor = URSCompositor();

        if (compositor && [compositor compositingActive] &&
            [compositor respondsToSelector:@selector(animateWindowTransition:fromRect:toRect:duration:fade:completion:)]) {
            [compositor animateWindowTransition:[frame window]
                                       fromRect:startRect
                                         toRect:targetRect
                                       duration:0.22
                                           fade:NO
                                     completion:^{
                // Destroyed while it grew: nothing to resize.
                if (![self stillManages:frame]) {
                    return;
                }
                [frame programmaticResizeToRect:targetRect];
                [frame setIsMaximized:YES];
                [titleBar drawTitleBarComponents];
                [frame updateAllResizeZonePositions];
                [frame applyRoundedCornersShapeMask];
                if (compositor && [compositor respondsToSelector:@selector(invalidateWindowPixmap:)]) {
                    [compositor invalidateWindowPixmap:[frame window]];
                }
            }];
        } else if (compositor && [compositor compositingActive] &&
                   [compositor respondsToSelector:@selector(animateWindowTransition:fromRect:toRect:duration:fade:)]) {
            // Fallback without a completion hook: animate, then resize shortly
            // after so the picture is captured at the old rect.
            [compositor animateWindowTransition:[frame window]
                                       fromRect:startRect
                                         toRect:targetRect
                                       duration:0.22
                                           fade:NO];
            // Delay the maximize finish to let the compositor capture the old rect.
            // Store captured state in a dictionary for the timer callback.
            NSMutableDictionary *maximizeInfo = [NSMutableDictionary dictionaryWithDictionary:@{
                @"frame": frame,
                @"posX": @(targetRect.position.x),
                @"posY": @(targetRect.position.y),
                @"width": @(targetRect.size.width),
                @"height": @(targetRect.size.height),
                @"titleBar": titleBar,
            }];
            if (compositor) {
                maximizeInfo[@"compositor"] = compositor;
            }
            [NSTimer scheduledTimerWithTimeInterval:0.22
                                             target:self
                                           selector:@selector(_performDelayedMaximize:)
                                           userInfo:maximizeInfo
                                            repeats:NO];
        } else {
            [frame programmaticResizeToRect:targetRect];
            [frame setIsMaximized:YES];
            [titleBar drawTitleBarComponents];
            [frame updateAllResizeZonePositions];
            [frame applyRoundedCornersShapeMask];
            if (compositor && [compositor compositingActive] &&
                [compositor respondsToSelector:@selector(invalidateWindowPixmap:)]) {
                [compositor invalidateWindowPixmap:[frame window]];
            }
        }
        
        /*** Update resize zone positions if they exist ***/
        [frame updateAllResizeZonePositions];

        // Log geometry right before flushing and applying shape masks
        //NSLog(@"[Maximize] pre-flush geometry frameRect=(%d,%d %u x %u) titleRect=(%d,%d %u x %u) clientRect=(%d,%d %u x %u)",
        //      (int)[frame windowRect].position.x, (int)[frame windowRect].position.y, (unsigned)[frame windowRect].size.width, (unsigned)[frame windowRect].size.height,
        //      (int)[titleBar windowRect].position.x, (int)[titleBar windowRect].position.y, (unsigned)[titleBar windowRect].size.width, (unsigned)[titleBar windowRect].size.height,
        //      (int)[clientWindow windowRect].position.x, (int)[clientWindow windowRect].position.y, (unsigned)[clientWindow windowRect].size.width, (unsigned)[clientWindow windowRect].size.height);

        /*** Flush to ensure X server has processed configure requests ***/
        xcb_flush([self connection]);

        /*** Update shape mask for new dimensions ***/
        [frame applyRoundedCornersShapeMask];
        //NSLog(@"[Maximize] applied rounded corners for frame %u", [frame window]);

        window = nil;
        frame = nil;
        clientWindow = nil;
        titleBar = nil;
        return;
    }

    if ([window isMinimized])
    {
        [window restoreFromIconified];
        window = nil;
        return;
    }

    if ([window isKindOfClass:[XCBFrame class]])
    {
        frame = (XCBFrame *) window;
        clientWindow = [frame childWindowForKey:ClientWindow];
    }

    if ([window isKindOfClass:[XCBTitleBar class]])
    {
        frame = (XCBFrame *) [window parentWindow];
        clientWindow = [frame childWindowForKey:ClientWindow];
    }

    if ([window isKindOfClass:[XCBWindow class]] &&
        [[window parentWindow] isKindOfClass:[XCBFrame class]])
    {
        frame = (XCBFrame *) [window parentWindow];
        clientWindow = [frame childWindowForKey:ClientWindow];
    }

    // A click into the content of an inactive window of an application that
    // orders its windows itself is left to that application: the view under
    // the pointer may want the window to stay where it is until the button
    // comes up (an item dragged out of a window behind into the one in
    // front), or for good once a drag starts.  Raising or focusing it here,
    // on the press, would bring it forward before the application could say
    // so.  Clicks on the title bar and the border still raise at once.
    // The press arrives on the frame as well, with the client as the child
    // the pointer is in.
    BOOL pressInContent = clientWindow && frame &&
        (window == clientWindow ||
         (window == frame && anEvent->child == [clientWindow window]));
    if (pressInContent &&
        anEvent->detail == XCB_BUTTON_INDEX_1 &&
        [self clientOrdersItselfOnClick:clientWindow]) {
        window = nil;
        clientWindow = nil;
        frame = nil;
        return;
    }

    // Always update _NET_ACTIVE_WINDOW to the client window, regardless of which
    // discovery block ran above (frame click, titlebar click, or frame-child click).
    // Apps without WM_TAKE_FOCUS (e.g. Chrome) rely entirely on this update
    // because focus() alone does not reach updateNetActiveWindow for those apps.
    // A click on a floating palette must not move X focus or the active
    // window: the palette's application asks for focus itself (it becomes
    // key only when a text field needs it), and until then the document
    // stays active, keeps its active titlebar and its menu in Menu.app.
    BOOL isPaletteClick = clientWindow && [clientWindow isUtilityPanel];

    if (clientWindow && !isPaletteClick) {
        self.expectedFocusWindow = [clientWindow window];
        self.expectedFocusTimestamp = anEvent->time;
        EWMHService *ewmhActiveService = [EWMHService sharedInstanceWithConnection:self];
        //NSLog(@"[handleButtonPress] Setting _NET_ACTIVE_WINDOW to client 0x%x (clicked 0x%x)",
        //      [clientWindow window], [window window]);
        [ewmhActiveService updateNetActiveWindow:clientWindow];
        ewmhActiveService = nil;
    }

    // Check if this is a menu-type window - don't change focus for menus
    // as this would interfere with how GNUstep/AppKit manages menu focus
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    NSString *windowType = [window windowType];
    BOOL isMenuWindow = [windowType isEqualToString:[ewmhService EWMHWMWindowTypeMenu]] ||
                        [windowType isEqualToString:[ewmhService EWMHWMWindowTypePopupMenu]] ||
                        [windowType isEqualToString:[ewmhService EWMHWMWindowTypeDropdownMenu]];
    
    // Check if this is a desktop window - don't raise desktop windows
    BOOL isDesktopWindow = [windowType isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]];
    // Also check clientWindow's type in case window is undecorated
    if (!isDesktopWindow && clientWindow) {
        NSString *clientType = [clientWindow windowType];
        isDesktopWindow = [clientType isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]];
    }
    ewmhService = nil;
    
    if (isMenuWindow) {
        // For menu windows, just return - let the application handle its own menu events
        window = nil;
        clientWindow = nil;
        return;
    }

    // CRITICAL: ALWAYS set focus when clicking on a window
    // This ensures that no matter what, clicking allows typing in that window
    if (clientWindow && frame) {
        if (!isPaletteClick)
            [clientWindow focus];
        // Don't raise desktop windows - they should always stay at the bottom
        if (!isDesktopWindow) {
            // Check if this window is already the topmost — if so, skip raising.
            BOOL alreadyTopmost = NO;
            xcb_window_t rootWin = [[[[self screens] firstObject] rootWindow] window];
            xcb_query_tree_cookie_t qtC = xcb_query_tree(connection, rootWin);
            xcb_query_tree_reply_t *qtR = xcb_query_tree_reply(connection, qtC, NULL);
            if (qtR) {
                int n = xcb_query_tree_children_length(qtR);
                xcb_window_t *kids = xcb_query_tree_children(qtR);
                if (n > 0 && kids[n - 1] == [frame window])
                    alreadyTopmost = YES;
                free(qtR);
            }

            if (!alreadyTopmost) {
                [frame stackAbove];
                [frame raiseResizeHandle];
                [self restackDockWindowsAbove];
                // Re-raise all undecorated windows of the same PID
                // (menus, dialogs, popups, etc.) above the parent frame.
                uint32_t winPid = [clientWindow pid];
                if (winPid > 0) {
                    for (XCBWindow *w in [windowsMap allValues]) {
                        if ([w pid] != winPid) continue;
                        if ([w isKindOfClass:[XCBFrame class]]) continue;
                        if (![w decorated]) {
                            [w stackAbove];
                        }
                    }
                }
            }
        }
    } else if (window && [window isKindOfClass:[XCBWindow class]]) {
        // Fallback: If we couldn't find client/frame but have a window, focus it directly
        // Don't focus or raise desktop windows — they must stay at the bottom.
        // Focusing the desktop sends _NET_ACTIVE_WINDOW which prompts the workspace
        // application to reconfigure itself above other windows.
        // A window of the No Input model (Menu.app's bar) is clicked
        // without taking the focus from the frontmost application.
        //
        // A press on a window that is not in a frame can arrive on the
        // root window (its passive grab is the outermost), with the window
        // pressed as the child: that window is the one to consider.
        // Focusing the root instead took the focus from the frontmost
        // application, which deactivated and hid its menu bar while the
        // menu the press opened was shown.
        XCBWindow *focusTarget = window;
        xcb_window_t rootId = [[[[self screens] firstObject] rootWindow] window];
        if ([window window] == rootId && anEvent->child != XCB_NONE) {
            focusTarget = [self windowForXCBId:anEvent->child];
            if ([focusTarget isKindOfClass:[XCBFrame class]]) {
                focusTarget = [(XCBFrame *)focusTarget childWindowForKey:ClientWindow];
            }
        }
        int32_t level = 0;
        BOOL hasLevel = focusTarget != nil &&
            [[EWMHService sharedInstanceWithConnection:self] clientWindowLevel:&level
                                                                    forWindow:focusTarget];
        if (!isDesktopWindow && focusTarget != nil &&
            URSClickFocusesUnframedWindow([focusTarget acceptsInputFocus], hasLevel, level)) {
            [focusTarget focus];
        }
        if (!isDesktopWindow) {
            BOOL alreadyTopmost = NO;
            xcb_window_t rootWin2 = [[[[self screens] firstObject] rootWindow] window];
            xcb_query_tree_cookie_t qtC = xcb_query_tree(connection, rootWin2);
            xcb_query_tree_reply_t *qtR = xcb_query_tree_reply(connection, qtC, NULL);
            if (qtR) {
                int n = xcb_query_tree_children_length(qtR);
                xcb_window_t *kids = xcb_query_tree_children(qtR);
                if (n > 0 && kids[n - 1] == [window window])
                    alreadyTopmost = YES;
                free(qtR);
            }
            if ([window isDocumentWindow]) {
                [window raiseAsDocument];
                [self restackDockWindowsAbove];
            }
            else if (alreadyTopmost) { [self flush]; }
            else {
                uint32_t values[] = { XCB_STACK_MODE_ABOVE };
                xcb_configure_window(connection, [window window], XCB_CONFIG_WINDOW_STACK_MODE, values);
                [self flush];
                [self restackDockWindowsAbove];
                // This is a raw xcb_configure_window, not -[XCBWindow
                // stackAbove], so it does not go through XCBFrame's
                // override that keeps palettes above their document -
                // reassert explicitly here too.
                if (![window isAbove]) {
                    uint32_t rpid = [window pid];
                    if (rpid > 0) {
                        [self reassertAboveFramesForPid:rpid];
                    }
                }
            }
            uint32_t winPid = [window pid];
            if (winPid > 0) {
                for (XCBWindow *w in [windowsMap allValues]) {
                    if ([w pid] != winPid) continue;
                    if ([w isKindOfClass:[XCBFrame class]]) continue;
                    if (![w decorated]) {
                        [w stackAbove];
                    }
                }
            }
        }
    } else {
        // Last resort: ungrab keyboard to prevent being stuck
        xcb_ungrab_keyboard(connection, XCB_CURRENT_TIME);
        [self flush];
        return;
    }

    // Only proceed with frame-specific operations if we have a valid frame
    if (!frame) {
        window = nil;
        clientWindow = nil;
        return;
    }

    titleBar = (XCBTitleBar *) [frame childWindowForKey:TitleBar];
    [titleBar setIsAbove:YES];
    [titleBar setButtonsAbove:YES];
    if (![titleBar isGSThemeActive]) {
        [titleBar drawTitleBarComponents];
        [self drawAllTitleBarsExcept:titleBar];
    }

    XCBRect frameRect = [frame windowRect];
    XCBPoint relativeOffset = XCBMakePoint(anEvent->root_x - frameRect.position.x, anEvent->root_y - frameRect.position.y);
    [frame setOffset:relativeOffset];

    if ([frame window] != anEvent->root && [[frame childWindowForKey:ClientWindow] canMove])
    {
        dragState = YES;
        self.draggedFrame = frame;

        // Keep rounded corners stable during move in non-composited mode.
        // This is a cheap one-time call per drag and repairs any stale mask state.
        [frame applyRoundedCornersShapeMask];
        
        // Cache workarea when drag starts for performance
        XCBScreen *screen = [frame onScreen];
        if (screen) {
            EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
            XCBWindow *rootWindow = [screen rootWindow];
            self.workareaValid = [ewmhService readWorkareaForRootWindow:rootWindow 
                                                                      x:&_cachedWorkareaX 
                                                                      y:&_cachedWorkareaY 
                                                                  width:&_cachedWorkareaWidth 
                                                                 height:&_cachedWorkareaHeight];
            if (!self.workareaValid) {
                // No workarea set, use full screen
                _cachedWorkareaX = 0;
                _cachedWorkareaY = 0;
                _cachedWorkareaWidth = [screen width];
                _cachedWorkareaHeight = [screen height];
                self.workareaValid = YES;
            }
            ewmhService = nil;
            rootWindow = nil;
        } else {
            self.workareaValid = NO;
        }
    }
    else
        dragState = NO;


    /*** RESIZE WINDOW BY CLICKING ON THE BORDER ***/

    if ([titleBar window] != anEvent->event && [[frame childWindowForKey:ClientWindow] canResize])
    {
        // Check if click is on any resize zone (new theme-driven zones or legacy handle)
        BOOL handledResizeZone = NO;
        xcb_window_t clickedWindow = anEvent->event;

        // Check legacy resize handle (SE corner)
        XCBWindow *resizeHandle = [frame childWindowForKey:ResizeHandle];
        if (resizeHandle && [resizeHandle window] == clickedWindow) {
            [frame setBottomBorderClicked:YES];
            [frame setRightBorderClicked:YES];
            handledResizeZone = YES;
        }

        // Check theme-driven resize zones
        // SE corner
        XCBWindow *zoneSE = [frame childWindowForKey:ResizeZoneSE];
        if (!handledResizeZone && zoneSE && [zoneSE window] == clickedWindow) {
            [frame setBottomBorderClicked:YES];
            [frame setRightBorderClicked:YES];
            handledResizeZone = YES;
        }

        // NW corner
        XCBWindow *zoneNW = [frame childWindowForKey:ResizeZoneNW];
        if (!handledResizeZone && zoneNW && [zoneNW window] == clickedWindow) {
            [frame setTopBorderClicked:YES];
            [frame setLeftBorderClicked:YES];
            handledResizeZone = YES;
        }

        // NE corner
        XCBWindow *zoneNE = [frame childWindowForKey:ResizeZoneNE];
        if (!handledResizeZone && zoneNE && [zoneNE window] == clickedWindow) {
            [frame setTopBorderClicked:YES];
            [frame setRightBorderClicked:YES];
            handledResizeZone = YES;
        }

        // SW corner
        XCBWindow *zoneSW = [frame childWindowForKey:ResizeZoneSW];
        if (!handledResizeZone && zoneSW && [zoneSW window] == clickedWindow) {
            [frame setBottomBorderClicked:YES];
            [frame setLeftBorderClicked:YES];
            handledResizeZone = YES;
        }

        // N edge
        XCBWindow *zoneN = [frame childWindowForKey:ResizeZoneN];
        if (!handledResizeZone && zoneN && [zoneN window] == clickedWindow) {
            [frame setTopBorderClicked:YES];
            handledResizeZone = YES;
        }

        // S edge
        XCBWindow *zoneS = [frame childWindowForKey:ResizeZoneS];
        if (!handledResizeZone && zoneS && [zoneS window] == clickedWindow) {
            [frame setBottomBorderClicked:YES];
            handledResizeZone = YES;
        }

        // E edge
        XCBWindow *zoneE = [frame childWindowForKey:ResizeZoneE];
        if (!handledResizeZone && zoneE && [zoneE window] == clickedWindow) {
            [frame setRightBorderClicked:YES];
            handledResizeZone = YES;
        }

        // W edge
        XCBWindow *zoneW = [frame childWindowForKey:ResizeZoneW];
        if (!handledResizeZone && zoneW && [zoneW window] == clickedWindow) {
            [frame setLeftBorderClicked:YES];
            handledResizeZone = YES;
        }

        // Grow box zone (overlays SE corner with larger size)
        XCBWindow *zoneGrowBox = [frame childWindowForKey:ResizeZoneGrowBox];
        if (!handledResizeZone && zoneGrowBox && [zoneGrowBox window] == clickedWindow) {
            [frame setBottomBorderClicked:YES];
            [frame setRightBorderClicked:YES];
            handledResizeZone = YES;
        }

        if (handledResizeZone) {
            if ([frame grabPointer]) {
                resizeState = YES;
                dragState = NO;
            }
        } else {
            // Check border clicks (fallback for clicking on frame borders directly)
            [self borderClickedForFrameWindow:frame withEvent:anEvent];
        }
    }

    frame = nil;
    window = nil;
    titleBar = nil;
    clientWindow = nil;
}

- (void)handleButtonRelease:(xcb_button_release_event_t *)anEvent
{
    XCBWindow *window = [self windowForXCBId:anEvent->event];
    XCBFrame *frame;

    if ([window isKindOfClass:[XCBFrame class]])
    {
        frame = (XCBFrame *) window;
        [frame setBottomBorderClicked:NO];
        [frame setRightBorderClicked:NO];
        [frame setLeftBorderClicked:NO];
        [frame setTopBorderClicked:NO];
        [frame showLeftPointerCursor];
        [window showLeftPointerCursor];

        if (resizeState)
        {
            [frame refreshBorder];
            [frame configureClient];
            // Re-apply rounded corner shape masks now that resize is final.
            // Doing this during the resize motion would block on xcb_get_geometry
            // on every pixel of movement, causing wild size jumps.
            [frame applyRoundedCornersShapeMask];
            [frame updateAllResizeZonePositions];
        }
    }

    /*if (resizeState && [window isKindOfClass:[XCBFrame class]])
    {
        frame = (XCBFrame*) window;
        XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];
        [frame description];
        [clientWindow description];
        [frame refreshBorder];
        [frame configureClient];

        clientWindow = nil;
    }*/

    // Execute snap if preview was shown and we're in a snap zone
    if (self.snapPreviewShown && self.pendingSnapZone != SnapZoneNone) {
        // Get the frame from the titlebar if we were dragging it
        XCBFrame *snapFrame = nil;
        if ([window isKindOfClass:[XCBTitleBar class]]) {
            snapFrame = (XCBFrame *)[window parentWindow];
        } else if ([window isKindOfClass:[XCBFrame class]]) {
            snapFrame = (XCBFrame *)window;
        }

        if (snapFrame) {
            [self executeSnapForZone:self.pendingSnapZone frame:snapFrame];
        }
    }

    // Always clean up snap state
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(showPendingSnapPreview)
                                               object:nil];
    self.draggedFrame = nil;
    [self hideSnapPreview];
    self.pendingSnapZone = SnapZoneNone;
    self.snapPreviewShown = NO;

    // Always ungrab pointer directly — the release may arrive on a different window
    // than the one that was grabbed (e.g., frame vs titlebar), so we can't rely on
    // the per-window pointerGrabbed flag.
    xcb_ungrab_pointer(connection, XCB_CURRENT_TIME);
    [self flush];
    dragState = NO;
    self.workareaValid = NO;  // Clear cached workarea
    resizeState = NO;
    window = nil;
    frame = nil;
}

- (void)handleFocusOut:(xcb_focus_out_event_t *)anEvent
{
}

- (void)handleFocusIn:(xcb_focus_in_event_t *)anEvent
{
    // Update _NET_ACTIVE_WINDOW when focus changes (e.g., from Alt-Tab)
    // Only handle focus changes that aren't from pointer grabs to avoid feedback loops
    if (anEvent->mode == XCB_NOTIFY_MODE_NORMAL || anEvent->mode == XCB_NOTIFY_MODE_WHILE_GRABBED) {
        // Clear stale expected focus (older than 100ms)
        // xcb_timestamp_t is in milliseconds from server
        if (self.expectedFocusWindow != 0 &&
            self.expectedFocusTimestamp != 0 &&
            currentTime > self.expectedFocusTimestamp &&
            (currentTime - self.expectedFocusTimestamp) > 100) {
            self.expectedFocusWindow = 0;
            self.expectedFocusTimestamp = 0;
        }

        XCBWindow *window = [self windowForXCBId:anEvent->event];
        if (window) {
            // Determine the target window for _NET_ACTIVE_WINDOW
            xcb_window_t targetWindowId = 0;
            XCBWindow *targetWindow = nil;

            // If this is a frame window, get the client window
            if ([window isKindOfClass:[XCBFrame class]]) {
                XCBFrame *frame = (XCBFrame *)window;
                XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];
                if (clientWindow) {
                    targetWindowId = [clientWindow window];
                    targetWindow = clientWindow;
                }
            }
            // If this is a titlebar or child of a frame, use the frame's client window
            else if ([window isKindOfClass:[XCBTitleBar class]] ||
                     ([window parentWindow] && [[window parentWindow] isKindOfClass:[XCBFrame class]])) {
                XCBFrame *frame = [window isKindOfClass:[XCBTitleBar class]] ?
                                (XCBFrame *)[window parentWindow] :
                                (XCBFrame *)[window parentWindow];
                if (frame) {
                    XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];
                    if (clientWindow) {
                        targetWindowId = [clientWindow window];
                        targetWindow = clientWindow;
                    }
                }
            }
            // For undecorated client windows or direct focus targets, use the window itself
            else {
                targetWindowId = [window window];
                targetWindow = window;
            }

            if (targetWindow != nil && targetWindowId != 0) {
                // Check if this FocusIn is from our own focus call
                if (targetWindowId == self.expectedFocusWindow) {
                    // Skip - this FocusIn is from our own explicit focus call
                    // The updateNetActiveWindow was already called in the focus method
                } else {
                    // External focus change - do the update
                    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
                    [ewmhService updateNetActiveWindow:targetWindow];
                    ewmhService = nil;
                }
                // Clear expected focus after processing
                self.expectedFocusWindow = 0;
                self.expectedFocusTimestamp = 0;
            }
        }
    }
}

 - (void) handlePropertyNotify:(xcb_property_notify_event_t*)anEvent
{
    [self.liveMiniatures propertyChanged:anEvent->atom ofWindow:anEvent->window];

    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:self];

    NSString *name = [atomService atomNameFromAtom:anEvent->atom];

    XCBWindow *window = [self windowForXCBId:anEvent->window];

    if (!window)
    {
        atomService = nil;
        name = nil;
        return;
    }

    if ([name isEqualToString:@"_NET_WM_BYPASS_COMPOSITOR"])
    {
        // The client may set this only after the window is mapped, so re-apply
        // the compositor's redirect state when it changes.  See
        // -updateBypassCompositorForWindow: in URSCompositingManager.
        id<URSCompositingManaging> compositor = URSCompositor();
        [compositor updateBypassCompositorForWindow:anEvent->window];
    }

    if ([name isEqualToString:@"WM_HINTS"])
    {
        [window refreshCachedWMHints];
    }

    if ([name isEqualToString:URSCropTopProperty])
    {
        [window readCropTopKeepingFrame:YES];
    }

    if ([name isEqualToString:@"_WM_SHAPE_PATH"])
    {
        XCBWindow *parent = [window parentWindow];
        if ([parent isKindOfClass:[XCBFrame class]]
            && [(XCBFrame *)parent childWindowForKey:ClientWindow] == window)
        {
            [(XCBFrame *)parent clientShapePathChanged];
            [self flush];
        }
        else if (![window decorated] && ![window isKindOfClass:[XCBFrame class]])
        {
            [self applyShapePathOfUnframedWindow:window];
            [self flush];
        }
    }

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];

    if ([name isEqualToString:[ewmhService EWMHWMWindowType]])
    {
        void *windowTypeReply = [ewmhService getProperty:[ewmhService EWMHWMWindowType]
                                            propertyType:XCB_ATOM_ATOM
                                               forWindow:window
                                                  delete:NO
                                                  length:UINT32_MAX];
        if (windowTypeReply)
        {
            xcb_atom_t *atom = (xcb_atom_t *) xcb_get_property_value(windowTypeReply);

            if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeDesktop]])
            {
                //NSLog(@"PropertyNotify: Window %u identified as desktop type - stacking below", anEvent->window);
                [window setWindowType:[ewmhService EWMHWMWindowTypeDesktop]];
                [window stackBelow];
                [window setSkipTaskBar:YES];
                [window setSkipPager:YES];
                [ewmhService updateNetWmState:window];
            }
            else if (*atom == [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeDock]])
            {
                //NSLog(@"PropertyNotify: Window %u identified as dock type - stacking above", anEvent->window);
                [window setWindowType:[ewmhService EWMHWMWindowTypeDock]];
                [window stackAbove];

                // Only skip drop shadow for the Dock panel (identified by _NET_WM_NAME "Dock"),
                // not all DOCK-type windows (some may be opaque panels that need shadows)
                {
                    xcb_atom_t utf8Atom = [atomService atomFromCachedAtomsWithKey:[ewmhService UTF8_STRING]];
                    void *nameReply = [ewmhService getProperty:[ewmhService EWMHWMName]
                                                  propertyType:utf8Atom
                                                     forWindow:window
                                                        delete:NO
                                                        length:256];
                    if (nameReply)
                    {
                        // Property values are not NUL-terminated
                        const char *name = (const char *)xcb_get_property_value(nameReply);
                        int nameLength = xcb_get_property_value_length(nameReply);
                        if (name && nameLength == 4 && memcmp(name, "Dock", 4) == 0)
                        {
                            id<URSCompositingManaging> compositor = URSCompositor();
                            if (compositor) {
                                [compositor setSkipShadowForWindow:[window window]];
                            }
                        }
                        free(nameReply);
                    }
                }
            }
            free(windowTypeReply);
        }
    }

    // Handle _NET_WORKAREA changes on root window to update cached workarea
    XCBScreen *screen = [[self screens] objectAtIndex:0];
    XCBWindow *rootWindow = [screen rootWindow];
    if ([name isEqualToString:[ewmhService EWMHWorkarea]] && anEvent->window == [rootWindow window])
    {
        //NSLog(@"PropertyNotify: _NET_WORKAREA changed on root window - updating cached workarea");
        if (screen && rootWindow) {
            self.workareaValid = [ewmhService readWorkareaForRootWindow:rootWindow 
                                                                      x:&_cachedWorkareaX 
                                                                      y:&_cachedWorkareaY 
                                                                  width:&_cachedWorkareaWidth 
                                                                 height:&_cachedWorkareaHeight];
            if (!self.workareaValid) {
                // Fallback to full screen if workarea read fails
                _cachedWorkareaX = 0;
                _cachedWorkareaY = 0;
                _cachedWorkareaWidth = [screen width];
                _cachedWorkareaHeight = [screen height];
                self.workareaValid = YES;
            }
            // A strut appeared, grew, or moved (e.g. the menu bar mapped
            // after this window did) - push anything now sitting under it
            // back into view.
            [self reclampAllFramesToWorkarea];
        }
    }

    ewmhService = nil;
    atomService = nil;
    name = nil;
    window = nil;

    return;
}

// Shows a minimized window again at its own place, with the restore
// animation out of its icon or tile, and focuses it.
- (void)restoreMinimizedFrame:(XCBFrame *)frame
                     titleBar:(XCBTitleBar *)titleBar
                       client:(XCBWindow *)clientWindow
                       window:(XCBWindow *)window
{
    if (frame != nil)
    {
        [self mapWindow:frame];
        [frame setIsMinimized:NO];
        [frame setNormalState];
    }

    if (titleBar != nil)
    {
        [self mapWindow:titleBar];
        [titleBar drawTitleBarComponents];
    }

    if (clientWindow)
    {
        [self mapWindow:clientWindow];
        [clientWindow setIsMinimized:NO];
        [clientWindow setNormalState];
    }

    XCBWindow *restoreTarget = frame ? (XCBWindow *)frame : window;
    if (restoreTarget) {
        id<URSCompositingManaging> compositor = URSCompositor();
        if (compositor && [compositor compositingActive]) {
            XCBWindow *iconWindow = clientWindow ? clientWindow : restoreTarget;
            XCBRect iconRect = XCBInvalidRect;
            [self resolveIconGeometryForWindow:iconWindow outRect:&iconRect];
            XCBRect endRect = [restoreTarget windowRect];
            [compositor animateWindowRestore:[restoreTarget window]
                                   fromRect:iconRect
                                     toRect:endRect];
        }
    }

    [frame stackAbove];
    [frame raiseResizeHandle];
    [self restackDockWindowsAbove];
    [clientWindow focus];
    [self drawAllTitleBarsExcept:titleBar];
}

- (BOOL)resolveIconGeometryForWindow:(XCBWindow *)window outRect:(XCBRect *)rectOut
{
    if (!window || !rectOut) {
        return NO;
    }

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    xcb_get_property_reply_t *reply = [ewmhService getProperty:[ewmhService EWMHWMIconGeometry]
                                                  propertyType:XCB_ATOM_CARDINAL
                                                     forWindow:window
                                                        delete:NO
                                                        length:4];
    if (reply) {
        int len = xcb_get_property_value_length(reply);
        if (len >= (int)(sizeof(uint32_t) * 4)) {
            uint32_t *values = (uint32_t *)xcb_get_property_value(reply);
            XCBPoint pos = XCBMakePoint(values[0], values[1]);
            XCBSize size = XCBMakeSize((uint16_t)values[2], (uint16_t)values[3]);
            if (size.width > 0 && size.height > 0) {
                *rectOut = XCBMakeRect(pos, size);
                free(reply);
                return YES;
            }
        }
        free(reply);
    }

    XCBScreen *screen = [window onScreen];
    if (!screen) {
        return NO;
    }

    uint16_t iconSize = 48;
    double x = ((double)[screen width] - iconSize) * 0.5;
    double y = (double)[screen height] - iconSize;
    *rectOut = XCBMakeRect(XCBMakePoint(x, y), XCBMakeSize(iconSize, iconSize));
    return NO;
}

- (void)handleClientMessage:(xcb_client_message_event_t *)anEvent
{
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:self];
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    NSString *atomMessageName = [atomService atomNameFromAtom:anEvent->type];

    // data32[0]: the PID of an application to make frontmost without a
    // window of it being focused: sent by the Dock for an application that
    // has no window, and by Workspace when its desktop is clicked.  Menu.app
    // then shows that application's menu.
    if ([atomMessageName isEqualToString:@"_ACTIVATE_APPLICATION"]) {
        if (anEvent->format == 32 && anEvent->data.data32[0] > 0)
            [ewmhService activateGershwinAppForPid:(pid_t)anEvent->data.data32[0]];
        return;
    }

    // Handle Gershwin-specific window commands
    if ([atomMessageName isEqualToString:@"_CENTER_WINDOW"]) {
        //NSLog(@"[ClientMessage] Center Window requested");
        [self centerActiveWindow];
        return;
    }
    if ([atomMessageName isEqualToString:@"_TILE_LEFT"]) {
        //NSLog(@"[ClientMessage] Tile Left requested");
        [self tileActiveWindowLeft];
        return;
    }
    if ([atomMessageName isEqualToString:@"_TILE_RIGHT"]) {
        //NSLog(@"[ClientMessage] Tile Right requested");
        [self tileActiveWindowRight];
        return;
    }
    if ([atomMessageName isEqualToString:@"_TILE_TOP_LEFT"]) {
        //NSLog(@"[ClientMessage] Tile Top Left requested");
        [self tileActiveWindowToZone:SnapZoneTopLeft];
        return;
    }
    if ([atomMessageName isEqualToString:@"_TILE_TOP_RIGHT"]) {
        //NSLog(@"[ClientMessage] Tile Top Right requested");
        [self tileActiveWindowToZone:SnapZoneTopRight];
        return;
    }
    if ([atomMessageName isEqualToString:@"_TILE_BOTTOM_LEFT"]) {
        //NSLog(@"[ClientMessage] Tile Bottom Left requested");
        [self tileActiveWindowToZone:SnapZoneBottomLeft];
        return;
    }
    if ([atomMessageName isEqualToString:@"_TILE_BOTTOM_RIGHT"]) {
        //NSLog(@"[ClientMessage] Tile Bottom Right requested");
        [self tileActiveWindowToZone:SnapZoneBottomRight];
        return;
    }
    if ([atomMessageName isEqualToString:@"_WINDOW_CLOSE_ANIMATION"]) {
        // data32: [0]=animationType, [1..4]=target x,y,w,h (X11 root coords).
        int32_t animType = (anEvent->format == 32 && anEvent->type != XCB_NONE)
                           ? (int32_t)anEvent->data.data32[0] : WindowCloseAnimationFade;
        XCBRect targetRect = XCBInvalidRect;
        if (anEvent->format == 32) {
            targetRect = XCBMakeRect(XCBMakePoint(anEvent->data.data32[1],
                                                   anEvent->data.data32[2]),
                                      XCBMakeSize(anEvent->data.data32[3],
                                                   anEvent->data.data32[4]));
        }
        [self prepareCloseAnimationForClient:anEvent->window
                               animationType:animType
                                  targetRect:targetRect];
        return;
    }

    XCBWindow *window;
    XCBTitleBar *titleBar;
    XCBFrame *frame;
    XCBWindow *clientWindow;

    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:self];
    window = [self windowForXCBId:anEvent->window];

    if (window == nil && frame == nil && titleBar == nil)
    {
        if ([ewmhService ewmhClientMessage:atomMessageName])
        {
            window = [[XCBWindow alloc] initWithXCBWindow:anEvent->window andConnection:self];
            [ewmhService handleClientMessage:atomMessageName forWindow:window data:anEvent->data];
        }

        atomService = nil;
        ewmhService = nil;
        atomMessageName = nil;
        window = nil;
        return;
    }
    else if (window)
    {
        if ([ewmhService ewmhClientMessage:atomMessageName])
        {
            [ewmhService handleClientMessage:atomMessageName forWindow:window data:anEvent->data];

            if ([[window parentWindow] isKindOfClass:[XCBFrame class]]) //TODO: debUg to see if this is still necessary!!
            {
                frame = (XCBFrame *) [window parentWindow];
                titleBar = (XCBTitleBar *) [frame childWindowForKey:TitleBar]; //TODO: Can i put all this in a single method?
                if (![titleBar isGSThemeActive]) {
                    [titleBar drawTitleBarComponents];
                    [self drawAllTitleBarsExcept:titleBar];
                }
            }
        }
    }


    if ([window isKindOfClass:[XCBFrame class]])
    {
        frame = (XCBFrame *) [self windowForXCBId:anEvent->window];
        titleBar = (XCBTitleBar *) [frame childWindowForKey:TitleBar]; //FIXME: just cast!
        clientWindow = [frame childWindowForKey:ClientWindow];
    }
    else if ([window isKindOfClass:[XCBTitleBar class]])
    {
        titleBar = (XCBTitleBar *) [self windowForXCBId:anEvent->window]; //FIXME: just cast!
        frame = (XCBFrame *) [titleBar parentWindow];
        clientWindow = [frame childWindowForKey:ClientWindow];
    }
    else if ([window isKindOfClass:[XCBWindow class]])
    {
        window = [self windowForXCBId:anEvent->window]; // FIXME: ??????

        if ([window decorated])
        {
            frame = (XCBFrame *) [window parentWindow];
            titleBar = (XCBTitleBar *) [frame childWindowForKey:TitleBar];
            clientWindow = [frame childWindowForKey:ClientWindow];
        }
    }


    // Utility panels (palettes) are never miniaturized - they carry no
    // minimize button and this is the single choke point every minimize
    // request funnels through (titlebar button, app Cmd-M, EWMH pager).
    if (anEvent->type == [atomService atomFromCachedAtomsWithKey:[icccmService WMChangeState]] &&
        anEvent->format == 32 &&
        anEvent->data.data32[0] == ICCCM_WM_STATE_ICONIC &&
        ![frame isMinimized] &&
        ![clientWindow isUtilityPanel])
    {
        //NSLog(@"[WM_CHANGE_STATE] Minimizing window %u", anEvent->window);

        XCBWindow *targetWindow = frame ? (XCBWindow *)frame : window;
        if (targetWindow) {
            id<URSCompositingManaging> compositor = URSCompositor();

            XCBWindow *iconWindow = clientWindow ? clientWindow : targetWindow;
            XCBRect iconRect = XCBInvalidRect;
            [self resolveIconGeometryForWindow:iconWindow outRect:&iconRect];
            XCBRect startRect = [targetWindow windowRect];

            if (compositor && [compositor compositingActive]) {
                [self.liveMiniatures minimizeWillStartForFrame:frame client:clientWindow];
                // Defer unmap until the compositor finishes the minimize
                // animation, so the window stays in the X server tree and
                // the compositor's stacking order cache can find it.
    void (^hideWindows)(void) = ^{
                    // A window the Dock shows live stays mapped.
                    if ([self.liveMiniatures minimizeDidEndForFrame:frame client:clientWindow]) {
                        return;
                    }
                    // Destroyed on its way to the Dock: nothing to hide.
                    if (![self stillManages:(frame != nil ? (XCBWindow *)frame : clientWindow)]) {
                        return;
                    }
                    if (frame != nil) {
                        [frame setIconicState];
                        [frame setIsMinimized:YES];
                        [self unmapWindow:frame];
                    }
                    if (titleBar != nil) {
                        [self unmapWindow:titleBar];
                    }
                    if (clientWindow) {
                        [clientWindow setIconicState];
                        [clientWindow setIsMinimized:YES];
                        [self unmapWindow:clientWindow];
                    }
                };
                [compositor animateWindowMinimize:[targetWindow window]
                                        fromRect:startRect
                                          toRect:iconRect
                                      completion:hideWindows];
            } else {
                // No compositor — hide immediately
                if (frame != nil) {
                    [frame setIconicState];
                    [frame setIsMinimized:YES];
                    [self unmapWindow:frame];
                }
                if (titleBar != nil) {
                    [self unmapWindow:titleBar];
                }
                if (clientWindow) {
                    [clientWindow setIconicState];
                    [clientWindow setIsMinimized:YES];
                    [self unmapWindow:clientWindow];
                }
            }
        }

        //NSLog(@"[WM_CHANGE_STATE] Window minimized (hidden)");
    }
    else if ([frame isMinimized] &&
             anEvent->type == [atomService atomFromCachedAtomsWithKey:[icccmService WMChangeState]] &&
             anEvent->format == 32 &&
             anEvent->data.data32[0] != ICCCM_WM_STATE_ICONIC)
    {
        //NSLog(@"[WM_CHANGE_STATE] Restoring window %u", anEvent->window);

        [self restoreMinimizedFrame:frame titleBar:titleBar client:clientWindow window:window];

        //NSLog(@"[WM_CHANGE_STATE] Window restored");
    }

    window = nil;
    titleBar = nil;
    frame = nil;
    clientWindow = nil;
    atomService = nil;
    atomMessageName = nil;
    ewmhService = nil;
    icccmService = nil;

    return;
}

- (void)handleEnterNotify:(xcb_enter_notify_event_t *)anEvent
{
    XCBWindow *window = [self windowForXCBId:anEvent->event];

    if (anEvent->event == anEvent->root)
        [[URSPointerCursor sharedPointerCursor] pointerAtRootX:anEvent->root_x y:anEvent->root_y];

    if ([window isKindOfClass:[XCBWindow class]] &&
        [[window parentWindow] isKindOfClass:[XCBFrame class]])
    {
        [window grabButton];

        // Check if this is the resize handle - change cursor to resize cursor
        XCBFrame *frameWindow = (XCBFrame *)[window parentWindow];
        // Resize is disabled while shaded, so never advertise a resize cursor.
        if (![frameWindow shaded])
        {
        XCBWindow *resizeHandle = [frameWindow childWindowForKey:ResizeHandle];
        if (resizeHandle && [resizeHandle window] == anEvent->event) {
            // Mouse entered the resize handle - show resize cursor
            [frameWindow showResizeCursorForPosition:BottomRightCorner];
        }

        // Theme-driven resize zones
        XCBWindow *zoneN = [frameWindow childWindowForKey:ResizeZoneN];
        XCBWindow *zoneS = [frameWindow childWindowForKey:ResizeZoneS];
        XCBWindow *zoneE = [frameWindow childWindowForKey:ResizeZoneE];
        XCBWindow *zoneW = [frameWindow childWindowForKey:ResizeZoneW];
        XCBWindow *zoneNE = [frameWindow childWindowForKey:ResizeZoneNE];
        XCBWindow *zoneNW = [frameWindow childWindowForKey:ResizeZoneNW];
        XCBWindow *zoneSE = [frameWindow childWindowForKey:ResizeZoneSE];
        XCBWindow *zoneSW = [frameWindow childWindowForKey:ResizeZoneSW];
        XCBWindow *zoneGrowBox = [frameWindow childWindowForKey:ResizeZoneGrowBox];

        if (zoneN && [zoneN window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:TopBorder];
        else if (zoneS && [zoneS window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:BottomBorder];
        else if (zoneE && [zoneE window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:RightBorder];
        else if (zoneW && [zoneW window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:LeftBorder];
        else if (zoneNE && [zoneNE window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:TopRightCorner];
        else if (zoneNW && [zoneNW window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:TopLeftCorner];
        else if (zoneSE && [zoneSE window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:BottomRightCorner];
        else if (zoneSW && [zoneSW window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:BottomLeftCorner];
        else if (zoneGrowBox && [zoneGrowBox window] == anEvent->event)
            [frameWindow showResizeCursorForPosition:BottomRightCorner];
        }

        // Hover-peek: rolling a shaded window down at reduced opacity while
        // the pointer rests on its titlebar (or a titlebar subwindow).
        XCBTitleBar *titlebar = (XCBTitleBar *)[frameWindow childWindowForKey:TitleBar];
        BOOL isTitlebar = titlebar &&
            (anEvent->event == [titlebar window] ||
             [[window parentWindow] isKindOfClass:[XCBTitleBar class]]);
        // Ignore moves between the titlebar and its own subwindows (buttons):
        // detail INFERIOR means the pointer went to a child, still on the
        // titlebar decoration, so the peek must not start/stop.
        if (isTitlebar && [frameWindow shaded] &&
            anEvent->detail != XCB_NOTIFY_DETAIL_INFERIOR)
            [frameWindow beginHoverPeek];

        frameWindow = nil;
    }

    if ([window isKindOfClass:[XCBFrame class]])
    {
        XCBFrame *frameWindow = (XCBFrame *) window;
        XCBWindow *clientWindow = [frameWindow childWindowForKey:ClientWindow];

        [clientWindow grabButton];
        clientWindow = nil;
        frameWindow = nil;
    }

    if ([window isKindOfClass:[XCBTitleBar class]])
    {
        XCBTitleBar *titleBar = (XCBTitleBar *) window;
        XCBFrame *frameWindow = (XCBFrame *) [titleBar parentWindow];
        XCBWindow *clientWindow = [frameWindow childWindowForKey:ClientWindow];

        [clientWindow grabButton];

        titleBar = nil;
        frameWindow = nil;
        clientWindow = nil;
    }
    
    // Handle undecorated windows (no frame parent) - these still need button grabs
    // so we can track focus changes for _NET_ACTIVE_WINDOW.
    // Skip menu-type windows: GNUstep handles its own menu mouse tracking,
    // and a synchronous button grab would freeze the pointer, preventing
    // the menu from receiving button-release events.
    if (window && [window isKindOfClass:[XCBWindow class]] && ![window decorated])
    {
        NSString *wType = [window windowType];
        EWMHService *ewmh = [EWMHService sharedInstanceWithConnection:self];
        BOOL isMenu = [wType isEqualToString:[ewmh EWMHWMWindowTypePopupMenu]] ||
                      [wType isEqualToString:[ewmh EWMHWMWindowTypeDropdownMenu]] ||
                      [wType isEqualToString:[ewmh EWMHWMWindowTypeMenu]];
        ewmh = nil;

        if (!isMenu)
        {
            XCBWindow *parent = [window parentWindow];
            if (!parent || ![parent isKindOfClass:[XCBFrame class]])
            {
                [window grabButton];
                //NSLog(@"[EnterNotify] Grabbed button on undecorated window %u", [window window]);
            }
        }
    }

    window = nil;
}

 - (void)handleLeaveNotify:(xcb_leave_notify_event_t *)anEvent
 {
     XCBWindow *window = [self windowForXCBId:anEvent->event];

     // Pointer left the whole window.  If a peek is still active (its titlebar
     // LeaveNotify can be coalesced/lost during a frantic in-out), end it here
     // so the window always rolls back up.  Otherwise re-arm hover-peek so a
     // later hover (after a peek collapsed) can fire again.
     if ([window isKindOfClass:[XCBFrame class]]) {
         XCBFrame *frameWindow = (XCBFrame *)window;
         if (frameWindow.peeking)
             [frameWindow endHoverPeek];
         else
             frameWindow.hoverPeekArmed = YES;
         window = nil;
         return;
     }

     if ([window isKindOfClass:[XCBWindow class]] &&
         [[window parentWindow] isKindOfClass:[XCBFrame class]])
     {
        // Check if this is the resize handle - change cursor back to normal pointer
        XCBFrame *frameWindow = (XCBFrame *)[window parentWindow];
        XCBWindow *resizeHandle = [frameWindow childWindowForKey:ResizeHandle];
        if (resizeHandle && [resizeHandle window] == anEvent->event) {
            // Mouse left the resize handle - show normal pointer cursor
            [frameWindow showLeftPointerCursor];
        }

        // Theme-driven resize zones - restore cursor when leaving
        XCBWindow *zoneN = [frameWindow childWindowForKey:ResizeZoneN];
        XCBWindow *zoneS = [frameWindow childWindowForKey:ResizeZoneS];
        XCBWindow *zoneE = [frameWindow childWindowForKey:ResizeZoneE];
        XCBWindow *zoneW = [frameWindow childWindowForKey:ResizeZoneW];
        XCBWindow *zoneNE = [frameWindow childWindowForKey:ResizeZoneNE];
        XCBWindow *zoneNW = [frameWindow childWindowForKey:ResizeZoneNW];
        XCBWindow *zoneSE = [frameWindow childWindowForKey:ResizeZoneSE];
        XCBWindow *zoneSW = [frameWindow childWindowForKey:ResizeZoneSW];
        XCBWindow *zoneGrowBox = [frameWindow childWindowForKey:ResizeZoneGrowBox];

        if ((zoneN && [zoneN window] == anEvent->event) ||
            (zoneS && [zoneS window] == anEvent->event) ||
            (zoneE && [zoneE window] == anEvent->event) ||
            (zoneW && [zoneW window] == anEvent->event) ||
            (zoneNE && [zoneNE window] == anEvent->event) ||
            (zoneNW && [zoneNW window] == anEvent->event) ||
            (zoneSE && [zoneSE window] == anEvent->event) ||
            (zoneSW && [zoneSW window] == anEvent->event) ||
            (zoneGrowBox && [zoneGrowBox window] == anEvent->event))
        {
            [frameWindow showLeftPointerCursor];
        }

        // Hover-peek ends when the pointer leaves the titlebar decoration.
        XCBTitleBar *titlebar = (XCBTitleBar *)[frameWindow childWindowForKey:TitleBar];
        BOOL isTitlebar = titlebar &&
            (anEvent->event == [titlebar window] ||
             [[window parentWindow] isKindOfClass:[XCBTitleBar class]]);
        // Only roll up when the pointer truly leaves the titlebar decoration
        // (to the window body or off-window), not when it moves onto a
        // titlebar button (detail INFERIOR = went to a child subwindow).
        if (isTitlebar && frameWindow.peeking &&
            anEvent->detail != XCB_NOTIFY_DETAIL_INFERIOR)
            [frameWindow endHoverPeek];

        frameWindow = nil;
        resizeHandle = nil;
    }

    window = nil;
}

- (void)handleVisibilityEvent:(xcb_visibility_notify_event_t *)anEvent
{
    /*XCBWindow *window = [self windowForXCBId:anEvent->window];
    XCBFrame *frame;
    XCBWindow *clientWindow;
    XCBTitleBar* titleBar;*/

    /*if ([window isKindOfClass:[XCBFrame class]])
    {
        frame = (XCBFrame *) window;
        clientWindow = [frame childWindowForKey:ClientWindow];
    }*/

    /*if (anEvent->state == XCB_VISIBILITY_UNOBSCURED &&
        anEvent->window == [frame window] &&
        [frame isAbove])
    {
        if ([clientWindow pixmap] == 0)
            [clientWindow createPixmap];
    }*/

    /*window = nil;
    clientWindow = nil;
    titleBar = nil;*/
}

- (void)handleExpose:(xcb_expose_event_t *)anEvent
{
    XCBWindow *window = [self windowForXCBId:anEvent->window];
    [window onScreen];
    XCBTitleBar *titleBar;
    XCBRect area;
    XCBPoint position;
    XCBSize size;

    //NSLog(@"EXPOSE EVENT FOR WINDOW: %u of kind: %@", [window window], NSStringFromClass([window class]));

    /*if ([window isKindOfClass:[XCBWindow class]] && [[window parentWindow] isKindOfClass:[XCBFrame class]])
    {
        //TODO: frame needs a pixmap too.
        //NSLog(@"EXPOSE EVENT FOR WINDOW: %u of kind: %@", [window window], NSStringFromClass([window class]));
        XCBFrame *frame = (XCBFrame*)window;
        position = XCBMakePoint(anEvent->x, anEvent->y);
        size = XCBMakeSize(anEvent->width, anEvent->height);
        area = XCBMakeRect(position, size);
        [window drawArea:area];
    }*/

    if ([window isKindOfClass:[XCBFrame class]])
    {
        // The window border belongs to the frame; X just cleared it.
        [URSThemeIntegration repaintFrameBorder:(XCBFrame *)window];
    }

    if ([window isMaximizeButton])
    {
        titleBar = (XCBTitleBar*) [window parentWindow];
        position = XCBMakePoint(anEvent->x, anEvent->y);
        size = XCBMakeSize(anEvent->width, anEvent->height);
        area = XCBMakeRect(position, size);
        [[titleBar maximizeWindowButton] drawArea:area];
    }

    if ([window isCloseButton])
    {
        titleBar = (XCBTitleBar*) [window parentWindow];
        position = XCBMakePoint(anEvent->x, anEvent->y);
        size = XCBMakeSize(anEvent->width, anEvent->height);
        area = XCBMakeRect(position, size);
        [[titleBar hideWindowButton] drawArea:area];
    }

    if ([window isMinimizeButton])
    {
        titleBar = (XCBTitleBar*) [window parentWindow];
        position = XCBMakePoint(anEvent->x, anEvent->y);
        size = XCBMakeSize(anEvent->width, anEvent->height);
        area = XCBMakeRect(position, size);
        [[titleBar minimizeWindowButton] drawArea:area];
    }

    if ([window isKindOfClass:[XCBTitleBar class]])
    {
        //NSLog(@"EXPOSE EVENT FOR WINDOW: %u of kind: %@", [window window], NSStringFromClass([window class]));
        titleBar = (XCBTitleBar *) window;

        if (!resizeState)
        {
            /*[titleBar drawTitleBarComponents[[titleBar parentWindow] isAbove] ? TitleBarUpColor
                                                                                       : TitleBarDownColor];*/
            position = XCBMakePoint(anEvent->x, anEvent->y);
            size = XCBMakeSize(anEvent->width, anEvent->height);
            area = XCBMakeRect(position, size);
            [titleBar drawArea:area];
        }
        else if (resizeState && anEvent->count == 0)
        {
            /*xcb_copy_area(connection,
                          [titleBar pixmap],
                          [titleBar window],
                          [titleBar graphicContextId],
                          0,
                          0,
                          anEvent->x,
                          anEvent->y,
                          anEvent->width,
                          anEvent->height);*/
            //[titleBar setTitleIsSet:NO];
            //[titleBar setWindowTitle:[titleBar windowTitle]];
            /* [titleBar drawArcsForColor:[[titleBar parentWindow] isAbove] ? TitleBarUpColor
                                                                         : TitleBarDownColor];*/
            position = XCBMakePoint(anEvent->x, anEvent->y);
            size = XCBMakeSize(anEvent->width, anEvent->height);
            area = XCBMakeRect(position, size);
            [titleBar drawArea:area];
        }

    }

    window = nil;
    titleBar = nil;
}

- (void)handleReparentNotify:(xcb_reparent_notify_event_t *)anEvent
{
    XCBWindow *window = [self windowForXCBId:anEvent->window];
    XCBWindow *parent = [self windowForXCBId:anEvent->parent];

    if (parent == nil)
        parent = [[XCBWindow alloc] initWithXCBWindow:anEvent->parent andConnection:self];

    [window setParentWindow:parent];

    window = nil;
    parent = nil;
}

// The outline a window asked for with _WM_SHAPE_PATH, nil when it has none
- (URSShapePath *)shapePathOfWindow:(XCBWindow *)window
{
    xcb_atom_t atom = [[XCBAtomService sharedInstanceWithConnection:self]
                          cacheAtom:@"_WM_SHAPE_PATH"];
    xcb_get_property_reply_t *reply =
        xcb_get_property_reply(connection,
            xcb_get_property(connection, 0, [window window], atom, XCB_ATOM_INTEGER, 0, 65536),
            NULL);
    URSShapePath *path = nil;
    if (reply && reply->type == XCB_ATOM_INTEGER && reply->format == 32) {
        path = [URSShapePath shapePathWithValues:(const int32_t *)xcb_get_property_value(reply)
                                           count:(NSUInteger)xcb_get_property_value_length(reply) / 4];
    }
    free(reply);
    return path;
}

- (id<URSShapePathCompositing>)shapePathCompositor
{
    return URSActiveCompositor();
}

// A window that has no frame (a notification, a popup) gets no outline from
// a frame, so the compositor is given its outline directly: it then cuts the
// window's corners with an antialiased edge and casts a shadow along them,
// instead of painting and shadowing the whole rectangle.
- (void)applyShapePathOfUnframedWindow:(XCBWindow *)window
{
    [[self shapePathCompositor] setShapePath:[self shapePathOfWindow:window]
                               clientOriginX:0
                                           y:0
                                   forWindow:[window window]];
}

- (void)handleDestroyNotify:(xcb_destroy_notify_event_t *)anEvent
{
    /* case to handle:
     * the window is a client window: get the frame
     * the window is a title bar child button window: get the frame from the title bar
     * after getting the frame:
     * unregister title bar, title bar children and client window.
     */

    XCBWindow *window = [self windowForXCBId:anEvent->window];
    XCBFrame *frameWindow = nil;
    XCBTitleBar *titleBarWindow = nil;
    XCBWindow *clientWindow = nil;

    /* The compositor keys outlines by window id, and X reuses ids. */
    [[self shapePathCompositor] setShapePath:nil clientOriginX:0 y:0 forWindow:anEvent->window];

    /* An unmapped window was cleared from _NET_ACTIVE_WINDOW already; one
       destroyed without being unmapped by us (its client was killed while
       we were not watching it unmap) is cleared here, or the property would
       name a window that no longer exists. */
    [[EWMHService sharedInstanceWithConnection:self] clearNetActiveWindowIfItIs:anEvent->window];

    if ([window isKindOfClass:[XCBFrame class]])
    {
        frameWindow = (XCBFrame *) window;
        titleBarWindow = (XCBTitleBar *) [frameWindow childWindowForKey:TitleBar];
        clientWindow = [frameWindow childWindowForKey:ClientWindow];
    }

    if ([window isKindOfClass:[XCBWindow class]])
    {
        if ([[window parentWindow] isKindOfClass:[XCBFrame class]]) /* then is the client window */
        {
            frameWindow = (XCBFrame *) [window parentWindow];
            clientWindow = window;
            titleBarWindow = (XCBTitleBar *) [frameWindow childWindowForKey:TitleBar];
            [frameWindow setNeedDestroy:YES]; /* at this point maybe i can avoid to force this to YES */
        }

        if ([[window parentWindow] isKindOfClass:[XCBTitleBar class]]) /* then is the client window */
        {
            frameWindow = (XCBFrame *) [[window parentWindow] parentWindow];
            [frameWindow setNeedDestroy:YES]; /* at this point maybe i can avoid to force this to YES */
            titleBarWindow = (XCBTitleBar *) [frameWindow childWindowForKey:TitleBar];
            clientWindow = [frameWindow childWindowForKey:ClientWindow];
        }

    }

    if ([window isKindOfClass:[XCBTitleBar class]])
    {
        titleBarWindow = (XCBTitleBar *) window;
        frameWindow = (XCBFrame *) [titleBarWindow parentWindow];
        clientWindow = [frameWindow childWindowForKey:ClientWindow];
    }

    // Cancel any pending force-quit timer on the client window
    [clientWindow cancelCloseTimer];

    if (frameWindow != nil &&
        [frameWindow needDestroy]) /*evaluete if the check on destroy window is necessary or not */
    {
        titleBarWindow = (XCBTitleBar *) [frameWindow childWindowForKey:TitleBar];
        [self unregisterWindow:[titleBarWindow hideWindowButton]];
        [self unregisterWindow:[titleBarWindow minimizeWindowButton]];
        [self unregisterWindow:[titleBarWindow maximizeWindowButton]];
        [self unregisterWindow:titleBarWindow];
        // Each button's -parentWindow strongly points back at titleBarWindow,
        // so unregistering them above (which only drops windowsMap's own
        // reference) does not free titleBarWindow or the frame it in turn
        // points back at: -releaseButtons breaks that cycle explicitly.
        [titleBarWindow releaseButtons];
        // Client is going away for good: remove it from the save-set so the
        // X server no longer reparents it if this WM later dies.
        if (clientWindow != nil) {
            xcb_change_save_set([self connection], XCB_SET_MODE_DELETE, [clientWindow window]);
        }
        [self unregisterWindow:clientWindow];
        [[frameWindow getChildren] removeAllObjects];
        [frameWindow destroy];
    }

    [self unregisterWindow:window];


    frameWindow = nil;
    titleBarWindow = nil;
    window = nil;
    clientWindow = nil;

    return;
}

- (void)borderClickedForFrameWindow:(XCBFrame *)aFrame withEvent:(xcb_button_press_event_t *)anEvent
{
    int rightBorder = [aFrame windowRect].size.width;
    int bottomBorder = [aFrame windowRect].size.height;
    int leftBorder = [aFrame windowRect].position.x;
    int topBorder = [aFrame windowRect].position.y;

    if (rightBorder == anEvent->event_x || (rightBorder - 1) < anEvent->event_x)
    {
        if (![aFrame grabPointer])
        {
            NSLog(@"Unable to grab the pointer");
            return;
        }

        resizeState = YES;
        dragState = NO;
        [aFrame setRightBorderClicked:YES];
    }

    if (bottomBorder == anEvent->event_y || (bottomBorder - 1) < anEvent->event_y)
    {
        if (![aFrame grabPointer])
        {
            NSLog(@"Unable to grab the pointer");
            return;
        }

        resizeState = YES;
        dragState = NO;
        [aFrame setBottomBorderClicked:YES];

    }

    if ((bottomBorder == anEvent->event_y || (bottomBorder - 1) < anEvent->event_y) &&
        (rightBorder == anEvent->event_x || (rightBorder - 1) < anEvent->event_x))
    {
        if (![aFrame grabPointer])
        {
            NSLog(@"Unable to grab the pointer");
            return;
        }

        resizeState = YES;
        dragState = NO;
        [aFrame setBottomBorderClicked:YES];
        [aFrame setRightBorderClicked:YES];
    }

    if (leftBorder == anEvent->root_x || (leftBorder + 3) > anEvent->root_x)
    {
        if (![aFrame grabPointer])
        {
            NSLog(@"Unable to grab the pointer");
            return;
        }

        resizeState = YES;
        dragState = NO;

        [aFrame setLeftBorderClicked:YES];
    }

    if (topBorder == anEvent->root_y)
    {
        if (![aFrame grabPointer])
        {
            NSLog(@"Unable to grab the pointer");
            return;
        }

        resizeState = YES;
        dragState = NO;

        [aFrame setTopBorderClicked:YES];
    }

}

- (void)drawAllTitleBarsExcept:(XCBTitleBar *)aTitileBar
{
    // When GSTheme is active, titlebars are rendered exclusively through
    // focus events (handleFocusChange:), so stacking order must NOT repaint
    // them here.  We still must reset isAbove on every other titlebar so the
    // active-decoration and spinner state stays consistent with focus, but we
    // skip drawTitleBarComponents: that would overwrite the GSTheme pixmaps
    // with the non-GSTheme look.
    BOOL gsTheme = [aTitileBar isGSThemeActive];

    NSArray *windows = [windowsMap allValues];
    NSUInteger size = [windows count];

    for (int i = 0; i < size; i++)
    {
        XCBWindow *tmp = [windows objectAtIndex:i];

        if ([tmp isKindOfClass:[XCBTitleBar class]])
        {
            XCBTitleBar *titleBar = (XCBTitleBar *) tmp;

            if (titleBar != aTitileBar)
            {
                XCBFrame *frame = (XCBFrame *) [titleBar parentWindow];
                XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];

                if ([clientWindow alwaysOnTop])
                {
                    //NSLog(@"Always on top");
                    windows = nil;
                    tmp = nil;
                    frame = nil;
                    clientWindow = nil;
                    titleBar = nil;
                    continue;
                }

                [titleBar setIsAbove:NO];
                [titleBar setButtonsAbove:NO];
                if (!gsTheme) {
                    [titleBar drawTitleBarComponents];
                }
                [frame setIsAbove:NO];
                frame = nil;
            }

            titleBar = nil;
        }

        tmp = nil;
    }

    windows = nil;
}

- (void) sendEvent:(const char *)anEvent toClient:(XCBWindow*)aWindow propagate:(BOOL)propagating
{
    xcb_send_event(connection, propagating, [aWindow window], XCB_EVENT_MASK_STRUCTURE_NOTIFY, anEvent);
}

//TODO: tenere traccia del tempo per ogni evento.

- (xcb_timestamp_t)currentTime
{
    return currentTime;
}

- (void)setCurrentTime:(xcb_timestamp_t)time
{
    currentTime = time;
}

/* Takes the screen over as ICCCM 2.8 asks of a manager selection, which is
 * how one window manager hands over to the next:
 *
 *   1. The selection is taken with a real server timestamp, never
 *      CurrentTime, so that of two managers starting at once the later
 *      request wins and both agree which one that is.
 *   2. The previous owner's window is watched before the selection is
 *      taken.  The previous owner gets SelectionClear, puts its windows back
 *      on the root and destroys that window last, so its DestroyNotify says
 *      the screen is free.  Taking SubstructureRedirect before then would
 *      race its clean-up.
 *   3. The new owner announces itself with a MANAGER message to the root.
 *
 * A previous WindowManager of our own user that does not hand over in time
 * is hung, and is terminated; any other window manager is waited for only. */
- (BOOL)becomeWindowManagerOfScreen:(uint32_t)screenId selectionWindow:(XCBWindow *)selectionWindow
{
    xcb_window_t ownWindow = [selectionWindow window];
    xcb_window_t root = [[[screens objectAtIndex:screenId] rootWindow] window];
    xcb_atom_t selection = [self windowManagerSelectionOfScreen:screenId];

    xcb_timestamp_t timestamp = [self serverTimeFromWindow:ownWindow];
    if (timestamp == XCB_CURRENT_TIME) {
        NSLog(@"[WindowManager] The X server sent no timestamp; cannot take the screen");
        return NO;
    }

    // Read before taking the selection: afterwards we are the owner.
    xcb_window_t previousOwner = [self ownerOfSelection:selection];
    pid_t previousPID = [self windowManagerPIDOwningSelectionOfScreen:screenId];
    if (previousOwner != XCB_NONE) {
        uint32_t mask = XCB_EVENT_MASK_STRUCTURE_NOTIFY;
        xcb_generic_error_t *error =
            xcb_request_check(connection, xcb_change_window_attributes_checked(connection, previousOwner,
                                                                               XCB_CW_EVENT_MASK, &mask));
        if (error != NULL) {
            // Already destroyed: the previous owner is gone.
            free(error);
            previousOwner = XCB_NONE;
        }
    }

    xcb_set_selection_owner(connection, ownWindow, selection, timestamp);
    if ([self ownerOfSelection:selection] != ownWindow) {
        NSLog(@"[WindowManager] Another window manager took the screen at the same time");
        return NO;
    }

    if (previousOwner != XCB_NONE &&
        ![self waitForDestructionOfWindow:previousOwner timeout:URSHandoverTimeout]) {
        NSString *ownExecutable = URSExecutablePathForProcess(getpid());
        BOOL ours = URSIsOwnWindowManagerInstance(previousPID, getpid(), getuid(), ownExecutable,
                                                  ^NSString *(pid_t pid) { return URSExecutablePathForProcess(pid); },
                                                  ^uid_t(pid_t pid) { return URSUserOfProcess(pid); });
        if (!ours) {
            NSLog(@"[WindowManager] The previous window manager did not hand over the screen");
            return NO;
        }
        URSTerminateProcess(previousPID);
        if (![self waitForDestructionOfWindow:previousOwner timeout:URSTerminatedOwnerTimeout]) {
            NSLog(@"[WindowManager] The previous WindowManager kept the screen after it was terminated");
            return NO;
        }
    }

    // Only one client may redirect the root's children; a manager that does
    // not take part in the selection protocol still holds it here.
    uint32_t rootMask = XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY;
    xcb_generic_error_t *redirectError =
        xcb_request_check(connection, xcb_change_window_attributes_checked(connection, root,
                                                                           XCB_CW_EVENT_MASK, &rootMask));
    if (redirectError != NULL) {
        free(redirectError);
        NSLog(@"[WindowManager] A window manager that does not hand over holds the screen");
        return NO;
    }

    xcb_client_message_event_t manager;
    memset(&manager, 0, sizeof(manager));
    manager.response_type = XCB_CLIENT_MESSAGE;
    manager.window = root;
    manager.format = 32;
    manager.type = [[[EWMHService sharedInstanceWithConnection:self] atomService] cacheAtom:@"MANAGER"];
    manager.data.data32[0] = timestamp;
    manager.data.data32[1] = selection;
    manager.data.data32[2] = ownWindow;
    xcb_send_event(connection, 0, root, XCB_EVENT_MASK_STRUCTURE_NOTIFY, (const char *)&manager);
    xcb_flush(connection);
    return YES;
}

- (xcb_atom_t)windowManagerSelectionOfScreen:(uint32_t)screenId
{
    NSString *name = [NSString stringWithFormat:@"WM_S%u", screenId];
    return [[[EWMHService sharedInstanceWithConnection:self] atomService] cacheAtom:name];
}

- (xcb_window_t)ownerOfSelection:(xcb_atom_t)selection
{
    xcb_get_selection_owner_reply_t *reply =
        xcb_get_selection_owner_reply(connection, xcb_get_selection_owner(connection, selection), NULL);
    if (reply == NULL) {
        return XCB_NONE;
    }
    xcb_window_t owner = reply->owner;
    free(reply);
    return owner;
}

/* The server's time now, as ICCCM 2.1 tells clients to get it: a property
 * append of no data changes nothing, but the server stamps the
 * PropertyNotify it sends for it.  XCB_CURRENT_TIME when none came. */
- (xcb_timestamp_t)serverTimeFromWindow:(xcb_window_t)window
{
    uint32_t mask = XCB_EVENT_MASK_PROPERTY_CHANGE;
    xcb_change_window_attributes(connection, window, XCB_CW_EVENT_MASK, &mask);
    xcb_change_property(connection, XCB_PROP_MODE_APPEND, window, XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 8, 0, NULL);
    xcb_flush(connection);

    xcb_generic_event_t *event =
        [self waitForEventMatching:^BOOL(xcb_generic_event_t *candidate) {
            return (candidate->response_type & ~0x80) == XCB_PROPERTY_NOTIFY &&
                   ((xcb_property_notify_event_t *)candidate)->window == window;
        } timeout:URSHandoverTimeout];
    xcb_timestamp_t time = XCB_CURRENT_TIME;
    if (event != NULL) {
        time = ((xcb_property_notify_event_t *)event)->time;
        free(event);
    }

    mask = XCB_EVENT_MASK_NO_EVENT;
    xcb_change_window_attributes(connection, window, XCB_CW_EVENT_MASK, &mask);
    return time;
}

- (BOOL)waitForDestructionOfWindow:(xcb_window_t)window timeout:(NSTimeInterval)timeout
{
    xcb_generic_event_t *event =
        [self waitForEventMatching:^BOOL(xcb_generic_event_t *candidate) {
            return (candidate->response_type & ~0x80) == XCB_DESTROY_NOTIFY &&
                   ((xcb_destroy_notify_event_t *)candidate)->window == window;
        } timeout:timeout];
    free(event);
    return event != NULL;
}

/* Reads events until one matches or the time is up.  The event loop is not
 * running yet, so the others are kept for it rather than dropped: a map
 * request lost here would leave its window unmapped for good. */
- (xcb_generic_event_t *)waitForEventMatching:(BOOL (^)(xcb_generic_event_t *event))matches
                                      timeout:(NSTimeInterval)timeout
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    xcb_flush(connection);
    while (xcb_connection_has_error(connection) == 0) {
        xcb_generic_event_t *event;
        while ((event = xcb_poll_for_event(connection)) != NULL) {
            if (matches(event)) {
                return event;
            }
            if (_deferredEvents == nil) {
                _deferredEvents = [NSMutableArray array];
            }
            [_deferredEvents addObject:[NSValue valueWithPointer:event]];
        }
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0) {
            break;
        }
        struct pollfd readable = { .fd = xcb_get_file_descriptor(connection), .events = POLLIN };
        poll(&readable, 1, (int)ceil(remaining * 1000));
    }
    return NULL;
}

- (xcb_generic_event_t *)nextDeferredEvent
{
    if ([_deferredEvents count] == 0) {
        return NULL;
    }
    xcb_generic_event_t *event = [[_deferredEvents objectAtIndex:0] pointerValue];
    [_deferredEvents removeObjectAtIndex:0];
    return event;
}

// The pid our own and other EWMH window managers put on the window that owns
// WM_Sn; X scopes the selection to this display and screen.  0 when unowned
// or the owner does not say.
- (pid_t)windowManagerPIDOwningSelectionOfScreen:(uint32_t)screenId
{
    xcb_window_t owner = [self ownerOfSelection:[self windowManagerSelectionOfScreen:screenId]];
    if (owner == XCB_NONE) {
        return 0;
    }
    XCBWindow *ownerWindow = [[XCBWindow alloc] initWithXCBWindow:owner andConnection:self];
    uint32_t pid = [[EWMHService sharedInstanceWithConnection:self] netWMPidForWindow:ownerWindow];
    if (pid == (uint32_t)-1 || pid > INT_MAX) {
        return 0;
    }
    return (pid_t)pid;
}

- (XCBWindow *)rootWindowForScreenNumber:(int)number
{
    return [[screens objectAtIndex:number] rootWindow];
}

- (void)addDamagedRegion:(XCBRegion *)damagedRegion
{
    if (damagedRegions == nil)
        damagedRegions = [[XCBRegion alloc] initWithConnection:self rectagles:0 count:0];

    [damagedRegions unionWithRegion:damagedRegion destination:damagedRegions];
    [self setNeedFlush:YES];
}

- (xcb_window_t*)clientList
{
    return clientList;
}

- (void) grabServer
{
    xcb_grab_server(connection);
}

- (void) ungrabServer
{
    xcb_ungrab_server(connection);
}

- (void)dealloc
{
    [screens removeAllObjects];
    screens = nil;
    [windowsMap removeAllObjects];
    windowsMap = nil;
    displayName = nil;
    damagedRegions = nil;

    xcb_disconnect(connection);
    icccmService = nil;
}

- (void) handleCreateNotify: (xcb_create_notify_event_t*)anEvent
{
    // Create notify is sent when a window is created.
    // We typically don't need to take action here as we handle windows on MapRequest.
    // This method is kept for future tracking/debugging, but by default it stays silent.

    XCBWindow *parentWindow = [self windowForXCBId:anEvent->parent];
    if (parentWindow) {
        // New child window under a tracked parent - compositor will pick it up on MapNotify
    }
}

- (void) handleKeyPress: (xcb_key_press_event_t*)anEvent
{
    // Handle keyboard input events
    // For now, we'll implement basic key handling for window manager shortcuts

    // Update current time for this event
    [self setCurrentTime:anEvent->time];

    // Get the focused window
    XCBWindow *focusedWindow = [self windowForXCBId:anEvent->event];

    // Basic Alt+Tab window switching could be implemented here
    // For now, just forward the key event to the focused window
    if (focusedWindow) {
        // The key event is automatically delivered to the focused window by X11
        // Additional window manager key bindings can be implemented here
    }
}

- (void) handleKeyRelease: (xcb_key_release_event_t*)anEvent
{
    // Handle keyboard release events
    // Typically used to complete key combinations like Alt+Tab

    // Update current time for this event
    [self setCurrentTime:anEvent->time];

    // End of key combination sequences can be handled here
    // For example, completing Alt+Tab window switching
}

- (void) handleCirculateRequest: (xcb_circulate_request_event_t*)anEvent
{
    // Handle window circulation requests (bring to front/send to back)
    //NSLog(@"[%@] Circulate request for window %u, place: %s",
    //      NSStringFromClass([self class]),
    //      anEvent->window,
    //      anEvent->place == XCB_CIRCULATE_RAISE_LOWEST ? "raise" : "lower");

    XCBWindow *window = [self windowForXCBId:anEvent->window];
    if (!window) {
        //NSLog(@"Window %u not found for circulate request", anEvent->window);
        return;
    }

    // Handle the circulation request
    if (anEvent->place == XCB_CIRCULATE_RAISE_LOWEST) {
        // Raise the lowest window to the top
        [window stackAbove];
        [self restackDockWindowsAbove];
        //NSLog(@"Raised window %u to top", anEvent->window);
    } else if (anEvent->place == XCB_CIRCULATE_LOWER_HIGHEST) {
        // Lower the highest window to the bottom
        [window stackBelow];
        //NSLog(@"Lowered window %u to bottom", anEvent->window);
    }

    // If this is a frame window, also handle its children
    if ([window isKindOfClass:[XCBFrame class]]) {
        XCBFrame *frame = (XCBFrame *)window;
        XCBTitleBar *titleBar = (XCBTitleBar *)[frame childWindowForKey:TitleBar];
        if (titleBar) {
            [titleBar setIsAbove:(anEvent->place == XCB_CIRCULATE_RAISE_LOWEST)];
            if (![titleBar isGSThemeActive]) {
                [titleBar drawTitleBarComponents];
            }
        }
    }

    [self setNeedFlush:YES];
}

#pragma mark - Directional Maximize

- (void)ensureWorkareaCache:(XCBFrame*)frame {
    // Ensure workarea is cached if not already valid
    if (!self.workareaValid) {
        XCBScreen *screen = [frame screen];
        if (!screen) {
            // Fallback: use first screen if frame doesn't have one
            screen = [screens firstObject];
            //NSLog(@"[Snap] ensureWorkareaCache: frame has no screen, using first screen");
        }
        if (screen) {
            XCBWindow *rootWindow = [screen rootWindow];
            EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
            self.workareaValid = [ewmhService readWorkareaForRootWindow:rootWindow
                                                                      x:&_cachedWorkareaX
                                                                      y:&_cachedWorkareaY
                                                                  width:&_cachedWorkareaWidth
                                                                 height:&_cachedWorkareaHeight];
            if (!self.workareaValid) {
                // Fallback to screen dimensions
                _cachedWorkareaX = 0;
                _cachedWorkareaY = 0;
                _cachedWorkareaWidth = [screen width];
                _cachedWorkareaHeight = [screen height];
                self.workareaValid = YES;
            }
        }
    }
}

- (void)maximizeFrameVertically:(XCBFrame*)frame {
    // Utility panels (palettes) are never maximized - matches the missing
    // titlebar zoom button.
    if ([[frame childWindowForKey:ClientWindow] isUtilityPanel])
        return;

    // Keep current X and width, expand Y and height to the monitor's area
    XCBRect current = [frame windowRect];
    XCBRect area = [self maximizedAreaForRect:current];

    // Save pre-maximize rect for restore
    [frame setOldRect:current];

    XCBRect target = XCBMakeRect(
        XCBMakePoint(current.position.x, area.position.y),
        XCBMakeSize(current.size.width, area.size.height));

    [frame programmaticResizeToRect:target];
    [frame setMaximizedVertically:YES];
    [frame updateAllResizeZonePositions];
    [frame applyRoundedCornersShapeMask];

    [self flush];
}

- (void)maximizeFrameHorizontally:(XCBFrame*)frame {
    // Utility panels (palettes) are never maximized - matches the missing
    // titlebar zoom button.
    if ([[frame childWindowForKey:ClientWindow] isUtilityPanel])
        return;

    // Keep current Y and height, expand X and width to the monitor's area
    XCBRect current = [frame windowRect];
    XCBRect area = [self maximizedAreaForRect:current];

    // Save pre-maximize rect for restore
    [frame setOldRect:current];

    XCBRect target = XCBMakeRect(
        XCBMakePoint(area.position.x, current.position.y),
        XCBMakeSize(area.size.width, current.size.height));

    [frame programmaticResizeToRect:target];
    [frame setMaximizedHorizontally:YES];
    [frame updateAllResizeZonePositions];
    [frame applyRoundedCornersShapeMask];

    [self flush];
}

#pragma mark - Struts / Workarea

static NSRect nsRectFromXCB(XCBRect r)
{
    return NSMakeRect(r.position.x, r.position.y, r.size.width, r.size.height);
}

static XCBRect xcbRectFromNS(NSRect r)
{
    return XCBMakeRect(XCBMakePoint((int32_t)NSMinX(r), (int32_t)NSMinY(r)),
                       XCBMakeSize((uint32_t)NSWidth(r), (uint32_t)NSHeight(r)));
}

- (XCBRect)maximizedAreaForRect:(XCBRect)rect
{
    if (self.monitorAreas) {
        return xcbRectFromNS([self.monitorAreas usableRectForRect:nsRectFromXCB(rect)]);
    }
    XCBScreen *screen = [screens firstObject];
    int32_t x = 0, y = 0;
    uint32_t w = [screen width], h = [screen height];
    [[EWMHService sharedInstanceWithConnection:self]
        readWorkareaForRootWindow:[screen rootWindow] x:&x y:&y width:&w height:&h];
    return XCBMakeRect(XCBMakePoint(x, y), XCBMakeSize(w, h));
}

- (XCBRect)fullscreenAreaForRect:(XCBRect)rect
{
    if (self.monitorAreas) {
        return xcbRectFromNS([self.monitorAreas monitorRectForRect:nsRectFromXCB(rect)]);
    }
    XCBScreen *screen = [screens firstObject];
    return XCBMakeRect(XCBMakePoint(0, 0), XCBMakeSize([screen width], [screen height]));
}

- (XCBPoint)clampFramePosition:(XCBPoint)pos size:(XCBSize)size
{
    int32_t waX = _cachedWorkareaX;
    int32_t waY = _cachedWorkareaY;
    uint32_t waW = _cachedWorkareaWidth;
    uint32_t waH = _cachedWorkareaHeight;

    if (!self.workareaValid) {
        // The cache is only ever populated reactively (WM startup adoption
        // writing _NET_WORKAREA for the first time, or a later
        // PropertyNotify) - a client whose first window maps in the brief
        // window before that first write (e.g. an app launched right after
        // a WM restart, while Menu - already running from before - never
        // changes the property again) would otherwise never get clamped
        // at all.  Fall back to a live, synchronous read: cheap (one
        // round trip, only on the miss) and removes the race entirely
        // instead of silently skipping the clamp.
        EWMHService *ewmhServiceForClamp = [EWMHService sharedInstanceWithConnection:self];
        XCBScreen *screenForClamp = [[self screens] count] > 0 ? [[self screens] objectAtIndex:0] : nil;
        XCBWindow *rootForClamp = [screenForClamp rootWindow];
        if (!rootForClamp ||
            ![ewmhServiceForClamp readWorkareaForRootWindow:rootForClamp
                                                            x:&waX y:&waY width:&waW height:&waH]) {
            return pos;
        }
    }

    // Minimum pixels of window that must remain visible/reachable on each
    // edge - same margin the interactive-move clamp already uses, so a
    // window dragged, mapped or re-clamped after a strut change ends up
    // constrained the same way either way.
    const int32_t MIN_VISIBLE_PIXELS = 16;

    int32_t frameX = pos.x;
    int32_t frameY = pos.y;
    int32_t frameWidth = (int32_t)size.width;

    // Never let the titlebar sit inside a top strut (menu bar) - push the
    // whole frame down to the workarea top, keeping x untouched.
    if (frameY < waY) {
        frameY = waY;
    }

    int32_t minFrameX = waX + MIN_VISIBLE_PIXELS - frameWidth;
    if (frameX < minFrameX) {
        frameX = minFrameX;
    }

    int32_t maxFrameX = waX + (int32_t)waW - MIN_VISIBLE_PIXELS;
    if (frameX > maxFrameX) {
        frameX = maxFrameX;
    }

    int32_t maxFrameY = waY + (int32_t)waH - MIN_VISIBLE_PIXELS;
    if (frameY > maxFrameY) {
        frameY = maxFrameY;
    }

    return XCBMakePoint((int16_t)frameX, (int16_t)frameY);
}

- (void)reclampAllFramesToWorkarea
{
    if (!self.workareaValid)
        return;

    for (XCBWindow *win in [[self windowsMap] allValues]) {
        if (![win isKindOfClass:[XCBFrame class]])
            continue;

        XCBFrame *frame = (XCBFrame *)win;
        XCBRect rect = [frame windowRect];
        XCBPoint clamped = [self clampFramePosition:rect.position size:rect.size];
        if (clamped.x == rect.position.x && clamped.y == rect.position.y)
            continue;

        uint32_t values[] = {(uint32_t)(int32_t)clamped.x, (uint32_t)(int32_t)clamped.y};
        xcb_configure_window(connection, [frame window],
                             XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y, values);
        rect.position = clamped;
        [frame setWindowRect:rect];
        [frame setOriginalRect:rect];
        [frame configureClient];
    }

    [self flush];
}

#pragma mark - Window Snap/Tiling

- (void)executeSnapForZone:(SnapZone)zone frame:(XCBFrame *)frame {
    if (!frame || zone == SnapZoneNone) {
        //NSLog(@"[Snap] executeSnapForZone: no frame or zone is None");
        return;
    }
    // The resize itself is refused for a window whose size is fixed
    // (programmaticResizeToRect:), but the rest would still mark it snapped
    // or maximized and remember its rect, so the next drag would "restore"
    // a size it never left.
    if (![[frame childWindowForKey:ClientWindow] canResize]) {
        return;
    }

    [self ensureWorkareaCache:frame];
    // The monitor the window is on, not the whole screen across monitors.
    XCBRect wa = [self maximizedAreaForRect:[frame windowRect]];
    //NSLog(@"[Snap] executeSnapForZone: zone=%ld workarea=(%d,%d,%u,%u) valid=%d",
    //      (long)zone, wa.position.x, wa.position.y,
    //      wa.size.width, wa.size.height, self.workareaValid);

    // Dragged away again, the window gets back the size it had before its
    // first snap; snapping it on to another edge, or snapping a maximized
    // window, must not replace that with a snapped size.
    if (![frame isSnapped] && ![frame isMaximized])
        [frame setOldRect:[frame windowRect]];

    XCBRect targetRect;
    switch (zone) {
        case SnapZoneTop:
            // Full maximize
            targetRect = XCBMakeRect(
                XCBMakePoint(wa.position.x, wa.position.y),
                XCBMakeSize(wa.size.width, wa.size.height));
            [frame setIsMaximized:YES];
            //NSLog(@"[Snap] Maximizing window to workarea");
            break;

        case SnapZoneLeft:
            // Left half of screen
            targetRect = XCBMakeRect(
                XCBMakePoint(wa.position.x, wa.position.y),
                XCBMakeSize(wa.size.width / 2, wa.size.height));
            //NSLog(@"[Snap] Tiling window to left half");
            break;

        case SnapZoneRight:
            // Right half of screen
            targetRect = XCBMakeRect(
                XCBMakePoint(wa.position.x + wa.size.width / 2, wa.position.y),
                XCBMakeSize(wa.size.width / 2, wa.size.height));
            //NSLog(@"[Snap] Tiling window to right half");
            break;

        case SnapZoneTopLeft:
            // Top-left quarter
            targetRect = XCBMakeRect(
                XCBMakePoint(wa.position.x, wa.position.y),
                XCBMakeSize(wa.size.width / 2, wa.size.height / 2));
            //NSLog(@"[Snap] Tiling window to top-left quarter");
            break;

        case SnapZoneTopRight:
            // Top-right quarter
            targetRect = XCBMakeRect(
                XCBMakePoint(wa.position.x + wa.size.width / 2, wa.position.y),
                XCBMakeSize(wa.size.width / 2, wa.size.height / 2));
            //NSLog(@"[Snap] Tiling window to top-right quarter");
            break;

        case SnapZoneBottomLeft:
            // Bottom-left quarter
            targetRect = XCBMakeRect(
                XCBMakePoint(wa.position.x, wa.position.y + wa.size.height / 2),
                XCBMakeSize(wa.size.width / 2, wa.size.height / 2));
            //NSLog(@"[Snap] Tiling window to bottom-left quarter");
            break;

        case SnapZoneBottomRight:
            // Bottom-right quarter
            targetRect = XCBMakeRect(
                XCBMakePoint(wa.position.x + wa.size.width / 2, wa.position.y + wa.size.height / 2),
                XCBMakeSize(wa.size.width / 2, wa.size.height / 2));
            //NSLog(@"[Snap] Tiling window to bottom-right quarter");
            break;

        default:
            return;
    }

    // Animate if compositor is active
    {
        id<URSCompositingManaging> compositor = URSCompositor();
        if (compositor && [compositor compositingActive] &&
            [compositor respondsToSelector:@selector(animateWindowTransition:fromRect:toRect:duration:fade:)]) {
            XCBRect startRect = [frame windowRect];
            [frame programmaticResizeToRect:targetRect];
            XCBRect endRect = [frame windowRect];
            [compositor animateWindowTransition:[frame window]
                                       fromRect:startRect
                                         toRect:endRect
                                       duration:0.2
                                           fade:NO];
        } else {
            [frame programmaticResizeToRect:targetRect];
        }
    }

    [frame setIsSnapped:YES];
    [frame updateAllResizeZonePositions];
    [frame applyRoundedCornersShapeMask];

    // Redraw title bar
    XCBTitleBar *titleBar = (XCBTitleBar *)[frame childWindowForKey:TitleBar];
    if (titleBar) {
        [titleBar drawTitleBarComponents];
    }

    [self flush];
}

// The pointer stayed in the snap zone for the linger time.
- (void)showPendingSnapPreview {
    if (!dragState || self.pendingSnapZone == SnapZoneNone ||
        self.snapPreviewShown || !self.draggedFrame) {
        return;
    }
    [self showSnapPreviewForZone:self.pendingSnapZone frame:self.draggedFrame];
    self.snapPreviewShown = YES;
}

- (void)showSnapPreviewForZone:(SnapZone)zone frame:(XCBFrame *)frame {
    //NSLog(@"[Snap] showSnapPreviewForZone called with zone=%ld", (long)zone);

    if (zone == SnapZoneNone) {
        [self hideSnapPreview];
        return;
    }

    // Use URSSnapPreviewOverlay if available (loaded from WindowManager app)
    Class overlayClass = NSClassFromString(@"URSSnapPreviewOverlay");
    if (overlayClass && [overlayClass respondsToSelector:@selector(sharedOverlay)]) {
        id overlay = [overlayClass performSelector:@selector(sharedOverlay)];

        // Calculate preview rect based on snap zone
        [self ensureWorkareaCache:frame];
        // The monitor the window is on, not the whole screen across monitors.
        XCBRect wa = [self maximizedAreaForRect:[frame windowRect]];

        // Get screen height for X11 to GNUstep coordinate conversion
        // X11: Y=0 at top, GNUstep/NSWindow: Y=0 at bottom
        XCBScreen *xcbScreen = [screens firstObject];
        CGFloat screenHeight = [xcbScreen height];

        CGFloat previewX = 0, previewWidth = 0, previewHeight = 0;
        NSRect previewRect = NSZeroRect;

        switch (zone) {
            case SnapZoneTop:
                previewWidth = wa.size.width;
                previewHeight = wa.size.height;
                previewX = wa.position.x;
                previewRect = NSMakeRect(previewX,
                                         screenHeight - wa.position.y - previewHeight,
                                         previewWidth, previewHeight);
                break;
            case SnapZoneLeft:
                previewWidth = wa.size.width / 2;
                previewHeight = wa.size.height;
                previewX = wa.position.x;
                previewRect = NSMakeRect(previewX,
                                         screenHeight - wa.position.y - previewHeight,
                                         previewWidth, previewHeight);
                break;
            case SnapZoneRight:
                previewWidth = wa.size.width / 2;
                previewHeight = wa.size.height;
                previewX = wa.position.x + wa.size.width / 2;
                previewRect = NSMakeRect(previewX,
                                         screenHeight - wa.position.y - previewHeight,
                                         previewWidth, previewHeight);
                break;
            case SnapZoneTopLeft:
                previewWidth = wa.size.width / 2;
                previewHeight = wa.size.height / 2;
                previewX = wa.position.x;
                // Top quarter: X11 Y is at workarea top
                previewRect = NSMakeRect(previewX,
                                         screenHeight - wa.position.y - previewHeight,
                                         previewWidth, previewHeight);
                break;
            case SnapZoneTopRight:
                previewWidth = wa.size.width / 2;
                previewHeight = wa.size.height / 2;
                previewX = wa.position.x + wa.size.width / 2;
                // Top quarter: X11 Y is at workarea top
                previewRect = NSMakeRect(previewX,
                                         screenHeight - wa.position.y - previewHeight,
                                         previewWidth, previewHeight);
                break;
            case SnapZoneBottomLeft:
                previewWidth = wa.size.width / 2;
                previewHeight = wa.size.height / 2;
                previewX = wa.position.x;
                // Bottom quarter: X11 Y is at workarea midpoint
                previewRect = NSMakeRect(previewX,
                                         screenHeight - (wa.position.y + wa.size.height / 2) - previewHeight,
                                         previewWidth, previewHeight);
                break;
            case SnapZoneBottomRight:
                previewWidth = wa.size.width / 2;
                previewHeight = wa.size.height / 2;
                previewX = wa.position.x + wa.size.width / 2;
                // Bottom quarter: X11 Y is at workarea midpoint
                previewRect = NSMakeRect(previewX,
                                         screenHeight - (wa.position.y + wa.size.height / 2) - previewHeight,
                                         previewWidth, previewHeight);
                break;
            default:
                NSLog(@"[Snap] WARNING: Unknown zone %ld in showSnapPreviewForZone", (long)zone);
                return;
        }

        //NSLog(@"[Snap] Showing preview for zone=%ld rect=(%.0f,%.0f,%.0f,%.0f)",
        //      (long)zone, previewRect.origin.x, previewRect.origin.y,
        //      previewRect.size.width, previewRect.size.height);

        if ([overlay respondsToSelector:@selector(showPreviewForRect:)]) {
            // Defer out of the XCB event processing loop so that orderFront:nil
            // inside showPreviewForRect: does not interfere with the active pointer
            // grab, which would prevent further motion events from reaching the drag.
            [overlay performSelector:@selector(showPreviewForRect:)
                          withObject:[NSValue valueWithRect:previewRect]
                          afterDelay:0.0];
        }
    }
}

- (void)hideSnapPreview {
    Class overlayClass = NSClassFromString(@"URSSnapPreviewOverlay");
    if (overlayClass && [overlayClass respondsToSelector:@selector(sharedOverlay)]) {
        id overlay = [overlayClass performSelector:@selector(sharedOverlay)];
        if ([overlay respondsToSelector:@selector(hide)]) {
            [overlay performSelector:@selector(hide)];
        }
    }
}

- (XCBFrame *)getActiveFrame {
    // Read _NET_ACTIVE_WINDOW from root window to find the active window
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:self];
    XCBScreen *screen = [screens firstObject];
    if (!screen) {
        return nil;
    }

    XCBWindow *rootWindow = [screen rootWindow];
    if (!rootWindow) {
        return nil;
    }

    // Query _NET_ACTIVE_WINDOW property
    xcb_get_property_reply_t *reply = (xcb_get_property_reply_t *)[ewmhService getProperty:[ewmhService EWMHActiveWindow]
                                                                              propertyType:XCB_ATOM_WINDOW
                                                                                 forWindow:rootWindow
                                                                                    delete:NO
                                                                                    length:1];
    if (!reply || reply->type == XCB_ATOM_NONE || xcb_get_property_value_length(reply) == 0) {
        if (reply) free(reply);
        return nil;
    }

    xcb_window_t *activeWindowId = (xcb_window_t *)xcb_get_property_value(reply);
    xcb_window_t windowId = *activeWindowId;
    free(reply);

    if (windowId == XCB_WINDOW_NONE) {
        return nil;
    }

    // Find the window in our map
    XCBWindow *activeWindow = [self windowForXCBId:windowId];
    if (!activeWindow) {
        return nil;
    }

    // Get the frame
    XCBFrame *frame = nil;
    if ([activeWindow isKindOfClass:[XCBFrame class]]) {
        frame = (XCBFrame *)activeWindow;
    } else if ([[activeWindow parentWindow] isKindOfClass:[XCBFrame class]]) {
        frame = (XCBFrame *)[activeWindow parentWindow];
    }

    return frame;
}

- (void)tileActiveWindowLeft {
    XCBFrame *frame = [self getActiveFrame];

    if (!frame) {
        //NSLog(@"[Tile] No active window to tile");
        return;
    }

    [self executeSnapForZone:SnapZoneLeft frame:frame];
}

- (void)tileActiveWindowRight {
    XCBFrame *frame = [self getActiveFrame];

    if (!frame) {
        //NSLog(@"[Tile] No active window to tile");
        return;
    }

    [self executeSnapForZone:SnapZoneRight frame:frame];
}

- (void)tileActiveWindowToZone:(SnapZone)zone {
    XCBFrame *frame = [self getActiveFrame];

    if (!frame) {
        //NSLog(@"[Tile] No active window to tile");
        return;
    }

    [self executeSnapForZone:zone frame:frame];
}

- (void)centerActiveWindow {
    XCBFrame *frame = [self getActiveFrame];

    if (!frame) {
        //NSLog(@"[Center] No active window to center");
        return;
    }

    [self ensureWorkareaCache:frame];
    // The monitor the window is on, not the whole screen across monitors.
    XCBRect wa = [self maximizedAreaForRect:[frame windowRect]];

    // Get current window size
    XCBRect currentRect = [frame windowRect];
    uint32_t windowWidth = currentRect.size.width;
    uint32_t windowHeight = currentRect.size.height;

    // Calculate centered position
    int32_t centerX = wa.position.x + (wa.size.width - windowWidth) / 2;
    int32_t centerY = wa.position.y + (wa.size.height - windowHeight) / 2;

    // Ensure window stays within workarea
    if (centerX < wa.position.x) centerX = wa.position.x;
    if (centerY < wa.position.y) centerY = wa.position.y;

    XCBRect targetRect = XCBMakeRect(
        XCBMakePoint(centerX, centerY),
        XCBMakeSize(windowWidth, windowHeight));

    //NSLog(@"[Center] Centering window to (%d, %d)", centerX, centerY);

    // Save current rect for restore
    [frame setOldRect:currentRect];

    [frame programmaticResizeToRect:targetRect];
    [frame updateAllResizeZonePositions];
    [frame applyRoundedCornersShapeMask];

    [self flush];
}

- (void)centerFrame:(XCBFrame *)frame {
    if (!frame) {
        //NSLog(@"[Center] No frame to center");
        return;
    }

    [self ensureWorkareaCache:frame];
    // The monitor the window is on, not the whole screen across monitors.
    XCBRect wa = [self maximizedAreaForRect:[frame windowRect]];

    XCBRect currentRect = [frame windowRect];
    uint32_t windowWidth = currentRect.size.width;
    uint32_t windowHeight = currentRect.size.height;

    int32_t centerX = wa.position.x + (wa.size.width - windowWidth) / 2;
    int32_t centerY = wa.position.y + (wa.size.height - windowHeight) / 2;

    if (centerX < wa.position.x) centerX = wa.position.x;
    if (centerY < wa.position.y) centerY = wa.position.y;

    XCBRect targetRect = XCBMakeRect(
        XCBMakePoint(centerX, centerY),
        XCBMakeSize(windowWidth, windowHeight));

    //NSLog(@"[Center] Centering frame to (%d, %d)", centerX, centerY);

    [frame setOldRect:currentRect];

    [frame programmaticResizeToRect:targetRect];
    [frame updateAllResizeZonePositions];
    [frame applyRoundedCornersShapeMask];

    [self flush];
}

#pragma mark - Timer callbacks (replaces libdispatch usage)

- (void)_performDelayedMaximize:(NSTimer *)timer
{
    NSDictionary *info = timer.userInfo;
    XCBFrame *frame = info[@"frame"];
    XCBTitleBar *titleBar = info[@"titleBar"];
    id<URSCompositingManaging> compositor = info[@"compositor"];
    double px = [info[@"posX"] doubleValue];
    double py = [info[@"posY"] doubleValue];
    double w  = [info[@"width"] doubleValue];
    double h  = [info[@"height"] doubleValue];
    XCBPoint pt = {px, py};
    XCBSize sz = {(uint16_t)w, (uint16_t)h};
    XCBRect targetRect = XCBMakeRect(pt, sz);

    [frame programmaticResizeToRect:targetRect];
    [frame setIsMaximized:YES];
    [titleBar drawTitleBarComponents];
    [frame updateAllResizeZonePositions];
    [frame applyRoundedCornersShapeMask];
    if (compositor && [compositor respondsToSelector:@selector(invalidateWindowPixmap:)]) {
        [compositor invalidateWindowPixmap:[frame window]];
    }
}

@end
