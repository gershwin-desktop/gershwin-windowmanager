//
//  EWMH.m
//  XCBKit
//
//  Created by Alessandro Sangiuliano on 07/01/20.
//  Copyright (c) 2020 alex. All rights reserved.
//

#import "EWMHService.h"
#import "Transformers.h"
#import "EEwmh.h"
#import "URSOutputScale.h"
#import "XCBFrame.h"
#import "TitleBarSettingsService.h"
#import "XCBTypes.h"
#import "URSThemeIntegration.h"
#import "URSActiveApplicationPolicy.h"
#import "URSCompositorLookup.h"
#import "URSFrameOffsets.h"
#import <unistd.h>

@protocol URSCompositingManaging <NSObject>
- (void)animateWindowRestore:(xcb_window_t)windowId
                                        fromRect:(XCBRect)startRect
                                            toRect:(XCBRect)endRect;
@end

@interface EWMHService ()
// The client lists as last written, by property name.  Windows are raised
// all the time, mostly without changing either list, and each write wakes
// every application watching the root window.
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSData *> *publishedClientLists;
@end

@implementation EWMHService

@synthesize atoms;
@synthesize connection;
@synthesize atomService;


// Root window properties (some are also messages too)
@synthesize EWMHSupported;
@synthesize EWMHClientList;
@synthesize EWMHClientListStacking;
@synthesize EWMHNumberOfDesktops;
@synthesize EWMHDesktopGeometry;
@synthesize EWMHDesktopViewport;
@synthesize EWMHCurrentDesktop;
@synthesize EWMHDesktopNames;
@synthesize EWMHActiveWindow;
@synthesize EWMHWorkarea;
@synthesize EWMHSupportingWMCheck;
@synthesize EWMHVirtualRoots;
@synthesize EWMHDesktopLayout;
@synthesize EWMHShowingDesktop;

// Root Window Messages
@synthesize EWMHCloseWindow;
@synthesize EWMHMoveresizeWindow;
@synthesize EWMHWMMoveresize;
@synthesize EWMHRestackWindow;
@synthesize EWMHRequestFrameExtents;

// Application window properties
@synthesize EWMHWMName;
@synthesize EWMHWMVisibleName;
@synthesize EWMHWMIconName;
@synthesize EWMHWMVisibleIconName;
@synthesize EWMHWMDesktop;
@synthesize EWMHWMWindowType;
@synthesize EWMHWMState;
@synthesize EWMHWMAllowedActions;
@synthesize EWMHWMStrut;
@synthesize EWMHWMStrutPartial;
@synthesize EWMHWMIconGeometry;
@synthesize EWMHWMIcon;
@synthesize EWMHWMPid;
@synthesize EWMHWMHandledIcons;
@synthesize EWMHWMUserTime;
@synthesize EWMHWMUserTimeWindow;
@synthesize EWMHWMFrameExtents;

// The window types (used with EWMH_WMWindowType)
@synthesize EWMHWMWindowTypeDesktop;
@synthesize EWMHWMWindowTypeDock;
@synthesize EWMHWMWindowTypeToolbar;
@synthesize EWMHWMWindowTypeMenu;
@synthesize EWMHWMWindowTypeUtility;
@synthesize EWMHWMWindowTypeSplash;
@synthesize EWMHWMWindowTypeDialog;
@synthesize EWMHWMWindowTypeDropdownMenu;
@synthesize EWMHWMWindowTypePopupMenu;

@synthesize EWMHWMWindowTypeTooltip;
@synthesize EWMHWMWindowTypeNotification;
@synthesize EWMHWMWindowTypeCombo;
@synthesize EWMHWMWindowTypeDnd;

@synthesize EWMHWMWindowTypeNormal;

// The application window states (used with EWMH_WMWindowState)
@synthesize EWMHWMStateModal;
@synthesize EWMHWMStateSticky;
@synthesize EWMHWMStateMaximizedVert;
@synthesize EWMHWMStateMaximizedHorz;
@synthesize EWMHWMStateShaded;
@synthesize EWMHWMStateSkipTaskbar;
@synthesize EWMHWMStateSkipPager;
@synthesize EWMHWMStateHidden ;
@synthesize EWMHWMStateFullscreen;
@synthesize EWMHWMStateAbove;
@synthesize EWMHWMStateBelow;
@synthesize EWMHWMStateDemandsAttention;

// The application window allowed actions (used with EWMH_WMAllowedActions)
@synthesize EWMHWMActionMove;
@synthesize EWMHWMActionResize;
@synthesize EWMHWMActionMinimize;
@synthesize EWMHWMActionShade;
@synthesize EWMHWMActionStick;
@synthesize EWMHWMActionMaximizeHorz;
@synthesize EWMHWMActionMaximizeVert;
@synthesize EWMHWMActionFullscreen;
@synthesize EWMHWMActionChangeDesktop;
@synthesize EWMHWMActionClose;
@synthesize EWMHWMActionAbove;
@synthesize EWMHWMActionBelow;

// Window Manager Protocols
@synthesize EWMHWMPing;
@synthesize EWMHWMSyncRequest;
@synthesize EWMHWMFullscreenMonitors;

// Other properties
@synthesize EWMHWMFullPlacement;
@synthesize UTF8_STRING;
@synthesize MANAGER;
@synthesize KdeNetWFrameStrut;
@synthesize MotifWMHints;
@synthesize GershwinActiveApp;

//GNUstep properties
@synthesize GNUStepMiniaturizeWindow;
@synthesize GNUStepHideApp;
@synthesize GNUStepWmAttr;
@synthesize GNUStepTitleBarState;
@synthesize GNUStepFrameOffset;

//Added EWMH properties

@synthesize EWMHStartupId;
@synthesize EWMHFrameExtents;
@synthesize EWMHStrutPartial;
@synthesize EWMHVisibleIconName;

// Custom window properties
@synthesize WindowId;
@synthesize GWSpatialPath;
@synthesize GWSpatialNavigate;

- (id) initWithConnection:(XCBConnection*)aConnection
{
    self = [super init];

    if (self == nil)
    {
        NSLog(@"Unable to init!");
        return nil;
    }

    connection = aConnection;

    // Root window properties (some are also messages too)

    EWMHSupported = @"_NET_SUPPORTED";
    EWMHClientList = @"_NET_CLIENT_LIST";
    EWMHClientListStacking = @"_NET_CLIENT_LIST_STACKING";
    EWMHNumberOfDesktops = @"_NET_NUMBER_OF_DESKTOPS";
    EWMHDesktopGeometry = @"_NET_DESKTOP_GEOMETRY";
    EWMHDesktopViewport = @"_NET_DESKTOP_VIEWPORT";
    EWMHCurrentDesktop = @"_NET_CURRENT_DESKTOP";
    EWMHDesktopNames = @"_NET_DESKTOP_NAMES";
    EWMHActiveWindow = @"_NET_ACTIVE_WINDOW";
    EWMHWorkarea = @"_NET_WORKAREA";
    EWMHSupportingWMCheck = @"_NET_SUPPORTING_WM_CHECK";
    EWMHVirtualRoots = @"_NET_VIRTUAL_ROOTS";
    EWMHDesktopLayout = @"_NET_DESKTOP_LAYOUT";
    EWMHShowingDesktop = @"_NET_SHOWING_DESKTOP";

    // Root Window Messages
    EWMHCloseWindow = @"_NET_CLOSE_WINDOW";
    EWMHMoveresizeWindow = @"_NET_MOVERESIZE_WINDOW";
    EWMHWMMoveresize = @"_NET_WM_MOVERESIZE";
    EWMHRestackWindow = @"_NET_RESTACK_WINDOW";
    EWMHRequestFrameExtents = @"_NET_REQUEST_FRAME_EXTENTS";

    // Application window properties
    EWMHWMName = @"_NET_WM_NAME";
    EWMHWMVisibleName = @"_NET_WM_VISIBLE_NAME";
    EWMHWMIconName = @"_NET_WM_ICON_NAME";
    EWMHWMVisibleIconName = @"_NET_WM_VISIBLE_ICON_NAME";
    EWMHWMDesktop = @"_NET_WM_DESKTOP";
    EWMHWMWindowType = @"_NET_WM_WINDOW_TYPE";
    EWMHWMState = @"_NET_WM_STATE";
    EWMHWMAllowedActions = @"_NET_WM_ALLOWED_ACTIONS";
    EWMHWMStrut = @"_NET_WM_STRUT";
    EWMHWMStrutPartial = @"_NET_WM_STRUT_PARTIAL";
    EWMHWMIconGeometry = @"_NET_WM_ICON_GEOMETRY";
    EWMHWMIcon = @"_NET_WM_ICON";
    EWMHWMPid = @"_NET_WM_PID";
    EWMHWMHandledIcons = @"_NET_WM_HANDLED_ICONS";
    EWMHWMUserTime = @"_NET_WM_USER_TIME";
    EWMHWMUserTimeWindow = @"_NET_WM_USER_TIME_WINDOW";
    EWMHWMFrameExtents = @"_NET_FRAME_EXTENTS";

    // The window types (used with EWMH_WMWindowType)
    EWMHWMWindowTypeDesktop = @"_NET_WM_WINDOW_TYPE_DESKTOP";
    EWMHWMWindowTypeDock = @"_NET_WM_WINDOW_TYPE_DOCK";
    EWMHWMWindowTypeToolbar = @"_NET_WM_WINDOW_TYPE_TOOLBAR";
    EWMHWMWindowTypeMenu = @"_NET_WM_WINDOW_TYPE_MENU";
    EWMHWMWindowTypeUtility = @"_NET_WM_WINDOW_TYPE_UTILITY";
    EWMHWMWindowTypeSplash = @"_NET_WM_WINDOW_TYPE_SPLASH";
    EWMHWMWindowTypeDialog = @"_NET_WM_WINDOW_TYPE_DIALOG";
    EWMHWMWindowTypeDropdownMenu = @"_NET_WM_WINDOW_TYPE_DROPDOWN_MENU";
    EWMHWMWindowTypePopupMenu = @"_NET_WM_WINDOW_TYPE_POPUP_MENU";

    EWMHWMWindowTypeTooltip = @"_NET_WM_WINDOW_TYPE_TOOLTIP";
    EWMHWMWindowTypeNotification = @"_NET_WM_WINDOW_TYPE_NOTIFICATION";
    EWMHWMWindowTypeCombo = @"_NET_WM_WINDOW_TYPE_COMBO";
    EWMHWMWindowTypeDnd = @"_NET_WM_WINDOW_TYPE_DND";

    EWMHWMWindowTypeNormal = @"_NET_WM_WINDOW_TYPE_NORMAL";

    // The application window states (used with EWMH_WMWindowState)
    EWMHWMStateModal = @"_NET_WM_STATE_MODAL";
    EWMHWMStateSticky = @"_NET_WM_STATE_STICKY";
    EWMHWMStateMaximizedVert = @"_NET_WM_STATE_MAXIMIZED_VERT";
    EWMHWMStateMaximizedHorz = @"_NET_WM_STATE_MAXIMIZED_HORZ";
    EWMHWMStateShaded = @"_NET_WM_STATE_SHADED";
    EWMHWMStateSkipTaskbar = @"_NET_WM_STATE_SKIP_TASKBAR";
    EWMHWMStateSkipPager = @"_NET_WM_STATE_SKIP_PAGER";
    EWMHWMStateHidden = @"_NET_WM_STATE_HIDDEN";
    EWMHWMStateFullscreen = @"_NET_WM_STATE_FULLSCREEN";
    EWMHWMStateAbove = @"_NET_WM_STATE_ABOVE";
    EWMHWMStateBelow = @"_NET_WM_STATE_BELOW";
    EWMHWMStateDemandsAttention = @"_NET_WM_STATE_DEMANDS_ATTENTION";

    // The application window allowed actions (used with EWMH_WMAllowedActions)
    EWMHWMActionMove = @"_NET_WM_ACTION_MOVE";
    EWMHWMActionResize = @"_NET_WM_ACTION_RESIZE";
    EWMHWMActionMinimize = @"_NET_WM_ACTION_MINIMIZE";
    EWMHWMActionShade = @"_NET_WM_ACTION_SHADE";
    EWMHWMActionStick = @"_NET_WM_ACTION_STICK";
    EWMHWMActionMaximizeHorz = @"_NET_WM_ACTION_MAXIMIZE_HORZ";
    EWMHWMActionMaximizeVert = @"_NET_WM_ACTION_MAXIMIZE_VERT";
    EWMHWMActionFullscreen = @"_NET_WM_ACTION_FULLSCREEN";
    EWMHWMActionChangeDesktop = @"_NET_WM_ACTION_CHANGE_DESKTOP";
    EWMHWMActionClose = @"_NET_WM_ACTION_CLOSE";
    EWMHWMActionAbove = @"_NET_WM_ACTION_ABOVE";
    EWMHWMActionBelow = @"_NET_WM_ACTION_BELOW";

    // Window Manager Protocols
    EWMHWMPing = @"_NET_WM_PING";
    EWMHWMSyncRequest = @"_NET_WM_SYNC_REQUEST";
    EWMHWMFullscreenMonitors = @"_NET_WM_FULLSCREEN_MONITORS";

    // Other properties
    EWMHWMFullPlacement = @"_NET_WM_FULL_PLACEMENT";
    UTF8_STRING = @"UTF8_STRING";
    MANAGER = @"MANAGER";
    KdeNetWFrameStrut = @"_KDE_NET_WM_FRAME_STRUT";
    MotifWMHints = @"_MOTIF_WM_HINTS";
    GershwinActiveApp = @"_ACTIVE_APPLICATION";

    //GNUStep properties

    GNUStepMiniaturizeWindow = @"_GNUSTEP_WM_MINIATURIZE_WINDOW";
    GNUStepHideApp = @"_GNUSTEP_WM_HIDE_APP";
    GNUStepFrameOffset = @"_GNUSTEP_FRAME_OFFSETS";
    GNUStepWmAttr = @"_GNUSTEP_WM_ATTR";
    GNUStepTitleBarState = @"_GNUSTEP_TITLEBAR_STATE";

    // Added EWMH properties

    EWMHStartupId = @"_NET_STARTUP_ID";
    EWMHFrameExtents = @"_NET_FRAME_EXTENTS";
    EWMHStrutPartial = @"_NET_WM_STRUT_PARTIAL";
    EWMHVisibleIconName = @"_NET_WM_VISIBLE_ICON_NAME";
    
    // Custom window property to display window ID
    WindowId = @"_WINDOW_ID";

    // Gershwin spatial path atoms
    GWSpatialPath = @"_GW_SPATIAL_PATH";
    GWSpatialNavigate = @"_GW_SPATIAL_NAVIGATE";

    //Array iitialization
    NSString* atomStrings[] =
    {
        EWMHSupported,
        EWMHClientList,
        EWMHClientListStacking,
        EWMHNumberOfDesktops,
        EWMHDesktopGeometry,
        EWMHDesktopViewport,
        EWMHCurrentDesktop,
        EWMHDesktopNames,
        EWMHActiveWindow,
        EWMHWorkarea,
        EWMHSupportingWMCheck,
        EWMHVirtualRoots,
        EWMHDesktopLayout,
        EWMHShowingDesktop,
        EWMHCloseWindow,
        EWMHMoveresizeWindow,
        EWMHWMMoveresize,
        EWMHRestackWindow,
        EWMHRequestFrameExtents,
        EWMHWMName,
        EWMHWMVisibleName,
        EWMHWMIconName,
        EWMHWMVisibleIconName,
        EWMHWMDesktop,
        EWMHWMWindowType,
        EWMHWMState,
        EWMHWMAllowedActions,
        EWMHWMStrut,
        EWMHWMStrutPartial,
        EWMHWMIconGeometry,
        EWMHWMIcon,
        EWMHWMPid,
        EWMHWMHandledIcons,
        EWMHWMUserTime,
        EWMHWMUserTimeWindow,
        EWMHWMFrameExtents,
        EWMHWMWindowTypeDesktop,
        EWMHWMWindowTypeDock,
        EWMHWMWindowTypeToolbar,
        EWMHWMWindowTypeMenu,
        EWMHWMWindowTypeUtility,
        EWMHWMWindowTypeSplash,
        EWMHWMWindowTypeDialog,
        EWMHWMWindowTypeDropdownMenu,
        EWMHWMWindowTypePopupMenu,
        EWMHWMWindowTypeTooltip,
        EWMHWMWindowTypeNotification,
        EWMHWMWindowTypeCombo,
        EWMHWMWindowTypeDnd,
        EWMHWMWindowTypeNormal,
        EWMHWMStateModal,
        EWMHWMStateSticky,
        EWMHWMStateMaximizedVert,
        EWMHWMStateMaximizedHorz,
        EWMHWMStateShaded,
        EWMHWMStateSkipTaskbar,
        EWMHWMStateSkipPager,
        EWMHWMStateHidden,
        EWMHWMStateFullscreen,
        EWMHWMStateAbove,
        EWMHWMStateBelow,
        EWMHWMStateDemandsAttention,
        EWMHWMActionMove,
        EWMHWMActionResize,
        EWMHWMActionMinimize,
        EWMHWMActionShade,
        EWMHWMActionStick,
        EWMHWMActionMaximizeHorz,
        EWMHWMActionMaximizeVert,
        EWMHWMActionFullscreen,
        EWMHWMActionChangeDesktop,
        EWMHWMActionClose,
        EWMHWMActionAbove,
        EWMHWMActionBelow,
        EWMHWMPing,
        EWMHWMSyncRequest,
        EWMHWMFullscreenMonitors,
        EWMHWMFullPlacement,
        GNUStepMiniaturizeWindow,
        GNUStepHideApp,
        GNUStepWmAttr,
        GNUStepTitleBarState,
        GNUStepFrameOffset,
        EWMHStartupId,
        EWMHFrameExtents,
        EWMHStrutPartial,
        EWMHVisibleIconName,
        UTF8_STRING,
        MANAGER,
        KdeNetWFrameStrut,
        MotifWMHints,
        GershwinActiveApp
    };

    atoms = [NSArray arrayWithObjects:atomStrings count:sizeof(atomStrings)/sizeof(NSString*)];
    atomService = [XCBAtomService sharedInstanceWithConnection:connection];
    [atomService cacheAtoms:atoms];

    return self;
}

+ (id) sharedInstanceWithConnection:(XCBConnection *)aConnection
{
    static EWMHService *sharedInstance = nil;

    // this is not thread safe, switch to libdispatch some day.
    if (sharedInstance == nil)
    {
        sharedInstance = [[self alloc] initWithConnection:aConnection];
    }

    return sharedInstance;
}


static BOOL atomInList(xcb_atom_t atom, const xcb_atom_t *list, uint32_t count)
{
    for (uint32_t i = 0; i < count; i++) {
        if (list[i] == atom) {
            return YES;
        }
    }
    return NO;
}

/* Replaces a property, unless it already holds exactly this value.  The
   window manager publishes its properties again from time to time in case
   another client overwrote them, and every write sends PropertyNotify to
   each client watching the window: for the root window, every
   application. */
static void replacePropertyIfChanged(xcb_connection_t *conn, xcb_window_t window,
                                     xcb_atom_t property, xcb_atom_t type, uint8_t format,
                                     uint32_t length, const void *data)
{
    uint32_t bytes = length * (format / 8);
    // One 32-bit unit more than the value, so a longer one shows as such.
    xcb_get_property_reply_t *reply = xcb_get_property_reply(
        conn, xcb_get_property(conn, 0, window, property, type, 0, (bytes + 3) / 4 + 1), NULL);
    BOOL same = reply && reply->type == type && reply->format == format &&
                reply->bytes_after == 0 &&
                (uint32_t)xcb_get_property_value_length(reply) == bytes &&
                memcmp(xcb_get_property_value(reply), data, bytes) == 0;
    free(reply);
    if (!same) {
        xcb_change_property(conn, XCB_PROP_MODE_REPLACE, window, property, type, format, length,
                            data);
    }
}

/* Other clients add their own atoms to _NET_SUPPORTED (Menu advertises its
   global-menu atoms there, which apps check before exporting their menus).
   Replacing the list on every reassertion would wipe those, so keep foreign
   entries and write only when one of ours is missing: an unconditional write
   also wakes every client watching the root window each time. */
- (void) mergeSupportedAtoms:(const xcb_atom_t *)ownAtoms
                       count:(uint32_t)count
                onRootWindow:(xcb_window_t)root
{
    xcb_connection_t *conn = [connection connection];
    xcb_atom_t supportedAtom = [[[atomService cachedAtoms] objectForKey:EWMHSupported] unsignedIntValue];

    xcb_get_property_cookie_t cookie = xcb_get_property(conn, 0, root, supportedAtom,
                                                        XCB_ATOM_ATOM, 0, UINT32_MAX / 4);
    xcb_get_property_reply_t *reply = xcb_get_property_reply(conn, cookie, NULL);

    const xcb_atom_t *existing = NULL;
    uint32_t existingCount = 0;
    if (reply && reply->format == 32 && reply->type == XCB_ATOM_ATOM) {
        existing = (const xcb_atom_t *)xcb_get_property_value(reply);
        existingCount = (uint32_t)xcb_get_property_value_length(reply) / sizeof(xcb_atom_t);
    }

    xcb_atom_t *merged = malloc((count + existingCount) * sizeof(xcb_atom_t));
    if (!merged) {
        free(reply);
        return;
    }
    memcpy(merged, ownAtoms, count * sizeof(xcb_atom_t));
    uint32_t total = count;
    for (uint32_t i = 0; i < existingCount; i++) {
        if (!atomInList(existing[i], ownAtoms, count)) {
            merged[total++] = existing[i];
        }
    }
    BOOL ownMissing = NO;
    for (uint32_t j = 0; j < count && !ownMissing; j++) {
        ownMissing = !atomInList(ownAtoms[j], existing, existingCount);
    }
    free(reply);

    if (ownMissing) {
        xcb_change_property(conn, XCB_PROP_MODE_REPLACE, root, supportedAtom,
                            XCB_ATOM_ATOM, 32, total, merged);
    }
    free(merged);
}

- (void) putPropertiesForRootWindow:(XCBWindow *)rootWindow andWmWindow:(XCBWindow *)wmWindow
{
    // Standard EWMH atoms the WM supports - only include atoms defined in EWMH spec
    NSString *rootProperties[] =
    {
        // Root Window Properties
        EWMHSupported,
        EWMHSupportingWMCheck,
        EWMHClientList,
        EWMHClientListStacking,
        EWMHNumberOfDesktops,
        EWMHCurrentDesktop,
        EWMHDesktopNames,
        EWMHActiveWindow,
        EWMHWorkarea,
        EWMHDesktopGeometry,
        EWMHDesktopViewport,
        EWMHVirtualRoots,
        EWMHDesktopLayout,
        EWMHShowingDesktop,
        
        // Root Window Messages
        EWMHCloseWindow,
        EWMHMoveresizeWindow,
        EWMHWMMoveresize,
        EWMHRestackWindow,
        
        // Window Manager Protocols
        EWMHWMPing,
        EWMHWMSyncRequest,
        EWMHRequestFrameExtents,
        
        // Client Window Properties
        EWMHWMName,
        EWMHWMIconName,
        EWMHWMDesktop,
        EWMHWMWindowType,
        EWMHWMState,
        EWMHWMAllowedActions,
        EWMHWMStrut,
        EWMHWMStrutPartial,
        EWMHWMIconGeometry,
        EWMHWMIcon,
        EWMHWMPid,
        EWMHWMUserTime,
        EWMHFrameExtents,
        
        // Window Types (all variants)
        EWMHWMWindowTypeDesktop,
        EWMHWMWindowTypeDock,
        EWMHWMWindowTypeToolbar,
        EWMHWMWindowTypeMenu,
        EWMHWMWindowTypeUtility,
        EWMHWMWindowTypeSplash,
        EWMHWMWindowTypeDialog,
        EWMHWMWindowTypeDropdownMenu,
        EWMHWMWindowTypePopupMenu,
        EWMHWMWindowTypeTooltip,
        EWMHWMWindowTypeNotification,
        EWMHWMWindowTypeCombo,
        EWMHWMWindowTypeDnd,
        EWMHWMWindowTypeNormal,
        
        // Window States (all variants)
        EWMHWMStateModal,
        EWMHWMStateSticky,
        EWMHWMStateMaximizedVert,
        EWMHWMStateMaximizedHorz,
        EWMHWMStateShaded,
        EWMHWMStateSkipTaskbar,
        EWMHWMStateSkipPager,
        EWMHWMStateHidden,
        EWMHWMStateFullscreen,
        EWMHWMStateAbove,
        EWMHWMStateBelow,
        EWMHWMStateDemandsAttention,
        
        // Window Actions (all variants)
        EWMHWMActionMove,
        EWMHWMActionResize,
        EWMHWMActionMinimize,
        EWMHWMActionShade,
        EWMHWMActionStick,
        EWMHWMActionMaximizeHorz,
        EWMHWMActionMaximizeVert,
        EWMHWMActionFullscreen,
        EWMHWMActionChangeDesktop,
        EWMHWMActionClose,
        EWMHWMActionAbove,
        EWMHWMActionBelow,

        // Gershwin window-animation protocol.  Advertising these atoms tells
        // clients (Workspace) that this WM implements the spatial open/close
        // animation protocol, so they set _WINDOW_BIRTH_ANIMATION and send
        // _WINDOW_CLOSE_ANIMATION only when the WM actually consumes them.
        @"_WINDOW_BIRTH_ANIMATION",
        @"_WINDOW_CLOSE_ANIMATION",

        // Window outlines: clients check for this before setting
        // _WM_SHAPE_PATH (see URSShapePath.h)
        @"_WM_SHAPE_PATH",

        // Live miniatures of minimized windows (see URSLiveMiniatureController.h)
        @"_WINDOW_LIVE_MINIATURE",

        // Unsaved changes show as a dot in the close button, so libs-back
        // does not put an asterisk before the title as well
        @"_GNUSTEP_WM_DOCUMENT_EDITED",
    };

    NSArray *rootAtoms = [NSArray arrayWithObjects:rootProperties count:sizeof(rootProperties)/sizeof(NSString*)];

    // Make sure the window-animation protocol atoms are interned so the
    // _NET_SUPPORTED array below carries real atom ids (FnFromNSArrayAtomsToXcbAtomTArray
    // only reads the cache; uncached names would map to 0).
    [atomService cacheAtoms: @[ @"_WINDOW_BIRTH_ANIMATION", @"_WINDOW_CLOSE_ANIMATION",
                                @"_WM_SHAPE_PATH", @"_WINDOW_LIVE_MINIATURE",
                                @"_GNUSTEP_WM_DOCUMENT_EDITED" ]];

    xcb_atom_t atomsTransformed[[rootAtoms count]];
    FnFromNSArrayAtomsToXcbAtomTArray(rootAtoms, atomsTransformed, atomService);

    [self mergeSupportedAtoms:atomsTransformed
                        count:(uint32_t)[rootAtoms count]
                 onRootWindow:[rootWindow window]];

    xcb_window_t wmXcbWindow = [wmWindow window];
    xcb_connection_t *conn = [connection connection];
    xcb_atom_t check = [[[atomService cachedAtoms] objectForKey:EWMHSupportingWMCheck] unsignedIntValue];

    // _NET_SUPPORTING_WM_CHECK on root and on the WM window, pointing to it
    replacePropertyIfChanged(conn, [rootWindow window], check, XCB_ATOM_WINDOW, 32, 1,
                             &wmXcbWindow);
    replacePropertyIfChanged(conn, wmXcbWindow, check, XCB_ATOM_WINDOW, 32, 1, &wmXcbWindow);

    // _NET_WM_NAME on the WM window
    replacePropertyIfChanged(conn, wmXcbWindow,
                             [[[atomService cachedAtoms] objectForKey:EWMHWMName] unsignedIntValue],
                             [[[atomService cachedAtoms] objectForKey:UTF8_STRING] unsignedIntValue],
                             8, 6, "uroswm");

    // _NET_WM_PID on the WM window
    uint32_t pid = (uint32_t)getpid();
    replacePropertyIfChanged(conn, wmXcbWindow,
                             [[[atomService cachedAtoms] objectForKey:EWMHWMPid] unsignedIntValue],
                             XCB_ATOM_CARDINAL, 32, 1, &pid);

    rootAtoms = nil;
}


- (void) changePropertiesForWindow:(XCBWindow *)aWindow
                          withMode:(uint8_t)mode
                      withProperty:(NSString*)propertyKey
                          withType:(xcb_atom_t)type
                        withFormat:(uint8_t)format
                    withDataLength:(uint32_t)dataLength
                          withData:(const void *) data
{
    xcb_atom_t property = [atomService atomFromCachedAtomsWithKey:propertyKey];

    xcb_change_property([connection connection],
                        mode,
                        [aWindow window],
                        property,
                        type,
                        format,
                        dataLength,
                        data);
}


- (void*) getProperty:(NSString *)aPropertyName
         propertyType:(xcb_atom_t)propertyType
            forWindow:(XCBWindow *)aWindow
               delete:(BOOL)deleteProperty
               length:(uint32_t)len
{
    if (!aWindow) return NULL;

    xcb_atom_t property = [atomService atomFromCachedAtomsWithKey:aPropertyName];

    xcb_get_property_cookie_t cookie = xcb_get_property([connection connection],
                                                        deleteProperty,
                                                        [aWindow window],
                                                        property,
                                                        propertyType,
                                                        0,
                                                        len);

    xcb_generic_error_t *error;
    xcb_get_property_reply_t *reply = xcb_get_property_reply([connection connection],
                                                             cookie,
                                                             &error);

    if (error)
    {
        free(error);
        return NULL;
    }

    if (reply == NULL)
    {
        // xcb returns NULL when the connection is in an error state
        return NULL;
    }

    if (reply->length == 0 && reply->format == 0 && reply->type == 0)
    {
        // Property not present - this is normal for many windows
        free(reply);
        return NULL;
    }

    return reply;
}

- (NSString *) utf8StringProperty:(NSString *)aPropertyName forWindow:(XCBWindow *)aWindow
{
    // Asking for type UTF8_STRING makes the server return no value when the
    // property has another type, so only real UTF-8 gets decoded as UTF-8.
    xcb_get_property_reply_t *reply =
        [self getProperty:aPropertyName
             propertyType:[atomService atomFromCachedAtomsWithKey:UTF8_STRING]
                forWindow:aWindow
                   delete:NO
                   length:UINT32_MAX];
    if (!reply)
        return nil;

    NSString *value = nil;
    int length = xcb_get_property_value_length(reply);
    if (length > 0)
        value = [[NSString alloc] initWithBytes:xcb_get_property_value(reply)
                                         length:length
                                       encoding:NSUTF8StringEncoding];
    free(reply);
    return value;
}

- (void) updateNetFrameExtentsForWindow:(XCBWindow *)aWindow
{
    TitleBarSettingsService *settings = [TitleBarSettingsService sharedInstance];
    /* A client asks with _NET_REQUEST_FRAME_EXTENTS before it is mapped,
       before the window is marked a utility panel at map time; its own
       declared style answers then, or a utility panel is told the taller
       title bar of an ordinary window and comes out sized wrong. */
    BOOL utility = [aWindow isUtilityPanel] || [self clientDeclaresUtilityWindowStyle:aWindow];
    /* Once framed, the frame's monitor decides the scale of its title bar
       and border; before, the global factor answers. */
    XCBWindow *parent = [aWindow parentWindow];
    CGFloat frameFactor = [parent isKindOfClass:[XCBFrame class]]
        ? [(XCBFrame *)parent decorationScaleFactor] : 0;
    uint16_t titleHeight = [settings heightForUtility:utility scaleFactor:frameFactor];

    BOOL compositorActive = URSActiveCompositor() != nil;

    CGFloat sf = frameFactor > 0 ? frameFactor : [settings scaleFactor];
    // A theme with its own window frame (Aaron's Platinum border) sets the
    // inset, and the client must know about it.
    URSFrameExtents e = URSFrameExtentsFor(titleHeight, sf, compositorActive,
                                           [URSThemeIntegration frameBorderWidthAtScaleFactor:frameFactor]);
    uint32_t extents[4] = { e.left, e.right, e.top, e.bottom };

    [self changePropertiesForWindow:aWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHWMFrameExtents
                           withType:XCB_ATOM_CARDINAL
                         withFormat:32
                     withDataLength:4
                           withData:extents];
}

- (void) updateNetFrameExtentsForWindow:(XCBWindow*)aWindow andExtents:(uint32_t[]) extents
{
    [self changePropertiesForWindow:aWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHWMFrameExtents
                           withType:XCB_ATOM_CARDINAL
                         withFormat:32
                     withDataLength:4
                           withData:extents];
}

// One field of the client's GNUstepWMAttributes (XGServerWindow.h): flags,
// window_style, window_level, reserved, miniaturize_pixmap, close_pixmap,
// miniaturize_mask, close_mask, extra_flags.  Every field is stored as one
// format-32 unit regardless of the compiler's native 'long' width, so the
// index of the field is the index of the word.  NO when it was not published.
- (BOOL) gnustepAttribute:(NSUInteger)index value:(uint32_t *)value forWindow:(XCBWindow*)aWindow
{
    if (!aWindow)
        return NO;

    void *reply = [self getProperty:GNUStepWmAttr
                        propertyType:XCB_GET_PROPERTY_TYPE_ANY
                           forWindow:aWindow
                              delete:NO
                              length:(uint32_t)index + 1];
    if (!reply)
        return NO;

    BOOL found = NO;
    int len = xcb_get_property_value_length((xcb_get_property_reply_t *)reply);
    if (len >= (int)((index + 1) * sizeof(uint32_t)))
    {
        *value = ((uint32_t *)xcb_get_property_value(reply))[index];
        found = YES;
    }
    free(reply);
    return found;
}

- (BOOL) clientDeclaresUtilityWindowStyle:(XCBWindow*)aWindow
{
    uint32_t style = 0;

    // NSUtilityWindowMask == 16 (NSPanel.h).
    return [self gnustepAttribute:1 value:&style forWindow:aWindow] && (style & 16) != 0;
}

- (BOOL) clientDeclaresEditedDocument:(XCBWindow*)aWindow
{
    uint32_t extraFlags = 0;

    // GSDocumentEditedFlag == 1 (XGServerWindow.h).
    return [self gnustepAttribute:8 value:&extraFlags forWindow:aWindow] && (extraFlags & 1) != 0;
}

- (BOOL) clientWindowLevel:(int32_t *)level forWindow:(XCBWindow*)aWindow
{
    uint32_t value = 0;

    if (!level || ![self gnustepAttribute:2 value:&value forWindow:aWindow])
        return NO;
    *level = (int32_t)value;
    return YES;
}

- (BOOL) clientDeclaresFloatingOrAboveLevel:(XCBWindow*)aWindow
{
    // NSFloatingWindowLevel == 2 (NSWindow.h) - any window the client asked
    // to float above normal ones (whether or not it also set
    // NSUtilityWindowMask) must keep-above so a document raise never
    // buries it, matching what a real floating panel does on screen.
    int32_t level = 0;
    return [self clientWindowLevel:&level forWindow:aWindow] && level >= 2;
}

- (BOOL)windowDeclaresModalState:(XCBWindow *)aWindow
{
    if (!aWindow)
        return NO;

    void *reply = [self getProperty:EWMHWMState
                        propertyType:XCB_ATOM_ATOM
                           forWindow:aWindow
                              delete:NO
                              length:UINT32_MAX];
    if (!reply)
        return NO;

    xcb_atom_t modalAtom = [atomService atomFromCachedAtomsWithKey:EWMHWMStateModal];

    BOOL isModal = NO;
    int count = xcb_get_property_value_length((xcb_get_property_reply_t *)reply) / sizeof(xcb_atom_t);
    xcb_atom_t *stateAtoms = (xcb_atom_t *)xcb_get_property_value(reply);
    for (int i = 0; i < count && !isModal; i++)
    {
        if (stateAtoms[i] == modalAtom)
            isModal = YES;
    }
    free(reply);
    return isModal;
}

- (void)updateNetWmWindowTypeDockForWindow:(XCBWindow *)aWindow
{
    xcb_atom_t atom = [atomService atomFromCachedAtomsWithKey:EWMHWMWindowTypeDock];
    
    [self changePropertiesForWindow:aWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHWMWindowType
                           withType:XCB_ATOM_ATOM
                         withFormat:32
                     withDataLength:1
                           withData:&atom];
}

- (BOOL) ewmhClientMessage:(NSString *)anAtomMessageName
{
    NSString *net = @"NET";
    BOOL ewmh = NO;

    NSString *sub = [anAtomMessageName componentsSeparatedByString:@"_"][1];

    if ([net isEqualToString:sub])
        ewmh = YES;
    else
        ewmh = NO;

    net = nil;
    sub = nil;

    return ewmh;
}

- (void) handleClientMessage:(NSString*)anAtomMessageName forWindow:(XCBWindow*)aWindow data:(xcb_client_message_data_t)someData
{
    if ([anAtomMessageName isEqualToString:EWMHRequestFrameExtents])
    {
        // _NET_REQUEST_FRAME_EXTENTS: respond with actual frame extents on
        // the requesting window.  Use the same compositor-aware logic.
        [self updateNetFrameExtentsForWindow:aWindow];

        return;
    }

    /*** if it is _NET_ACTIVE_WINDOW, focus the window that updates the property too. ***/

    if ([anAtomMessageName isEqualToString:EWMHActiveWindow])
    {
        BOOL wasMinimized = NO;
        XCBFrame *frame = nil;
        XCBTitleBar *titleBar = nil;
        XCBWindow *clientWindow = aWindow;

        if ([[aWindow parentWindow] isKindOfClass:[XCBFrame class]])
        {
            frame = (XCBFrame *) [aWindow parentWindow];
            titleBar = (XCBTitleBar *) [frame childWindowForKey:TitleBar];
            clientWindow = [frame childWindowForKey:ClientWindow];
            wasMinimized = [frame isMinimized] || [aWindow isMinimized];
        }
        else
        {
            wasMinimized = [aWindow isMinimized];
        }

        if (wasMinimized)
        {
            if (frame)
            {
                [connection mapWindow:frame];
                [frame setIsMinimized:NO];
                [frame setNormalState];
            }

            if (titleBar)
            {
                [connection mapWindow:titleBar];
                [titleBar drawTitleBarComponents];
            }

            if (clientWindow)
            {
                [connection mapWindow:clientWindow];
                [clientWindow setIsMinimized:NO];
                [clientWindow setNormalState];
            }

            XCBWindow *restoreTarget = frame ? (XCBWindow *)frame : aWindow;
            if (restoreTarget)
            {
                xcb_get_property_reply_t *reply = [self getProperty:EWMHWMIconGeometry
                                                      propertyType:XCB_ATOM_CARDINAL
                                                         forWindow:aWindow
                                                            delete:NO
                                                            length:4];
                XCBRect iconRect = XCBInvalidRect;
                if (reply)
                {
                    int len = xcb_get_property_value_length(reply);
                    if (len >= (int)(sizeof(uint32_t) * 4))
                    {
                        uint32_t *values = (uint32_t *)xcb_get_property_value(reply);
                        XCBPoint pos = XCBMakePoint(values[0], values[1]);
                        XCBSize size = XCBMakeSize((uint16_t)values[2], (uint16_t)values[3]);
                        if (size.width > 0 && size.height > 0)
                        {
                            iconRect = XCBMakeRect(pos, size);
                        }
                    }
                    free(reply);
                }

                if (!FnCheckXCBRectIsValid(iconRect))
                {
                    XCBScreen *screen = [aWindow screen];
                    if (screen)
                    {
                        uint16_t iconSize = 48;
                        double x = ((double)[screen width] - iconSize) * 0.5;
                        double y = (double)[screen height] - iconSize;
                        iconRect = XCBMakeRect(XCBMakePoint(x, y), XCBMakeSize(iconSize, iconSize));
                    }
                }

                id<URSCompositingManaging> compositor = URSActiveCompositor();
                if ([compositor respondsToSelector:@selector(animateWindowRestore:fromRect:toRect:)])
                {
                    [compositor animateWindowRestore:[restoreTarget window]
                                          fromRect:iconRect
                                            toRect:[restoreTarget windowRect]];
                }
            }
        }

        // Don't steal focus or raise if the window is already the topmost.
        // Without this check, _NET_ACTIVE_WINDOW during a dropdown menu
        // would focus+raise the main window, hiding the transient menu.
        xcb_connection_t *xcb = [connection connection];
        XCBScreen *scr = [[connection screens] firstObject];
        xcb_window_t rootWin = [[scr rootWindow] window];
        xcb_query_tree_cookie_t qtC = xcb_query_tree(xcb, rootWin);
        xcb_query_tree_reply_t *qtR = xcb_query_tree_reply(xcb, qtC, NULL);
        BOOL alreadyTop = NO;
        if (qtR) {
            int n = xcb_query_tree_children_length(qtR);
            xcb_window_t *kids = xcb_query_tree_children(qtR);
            xcb_window_t checkWin = [aWindow decorated] ? [[aWindow parentWindow] window] : [aWindow window];
            if (n > 0 && kids[n - 1] == checkWin)
                alreadyTop = YES;
            free(qtR);
        }

        if (!alreadyTop) {
            [aWindow focus];
            if ([[aWindow parentWindow] isKindOfClass:[XCBFrame class]])
            {
                frame = (XCBFrame *) [aWindow parentWindow];
                titleBar = (XCBTitleBar *) [frame childWindowForKey:TitleBar];
                [frame stackAbove];
                [connection restackDockWindowsAbove];
                if (![titleBar isGSThemeActive]) {
                    [titleBar drawTitleBarComponents];
                    [connection drawAllTitleBarsExcept:titleBar];
                }
                frame = nil;
                titleBar = nil;
            }
            else if ([aWindow isKindOfClass:[XCBFrame class]])
            {
                // Activation requests addressed to the frame id (what
                // pagers resolve via WM_NAME) must raise the frame too;
                // it has no parent frame, so the branch above never fired
                // and the window was focused but left buried.
                [(XCBFrame *)aWindow stackAbove];
                [connection restackDockWindowsAbove];
            }
        }

        // Always publish the active window on the root, even when the window
        // was already the topmost and we skipped the raise/focus above.
        // Menu.app tracks _NET_ACTIVE_WINDOW to show the frontmost app's menu,
        // and without this an automation request for an already-topmost window
        // would leave the property pointing at a stale window.
        [self updateNetActiveWindow:aWindow
                   requestedByPager:someData.data32[0] == URS_ACTIVATION_SOURCE_PAGER];

        return;
    }

    if ([anAtomMessageName isEqualToString:EWMHWMState])
    {
        Action action = someData.data32[0];
        xcb_atom_t firstProp = someData.data32[1];
        xcb_atom_t secondProp = someData.data32[2];

        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateSkipTaskbar] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateSkipTaskbar])
        {
            BOOL skipTaskBar = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && ![aWindow skipTaskBar]);
            [aWindow setSkipTaskBar:skipTaskBar];
            [self updateNetWmState:aWindow];
        }

        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateSkipPager] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateSkipPager])
        {
            BOOL skipPager = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && ![aWindow skipTaskBar]);
            [aWindow setSkipPager:skipPager];
            [self updateNetWmState:aWindow];
        }

        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateAbove] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateAbove])
        {
            // The keep-above flag is reported through _NET_WM_STATE on the
            // CLIENT window, but the frame is what actually takes part in
            // root-level stacking.  Messages may address either id, so both
            // objects are resolved up front; without this, requests were
            // either silently ignored (client addressed: only the client was
            // restacked inside its frame) or left the window stuck above its
            // peers forever (no restack on remove/toggle-off).
            XCBWindow *topLevel = aWindow;
            XCBWindow *stateOwner = aWindow;

            if ([aWindow isKindOfClass:[XCBFrame class]])
            {
                topLevel = aWindow;
                stateOwner = [(XCBFrame *)aWindow childWindowForKey:ClientWindow] ?: aWindow;
            }
            else if ([aWindow decorated] &&
                     [[aWindow parentWindow] isKindOfClass:[XCBFrame class]])
            {
                topLevel = [aWindow parentWindow];
            }

            BOOL wasAbove = [stateOwner isAbove];
            BOOL above = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && !wasAbove);

            // Only restack when the state really changes; a redundant REMOVE
            // on an ordinary window must not move anything.
            if (above && !wasAbove)
            {
                [topLevel stackAbove];
                [connection restackDockWindowsAbove];
                [stateOwner setIsAbove:YES];
                [stateOwner setIsBelow:NO];
            }
            else if (!above && wasAbove)
            {
                [connection lowerNormalWindowBeneathAllPeers:topLevel];
                [stateOwner setIsAbove:NO];
            }

            [self updateNetWmState:stateOwner];
        }

        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateBelow] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateBelow])
        {
            XCBWindow *topLevel = aWindow;
            XCBWindow *stateOwner = aWindow;

            if ([aWindow isKindOfClass:[XCBFrame class]])
            {
                topLevel = aWindow;
                stateOwner = [(XCBFrame *)aWindow childWindowForKey:ClientWindow] ?: aWindow;
            }
            else if ([aWindow decorated] &&
                     [[aWindow parentWindow] isKindOfClass:[XCBFrame class]])
            {
                topLevel = [aWindow parentWindow];
            }

            BOOL wasBelow = [stateOwner isBelow];
            BOOL below = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && !wasBelow);

            if (below && !wasBelow)
            {
                // Keep-below stops at the desktop layer; a window must never
                // disappear underneath it.
                [connection lowerNormalWindowAboveDesktop:topLevel];
                [stateOwner setIsBelow:YES];
                [stateOwner setIsAbove:NO];
            }
            else if (!below && wasBelow)
            {
                // Removing keep-below returns the window to ordinary stacking.
                [connection lowerNormalWindowBeneathAllPeers:topLevel];
                [stateOwner setIsBelow:NO];
            }

            [self updateNetWmState:stateOwner];
        }

        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateMaximizedHorz] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateMaximizedHorz])
        {
            BOOL maxHorz = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && ![aWindow maximizedHorizontally]);
            XCBSize size;
            XCBPoint position;
            XCBFrame *frame;
            XCBTitleBar *titleBar;

            // The usable area of the monitor the window is on, so a maximized
            // window neither spans several monitors nor covers their panels.
            XCBRect windowArea = [connection maximizedAreaForRect:
                [aWindow decorated] ? [[aWindow parentWindow] windowRect] : [aWindow windowRect]];
            int32_t workareaX = windowArea.position.x;
            uint32_t workareaWidth = windowArea.size.width;

            // Utility panels (palettes) are never maximized - matches the
            // titlebar's missing zoom button and the snapping menu's guard.
            if (maxHorz && ![aWindow isUtilityPanel])
            {
                if ([aWindow isMinimized])
                    [aWindow restoreFromIconified];

                if ([aWindow decorated])
                {
                    frame = (XCBFrame*)[aWindow parentWindow];
                    titleBar = (XCBTitleBar*)[frame childWindowForKey:TitleBar];

                    // Save pre-maximize rect for restore
                    [frame setOldRect:[frame windowRect]];

                    // Respect client resizability: do nothing if the client is non-resizable
                    //XCBWindow *clientWin = (XCBWindow*)[frame childWindowForKey:ClientWindow];
                    //if (clientWin && ![clientWin canResize]) {
                    //    NSLog(@"[EWMH] Skipping horizontal maximize for non-resizable client %u", [clientWin window]);
                    //} else
                    {
                        /*** Use programmaticResizeToRect - keeps width, expands to workarea width ***/
                        XCBRect targetRect = XCBMakeRect(
                            XCBMakePoint(workareaX, [frame windowRect].position.y),
                            XCBMakeSize(workareaWidth, [frame windowRect].size.height));
                        [frame programmaticResizeToRect:targetRect];

                        // Update resize zones and shape mask
                        [frame updateAllResizeZonePositions];
                        [frame applyRoundedCornersShapeMask];

                        [titleBar drawTitleBarComponents];
                    }

                    frame = nil;
                    titleBar = nil;
                }
                else
                {
                    //if (![aWindow canResize]) {
                    //    NSLog(@"[EWMH] Skipping horizontal maximize for non-resizable undecorated client %u", [aWindow window]);
                    //} else
                    {
                        size = XCBMakeSize(workareaWidth, [aWindow windowRect].size.height);
                        position = XCBMakePoint(workareaX, [aWindow windowRect].position.y);
                        [aWindow maximizeToSize:size andPosition:position];
                    }
                }

                [aWindow setMaximizedHorizontally:maxHorz];
            }

            [self updateNetWmState:aWindow];
        }

        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateMaximizedVert] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateMaximizedVert])
        {
            BOOL maxVert = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && ![aWindow maximizedVertically]);
            XCBSize size;
            XCBPoint position;
            XCBFrame *frame;
            XCBTitleBar *titleBar;

            // The usable area of the monitor the window is on, so a maximized
            // window neither spans several monitors nor covers their panels.
            XCBRect windowArea = [connection maximizedAreaForRect:
                [aWindow decorated] ? [[aWindow parentWindow] windowRect] : [aWindow windowRect]];
            int32_t workareaY = windowArea.position.y;
            uint32_t workareaHeight = windowArea.size.height;

            // Utility panels (palettes) are never maximized - matches the
            // titlebar's missing zoom button and the snapping menu's guard.
            if (maxVert && ![aWindow isUtilityPanel])
            {
                if ([aWindow isMinimized])
                    [aWindow restoreFromIconified];

                if ([aWindow decorated])
                {
                    frame = (XCBFrame*)[aWindow parentWindow];
                    titleBar = (XCBTitleBar*)[frame childWindowForKey:TitleBar];

                    // Save pre-maximize rect for restore
                    [frame setOldRect:[frame windowRect]];

                    // Respect client resizability: do nothing if the client is non-resizable
                    //XCBWindow *clientWin = (XCBWindow*)[frame childWindowForKey:ClientWindow];
                    //if (clientWin && ![clientWin canResize]) {
                    //    NSLog(@"[EWMH] Skipping vertical maximize for non-resizable client %u", [clientWin window]);
                    //} else
                    {
                        /*** Use programmaticResizeToRect - keeps width, expands to workarea height ***/
                        XCBRect targetRect = XCBMakeRect(
                            XCBMakePoint([frame windowRect].position.x, workareaY),
                            XCBMakeSize([frame windowRect].size.width, workareaHeight));
                        [frame programmaticResizeToRect:targetRect];

                        // Update resize zones and shape mask
                        [frame updateAllResizeZonePositions];
                        [frame applyRoundedCornersShapeMask];

                        [titleBar drawTitleBarComponents];
                    }

                    frame = nil;
                    titleBar = nil;
                }
                else
                {
                    //if (![aWindow canResize]) {
                    //    NSLog(@"[EWMH] Skipping vertical maximize for non-resizable undecorated client %u", [aWindow window]);
                    //} else
                    {
                        size = XCBMakeSize([aWindow windowRect].size.width, workareaHeight);
                        position = XCBMakePoint([aWindow windowRect].position.x, workareaY);
                        [aWindow maximizeToSize:size andPosition:position];
                    }
                }

                [aWindow setMaximizedVertically:maxVert];
            }

            [self updateNetWmState:aWindow];
        }

        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateFullscreen] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateFullscreen])
        {
            BOOL fullscr = (action == _NET_WM_STATE_ADD)
                        || (action == _NET_WM_STATE_TOGGLE && ![aWindow fullScreen]);

            // Fullscreen covers the window's whole monitor, panels included,
            // not the screen across every monitor.
            XCBRect monitor = [connection fullscreenAreaForRect:
                [aWindow decorated] ? [[aWindow parentWindow] windowRect] : [aWindow windowRect]];
            int32_t scrX = monitor.position.x, scrY = monitor.position.y;
            uint32_t scrW = monitor.size.width, scrH = monitor.size.height;

            if (fullscr)
            {
                // --- ENTER FULLSCREEN ---
                if ([aWindow isMinimized])
                    [aWindow restoreFromIconified];

                // Save geometry only on first entry (not on redundant calls)
                if (![aWindow fullScreen])
                {
                    [aWindow setOldRect:[aWindow windowRect]];
                    if ([aWindow decorated])
                    {
                        XCBFrame *frame = (XCBFrame *)[aWindow parentWindow];
                        [frame setOldRect:[frame windowRect]];
                    }
                }

                if ([aWindow decorated])
                {
                    XCBFrame *frame = (XCBFrame *)[aWindow parentWindow];
                    XCBTitleBar *titleBar = (XCBTitleBar *)[frame childWindowForKey:TitleBar];
                    XCBWindow *clientWin = [frame childWindowForKey:ClientWindow];

                    // Hide decorations — resize titlebar to zero so no
                    // UnmapNotify fires (handleUnMapNotify would otherwise
                    // follow the parent chain and destroy the whole frame).
                    {
                        uint32_t zvals[2] = {0, 0};
                        xcb_configure_window([connection connection], [titleBar window],
                                             XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                             zvals);
                    }
                    [frame destroyResizeZones];

                    // Resize frame to fill the monitor
                    XCBRect targetRect = XCBMakeRect(XCBMakePoint(scrX, scrY),
                                                      XCBMakeSize(scrW, scrH));
                    uint32_t fvals[4] = {(uint32_t)scrX, (uint32_t)scrY, scrW, scrH};
                    xcb_configure_window([connection connection], [frame window],
                                         XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y
                                         | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                         fvals);
                    [frame setWindowRect:targetRect];

                    // Resize client to fill the entire frame (no titlebar offset)
                    uint32_t cvals[4] = {0, 0, scrW, scrH};
                    xcb_configure_window([connection connection], [clientWin window],
                                         XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y
                                         | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                         cvals);
                    [clientWin setWindowRect:XCBMakeRect(XCBMakePoint(0, 0),
                                                          XCBMakeSize(scrW, scrH))];

                    [aWindow setFullScreen:YES];
                    [clientWin setCropTop:0];
                    /* The title bar keeps its size there, and a crop had put
                     * the client below it. */
                    uint32_t above = XCB_STACK_MODE_ABOVE;
                    xcb_configure_window([connection connection], [clientWin window],
                                         XCB_CONFIG_WINDOW_STACK_MODE, &above);

                    [frame applyRoundedCornersShapeMask];

                    // Raise above panels by bumping stacking
                    [frame stackAbove];
                    [connection restackDockWindowsAbove];
                    [connection flush];

                    frame = nil;
                    titleBar = nil;
                    clientWin = nil;
                }
                else
                {
                    // Undecorated window: resize to fill its whole monitor
                    uint32_t vals[4] = {(uint32_t)scrX, (uint32_t)scrY, scrW, scrH};
                    xcb_configure_window([connection connection], [aWindow window],
                                         XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y
                                         | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                         vals);
                    [aWindow setWindowRect:XCBMakeRect(XCBMakePoint(scrX, scrY),
                                                        XCBMakeSize(scrW, scrH))];
                    [aWindow setFullScreen:YES];
                    [connection flush];
                }
            }
            else
            {
                // --- EXIT FULLSCREEN ---
                XCBRect restoredRect = [aWindow oldRect];

                if ([aWindow decorated])
                {
                    XCBFrame *frame = (XCBFrame *)[aWindow parentWindow];
                    XCBWindow *clientWin = [frame childWindowForKey:ClientWindow];

                    // Restore frame rect from saved geometry
                    XCBRect frameRect = [frame oldRect];
                    uint32_t fvals[4] = {(uint32_t)frameRect.position.x,
                                         (uint32_t)frameRect.position.y,
                                         frameRect.size.width,
                                         frameRect.size.height};
                    xcb_configure_window([connection connection], [frame window],
                                         XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y
                                         | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                         fvals);
                    [frame setWindowRect:frameRect];

                    // Resize titlebar back to full width (was set to 0x0 on
                    // fullscreen enter — it was never unmapped).
                    XCBTitleBar *titleBar = (XCBTitleBar *)[frame childWindowForKey:TitleBar];
                    uint16_t titleHgt = [clientWin decorationTitleHeight];
                    {
                        uint32_t tvals[2] = {frameRect.size.width, titleHgt};
                        xcb_configure_window([connection connection], [titleBar window],
                                             XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                             tvals);
                    }

                    // Recalculate client position inside the frame (below titlebar)
                    int cb = [frame clientBorder];
                    XCBRect clientRect = XCBMakeRect(XCBMakePoint(cb, titleHgt),
                                                      XCBMakeSize(frameRect.size.width - 2 * cb,
                                                                   frameRect.size.height - titleHgt - cb));
                    uint32_t cvals[4] = {(uint32_t)clientRect.position.x,
                                         (uint32_t)clientRect.position.y,
                                         clientRect.size.width,
                                         clientRect.size.height};
                    XCBConfigureClient(clientWin,
                                       XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y
                                       | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                       cvals);
                    [clientWin setWindowRect:clientRect];

                    // Recreate resize zones and shape mask
                    if ([clientWin canResize])
                        [frame createResizeZonesFromTheme];
                    [frame applyRoundedCornersShapeMask];

                    [aWindow setFullScreen:NO];
                    [clientWin readCropTopKeepingFrame:YES];
                    [connection flush];

                    frame = nil;
                    clientWin = nil;
                }
                else
                {
                    // Restore undecorated window to saved rect
                    if (restoredRect.size.width > 0 && restoredRect.size.height > 0)
                    {
                        uint32_t vals[4] = {(uint32_t)restoredRect.position.x,
                                             (uint32_t)restoredRect.position.y,
                                             restoredRect.size.width,
                                             restoredRect.size.height};
                        xcb_configure_window([connection connection], [aWindow window],
                                             XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y
                                             | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                             vals);
                        [aWindow setWindowRect:restoredRect];
                    }
                    [aWindow setFullScreen:NO];
                    [connection flush];
                }
            }

            [self updateNetWmState:aWindow];
        }

        /*** WindowShade (titlebar double-click uses the same XCBFrame methods) ***/

        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateShaded] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateShaded])
        {
            // Same target resolution as the above/below states: the flag is
            // reported on the CLIENT, but the frame is what gets resized.
            XCBWindow *stateOwner = aWindow;
            XCBFrame *topLevel = nil;

            if ([aWindow isKindOfClass:[XCBFrame class]])
            {
                topLevel = (XCBFrame *)aWindow;
                stateOwner = [topLevel childWindowForKey:ClientWindow] ?: aWindow;
            }
            else if ([aWindow decorated] &&
                     [[aWindow parentWindow] isKindOfClass:[XCBFrame class]])
            {
                topLevel = (XCBFrame *)[aWindow parentWindow];
            }

            BOOL wasShaded = [stateOwner shaded];
            BOOL shade = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && !wasShaded);

            if (topLevel)
            {
                if (shade && !wasShaded)
                    [topLevel shade];
                else if (!shade && wasShaded)
                    [topLevel unshade];
            }

            [self updateNetWmState:stateOwner];
        }

        /*** TODO: test ***/
        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateHidden] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateHidden])
        {
            BOOL minimize = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && ![aWindow isMinimized]);

            if (minimize)
            {
                [aWindow minimize];
                [aWindow setIsMinimized:minimize];
            }

            [self updateNetWmState:aWindow];
        }

        /*** TODO: test it. for now just focus the window and set it active ***/
        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateDemandsAttention] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateDemandsAttention])
        {
            BOOL attention = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && ![aWindow gotAttention]);

            if (attention)
            {
                [aWindow focus];
                [aWindow setGotAttention:attention];
            }

            [self updateNetWmState:aWindow];
        }

/* 
 * This caused the Desktop window to have the "Above" atom set, which is not desired.
        if (firstProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateSticky] ||
            secondProp == [atomService atomFromCachedAtomsWithKey:EWMHWMStateSticky])
        {
            BOOL always = (action == _NET_WM_STATE_ADD) || (action == _NET_WM_STATE_TOGGLE && ![aWindow alwaysOnTop]);

            if (always)
            {
                [aWindow stackAbove];
                [aWindow setAlwaysOnTop:always];
            }

            [self updateNetWmState:aWindow];
        }
*/
    }

}

- (void) toggleFullscreenForWindow:(XCBWindow *)aWindow
{
    xcb_client_message_data_t data;
    data.data32[0] = _NET_WM_STATE_TOGGLE;
    data.data32[1] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateFullscreen];
    data.data32[2] = XCB_NONE;
    data.data32[3] = 1; // source indication: 1 = application
    data.data32[4] = 0;

    [self handleClientMessage:EWMHWMState forWindow:aWindow data:data];
}

- (void) updateNetWmState:(XCBWindow*)aWindow
{
    int i = 0;
    xcb_atom_t props[12];

    if ([aWindow skipTaskBar])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateSkipTaskbar];

    if ([aWindow skipPager])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateSkipPager];

    if ([aWindow isAbove])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateAbove];

    if ([aWindow isBelow])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateBelow];

    if ([aWindow maximizedHorizontally])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateMaximizedHorz];

    if ([aWindow maximizedVertically])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateMaximizedVert];

    if ([aWindow shaded])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateShaded];

    if ([aWindow isMinimized])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateHidden];

    if ([aWindow fullScreen])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateFullscreen];

    if ([aWindow gotAttention])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateDemandsAttention];

    if ([aWindow alwaysOnTop])
        props[i++] = [atomService atomFromCachedAtomsWithKey:EWMHWMStateSticky];

    [self changePropertiesForWindow:aWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHWMState
                           withType:XCB_ATOM_ATOM
                         withFormat:32
                     withDataLength:i
                           withData:props];
}

- (uint32_t)netWMPidForWindow:(XCBWindow *)aWindow
{
    void *reply = [self getProperty:EWMHWMPid propertyType:XCB_ATOM_CARDINAL
                          forWindow:aWindow
                             delete:NO
                             length:1];

    if (!reply)
        return (uint32_t)-1;

    if (xcb_get_property_value_length((xcb_get_property_reply_t *)reply) < (int)sizeof(uint32_t))
    {
        free(reply);
        return (uint32_t)-1;
    }

    uint32_t *net = xcb_get_property_value(reply);

    uint32_t pid = *net;

    free(reply);
    net = NULL;

    return pid;

}


- (xcb_get_property_reply_t*) netWmIconFromWindow:(XCBWindow*)aWindow
{
    xcb_get_property_cookie_t cookie = xcb_get_property_unchecked([connection connection],
                                                                  false,
                                                                  [aWindow window],
                                                                  [atomService atomFromCachedAtomsWithKey:EWMHWMIcon],
                                                                  XCB_ATOM_CARDINAL,
                                                                  0,
                                                                  UINT32_MAX);

    xcb_get_property_reply_t *reply = xcb_get_property_reply([connection connection], cookie, NULL);
    return reply;
}

- (void) publishClientList:(const xcb_window_t *)windows
                     count:(uint32_t)count
                        as:(NSString *)property
                  onWindow:(XCBWindow *)rootWindow
{
    NSData *list = [NSData dataWithBytes:windows length:count * sizeof(xcb_window_t)];
    if ([[self.publishedClientLists objectForKey:property] isEqualToData:list]) {
        return;
    }
    if (self.publishedClientLists == nil) {
        self.publishedClientLists = [NSMutableDictionary dictionary];
    }
    [self.publishedClientLists setObject:list forKey:property];
    [self changePropertiesForWindow:rootWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:property
                           withType:XCB_ATOM_WINDOW
                         withFormat:32
                     withDataLength:count
                           withData:windows];
}

- (void) updateNetClientList
{
    uint32_t size = [connection clientListIndex];

    //TODO: with more screens this need to be looped ?
    XCBWindow *rootWindow = [connection rootWindowForScreenNumber:0];

    [self publishClientList:[connection clientList]
                      count:size
                         as:EWMHClientList
                   onWindow:rootWindow];

    // _NET_CLIENT_LIST_STACKING must reflect actual stacking order (bottom-to-top)
    if (size > 0) {
        xcb_connection_t *conn = [connection connection];
        xcb_query_tree_cookie_t tree_cookie = xcb_query_tree(conn, [rootWindow window]);
        xcb_query_tree_reply_t *tree_reply = xcb_query_tree_reply(conn, tree_cookie, NULL);

        xcb_window_t stackingList[size];
        uint32_t stackingCount = 0;

        if (tree_reply) {
            xcb_window_t *children = xcb_query_tree_children(tree_reply);
            int num_children = xcb_query_tree_children_length(tree_reply);

            NSMutableSet *clientSet = [NSMutableSet setWithCapacity:size];
            for (uint32_t i = 0; i < size; i++) {
                [clientSet addObject:@([connection clientList][i])];
            }

            // The root's children are frames for framed clients, so a frame
            // stands for the client inside it.
            for (int i = 0; i < num_children; i++) {
                xcb_window_t child = children[i];
                XCBWindow *childWindow = [connection windowForXCBId:child];
                if ([childWindow isKindOfClass:[XCBFrame class]]) {
                    XCBWindow *client = [(XCBFrame *)childWindow childWindowForKey:ClientWindow];
                    child = client ? [client window] : XCB_NONE;
                }
                NSNumber *childNumber = @(child);
                if ([clientSet containsObject:childNumber]) {
                    stackingList[stackingCount++] = child;
                    [clientSet removeObject:childNumber];
                }
            }

            // Append any clients not present in the query tree (e.g., unmapped)
            if (stackingCount < size) {
                NSMutableSet *addedSet = [NSMutableSet setWithCapacity:stackingCount];
                for (uint32_t i = 0; i < stackingCount; i++) {
                    [addedSet addObject:@(stackingList[i])];
                }
                for (uint32_t i = 0; i < size; i++) {
                    NSNumber *clientNumber = @([connection clientList][i]);
                    if (![addedSet containsObject:clientNumber]) {
                        stackingList[stackingCount++] = [clientNumber unsignedIntValue];
                    }
                }
            }

            free(tree_reply);
        } else {
            // Fallback to client registration order if stacking can't be queried
            for (uint32_t i = 0; i < size; i++) {
                stackingList[stackingCount++] = [connection clientList][i];
            }
        }

        [self publishClientList:stackingList
                          count:stackingCount
                             as:EWMHClientListStacking
                       onWindow:rootWindow];
    } else {
        [self publishClientList:NULL count:0 as:EWMHClientListStacking onWindow:rootWindow];
    }

    rootWindow = nil;
}

- (void) updateNetActiveWindow:(XCBWindow*)aWindow
{
    [self updateNetActiveWindow:aWindow requestedByPager:NO];
}

- (void) updateNetActiveWindow:(XCBWindow*)aWindow requestedByPager:(BOOL)byPager
{
    // Pagers find windows by the frame's WM_NAME, so an activation can name
    // the frame; the active window is the application window in it.
    if ([aWindow isKindOfClass:[XCBFrame class]]) {
        XCBWindow *client = [(XCBFrame *)aWindow childWindowForKey:ClientWindow];
        if (client != nil) {
            aWindow = client;
        }
    }

    XCBWindow *rootWindow = [connection rootWindowForScreenNumber:0];
    xcb_window_t win = [aWindow window];
    const xcb_setup_t *setup = xcb_get_setup([connection connection]);
    switch (URSActiveWindowUpdateForFocus(win, [rootWindow window],
                                          setup->resource_id_base, setup->resource_id_mask)) {
    case URSActiveWindowKeep:
        return;
    case URSActiveWindowPublishNone:
        [self publishNoActiveWindow];
        return;
    case URSActiveWindowPublish:
        break;
    }

    [self changePropertiesForWindow:rootWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHActiveWindow
                           withType:XCB_ATOM_WINDOW
                         withFormat:32
                     withDataLength:1
                           withData:&win];

    /* A click on the desktop itself is reported by Workspace
       (_ACTIVATE_APPLICATION with its own PID), because the window manager
       does not see it. */
    BOOL isDesktop = [[aWindow windowType] isEqualToString:EWMHWMWindowTypeDesktop];
    if (URSActiveWindowMakesItsApplicationFrontmost(isDesktop, byPager)) {
        // Windows the WM does not frame have no cached pid
        u_int32_t pid = [aWindow pid];
        if (pid == 0 || pid == (u_int32_t)-1)
            pid = [self netWMPidForWindow:aWindow];
        if (pid != 0 && pid != (u_int32_t)-1)
            [self updateGershwinActiveAppForPid:(pid_t)pid];
    }
    lastActiveWindowId = win;

    rootWindow = nil;
}

- (void) updateGershwinActiveAppForPid:(pid_t)pid
{
    XCBWindow *rootWindow = [connection rootWindowForScreenNumber:0];
    uint32_t value = (uint32_t)pid;

    [self changePropertiesForWindow:rootWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:GershwinActiveApp
                           withType:XCB_ATOM_CARDINAL
                         withFormat:32
                     withDataLength:1
                           withData:&value];
    [connection flush];
    rootWindow = nil;
}

- (void) activateGershwinAppForPid:(pid_t)pid
{
    // The application's own window may have the focus already (Workspace
    // reporting a click on its desktop); it stays the active window
    XCBWindow *active = lastActiveWindowId != XCB_NONE
        ? [connection windowForXCBId:lastActiveWindowId] : nil;
    if (active && [self netWMPidForWindow:active] == (uint32_t)pid) {
        [self updateGershwinActiveAppForPid:pid];
        return;
    }

    // The application first: a client that reacts to the active window
    // going away reads the frontmost application right then.
    [self updateGershwinActiveAppForPid:pid];
    [self publishNoActiveWindow];
    [connection flush];
}

// None, as EWMH has it for no active window; clients read an empty property
// as garbage.
- (void) publishNoActiveWindow
{
    xcb_window_t none = XCB_NONE;
    [self changePropertiesForWindow:[connection rootWindowForScreenNumber:0]
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHActiveWindow
                           withType:XCB_ATOM_WINDOW
                         withFormat:32
                     withDataLength:1
                           withData:&none];
    lastActiveWindowId = XCB_NONE;
}

- (void) clearNetActiveWindowIfItIs:(xcb_window_t)window
{
    // The property on the root is what clients read, so it is what is
    // compared, not what this process last wrote.
    xcb_get_property_reply_t *reply = [self getProperty:EWMHActiveWindow
                                           propertyType:XCB_ATOM_WINDOW
                                              forWindow:[connection rootWindowForScreenNumber:0]
                                                 delete:NO
                                                 length:1];
    BOOL active = reply != NULL && reply->length > 0 &&
                  *(xcb_window_t *)xcb_get_property_value(reply) == window;
    free(reply);
    if (active) {
        [self publishNoActiveWindow];
    }
}

- (void) updateNetSupported:(NSArray*)atomsArray forRootWindow:(XCBWindow*)aRootWindow
{
    NSUInteger size = [atomsArray count];
    xcb_atom_t atomList[size];

    for (int i = 0; i < size; ++i)
        atomList[i] = [[atomsArray objectAtIndex:i] unsignedIntValue];

    [self changePropertiesForWindow:aRootWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHSupported
                           withType:XCB_ATOM_ATOM
                         withFormat:32 withDataLength:size
                           withData:atomList];
}

/* Write _GNUSTEP_FRAME_OFFSETS on the root window.  The GNUstep backend
 * reads this to determine how much frame decoration surrounds each window
 * style, so the top offset MUST match the real titlebar height.  The
 * property holds 15 styles x 4 (l,r,t,b) 16-bit values.  Missing one (or
 * leaving a stale value from a previous titlebar height) makes the backend
 * position content below the decoration, leaving a visible gap. */
- (void) updateGNUStepFrameOffsetsForRootWindow:(XCBWindow *)aRootWindow
{
    [self updateGNUStepFrameOffsetsForRootWindow:aRootWindow
                                compositorActive:URSActiveCompositor() != nil];
}

- (void) updateGNUStepFrameOffsetsForRootWindow:(XCBWindow *)aRootWindow
                               compositorActive:(BOOL)compositorActive
{
    if (!aRootWindow)
        return;

    TitleBarSettingsService *settings = [TitleBarSettingsService sharedInstance];
    uint16_t titleHeight = [settings heightDefined] ? [settings height] : [settings defaultHeight];

    /* 15 window styles x 4 offsets (l, r, t, b), 16-bit each, matching what
     * the GNUstep backend reads (XA_CARDINAL, format 16, 60 items). */
    uint16_t offsets[URSFrameOffsetStyles * 4];
    URSFrameOffsetsFill(offsets, titleHeight, [settings scaleFactor], compositorActive);

    replacePropertyIfChanged([connection connection], [aRootWindow window],
                             [atomService atomFromCachedAtomsWithKey:GNUStepFrameOffset],
                             XCB_ATOM_CARDINAL, 16, 60, offsets);
}

#pragma mark - EWMH Client Window Properties

/**
 * Set _NET_WM_DESKTOP on a window to specify which desktop it belongs to.
 * @param aWindow The window to modify
 * @param desktopIndex The desktop index (0-based), or 0xFFFFFFFF for all desktops
 */
- (void) setNetWmDesktopForWindow:(XCBWindow*)aWindow desktop:(uint32_t)desktopIndex
{
    if (!aWindow)
        return;

    [self changePropertiesForWindow:aWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHWMDesktop
                           withType:XCB_ATOM_CARDINAL
                         withFormat:32
                     withDataLength:1
                           withData:&desktopIndex];
}

/**
 * Set _NET_WM_ALLOWED_ACTIONS on a window to advertise which actions are supported.
 * For normal windows, this typically includes: MOVE, RESIZE, MINIMIZE, MAXIMIZE_HORZ,
 * MAXIMIZE_VERT, FULLSCREEN, CHANGE_DESKTOP, and CLOSE.
 */
- (void) setNetWmAllowedActionsForWindow:(XCBWindow*)aWindow
{
    if (!aWindow)
        return;

    // Standard set of actions supported for normal windows
    xcb_atom_t allowedActions[12];
    int actionCount = 0;

    // Get all the action atom values
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionMove] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionResize] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionMinimize] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionMaximizeHorz] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionMaximizeVert] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionFullscreen] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionChangeDesktop] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionClose] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionAbove] unsignedIntValue];
    allowedActions[actionCount++] = [[[atomService cachedAtoms] objectForKey:EWMHWMActionBelow] unsignedIntValue];

    [self changePropertiesForWindow:aWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHWMAllowedActions
                           withType:XCB_ATOM_ATOM
                         withFormat:32
                     withDataLength:actionCount
                           withData:allowedActions];
}

/**
 * Set _WINDOW_ID atom on a window to display its XCB window ID.
 * This makes it easy to identify windows with xprop.
 */
- (void) setWindowIdAtomForWindow:(XCBWindow*)aWindow
{
    if (!aWindow)
        return;

    xcb_window_t windowId = [aWindow window];
    static xcb_atom_t windowIdAtom = XCB_ATOM_NONE;

    if (windowIdAtom == XCB_ATOM_NONE)
    {
        static const char windowIdAtomName[] = "_WINDOW_ID";
        xcb_intern_atom_cookie_t cookie = xcb_intern_atom([connection connection],
                                                          0,
                                                          sizeof(windowIdAtomName) - 1,
                                                          windowIdAtomName);
        xcb_intern_atom_reply_t *reply = xcb_intern_atom_reply([connection connection],
                                                               cookie,
                                                               NULL);

        if (!reply)
            return;

        windowIdAtom = reply->atom;
        free(reply);
    }

    xcb_change_property([connection connection],
                        XCB_PROP_MODE_REPLACE,
                        windowId,
                        windowIdAtom,
                        XCB_ATOM_CARDINAL,
                        32,
                        1,
                        &windowId);
}

#pragma mark - Property Synchronization Between Client and Frame Windows

/**
 * Check if a property should be excluded from frame window synchronization.
 * Uses a blacklist approach - properties NOT in this list will be copied.
 * 
 * @param propertyAtom The atom ID of the property to check
 * @param propertyNameStr The property name string for logging
 * @return YES if property should be EXCLUDED from copying, NO if it should be copied
 */
- (BOOL) shouldExcludePropertyFromFrameSync:(xcb_atom_t)propertyAtom
                               propertyName:(NSString*)propertyNameStr
{
    (void)propertyAtom;
    // These properties should NOT be copied to frame window:
    // - We explicitly manage these ourselves
    // - These are client-window-specific
    // - These are implementation details
    
    static NSSet *excludedProperties = nil;
    if (excludedProperties == nil)
    {
        excludedProperties = [NSSet setWithObjects:
            // Explicitly managed by WM - don't copy
            @"_NET_WM_DESKTOP",
            @"_NET_WM_ALLOWED_ACTIONS",
            @"_WINDOW_ID",
            @"_NET_WM_STATE",              // We manage state transitions
            @"_NET_FRAME_EXTENTS",         // WM-specific frame info
            
            // Client-window-specific - shouldn't go on frame
            @"_NET_WM_SYNC_REQUEST_COUNTER",
            @"_NET_WM_SYNC_REQUEST",
            @"WM_STATE",                   // Window state - client-specific
            // ICCCM 4.1.2.5: WM_CLASS names the application instance/class
            // of a top-level client window, for tools that enumerate an
            // app's windows (session managers, xdotool/wmctrl -class
            // lookups). The frame is not that application window; copying
            // WM_CLASS onto it makes every managed window look like two
            // windows of the same class to such a tool, and the frame's
            // geometry includes the titlebar the client's own does not -
            // a query that resolves the frame instead of the client lands
            // on the titlebar and reports the WM's own arrow cursor as if
            // it were the client's.
            @"WM_CLASS",
            @"WM_CLIENT_MACHINE",
            @"WM_WINDOW_ROLE",             // Client window role
            @"WM_NORMAL_HINTS",            // Size hints - client-specific
            @"WM_HINTS",                   // Client hints
            @"WM_PROTOCOLS",               // Client protocols list
            @"_MOTIF_WM_HINTS",            // Motif hints
            @"_NET_WM_USER_TIME",          // User interaction time
            @"_NET_WM_USER_TIME_WINDOW",   // User time window
            @"_NET_WM_ICON_GEOMETRY",      // Icon geometry - typically manager-managed
            @"_NET_WM_BYPASS_COMPOSITOR",  // Compositor bypass - client-specific
            
            // GNUstep internal
            @"_GNUSTEP_WM_MINIATURIZE_WINDOW",
            @"_GNUSTEP_WM_HIDE_APP",
            @"_GNUSTEP_WM_ATTR",
            @"_GNUSTEP_TITLEBAR_STATE",
            @"_GNUSTEP_FRAME_OFFSETS",
            
            // Xdnd drag-drop - client-specific
            @"XdndAware",
            
            // KDE/DBus - client-specific
            @"_KDE_NET_WM_APPMENU_OBJECT_PATH",
            @"_KDE_NET_WM_APPMENU_SERVICE_NAME",
            @"_KDE_NET_WM_FRAME_STRUT",
            
            // Startup
            @"_NET_STARTUP_ID",
            
            nil];
    }
    
    if (propertyNameStr && [excludedProperties containsObject:propertyNameStr])
    {
        return YES;  // Should exclude
    }
    
    return NO;  // Should include (copy to frame)
}

/**
 * Synchronize all client window properties to the frame window (except blacklisted ones).
 * This uses a blacklist approach: copies all properties from client to frame EXCEPT those
 * explicitly excluded. This ensures complete property consistency and handles future properties
 * without code changes.
 * 
 * Properties that are blacklisted (NOT copied):
 * - WM-managed properties (_NET_WM_DESKTOP, _NET_WM_ALLOWED_ACTIONS, etc.)
 * - Client-window-specific internals (WM_STATE, WM_NORMAL_HINTS, etc.)
 * - Protocol and capability lists (WM_PROTOCOLS, XdndAware, etc.)
 * - D-Bus/KDE service properties
 */
- (void) syncCriticalClientPropertiesToFrameWindow:(XCBWindow*)clientWindow
{
    if (!clientWindow)
        return;
    
    XCBWindow *frameWindow = [clientWindow parentWindow];
    if (!frameWindow)
    {
        NSLog(@"[EWMH] syncCriticalClientPropertiesToFrameWindow: No parent frame window found for client %u", [clientWindow window]);
        return;
    }
    
    xcb_connection_t *conn = [connection connection];
    xcb_window_t clientWindowId = [clientWindow window];
    xcb_window_t frameWindowId = [frameWindow window];
    
    // Query the window tree to get all properties on the client window
    xcb_list_properties_cookie_t propCookie = xcb_list_properties(conn, clientWindowId);
    xcb_generic_error_t *error = NULL;
    xcb_list_properties_reply_t *propReply = xcb_list_properties_reply(conn, propCookie, &error);
    
    if (!propReply)
    {
        if (error)
        {
            NSLog(@"[EWMH] Error querying properties for client window %u (error code: %d)", clientWindowId, error->error_code);
            free(error);
        }
        else
        {
            NSLog(@"[EWMH] Failed to query properties for client window %u", clientWindowId);
        }
        return;
    }
    
    xcb_atom_t *clientAtoms = xcb_list_properties_atoms(propReply);
    int atomCount = xcb_list_properties_atoms_length(propReply);
    
    // Iterate through all properties on the client window
    for (int i = 0; i < atomCount; i++)
    {
        xcb_atom_t propAtom = clientAtoms[i];
        
        // Get property name for blacklist check
        xcb_get_atom_name_cookie_t nameCookie = xcb_get_atom_name(conn, propAtom);
        xcb_generic_error_t *nameError = NULL;
        xcb_get_atom_name_reply_t *nameReply = xcb_get_atom_name_reply(conn, nameCookie, &nameError);
        
        NSString *propName = nil;
        if (nameReply)
        {
            char *nameStr = xcb_get_atom_name_name(nameReply);
            int nameLen = xcb_get_atom_name_name_length(nameReply);
            propName = [NSString stringWithCString:nameStr length:nameLen];
        }
        else if (nameError)
        {
            free(nameError);
        }
        
        // Check blacklist
        if ([self shouldExcludePropertyFromFrameSync:propAtom propertyName:propName])
        {
            if (nameReply)
                free(nameReply);
            continue;
        }
        
        // Read the property value from client window
        xcb_get_property_cookie_t readCookie = xcb_get_property_unchecked(conn,
                                                                          0,
                                                                          clientWindowId,
                                                                          propAtom,
                                                                          XCB_ATOM_ANY,
                                                                          0,
                                                                          UINT32_MAX);
        
        xcb_generic_error_t *readError = NULL;
        xcb_get_property_reply_t *readReply = xcb_get_property_reply(conn, readCookie, &readError);
        
        if (!readReply)
        {
            if (readError)
            {
                NSLog(@"[EWMH] Error reading property %@ (error code: %d)", propName ? propName : @"(unknown)", readError->error_code);
                free(readError);
            }
            if (nameReply)
                free(nameReply);
            continue;
        }
        
        if (readReply->length == 0 || readReply->type == XCB_ATOM_NONE)
        {
            free(readReply);
            if (nameReply)
                free(nameReply);
            continue;
        }
        
        // Extract property data
        void *propertyData = xcb_get_property_value(readReply);
        uint32_t dataLength = xcb_get_property_value_length(readReply);
        uint8_t format = readReply->format;
        
        if (!propertyData || dataLength == 0)
        {
            free(readReply);
            if (nameReply)
                free(nameReply);
            continue;
        }
        
        // Convert format (bits) to number of items based on item size
        uint32_t itemCount = 0;
        if (format == 8)
            itemCount = dataLength;
        else if (format == 16)
            itemCount = dataLength / 2;
        else if (format == 32)
            itemCount = dataLength / 4;
        
        // Write property to frame window
        xcb_change_property(conn,
                            XCB_PROP_MODE_REPLACE,
                            frameWindowId,
                            propAtom,
                            readReply->type,
                            format,
                            itemCount,
                            propertyData);
        
        free(readReply);
        if (nameReply)
            free(nameReply);
    }
    
    free(propReply);
}

/**
 * Initialize all standard EWMH atoms on a newly mapped client window.
 * This ensures the window is fully EWMH-compliant from creation.
 * Sets: _NET_WM_DESKTOP, _NET_WM_ALLOWED_ACTIONS, _WINDOW_ID, and ensures other critical atoms are present.
 * 
 * Also applies atoms to the parent frame window so that interactive xprop clicking
 * on any part of the window (frame or client) will display the EWMH properties.
 * Additionally, copies critical client window properties (_NET_WM_NAME, _NET_WM_ICON, etc.)
 * from the client to frame window to maintain window property consistency.
 * WM_CLASS is excluded from this copy (shouldExcludePropertyFromFrameSync): it is
 * the ICCCM identity of the application's own top-level window, and a tool that
 * enumerates windows by WM_CLASS must find only the client, not the frame too.
 */
- (void) initializeClientWindowAtomsForWindow:(XCBWindow*)aWindow
{
    if (!aWindow)
        return;

    // Set _NET_WM_DESKTOP to 0 (first desktop/workspace)
    [self setNetWmDesktopForWindow:aWindow desktop:0];
    
    // Set _NET_WM_ALLOWED_ACTIONS with standard set of supported actions
    [self setNetWmAllowedActionsForWindow:aWindow];
    
    // Set _WINDOW_ID to display the XCB window ID
    [self setWindowIdAtomForWindow:aWindow];
    
    // Also set atoms on parent frame window so xprop clicking on frame shows atoms too
    XCBWindow *parentWindow = [aWindow parentWindow];
    if (parentWindow)
    {
        [self setNetWmDesktopForWindow:parentWindow desktop:0];
        [self setNetWmAllowedActionsForWindow:parentWindow];
        [self setWindowIdAtomForWindow:parentWindow];
        
        // Synchronize critical client properties to frame window
        // This ensures frame and client have consistent EWMH/ICCCM atoms
        [self syncCriticalClientPropertiesToFrameWindow:aWindow];
    }
}

#pragma mark - ICCCM/EWMH Strut and Workarea Support

- (BOOL) readStrutForWindow:(XCBWindow*)aWindow strut:(uint32_t[4])outStrut
{
    if (!aWindow) {
        return NO;
    }
    
    // Read _NET_WM_STRUT property (4 cardinals: left, right, top, bottom)
    void *reply = [self getProperty:EWMHWMStrut
                       propertyType:XCB_ATOM_CARDINAL
                          forWindow:aWindow
                             delete:NO
                             length:4];
    
    if (!reply) {
        return NO;
    }
    
    xcb_get_property_reply_t *propReply = (xcb_get_property_reply_t *)reply;
    
    if (propReply->type == XCB_ATOM_NONE || propReply->length < 4) {
        free(reply);
        return NO;
    }
    
    uint32_t *values = (uint32_t *)xcb_get_property_value(propReply);
    outStrut[0] = values[0]; // left
    outStrut[1] = values[1]; // right
    outStrut[2] = values[2]; // top
    outStrut[3] = values[3]; // bottom
    
    free(reply);
    return YES;
}

- (BOOL) readStrutPartialForWindow:(XCBWindow*)aWindow strut:(uint32_t[12])outStrut
{
    if (!aWindow) {
        return NO;
    }
    
    // Read _NET_WM_STRUT_PARTIAL property (12 cardinals)
    // left, right, top, bottom, 
    // left_start_y, left_end_y, right_start_y, right_end_y,
    // top_start_x, top_end_x, bottom_start_x, bottom_end_x
    void *reply = [self getProperty:EWMHWMStrutPartial
                       propertyType:XCB_ATOM_CARDINAL
                          forWindow:aWindow
                             delete:NO
                             length:12];
    
    if (!reply) {
        return NO;
    }
    
    xcb_get_property_reply_t *propReply = (xcb_get_property_reply_t *)reply;
    
    if (propReply->type == XCB_ATOM_NONE || propReply->length < 12) {
        free(reply);
        return NO;
    }
    
    uint32_t *values = (uint32_t *)xcb_get_property_value(propReply);
    for (int i = 0; i < 12; i++) {
        outStrut[i] = values[i];
    }
    
    free(reply);
    return YES;
}

- (void) updateWorkareaForRootWindow:(XCBWindow*)rootWindow 
                                   x:(int32_t)x 
                                   y:(int32_t)y 
                               width:(uint32_t)width 
                              height:(uint32_t)height
{
    if (!rootWindow) {
        NSLog(@"[EWMH] Cannot update workarea: no root window");
        return;
    }
    
    int32_t currentX = 0;
    int32_t currentY = 0;
    uint32_t currentWidth = 0;
    uint32_t currentHeight = 0;
    BOOL haveCurrent = [self readWorkareaForRootWindow:rootWindow
                                                   x:&currentX
                                                   y:&currentY
                                               width:&currentWidth
                                              height:&currentHeight];
    if (haveCurrent && currentX == x && currentY == y && currentWidth == width && currentHeight == height) {
        return;
    }

    // _NET_WORKAREA is an array of 4 CARDINALs per desktop: x, y, width, height
    // For now we support a single desktop
    uint32_t workarea[4] = { (uint32_t)x, (uint32_t)y, width, height };
    
    //NSLog(@"[EWMH] Setting _NET_WORKAREA: x=%d, y=%d, width=%u, height=%u", x, y, width, height);
    
    [self changePropertiesForWindow:rootWindow
                           withMode:XCB_PROP_MODE_REPLACE
                       withProperty:EWMHWorkarea
                           withType:XCB_ATOM_CARDINAL
                         withFormat:32
                     withDataLength:4
                           withData:workarea];
}

- (BOOL) isWindowTypeDock:(XCBWindow*)aWindow
{
    if (!aWindow) {
        return NO;
    }
    
    void *reply = [self getProperty:EWMHWMWindowType
                       propertyType:XCB_ATOM_ATOM
                          forWindow:aWindow
                             delete:NO
                             length:UINT32_MAX];
    
    if (!reply) {
        return NO;
    }
    
    xcb_get_property_reply_t *propReply = (xcb_get_property_reply_t *)reply;
    
    if (propReply->type == XCB_ATOM_NONE || propReply->length == 0) {
        free(reply);
        return NO;
    }
    
    xcb_atom_t *typeAtoms = (xcb_atom_t *)xcb_get_property_value(propReply);
    xcb_atom_t dockAtom = [atomService atomFromCachedAtomsWithKey:EWMHWMWindowTypeDock];
    
    BOOL isDock = NO;
    for (uint32_t i = 0; i < propReply->length; i++) {
        if (typeAtoms[i] == dockAtom) {
            isDock = YES;
            break;
        }
    }
    
    free(reply);
    return isDock;
}

- (BOOL) readWorkareaForRootWindow:(XCBWindow*)rootWindow x:(int32_t*)outX y:(int32_t*)outY width:(uint32_t*)outWidth height:(uint32_t*)outHeight
{
    if (!rootWindow) {
        return NO;
    }
    
    // Read _NET_WORKAREA property (4 cardinals per desktop: x, y, width, height)
    void *reply = [self getProperty:EWMHWorkarea
                       propertyType:XCB_ATOM_CARDINAL
                          forWindow:rootWindow
                             delete:NO
                             length:4];
    
    if (!reply) {
        return NO;
    }
    
    xcb_get_property_reply_t *propReply = (xcb_get_property_reply_t *)reply;
    
    if (propReply->type == XCB_ATOM_NONE || propReply->length < 4) {
        free(reply);
        return NO;
    }
    
    uint32_t *values = (uint32_t *)xcb_get_property_value(propReply);
    if (outX) *outX = (int32_t)values[0];
    if (outY) *outY = (int32_t)values[1];
    if (outWidth) *outWidth = values[2];
    if (outHeight) *outHeight = values[3];
    
    free(reply);
    return YES;
}


-(void)dealloc
{
    EWMHSupported = nil;
    EWMHClientList = nil;
    EWMHClientListStacking = nil;
    EWMHNumberOfDesktops = nil;
    EWMHDesktopGeometry = nil;
    EWMHDesktopViewport = nil;
    EWMHCurrentDesktop = nil;
    EWMHDesktopNames = nil;
    EWMHActiveWindow = nil;
    EWMHWorkarea = nil;
    EWMHSupportingWMCheck = nil;
    EWMHVirtualRoots = nil;
    EWMHDesktopLayout = nil;
    EWMHShowingDesktop = nil;

    // Root Window Messages
    EWMHCloseWindow = nil;
    EWMHMoveresizeWindow = nil;
    EWMHWMMoveresize = nil;
    EWMHRestackWindow = nil;
    EWMHRequestFrameExtents = nil;

    // Application window properties
    EWMHWMName = nil;
    EWMHWMVisibleName = nil;
    EWMHWMIconName = nil;
    EWMHWMVisibleIconName = nil;
    EWMHWMDesktop = nil;
    EWMHWMWindowType = nil;
    EWMHWMState = nil;
    EWMHWMAllowedActions = nil;
    EWMHWMStrut = nil;
    EWMHWMStrutPartial = nil;
    EWMHWMIconGeometry = nil;
    EWMHWMIcon = nil;
    EWMHWMPid = nil;
    EWMHWMHandledIcons = nil;
    EWMHWMUserTime = nil;
    EWMHWMUserTimeWindow = nil;
    EWMHWMFrameExtents = nil;

    // The window types (used with EWMH_WMWindowType)
    EWMHWMWindowTypeDesktop = nil;
    EWMHWMWindowTypeDock = nil;
    EWMHWMWindowTypeToolbar = nil;
    EWMHWMWindowTypeMenu = nil;
    EWMHWMWindowTypeUtility = nil;
    EWMHWMWindowTypeSplash = nil;
    EWMHWMWindowTypeDialog = nil;
    EWMHWMWindowTypeDropdownMenu = nil;
    EWMHWMWindowTypePopupMenu = nil;

    EWMHWMWindowTypeTooltip = nil;
    EWMHWMWindowTypeNotification = nil;
    EWMHWMWindowTypeCombo = nil;
    EWMHWMWindowTypeDnd = nil;

    EWMHWMWindowTypeNormal = nil;

    // The application window states (used with EWMH_WMWindowState)
    EWMHWMStateModal = nil;
    EWMHWMStateSticky = nil;
    EWMHWMStateMaximizedVert = nil;
    EWMHWMStateMaximizedHorz = nil;
    EWMHWMStateShaded = nil;
    EWMHWMStateSkipTaskbar = nil;
    EWMHWMStateSkipPager = nil;
    EWMHWMStateHidden = nil;
    EWMHWMStateFullscreen = nil;
    EWMHWMStateAbove = nil;
    EWMHWMStateBelow = nil;
    EWMHWMStateDemandsAttention = nil;

    // The application window allowed actions (used with EWMH_WMAllowedActions)
    EWMHWMActionMove = nil;
    EWMHWMActionResize = nil;
    EWMHWMActionMinimize = nil;
    EWMHWMActionShade = nil;
    EWMHWMActionStick = nil;
    EWMHWMActionMaximizeHorz = nil;
    EWMHWMActionMaximizeVert = nil;
    EWMHWMActionFullscreen = nil;
    EWMHWMActionChangeDesktop = nil;
    EWMHWMActionClose = nil;
    EWMHWMActionAbove = nil;
    EWMHWMActionBelow = nil;

    // Window Manager Protocols
    EWMHWMPing = nil;
    EWMHWMSyncRequest = nil;
    EWMHWMFullscreenMonitors = nil;

    // Other properties
    EWMHWMFullPlacement = nil;
    UTF8_STRING = nil;
    MANAGER = nil;
    KdeNetWFrameStrut = nil;
    MotifWMHints = nil;
    GershwinActiveApp = nil;

    //GNUStep properties

    GNUStepMiniaturizeWindow = nil;
    GNUStepHideApp = nil;
    GNUStepFrameOffset = nil;
    GNUStepWmAttr = nil;
    GNUStepTitleBarState = nil;

    // added properties

    EWMHStartupId = nil;
    EWMHFrameExtents = nil;
    EWMHStrutPartial = nil;
    EWMHVisibleIconName = nil;
    WindowId = nil;

    atoms = nil;
    connection = nil;
    atomService = nil;
}

@end
