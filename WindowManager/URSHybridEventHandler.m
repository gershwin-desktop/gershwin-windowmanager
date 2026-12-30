//
//  URSHybridEventHandler.m
//  uroswm - Event Coordinator
//
//  Created by Alessandro Sangiuliano on 22/06/20.
//  Copyright (c) 2020 Alessandro Sangiuliano. All rights reserved.
//
//  Coordinator: owns the XCB event loop and dispatches to single-responsibility
//  managers (focus, keyboard, workarea, titlebar, snapping menu).
//

#import "URSHybridEventHandler.h"
#import "URSDrawerController.h"
#import "URSPopoverController.h"
#import "URSDisplayController.h"
#import "URSSnapZone.h"
#import <unistd.h>
#import <fcntl.h>
#import <errno.h>
#import <string.h>
#import "URSProfiler.h"
#import "URSQueuedEvents.h"
#import "URSSequenceWatch.h"
#import "xcb/services/TitleBarSettingsService.h"
#import <GNUstepGUI/GSTheme.h>

/* Eau theme's live scale-factor cache reset (implemented by the theme), and
 * the titlebar height it wants at the current scale. */
@interface GSTheme (EauScaleFactor)
- (void)invalidateScaleFactorCache;
- (float)titlebarHeight;
@end

/* Class extension for private ivars */
@interface URSHybridEventHandler () {
@public
  xcb_window_t _spatialPathClientWindow;
}
@end
#import "XCBScreen.h"
#import "XCBQueryTreeReply.h"
#import "XCBAttributesReply.h"
#import <xcb/xcb.h>
#import <xcb/shape.h>
#import <xcb/xcb_icccm.h>
#import <xcb/xcb_aux.h>
#import <xcb/damage.h>
#import <xcb/present.h>
#import "URSOutputScales.h"
#import "URSPointerCursor.h"
#import <xcb/randr.h>
#import <xcb/xproto.h>
#import <X11/keysym.h>
#import "EWMHService.h"
#import "XCBAtomService.h"
#import "ICCCMService.h"
#import "XCBFrame.h"
#import "URSThemeIntegration.h"
#import "URSWorkspaceIsolation.h"
#import <GNUstepGUI/GSServicesManager.h>
#import "GSThemeTitleBar.h"
#import "URSWindowSwitcher.h"
#import "URSWindowFlowController.h"
#ifdef __GLIBC__
#include <malloc.h>
#endif

@interface URSHybridEventHandler () <URSXCBEventProcessing>
// Read end of the pipe a termination signal writes to; -1 while unset.
@property (assign, nonatomic) int terminationReadFD;
// Set once -cleanupBeforeExit has given the screen back.
@property (assign, nonatomic) BOOL cleanedUpBeforeExit;
@end

@implementation URSHybridEventHandler

/* Last seen GSScaleFactor, used to detect changes while polling. */
static CGFloat WMLastScaleFactor = 1.0;

- (void)startScaleFactorMonitoring
{
  /* Seed with the current factor so the first poll doesn't trigger a spurious
   * re-frame of freshly-decorated windows at startup. */
  [[NSUserDefaults standardUserDefaults] synchronize];
  WMLastScaleFactor = [[NSUserDefaults standardUserDefaults] floatForKey:@"GSScaleFactor"];
  if (WMLastScaleFactor == 0.0)
    WMLastScaleFactor = 1.0;

  [NSTimer scheduledTimerWithTimeInterval: 1.0
                                   target: self
                                 selector: @selector(checkScaleFactor:)
                                 userInfo: nil
                                  repeats: YES];
}

- (void)checkScaleFactor:(NSTimer *)timer
{
  [[NSUserDefaults standardUserDefaults] synchronize];

  CGFloat factor = [[NSUserDefaults standardUserDefaults] floatForKey:@"GSScaleFactor"];
  if (factor == 0.0)
    factor = 1.0;

  if (factor == WMLastScaleFactor)
    {
      return;
    }

  WMLastScaleFactor = factor;
  [self applyScaleFactor:factor];
}

/* Offsets before the check: the backend reads the offsets as soon as it sees
 * the check property. */
- (void)publishRootWindowProperties
{
  XCBWindow *rootWin = [[[self.connection screens] objectAtIndex:0] rootWindow];
  EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:[self connection]];
  [ewmhService updateGNUStepFrameOffsetsForRootWindow:rootWin];
  [ewmhService putPropertiesForRootWindow:rootWin andWmWindow:[self selectionManagerWindow]];
  [[self connection] flush];
}

- (void)startPropertyReassertion
{
  [NSTimer scheduledTimerWithTimeInterval: 5.0
                                   target: self
                                 selector: @selector(publishRootWindowProperties)
                                 userInfo: nil
                                  repeats: YES];
}

- (void)applyScaleFactor:(CGFloat)factor
{
  [[TitleBarSettingsService sharedInstance] setScaleFactor:factor];
  [self redecorateManagedWindows];
  /* The frames got their cursors above; the root window and the
   * Xcursor.size that applications which are not GNUstep read are not
   * frames. */
  [[URSPointerCursor sharedPointerCursor] outputScalesChanged];
}

/* The theme was switched under the running window manager.  Every number the
 * decorations are built from comes from the theme, so the whole set has to be
 * read again: the window manager keeps the frames it already has, and without
 * this they would go on being drawn by the theme that has gone until each of
 * them happens to be re-rendered for another reason. */
- (void)themeDidActivate:(NSNotification *)notification
{
  (void)notification;
  [URSThemeIntegration themeDidChange];
  [self redecorateManagedWindows];
}

/* Re-read every decoration metric from the theme and apply it to the windows
 * that are already framed.  Shared by the scale factor and the theme change,
 * which need exactly the same work: the scale factor is written into the
 * settings first, the theme change drops the render caches first. */
- (void)redecorateManagedWindows
{
  TitleBarSettingsService *settings = [TitleBarSettingsService sharedInstance];
  GSTheme *theme = [GSTheme theme];
  CGFloat factor = [settings scaleFactor];

  /* Titlebar drawing constants cache the scale factor; invalidate so the
   * next render uses the new value. */
  [URSThemeIntegration invalidateScaleFactorCache];

  /* The Eau theme's own decoration metrics (buttons, corners) cache the
   * factor too; reset them so the re-render below uses the new scale. */
  if ([theme respondsToSelector: @selector(invalidateScaleFactorCache)])
    [theme invalidateScaleFactorCache];

  /* The theme owns the titlebar height, and it need not be the factor times
   * the base height: a title bar drawn as pixel art keeps its rows whole
   * instead of following a fractional factor. */
  [settings setHeight:[theme respondsToSelector: @selector(titlebarHeight)]
                      ? (uint16_t)[theme titlebarHeight]
                      : (uint16_t)(22 * factor)];

  /* Keep the root _GNUSTEP_FRAME_OFFSETS in sync with the new titlebar
   * height so the GNUstep backend positions content flush below it. */
  XCBWindow *rootWin = [[[self.connection screens] objectAtIndex:0] rootWindow];
  EWMHService *ewmh = [EWMHService sharedInstanceWithConnection:self.connection];
  [ewmh updateGNUStepFrameOffsetsForRootWindow:rootWin];

  /* Re-frame every managed window so its titlebar height and frame inset
   * follow the new metrics.  reframeForDecorationChange self-guards (only
   * acts on frame-parented windows). */
  NSDictionary *windows = [self.connection windowsMap];
  for (XCBWindow *win in [windows allValues])
    {
      [win reframeForDecorationChange];
    }

  /* A theme that cannot draw per monitor turns the per-monitor factors off,
   * one that can turns them on. */
  [self updateFramesForOutputScales];

  /* Only a frame whose factor changed went through the whole of it above; all
   * the others changed size just the same, and the clients place themselves
   * by the extents. */
  for (XCBWindow *win in [[self.connection windowsMap] allValues])
    {
      if ([win isKindOfClass: [XCBFrame class]])
        {
          [(XCBFrame *)win decorationGeometryChanged];
        }
    }

  /* Re-render all titlebars with the new metrics. */
  xcb_window_t focusedId = self.focusManager.lastFocusedWindowId;
  [URSThemeIntegration refreshAllTitlebarsWithFocusedWindow:focusedId];
}

@synthesize connection;
@synthesize selectionManagerWindow;
@synthesize xcbEventsIntegrated;
@synthesize queuedEvents;
@synthesize nsRunLoopActive;
@synthesize eventCount;
@synthesize windowSwitcher;
@synthesize compositingManager;
@synthesize compositingRequested;
@synthesize focusManager;
@synthesize keyboardManager;
@synthesize workareaManager;
@synthesize titlebarController;
@synthesize snappingMenuController;
@synthesize randrEventBase = _randrEventBase;

#pragma mark - Initialization

- (id)init
{
    self = [super init];

    if (self == nil) {
        NSLog(@"Unable to init URSHybridEventHandler...");
        return nil;
    }

    // Initialize event tracking
    self.xcbEventsIntegrated = NO;
    self.nsRunLoopActive = NO;
    self.eventCount = 0;
    _randrEventBase = 0;
    // No pipe yet, and never the fd 0 the property would default to.
    _terminationReadFD = -1;

    // Initialize XCB connection
    connection = [XCBConnection sharedConnectionAsWindowManager:YES];
    
    // Initialize spatial path tracking
    _spatialPathClientWindow = XCB_NONE;

    // Initialize window switcher
    self.windowSwitcher = [URSWindowSwitcher sharedSwitcherWithConnection:connection];

    // --- Create single-responsibility managers ---
    self.focusManager = [[URSFocusManager alloc] initWithConnection:connection
                                                    selectionWindow:nil]; // set after registerAsWindowManager
    self.keyboardManager = [[URSKeyboardManager alloc] initWithConnection:connection
                                                          windowSwitcher:self.windowSwitcher];
    self.keyboardManager.focusManager = self.focusManager;
    self.keyboardManager.eventProcessor = self;
    self.windowSwitcher.focusManager = self.focusManager;
    self.workareaManager = [[URSWorkareaManager alloc] initWithConnection:connection];
    self.titlebarController = [[URSTitlebarController alloc] initWithConnection:connection];
    self.titlebarController.workareaManager = self.workareaManager;
    // Maximize, fullscreen and snapping in the xcb layer fill the window's
    // own monitor.
    connection.monitorAreas = self.workareaManager;
    self.titlebarController.focusManager = self.focusManager;
    URSWindowSnapObserveChanges();
    self.snappingMenuController = [[URSSnappingMenuController alloc] initWithConnection:connection];
    self.overviewController = [[URSOverviewController alloc] initWithConnection:connection
                                                                    focusManager:self.focusManager
                                                                  windowSwitcher:self.windowSwitcher];
    self.windowSwitcher.flowController = [[URSWindowFlowController alloc] initWithConnection:connection
                                                                               windowSwitcher:self.windowSwitcher];
    self.showDesktopController = [[URSShowDesktopController alloc] initWithConnection:connection
                                                                         focusManager:self.focusManager
                                                                       windowSwitcher:self.windowSwitcher
                                                                      workareaManager:self.workareaManager];
    self.flipSideController = [[URSFlipSideController alloc] initWithConnection:connection];
    self.liveMiniatureController = [[URSLiveMiniatureController alloc] initWithConnection:connection];
    self.liveMiniatureController.focusManager = self.focusManager;
    connection.liveMiniatures = self.liveMiniatureController;
    self.sheetController = [[URSSheetController alloc] initWithConnection:connection];
    // A sheet of the terminal on a window's back hangs from that window.
    self.sheetController.host = self.flipSideController;
    connection.closeRequestRouter = self;
    self.attachmentControllers = @[ self.sheetController,
                                    [[URSDrawerController alloc] initWithConnection:connection],
                                    [[URSPopoverController alloc] initWithConnection:connection],
                                    self.flipSideController ];
    self.windowSwitcher.attachmentControllers = self.attachmentControllers;
    self.snappingMenuController.flipSideController = self.flipSideController;
    self.flipSideController.framer = self;

    // Check if compositing was requested via command-line
    self.compositingRequested = [[NSUserDefaults standardUserDefaults] 
                                  boolForKey:@"URSCompositingEnabled"];
    
    if (self.compositingRequested) {
        //NSLog(@"[WindowManager] Compositing requested - will attempt to initialize");
    } else {
        //NSLog(@"[WindowManager] Compositing disabled - using direct rendering");
    }

    return self;
}

#pragma mark - NSApplicationDelegate Methods

- (void)applicationWillFinishLaunching:(NSNotification *)notification
{
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
    // Mark NSRunLoop as active
    self.nsRunLoopActive = YES;

    // The services port exists from here on, and nothing in the event handler
    // may ever block on the desktop.
    URSStopContactingWorkspaceApplication([[GSServicesManager manager] port]);

    // React live to GSScaleFactor changes like Menu.app does.
    [self startScaleFactorMonitoring];

    // Register as window manager
    BOOL registered = [self registerAsWindowManager];
    if (!registered) {
        NSLog(@"[WindowManager] Failed to register as WM; terminating");
        [NSApp terminate:nil];
        return;
    }

    // Wire selectionManagerWindow into the focus manager now that it exists
    self.focusManager.selectionManagerWindow = self.selectionManagerWindow;

    // Initialize compositing if requested
    if (self.compositingRequested) {
        [self initializeCompositing];
        self.titlebarController.compositingManager = self.compositingManager;
        self.overviewController.compositingManager = self.compositingManager;
        self.windowSwitcher.flowController.compositingManager = self.compositingManager;
        self.showDesktopController.compositingManager = self.compositingManager;
        self.liveMiniatureController.compositingManager = self.compositingManager;
        for (URSAttachmentController *attachments in self.attachmentControllers) {
            attachments.compositingManager = self.compositingManager;
        }
        NSArray *attachmentControllers = self.attachmentControllers;
        self.compositingManager.attachedWindowParent = ^xcb_window_t(xcb_window_t window) {
            for (URSAttachmentController *attachments in attachmentControllers) {
                xcb_window_t client = [attachments parentOfWindow:window];
                if (client != XCB_NONE) {
                    XCBFrame *frame = [attachments frameOfClient:client];
                    return frame ? [frame window] : XCB_NONE;
                }
            }
            return XCB_NONE;
        };
        self.wobblyWindowsController = [[URSWobblyWindowsController alloc] init];
        self.wobblyWindowsController.compositingManager = self.compositingManager;
        __weak URSHybridEventHandler *weakSelf = self;
        self.wobblyWindowsController.attachedWindowsOfFrame = ^NSArray<NSNumber *> *(xcb_window_t frame) {
            return [weakSelf attachedWindowsOfWindow:frame];
        };
    }

    /* Only now is it known whether clients are framed flush (compositor
     * active) or with a 1 px border; this corrects the offsets published at
     * registration if the compositor was asked for but did not start. */
    [self publishRootWindowProperties];

    // Periodically re-publish root _NET_SUPPORTING_WM_CHECK and _GNUSTEP_FRAME_OFFSETS
    // so they persist even if clobbered by other components (e.g. Menu's Global Menu
    // window overwriting root's check property).
    [self startPropertyReassertion];

    /* Follow the theme the user picks while the session runs.  GSTheme posts
     * this in every process that adopts the new theme, this one included. */
    [[NSNotificationCenter defaultCenter] addObserver: self
                                             selector: @selector(themeDidActivate:)
                                                 name: GSThemeDidActivateNotification
                                               object: nil];

    /* Windows already on screen are framed for the monitor they are on, so
     * the monitors' factors must be known before; setupRANDR below reads
     * them again once it watches for changes. */
    [[URSOutputScales sharedScales] reloadWithConnection:connection];

    // Decorate any existing windows already on screen
    [self decorateExistingWindowsOnStartup];
    [self.compositingManager releasePaintingWhenSettled];

    // Setup XCB event integration with NSRunLoop
    [self setupXCBEventIntegration];

    // Setup RANDR screen-change monitoring (always, independent of compositing)
    [self setupRANDR];

    // Setup keyboard grabbing for Alt-Tab
    [self.keyboardManager setupKeyboardGrabbing];
    [self.overviewController setUp];
    [self.showDesktopController setUp];

    /* Loading the desktop background and decorating every window go
       through tens of megabytes that are freed again, some of them only
       when the launch autorelease pool drains after this method; the heap
       is trimmed on the next pass of the run loop. */
    [self performSelector:@selector(releaseFreedHeapMemory)
               withObject:nil
               afterDelay:0];
}

- (void)releaseFreedHeapMemory
{
#ifdef __GLIBC__
    /* glibc gives memory back only from the top of the heap, so the freed
       pages below a surviving object stay resident for the life of the
       process.  The allocators of the BSDs return such pages on their own. */
    malloc_trim(0);
#endif
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender
{
    return NSTerminateNow;
}

- (void)applicationWillTerminate:(NSNotification *)notification
{
    //NSLog(@"[WindowManager] Application terminating - performing full cleanup");
    [self cleanupBeforeExit];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    // Keep running even if no windows are visible (window manager behavior)
    return NO;
}

#pragma mark - Compositing Management

- (void)initializeCompositing {
    //NSLog(@"[WindowManager] ================================================");
    //NSLog(@"[WindowManager] Initializing XRender compositing (experimental)");
    //NSLog(@"[WindowManager] ================================================");
    
    @try {
        // Create compositing manager singleton
        self.compositingManager = [URSCompositingManager sharedManager];
        
        // Initialize with our XCB connection
        BOOL initialized = [self.compositingManager initializeWithConnection:self.connection];
        
        if (!initialized) {
            //NSLog(@"[WindowManager] ⚠️  Compositing initialization failed");
            //NSLog(@"[WindowManager] ⚠️  Falling back to direct rendering (traditional mode)");
            //NSLog(@"[WindowManager] ⚠️  Windows will render normally without compositing");
            self.compositingManager = nil;
            return;
        }
        
        // Attempt to activate compositing
        BOOL activated = [self.compositingManager activateCompositing];
        
        if (!activated) {
            //NSLog(@"[WindowManager] ⚠️  Compositing activation failed");
            //NSLog(@"[WindowManager] ⚠️  Falling back to direct rendering (traditional mode)");
            //NSLog(@"[WindowManager] ⚠️  Windows will render normally without compositing");
            [self.compositingManager cleanup];
            self.compositingManager = nil;
            return;
        }
        
        //NSLog(@"[WindowManager] ✓ Compositing successfully activated!");
        //NSLog(@"[WindowManager] ✓ Windows will use XRender for transparency effects");
        //NSLog(@"[WindowManager] ================================================");
        
    } @catch (NSException *exception) {
        NSLog(@"[WindowManager] ❌ EXCEPTION initializing compositing: %@", exception.reason);
        //NSLog(@"[WindowManager] ❌ Falling back to non-compositing mode");
        if (self.compositingManager) {
            [self.compositingManager cleanup];
            self.compositingManager = nil;
        }
    }
}

#pragma mark - Original URSEventHandler Methods (Preserved)

// A newly started WindowManager always takes the display over; the window
// manager running there hands over as ICCCM 2.8 describes, see
// -[XCBConnection becomeWindowManagerOfScreen:selectionWindow:].
- (BOOL)registerAsWindowManager
{
    XCBScreen *screen = [[connection screens] objectAtIndex:0];

    XCBVisual *visual = [[XCBVisual alloc] initWithVisualId:[screen screen]->root_visual];
    [visual setVisualTypeForScreen:screen];

    selectionManagerWindow = [connection createWindowWithDepth:[screen screen]->root_depth
                                                 withParentWindow:[screen rootWindow]
                                                    withXPosition:-1
                                                    withYPosition:-1
                                                        withWidth:1
                                                       withHeight:1
                                                 withBorrderWidth:0
                                                     withXCBClass:XCB_COPY_FROM_PARENT
                                                     withVisualId:visual
                                                    withValueMask:0
                                                    withValueList:NULL
                                                  registerWindow:YES];

    [selectionManagerWindow setSkipTaskBar:YES];
    [selectionManagerWindow setSkipPager:YES];
    [selectionManagerWindow setDecorated:NO];

    if (![connection becomeWindowManagerOfScreen:0 selectionWindow:selectionManagerWindow]) {
        return NO;
    }

    //NSLog(@"[WindowManager] Successfully registered as window manager");

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
    [ewmhService updateNetWmState:selectionManagerWindow];

    /* The GNUstep backend reads _GNUSTEP_FRAME_OFFSETS once, when it first
     * sees _NET_SUPPORTING_WM_CHECK, and ignores later changes.  Both are
     * published now, because the compositor's own start runs a GNUstep
     * helper that needs a window manager to map its window, so the offsets
     * are those of the compositor as requested: flush when it is asked for,
     * with a border otherwise.  publishRootWindowProperties corrects them
     * should the compositor fail to start. */
    [ewmhService updateGNUStepFrameOffsetsForRootWindow:[screen rootWindow]
                                       compositorActive:self.compositingRequested];
    [ewmhService putPropertiesForRootWindow:[screen rootWindow]
                                andWmWindow:selectionManagerWindow];

    // Set initial workarea to full screen (no struts yet)
    [ewmhService updateWorkareaForRootWindow:[screen rootWindow]
                                           x:0
                                           y:0
                                       width:[screen width]
                                      height:[screen height]];
    
    [connection flush];

    // ARC handles cleanup automatically
    return YES;
}

#pragma mark - Existing Windows Decoration

// Frames a window that was mapped before this window manager started, as
// the map request handler would have; returns its client when it can take
// the focus.
- (XCBWindow *)adoptExistingWindow:(xcb_window_t)winId {
    XCBWindow *rootWindow = [[[connection screens] objectAtIndex:0] rootWindow];
    XCBWindow *focusable = nil;

    //NSLog(@"[WindowManager] Adopting existing window %u", winId);

    // Synthesize a map request so normal decoration flow runs
    xcb_map_request_event_t mapEvent = {0};
    mapEvent.response_type = XCB_MAP_REQUEST;
    mapEvent.parent = [rootWindow window];
    mapEvent.window = winId;

    [connection handleMapRequest:&mapEvent];

    // Mirror the XCB_MAP_REQUEST handler's post-processing for startup-adopted windows.
    // Without this, pre-existing windows miss compositor registration and fixed-size
    // border adjustment that the normal map-request flow provides.
    XCBWindow *mappedClient = [connection windowForXCBId:winId];
    if (mappedClient && [[mappedClient parentWindow] isKindOfClass:[XCBFrame class]]) {
        if (self.compositingManager && [self.compositingManager compositingActive]) {
            [self.compositingManager registerWindow:winId];
            [self registerChildWindowsForCompositor:winId depth:3];
            XCBFrame *frame = (XCBFrame *)[mappedClient parentWindow];
            [self.compositingManager registerWindow:[frame window]];
            [self registerChildWindowsForCompositor:[frame window] depth:3];
        }
        [self adjustBorderForFixedSizeWindow:winId];
        if ([self.focusManager isWindowFocusable:mappedClient allowDesktop:NO]) {
            focusable = mappedClient;
        }
    }

    // Apply GSTheme rendering to the titlebar immediately after decoration.
    // The normal XCB_MAP_REQUEST path calls this; we must replicate it for
    // startup-adopted windows or they keep the unstyled placeholder titlebar.
    [self applyGSThemeToRecentlyMappedWindow:[NSNumber numberWithUnsignedInt:winId]];
    return focusable;
}

// Shown as a window of its own: it is undecorated and borderless by its
// hints, and would otherwise be neither movable nor closable.
- (void)adoptOrphanedFlipSide:(xcb_window_t)winId {
    if ([self frameWindowAsOrdinary:winId
                       closeHandler:[self.flipSideController closeHandlerForAdoptedOrphan:winId]] == nil) {
        NSLog(@"[FlipSide] Orphaned terminal window %u cannot be framed; it is left as it is", winId);
    }
}

#pragma mark - XCBCloseRequestRouting

- (BOOL)closeRequestTakenOverForClient:(XCBWindow *)client {
    return [self.flipSideController closeFlipSideInsteadOfClient:[client window]];
}

- (BOOL)clientShowsSheet:(XCBWindow *)client {
    return [self.sheetController hasAttachedWindowNamingWindow:[client window]];
}

- (XCBWindow *)frameWindowAsOrdinary:(xcb_window_t)winId closeHandler:(void (^)(void))closeHandler {
    [connection frameNextMapOfWindow:winId asOrdinaryClosedBy:closeHandler];
    [self adoptExistingWindow:winId];
    XCBWindow *client = [connection windowForXCBId:winId];
    if (![[client parentWindow] isKindOfClass:[XCBFrame class]]) {
        return nil;
    }
    // It turns up without the user asking for it, so it must be seen to:
    // in front and focused, as a newly mapped window is.
    if (!connection.adoptingExistingWindows &&
        [self.focusManager isWindowFocusable:client allowDesktop:NO]) {
        [self performSelector:@selector(focusNewlyMappedWindow:) withObject:client afterDelay:0.1];
    }
    return client;
}

- (void)decorateExistingWindowsOnStartup {
    @try {
        XCBScreen *screen = [[connection screens] objectAtIndex:0];
        XCBWindow *rootWindow = [screen rootWindow];
        EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];

        XCBQueryTreeReply *tree = [rootWindow queryTree];
        xcb_window_t *children = [tree queryTreeAsArray];
        uint32_t childCount = tree.childrenLen;

        //NSLog(@"[WindowManager] Decorating %u pre-existing windows", childCount);

        // Focusing every adopted window in turn made each titlebar flash
        // active; only the topmost one (the tree is bottom-first) gets focus.
        XCBWindow *topmostAdopted = nil;
        NSMutableArray<NSNumber *> *attachedWindows = [NSMutableArray array];

        // A drawer was put next to its parent where the parent was before
        // it is framed (and maybe moved) below.
        for (uint32_t i = 0; i < childCount; i++) {
            for (URSAttachmentController *attachments in self.attachmentControllers) {
                [attachments rememberParentBeforeAdoptionOfWindow:children[i]];
            }
        }

        connection.adoptingExistingWindows = YES;
        for (uint32_t i = 0; i < childCount; i++) {
            xcb_window_t winId = children[i];

            // Skip our own helper/selection window and root
            if (winId == [rootWindow window] || winId == [self.selectionManagerWindow window]) {
                continue;
            }

            XCBWindow *win = [[XCBWindow alloc] initWithXCBWindow:winId andConnection:connection];
            [win updateAttributes];
            XCBAttributesReply *attrs = [win attributes];

            if (!attrs) {
                //NSLog(@"[WindowManager] Skipping window %u (no attributes)", winId);
                continue;
            }

            // Ignore override-redirect windows for decoration
            if (attrs.overrideRedirect) {
                //NSLog(@"[WindowManager] Skipping window %u (override-redirect)", winId);
                continue;
            }

            if (attrs.mapState != XCB_MAP_STATE_VIEWABLE) {
                //NSLog(@"[WindowManager] Skipping window %u (mapState %u)", winId, attrs.mapState);
                continue;
            }
            
            // Check if this is a dock window with struts - scan for struts even if already managed
            if ([ewmhService isWindowTypeDock:win]) {
                //NSLog(@"[WindowManager] Found dock window %u at startup - checking for struts", winId);
                [self.workareaManager readAndRegisterStrutForWindow:winId];
            }

            // Skip already-managed windows
            if ([connection windowForXCBId:winId]) {
                //NSLog(@"[WindowManager] Window %u already managed; skipping", winId);
                continue;
            }

            // A sheet or drawer hangs from its parent, which may come later
            // in the stacking order and must be framed first.
            if ([self attachmentControllerOfKind:winId] != nil) {
                [attachedWindows addObject:@(winId)];
                continue;
            }
            if ([self.flipSideController isOrphanedFlipSide:winId]) {
                [self adoptOrphanedFlipSide:winId];
                continue;
            }

            XCBWindow *adopted = [self adoptExistingWindow:winId];
            if (adopted) {
                topmostAdopted = adopted;
            }
        }
        for (NSNumber *attached in attachedWindows) {
            xcb_window_t attachedId = [attached unsignedIntValue];
            if ([[self attachmentControllerOfKind:attachedId] adoptMappedWindow:attachedId]) {
                if (self.compositingManager && [self.compositingManager compositingActive]) {
                    [self.compositingManager registerWindow:attachedId];
                }
                continue;
            }
            // A flip side whose window went while no window manager ran.
            if ([self attachmentControllerOfKind:attachedId] == self.flipSideController) {
                [self adoptOrphanedFlipSide:attachedId];
                continue;
            }
            // Its parent is undecorated: framed like any other window.
            XCBWindow *adopted = [self adoptExistingWindow:attachedId];
            if (adopted) {
                topmostAdopted = adopted;
            }
        }
        connection.adoptingExistingWindows = NO;

        if (topmostAdopted) {
            [self focusWindowAfterThemeApplied:topmostAdopted];
        }

        // Each adopted window got a new frame, and new windows are created on
        // top of the stack - above the Dock and the menu bar, which were above
        // them before this window manager started.  Put that layer back now
        // instead of leaving it buried until some later restack.
        [connection restackDockWindowsAbove];

        [connection flush];
        
        // Recalculate workarea after scanning all existing windows for struts
        [self.workareaManager recalculateWorkarea];
        
    } @catch (NSException *exception) {
        NSLog(@"[WindowManager] Exception while decorating existing windows: %@", exception.reason);
    }
}

#pragma mark - NSRunLoop Integration (New for Phase 1)

- (void)setupXCBEventIntegration
{

    // Get XCB file descriptor for monitoring
    int xcbFD = xcb_get_file_descriptor([connection connection]);
    if (xcbFD < 0) {
        NSLog(@"ERROR Phase 1: Failed to get XCB file descriptor");
        return;
    }

    // Follow libs-back pattern for NSRunLoop file descriptor monitoring
    NSRunLoop *currentRunLoop = [NSRunLoop currentRunLoop];

    // Add XCB file descriptor to NSRunLoop for read events
    [currentRunLoop addEvent:(void*)(uintptr_t)xcbFD
                        type:ET_RDESC
                     watcher:self
                     forMode:NSDefaultRunLoopMode];

    // Also add for NSRunLoopCommonModes to ensure events are processed
    [currentRunLoop addEvent:(void*)(uintptr_t)xcbFD
                        type:ET_RDESC
                     watcher:self
                     forMode:NSRunLoopCommonModes];

    // Menu tracking loops run in NSEventTrackingRunLoopMode — process XCB events
    // there too so the WM can handle MapRequest for popup menu windows
    [currentRunLoop addEvent:(void*)(uintptr_t)xcbFD
                        type:ET_RDESC
                     watcher:self
                     forMode:NSEventTrackingRunLoopMode];

    // NSAlert's -runModal runs its event loop in NSModalPanelRunLoopMode.
    // Without this, the MapRequest for the alert's own window is never
    // processed and the X server waits forever — deadlock.
    [currentRunLoop addEvent:(void*)(uintptr_t)xcbFD
                        type:ET_RDESC
                     watcher:self
                     forMode:NSModalPanelRunLoopMode];

    // An event read into memory while a reply was awaited leaves nothing on
    // the socket to wake the run loop: without this, a click that came just
    // then was handled only with the next event.
    __weak URSHybridEventHandler *weakSelf = self;
    self.queuedEvents =
        [[URSQueuedEvents alloc] initWithConnection:[connection connection]
                                            handler:^{
                                                [weakSelf processAvailableXCBEvents];
                                            }];
    [self.queuedEvents addToRunLoop:currentRunLoop forModes:[self eventModes]];

    self.xcbEventsIntegrated = YES;

    // Start monitoring for XCB events immediately
    [self performSelector:@selector(processAvailableXCBEvents)
               withObject:nil
               afterDelay:0.1];
}

- (NSArray *)eventModes
{
    return @[NSDefaultRunLoopMode, NSRunLoopCommonModes, NSEventTrackingRunLoopMode,
             NSModalPanelRunLoopMode];
}

- (void)teardownXCBEventIntegration
{
    if (!self.xcbEventsIntegrated || !connection) {
        return;
    }

    int xcbFD = xcb_get_file_descriptor([connection connection]);
    if (xcbFD >= 0) {
        NSRunLoop *currentRunLoop = [NSRunLoop currentRunLoop];
        [self.queuedEvents removeFromRunLoop:currentRunLoop forModes:[self eventModes]];
        for (NSString *mode in [self eventModes]) {
            [currentRunLoop removeEvent:(void*)(uintptr_t)xcbFD
                                   type:ET_RDESC
                                forMode:mode
                                   all:YES];
        }
    }

    self.xcbEventsIntegrated = NO;
}

- (void)handleFatalConnectionError:(int)errorCode
{
    if (self.xcbConnectionLost) {
        return;
    }
    self.xcbConnectionLost = YES;

    // XCB_CONN_CLOSED_REQ_LEN_EXCEED (4) is the one to watch for: libxcb
    // refuses to send a request longer than the server's maximum request
    // length and closes the connection itself, so nothing is logged server
    // side. See URSPutImageBanded() for the uploads that must stay bounded.
    NSLog(@"[WindowManager] FATAL: XCB connection unusable "
          @"(xcb_connection_has_error() = %d). Detaching from the run loop "
          @"and terminating rather than spinning.", errorCode);

    // Detach first: leaving the dead fd registered is what turns this into a
    // 100%% CPU busy loop.
    [self teardownXCBEventIntegration];

    [NSApp terminate:nil];
}

#pragma mark - RunLoopEvents Protocol Implementation

- (void)receivedEvent:(void*)data
                 type:(RunLoopEventType)type
                extra:(void*)extra
              forMode:(NSString*)mode
{
    if (type != ET_RDESC) {
        return;
    }
    if ((int)(uintptr_t)data == self.terminationReadFD) {
        [self handleTerminationSignal];
        return;
    }
    // Process available XCB events (non-blocking)
    [self processAvailableXCBEvents];
}

/* A termination signal only writes a byte to this pipe: shutting down from
 * the handler itself deadlocked the window manager.  The handler interrupts
 * whatever X call is in flight, and the X connection lock it holds is still
 * taken while the handler asks the server for a reply of its own, so the
 * process hangs forever with the desktop unmanaged. */
- (int)installTerminationPipe
{
    int fds[2];
    if (pipe(fds) != 0) {
        NSLog(@"[WindowManager] ERROR: could not create the termination pipe: %s",
              strerror(errno));
        return -1;
    }
    for (int i = 0; i < 2; i++) {
        fcntl(fds[i], F_SETFD, fcntl(fds[i], F_GETFD, 0) | FD_CLOEXEC);
        fcntl(fds[i], F_SETFL, fcntl(fds[i], F_GETFL, 0) | O_NONBLOCK);
    }
    self.terminationReadFD = fds[0];

    NSRunLoop *runLoop = [NSRunLoop currentRunLoop];
    for (NSString *mode in @[NSDefaultRunLoopMode, NSRunLoopCommonModes,
                             NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode]) {
        [runLoop addEvent:(void*)(uintptr_t)fds[0]
                     type:ET_RDESC
                  watcher:self
                  forMode:mode];
    }
    return fds[1];
}

- (void)handleTerminationSignal
{
    char drained[16];
    while (read(self.terminationReadFD, drained, sizeof(drained)) > 0) {
        ;
    }
    [self cleanupBeforeExit];
    [NSApp terminate:nil];
}

#pragma mark - Attached windows (sheets, drawers)

- (URSAttachmentController *)attachmentControllerOfKind:(xcb_window_t)window
{
    for (URSAttachmentController *attachments in self.attachmentControllers) {
        if ([attachments isAttachedKind:window]) {
            return attachments;
        }
    }
    return nil;
}

- (xcb_window_t)parentOfAttachedWindow:(xcb_window_t)window
{
    for (URSAttachmentController *attachments in self.attachmentControllers) {
        xcb_window_t parent = [attachments parentOfWindow:window];
        if (parent != XCB_NONE) {
            return parent;
        }
    }
    return XCB_NONE;
}

- (NSArray<NSNumber *> *)attachedWindowsOfWindow:(xcb_window_t)window
{
    NSMutableArray<NSNumber *> *attached = [NSMutableArray array];
    for (URSAttachmentController *attachments in self.attachmentControllers) {
        [attached addObjectsFromArray:[attachments attachedWindowsOfWindow:window]];
    }
    return attached;
}

// A frame the window manager is moving or resizing takes its sheets and
// drawers along in the same batch of requests, before the compositor
// paints the frame at its new place, so no frame shows the parent moved
// and them not yet.
- (void)attachedWindowsFollowMotion:(xcb_motion_notify_event_t *)motionEvent
{
    XCBWindow *window = [connection windowForXCBId:motionEvent->event];
    XCBFrame *frame = nil;
    if ([connection dragState] && [window isKindOfClass:[XCBTitleBar class]]) {
        frame = (XCBFrame *)[window parentWindow];
    } else if ([connection resizeState]) {
        // The grip is a child of the frame; the edges are the frame itself.
        frame = [window isKindOfClass:[XCBFrame class]] ? (XCBFrame *)window
                                                        : (XCBFrame *)[window parentWindow];
    }
    if (![frame isKindOfClass:[XCBFrame class]]) {
        return;
    }
    for (URSAttachmentController *attachments in self.attachmentControllers) {
        [attachments followFrame:frame];
    }
}

- (BOOL)passFocusToAttachedWindowOfWindow:(xcb_window_t)window
{
    for (URSAttachmentController *attachments in self.attachmentControllers) {
        if ([attachments passFocusToAttachedWindowOfWindow:window]) {
            return YES;
        }
    }
    return NO;
}

- (void)processMotionEvent:(xcb_motion_notify_event_t *)motionEvent
{
    if ([self.overviewController handleMotion:motionEvent]) {
        return;
    }
    /* Motion on the root itself is selected only for the pointer's size
     * (URSPointerCursor); nothing else ever saw it. */
    if (motionEvent->event == motionEvent->root) {
        [[URSPointerCursor sharedPointerCursor] pointerAtRootX:motionEvent->root_x
                                                             y:motionEvent->root_y];
        return;
    }
    // A held title bar button owns the pointer until it is released.
    if ([self.titlebarController handleButtonPressMotion:motionEvent]) {
        return;
    }
    [connection handleMotionNotify:motionEvent];
    [self.titlebarController handleResizeDuringMotion:motionEvent];
    [self attachedWindowsFollowMotion:motionEvent];
    [self handleCompositingDuringMotion:motionEvent];
    [self.titlebarController handleHoverDuringMotion:motionEvent];
}

// One per connection: the process has a single window manager connection.
static URSSequenceWatch URSWindowManagerSequenceWatch;

- (void)processAvailableXCBEvents
{
    // A broken XCB connection is unrecoverable and, worse, invisible without
    // this check: the closed socket sits at EOF so poll() reports it readable
    // forever, while xcb_poll_for_event() returns NULL immediately without
    // touching the fd. The run loop would then never block again and would
    // spin a core at 100% while silently servicing no events at all --
    // MapRequest included, which leaves every managed window unmapped.
    int connectionError = xcb_connection_has_error([connection connection]);
    if (connectionError != 0) {
        [self handleFatalConnectionError:connectionError];
        return;
    }

    URS_PROFILE_BEGIN(eventLoop);
    xcb_generic_event_t *e;
    xcb_motion_notify_event_t *lastMotionEvent = NULL;
    BOOL needFlush = NO;
    NSUInteger eventsProcessed = 0;
    const NSUInteger maxEventsPerCall = 50; // Limit to prevent CPU hogging
    BOOL moreEventsAvailable = NO;

    // Events read while the takeover waited for the previous window manager
    // came before anything still queued.
    xcb_generic_event_t *deferred;
    while ((deferred = [connection nextDeferredEvent]) != NULL) {
        [self processXCBEvent:deferred];
        free(deferred);
        needFlush = YES;
    }

    // Use xcb_poll_for_event (non-blocking) instead of xcb_wait_for_event (blocking).
    // The limit is checked first: polling takes the event off the queue, and
    // one taken past the limit was never handled.  Losing a client's withdraw
    // request that way left a quickly passed menu on the screen for good.
    while (eventsProcessed < maxEventsPerCall &&
           (e = [self.queuedEvents nextEvent])) {
        eventsProcessed++;
        URSSequenceWatchPacket(&URSWindowManagerSequenceWatch, [connection connection], e);

        // Motion event compression: accumulate the latest motion event
        // but don't process it until we see a non-motion event or the queue empties.
        if ((e->response_type & ~0x80) == XCB_MOTION_NOTIFY) {
            if (lastMotionEvent) {
                free(lastMotionEvent);
            }
            lastMotionEvent = malloc(sizeof(xcb_motion_notify_event_t));
            memcpy(lastMotionEvent, e, sizeof(xcb_motion_notify_event_t));
            free(e);
            continue;
        }

        // Flush pending compressed motion only before events that depend
        // on an up-to-date window position (button press/release).
        // Flushing before every non-motion event (e.g. DAMAGE) would
        // defeat compression and make resize unbearably slow.
        if (lastMotionEvent) {
            uint8_t nextType = e->response_type & ~0x80;
            if (nextType == XCB_BUTTON_RELEASE || nextType == XCB_BUTTON_PRESS) {
                [self processMotionEvent:lastMotionEvent];
                needFlush = YES;
                free(lastMotionEvent);
                lastMotionEvent = NULL;
            }
        }

        [self processXCBEvent:e];

        // Check if we need to flush after this event
        if ([self eventNeedsFlush:e]) {
            needFlush = YES;
        }

        free(e);
    }

    // Process any remaining compressed motion event (e.g. motion was last in queue)
    if (lastMotionEvent) {
        [self processMotionEvent:lastMotionEvent];
        needFlush = YES;
        free(lastMotionEvent);
        lastMotionEvent = NULL;
    }

    // Batched flush: only flush when needed
    if (needFlush) {
        [connection flush];
        [connection setNeedFlush:NO];
    }
    
    // Immediate repair when the compositor has pending work.  The
    // NameWindowPixmap snapshot + round-trips in getWindowPicture: ensure
    // we capture a consistent frozen state even with immediate painting.
    if (self.compositingManager &&
        [self.compositingManager compositingActive] &&
        [self.compositingManager hasPendingDamage]) {
        [self.compositingManager performRepairNow];
    }

    // If we hit the event limit, assume more events may be available
    // Don't poll again here as both xcb_poll_for_event and xcb_poll_for_queued_event
    // remove events from the queue, which would cause lost events
    if (eventsProcessed >= maxEventsPerCall) {
        moreEventsAvailable = YES;
    }

    // Update event statistics
    self.eventCount += eventsProcessed;

    // If we hit the limit and there are more events, reschedule processing
    // This prevents CPU hogging while maintaining responsiveness
    if (eventsProcessed >= maxEventsPerCall && moreEventsAvailable) {
        [self performSelector:@selector(processAvailableXCBEvents)
                   withObject:nil
                   afterDelay:0.001]; // Very short delay to yield CPU
    }

    URS_PROFILE_END(eventLoop);
}

- (BOOL)handleSnappingMenuTriggerForButtonPress:(xcb_button_press_event_t *)pressEvent
{
    if (!pressEvent || pressEvent->detail != XCB_BUTTON_INDEX_3) {
        return NO;
    }

    XCBWindow *window = [connection windowForXCBId:pressEvent->event];
    if (!window || ![window isKindOfClass:[XCBTitleBar class]]) {
        return NO;
    }

    XCBFrame *frame = (XCBFrame *)[window parentWindow];
    if (!frame || ![frame isKindOfClass:[XCBFrame class]]) {
        return NO;
    }

    // The pointer is grabbed in sync mode by default; unfreeze it before menu tracking.
    xcb_allow_events([connection connection], XCB_ALLOW_ASYNC_POINTER, pressEvent->time);

    NSValue *pressValue =
        [NSValue valueWithBytes:pressEvent objCType:@encode(xcb_button_press_event_t)];
    [self performSelector:@selector(showDeferredSnappingMenuForButtonPress:)
               withObject:pressValue
               afterDelay:0];

    return YES;
}

- (void)showDeferredSnappingMenuForButtonPress:(NSValue *)pressValue
{
    if (!pressValue) {
        return;
    }

    xcb_button_press_event_t pressEvent;
    [pressValue getValue:&pressEvent];

    XCBWindow *window = [connection windowForXCBId:pressEvent.event];
    if (!window || ![window isKindOfClass:[XCBTitleBar class]]) {
        return;
    }

    XCBFrame *frame = (XCBFrame *)[window parentWindow];
    if (!frame || ![frame isKindOfClass:[XCBFrame class]]) {
        return;
    }

    [self.snappingMenuController showSnappingContextMenuForFrame:frame
                                                     atX11Point:NSMakePoint(pressEvent.root_x,
                                                                            pressEvent.root_y)];
}

- (void)processXCBEvent:(xcb_generic_event_t*)event
{
    URS_PROFILE_BEGIN(eventDispatch);
    // Process individual XCB event (same logic as original startEventHandlerLoop)
    switch (event->response_type & ~0x80) {
        case XCB_VISIBILITY_NOTIFY: {
            xcb_visibility_notify_event_t *visibilityEvent = (xcb_visibility_notify_event_t *)event;
            [connection handleVisibilityEvent:visibilityEvent];
            break;
        }
        case XCB_EXPOSE: {
            xcb_expose_event_t *exposeEvent = (xcb_expose_event_t *)event;
            [connection handleExpose:exposeEvent];

            // Re-apply GSTheme if this is a titlebar expose event
            [self handleTitlebarExpose:exposeEvent];

            // Compositor handling runs once per expose batch (count == 0 on
            // the last event): handleExposeEvent/updateWindow damage the
            // window's FULL extents, so running them per rect of a
            // multi-rect exposure only multiplies identical region work.
            if (self.compositingManager && [self.compositingManager compositingActive] &&
                exposeEvent->count == 0) {
                [self.compositingManager handleExposeEvent:exposeEvent->window];
                // Update the specific window that was exposed for efficient redraw
                [self.compositingManager updateWindow:exposeEvent->window];
                // Force immediate repair for expose events (e.g., cursor blinking)
                [self.compositingManager performRepairNow];
            }
            break;
        }
        case XCB_ENTER_NOTIFY: {
            xcb_enter_notify_event_t *enterEvent = (xcb_enter_notify_event_t *)event;
            [connection handleEnterNotify:enterEvent];
            break;
        }
        case XCB_LEAVE_NOTIFY: {
            xcb_leave_notify_event_t *leaveEvent = (xcb_leave_notify_event_t *)event;
            [connection handleLeaveNotify:leaveEvent];
            // Clear hover state if leaving the hovered titlebar
            [self.titlebarController handleTitlebarLeave:leaveEvent];
            break;
        }
        case XCB_FOCUS_IN: {
            xcb_focus_in_event_t *focusInEvent = (xcb_focus_in_event_t *)event;
            [connection handleFocusIn:focusInEvent];
            if (focusInEvent->mode == XCB_NOTIFY_MODE_NORMAL) {
                XCBWindow *restore = [self.focusManager windowToRestoreAfterDesktopGrab:focusInEvent->event];
                if (restore) {
                    [restore focus];
                    break;
                }
            }
            // Focus events caused by a keyboard grab starting or ending say
            // nothing about which window has focus.  Alt-Tab releases its
            // grab while the old window is still focused, and the Ungrab
            // FocusIn that follows drew that window active again for a few
            // frames after the switch had drawn the new one active.
            if (focusInEvent->mode == XCB_NOTIFY_MODE_NORMAL ||
                focusInEvent->mode == XCB_NOTIFY_MODE_WHILE_GRABBED) {
                // A sheet or drawer has no titlebar of its own: its parent
                // shows as the active window while it has the focus, and the
                // parent passes on a focus it gets while its sheet is up.
                xcb_window_t focused = focusInEvent->event;
                // The terminal on a window's back is itself attached, but a
                // sheet it shows comes first.
                if ([self.sheetController passFocusToAttachedWindowOfWindow:focused]) {
                    break;
                }
                xcb_window_t attachedParent = [self parentOfAttachedWindow:focused];
                if (attachedParent != XCB_NONE) {
                    focused = attachedParent;
                } else if ([self passFocusToAttachedWindowOfWindow:focused]) {
                    break;
                }
                [self handleFocusChange:focused isActive:YES];
                [self.showDesktopController windowGotFocus:focused];
            }
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                // A raise/lower only changes pixels inside the affected
                // window's extents — damage those instead of the screen.
                [self.compositingManager markStackingOrderDirtyForWindow:focusInEvent->event];
            }
            break;
        }
        case XCB_FOCUS_OUT: {
            xcb_focus_out_event_t *focusOutEvent = (xcb_focus_out_event_t *)event;
            [connection handleFocusOut:focusOutEvent];
            // Titlebar active/inactive state is driven entirely by FocusIn.
            // Processing FocusOut here would cause a momentary inactive flash
            // when focus moves between child windows of the same application
            // (e.g. Chrome swapping rendering surfaces during page load).
            // The previously-focused window's titlebar is marked inactive by
            // handleFocusChange:isActive:YES when the next FocusIn arrives.
            break;
        }
        case XCB_BUTTON_PRESS: {
            xcb_button_press_event_t *pressEvent = (xcb_button_press_event_t *)event;
            [self.focusManager noteUserInput];
            if ([self.overviewController handleButtonPress:pressEvent] ||
                [self.showDesktopController handleButtonPress:pressEvent]) {
                break;
            }

            // Dismiss snapping context menu on any click outside it
            if (self.snappingMenuController.activeMenu) {
                NSEvent *syntheticUp = [NSEvent mouseEventWithType:NSLeftMouseUp
                                                          location:NSMakePoint(-1, -1)
                                                     modifierFlags:0
                                                         timestamp:0
                                                      windowNumber:0
                                                           context:nil
                                                       eventNumber:0
                                                        clickCount:1
                                                          pressure:0];
                [NSApp postEvent:syntheticUp atStart:YES];
                break;
            }

            // Titlebar right-click opens the snapping menu instead of entering drag/focus path.
            if ([self handleSnappingMenuTriggerForButtonPress:pressEvent]) {
                break;
            }

            // Check if this is a button click on a GSThemeTitleBar
            BOOL wasButtonPress = [self.titlebarController handleTitlebarButtonPress:pressEvent];
            if (!wasButtonPress) {
                // Not a titlebar button. Check for modifier+click on titlebar
                // with _GW_SPATIAL_PATH atom (spatial path popup).
                if (![self handleSpatialPathTitleClick:pressEvent]) {
                    // Not a spatial path click either; let xcbkit handle normally
                    // This follows the complete XCBKit activation path:
                    // 1. Focus the client window (WM_TAKE_FOCUS, _NET_ACTIVE_WINDOW, ungrab keyboard)
                    // 2. Raise the frame
                    // 3. Update titlebar states (active/inactive for all windows)
                    [connection handleButtonPress:pressEvent];
                }
            }
            
            // Button press typically raises the window (changes stacking
            // order); the raise only changes pixels inside the pressed
            // window's extents.
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                [self.compositingManager markStackingOrderDirtyForWindow:pressEvent->event];
            }
            break;
        }
        case XCB_BUTTON_RELEASE: {
            xcb_button_release_event_t *releaseEvent = (xcb_button_release_event_t *)event;
            if ([self.overviewController handleButtonRelease:releaseEvent] ||
                [self.showDesktopController handleButtonRelease:releaseEvent]) {
                break;
            }

            // Dismiss snapping context menu on button release outside it
            // (e.g., user held right-click on titlebar and released off the window)
            if (self.snappingMenuController.activeMenu) {
                NSEvent *syntheticUp = [NSEvent mouseEventWithType:NSLeftMouseUp
                                                          location:NSMakePoint(-1, -1)
                                                     modifierFlags:0
                                                         timestamp:0
                                                      windowNumber:0
                                                           context:nil
                                                       eventNumber:0
                                                        clickCount:1
                                                          pressure:0];
                [NSApp postEvent:syntheticUp atStart:YES];
                break;
            }

            // The release of a held title bar button performs it (or not).
            if ([self.titlebarController handleTitlebarButtonRelease:releaseEvent]) {
                break;
            }

            // Let xcbkit handle the release first
            [connection handleButtonRelease:releaseEvent];
            [self.wobblyWindowsController dragEnded];
            // After resize completes, update the titlebar with GSTheme
            [self.titlebarController handleResizeComplete:releaseEvent];

            // If this was a move/drag end on a titlebar or frame, refresh compositor pixmap
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                XCBWindow *releasedWindow = [connection windowForXCBId:releaseEvent->event];
                XCBFrame *frame = nil;
                if ([releasedWindow isKindOfClass:[XCBFrame class]]) {
                    frame = (XCBFrame *)releasedWindow;
                } else if ([releasedWindow isKindOfClass:[XCBTitleBar class]]) {
                    frame = (XCBFrame *)[releasedWindow parentWindow];
                } else if ([releasedWindow parentWindow] && [[releasedWindow parentWindow] isKindOfClass:[XCBFrame class]]) {
                    frame = (XCBFrame *)[releasedWindow parentWindow];
                }

                if (frame) {
                    [self.compositingManager invalidateWindowPixmap:[frame window]];
                    [self.compositingManager performRepairNow];
                }
            }
            break;
        }
        case XCB_MAP_NOTIFY: {
            xcb_map_notify_event_t *notifyEvent = (xcb_map_notify_event_t *)event;
            [connection handleMapNotify:notifyEvent];
            [self.showDesktopController windowMapped:notifyEvent->window];
            
            // Notify compositor of map event
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                [self.compositingManager mapWindow:notifyEvent->window];
                // Track mapped child windows (e.g., GPU/GL subwindows) to receive damage events
                [self registerChildWindowsForCompositor:notifyEvent->window depth:2];
            }
            for (URSAttachmentController *attachments in self.attachmentControllers) {
                [attachments windowMapped:notifyEvent->window];
            }
            [self.keyboardManager windowListChanged];
            break;
        }
        case XCB_MAP_REQUEST: {
            xcb_map_request_event_t *mapRequestEvent = (xcb_map_request_event_t *)event;
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                [self.compositingManager prepareWindowForMapRequest:mapRequestEvent->window];
            }

            URSAttachmentController *attaching = nil;
            for (URSAttachmentController *attachments in self.attachmentControllers) {
                if ([attachments handleMapRequest:mapRequestEvent]) {
                    attaching = attachments;
                    break;
                }
            }
            if (attaching) {
                if (self.compositingManager && [self.compositingManager compositingActive]) {
                    [self.compositingManager registerWindow:mapRequestEvent->window];
                }
                // A sheet is what the user answers now; the delay is the
                // same as for any new window, so its map has been processed.
                if (attaching.focusesOnMap) {
                    [self performSelector:@selector(focusNewlyMappedWindow:)
                               withObject:[connection windowForXCBId:mapRequestEvent->window]
                               afterDelay:0.1];
                }
                break;
            }

            // Check if this is a dock window with struts
            EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
            XCBWindow *tempWindow = [[XCBWindow alloc] initWithXCBWindow:mapRequestEvent->window andConnection:connection];
            if ([ewmhService isWindowTypeDock:tempWindow]) {
                //NSLog(@"[WindowManager] Dock window %u being mapped - checking for struts", mapRequestEvent->window);
                [self.workareaManager readAndRegisterStrutForWindow:mapRequestEvent->window];
                [self.workareaManager recalculateWorkarea];
            }
            tempWindow = nil;
            ewmhService = nil;

            // Resize window to 70% of screen size before mapping
            [self resizeWindowTo70Percent:mapRequestEvent->window];

            // Let XCBConnection handle the map request (creates frame for managed windows)
            [connection handleMapRequest:mapRequestEvent];

            XCBWindow *mappedClient = [connection windowForXCBId:mapRequestEvent->window];

            // Check if handleMapRequest created a frame for this window.
            // Unframed windows (menus, popups, tooltips, transients) only need
            // compositor registration — skip theme, focus, and border processing.
            if (!mappedClient || ![[mappedClient parentWindow] isKindOfClass:[XCBFrame class]]) {
                //NSLog(@"[WindowManager] Unframed window %u - skipping post-processing", mapRequestEvent->window);
                if (self.compositingManager && [self.compositingManager compositingActive]) {
                    [self.compositingManager registerWindow:mapRequestEvent->window];
                }
                break;
            }

            // --- Framed windows only below this point ---

            // Register window with compositor if active
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                //NSLog(@"[HybridEventHandler] Registering window %u with compositor (compositingActive=%d)", mapRequestEvent->window, (int)[self.compositingManager compositingActive]);
                [self.compositingManager registerWindow:mapRequestEvent->window];
                //NSLog(@"[HybridEventHandler] Registered client window %u", mapRequestEvent->window);
                // Register any existing child windows so their damage events are tracked
                [self registerChildWindowsForCompositor:mapRequestEvent->window depth:3];
                // Register children of the frame too
                XCBFrame *frame = (XCBFrame *)[mappedClient parentWindow];
                //NSLog(@"[HybridEventHandler] Registering frame window %u for client %u", [frame window], mapRequestEvent->window);
                [self.compositingManager registerWindow:[frame window]];
                [self registerChildWindowsForCompositor:[frame window] depth:3];
            }

            // Hide borders for windows with fixed sizes (like info panels and logout)
            [self adjustBorderForFixedSizeWindow:mapRequestEvent->window];

            // Apply GSTheme immediately with no delay
            [self applyGSThemeToRecentlyMappedWindow:[NSNumber numberWithUnsignedInt:mapRequestEvent->window]];

            // A restarted application takes back the terminal its window had.
            [self.flipSideController clientWindowFramed:mappedClient];

            // If the window has _NET_WM_STATE_FULLSCREEN set in its properties
            // (e.g. browser video fullscreen), immediately enter fullscreen mode.
            {
                EWMHService *ewmh = [EWMHService sharedInstanceWithConnection:connection];
                void *fullReply = [ewmh getProperty:[ewmh EWMHWMState]
                                      propertyType:XCB_ATOM_ATOM
                                         forWindow:mappedClient
                                            delete:NO
                                            length:UINT32_MAX];
                BOOL wantsFullscreen = NO;
                if (fullReply)
                {
                    xcb_atom_t *atoms = (xcb_atom_t *)xcb_get_property_value(fullReply);
                    uint32_t len = xcb_get_property_value_length(fullReply) / sizeof(xcb_atom_t);
                    xcb_atom_t fsAtom = [[ewmh atomService] atomFromCachedAtomsWithKey:[ewmh EWMHWMStateFullscreen]];
                    for (uint32_t i = 0; i < len; i++)
                    {
                        if (atoms[i] == fsAtom)
                        {
                            wantsFullscreen = YES;
                            break;
                        }
                    }
                    free(fullReply);
                }
                if (wantsFullscreen)
                {
                    [ewmh toggleFullscreenForWindow:mappedClient];
                }
            }

            // Try to focus the client window if it's focusable
            // This ensures dialogs, alerts, sheets and other special windows get focused too
            if ([self.focusManager isWindowFocusable:mappedClient allowDesktop:NO]) {
                // Schedule focus after a brief delay to ensure the window is fully set up
                // Use focusNewlyMappedWindow to ensure new windows always get focus
                [self performSelector:@selector(focusNewlyMappedWindow:)
                           withObject:mappedClient
                           afterDelay:0.1];
            }
            break;
        }
        case XCB_UNMAP_NOTIFY: {
            xcb_unmap_notify_event_t *unmapNotifyEvent = (xcb_unmap_notify_event_t *)event;
            xcb_window_t removedClientId = [self.focusManager clientWindowIdForWindowId:unmapNotifyEvent->window];
            uint32_t removedPid = [self.focusManager recordedPidForClientWindowId:removedClientId];
            for (URSAttachmentController *attachments in self.attachmentControllers) {
                [attachments windowWillUnmap:unmapNotifyEvent->window];
            }
            [connection handleUnMapNotify:unmapNotifyEvent];
            [self.showDesktopController windowUnmapped:unmapNotifyEvent->window];
            [self.liveMiniatureController windowUnmapped:unmapNotifyEvent->window];

            // Notify compositor of unmap event. The compositor will remove the
            // entire logical window group atomically, including decorations,
            // client content, and any shadows.
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                [self.compositingManager unmapWindow:unmapNotifyEvent->window];
            }

            [self.focusManager ensureFocusAfterWindowRemoval:removedClientId pid:removedPid];
            [self.keyboardManager windowListChanged];
            break;
        }
        case XCB_DESTROY_NOTIFY: {
            xcb_destroy_notify_event_t *destroyNotify = (xcb_destroy_notify_event_t *)event;
            xcb_window_t removedClientId = [self.focusManager clientWindowIdForWindowId:destroyNotify->window];
            uint32_t removedPid = [self.focusManager recordedPidForClientWindowId:removedClientId];
            
            // Unregister window from compositor before connection handles destroy
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                [self.compositingManager unregisterWindow:destroyNotify->window destroyed:YES];
            }
            
            // Remove any struts for this window
            if ([self.workareaManager removeStrutForWindow:destroyNotify->window]) {
                [self.workareaManager recalculateWorkarea];
            }

            // X recycles client window ids once a connection closes, so a
            // registration left behind here would attach to whatever
            // unrelated, later window happens to get the same id - hiding
            // its zoom button even though it is genuinely resizable (seen
            // live: a destroyed fixed-size probe window's id was reused by
            // the next EauTest launch, which then had no zoom button).
            [URSThemeIntegration unregisterFixedSizeWindow:destroyNotify->window];

            [connection handleDestroyNotify:destroyNotify];
            [self.showDesktopController windowDestroyed:destroyNotify->window];
            [self.liveMiniatureController windowDestroyed:destroyNotify->window];
            for (URSAttachmentController *attachments in self.attachmentControllers) {
                [attachments windowDestroyed:destroyNotify->window];
            }
            [self.focusManager ensureFocusAfterWindowRemoval:removedClientId pid:removedPid];
            [self.keyboardManager windowListChanged];
            break;
        }
        case XCB_CLIENT_MESSAGE: {
            xcb_client_message_event_t *clientMessageEvent = (xcb_client_message_event_t *)event;
            [connection handleClientMessage:clientMessageEvent];
            break;
        }
        case XCB_CONFIGURE_REQUEST: {
            xcb_configure_request_event_t *configRequest = (xcb_configure_request_event_t *)event;
            BOOL attached = NO;
            for (URSAttachmentController *attachments in self.attachmentControllers) {
                if ([attachments handleConfigureRequest:configRequest]) {
                    attached = YES;
                    break;
                }
            }
            if (attached) {
                break;
            }
            [connection handleConfigureWindowRequest:configRequest];
            break;
        }
        case XCB_CREATE_NOTIFY: {
            xcb_create_notify_event_t *createNotify = (xcb_create_notify_event_t *)event;
            [connection handleCreateNotify:createNotify];
            // Track newly created child windows for damage (e.g., GL subwindows)
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                [self.compositingManager registerWindow:createNotify->window];
                [self registerChildWindowsForCompositor:createNotify->window depth:2];
            }
            break;
        }
        case XCB_CONFIGURE_NOTIFY: {
            xcb_configure_notify_event_t *configureNotify = (xcb_configure_notify_event_t *)event;
            [connection handleConfigureNotify:configureNotify];
            for (URSAttachmentController *attachments in self.attachmentControllers) {
                [attachments windowConfigured:configureNotify];
            }

            // Notify compositor of window resize/move
            if (self.compositingManager && [self.compositingManager compositingActive]) {
                [self.compositingManager resizeWindow:configureNotify->window 
                                                    x:configureNotify->x
                                                    y:configureNotify->y
                                                width:configureNotify->width
                                               height:configureNotify->height];
                // Stacking can also change via ConfigureNotify (stack mode);
                // move/resize damage was already issued by resizeWindow: above.
                [self.compositingManager noteStackPosition:configureNotify->above_sibling
                                                 forWindow:configureNotify->window];
            }
            break;
        }
        case XCB_REPARENT_NOTIFY: {
            xcb_reparent_notify_event_t *reparentNotify = (xcb_reparent_notify_event_t *)event;
            [connection handleReparentNotify:reparentNotify];

            if (self.compositingManager && [self.compositingManager compositingActive]) {
                // Re-register to refresh parent/geometry.  Unregistering damages
                // what the window covered while it was painted; inside its new
                // parent it shows up as damage to that parent.
                [self.compositingManager unregisterWindow:reparentNotify->window destroyed:NO];
                [self.compositingManager registerWindow:reparentNotify->window];
            }
            break;
        }
        case XCB_PROPERTY_NOTIFY: {
            xcb_property_notify_event_t *propEvent = (xcb_property_notify_event_t *)event;
            // Check if this is a strut property change
            [self.workareaManager handleStrutPropertyChange:propEvent];
            [self handleWindowTitlePropertyChange:propEvent];
            [connection handlePropertyNotify:propEvent];
            [self.flipSideController windowPropertyChanged:propEvent];
            // Re-evaluate fixed-size status: a client's WM_NORMAL_HINTS can
            // be published as a placeholder at map time (see
            // -adjustBorderForFixedSizeWindow:) and corrected afterward once
            // its real style is known - re-check so a genuinely resizable
            // window's zoom button reflects that, instead of a stale
            // snapshot taken before the correction arrived.
            if ([[[XCBAtomService sharedInstanceWithConnection:connection]
                    atomNameFromAtom:propEvent->atom] isEqualToString:@"WM_NORMAL_HINTS"]) {
                [self adjustBorderForFixedSizeWindow:propEvent->window];
            }
            [self updateEditedDocumentFromProperty:propEvent];
            // App-signal content activity (gershwin-terminal sets this).  Fires
            // regardless of visibility, so it covers WindowShaded windows whose
            // client is clipped and thus emits no X Damage.
            if (propEvent->atom == [self gershwinContentActivityAtom]) {
                [self noteContentActivityFromProperty:propEvent->window];
            }
            break;
        }
        case XCB_KEY_PRESS: {
            xcb_key_press_event_t *keyPressEvent = (xcb_key_press_event_t *)event;
            if ([self.overviewController handleKeyPress:keyPressEvent] ||
                [self.showDesktopController handleKeyPress:keyPressEvent]) {
                break;
            }
            [self.keyboardManager handleKeyPress:keyPressEvent];
            break;
        }
        case XCB_MAPPING_NOTIFY: {
            xcb_mapping_notify_event_t *mappingEvent = (xcb_mapping_notify_event_t *)event;
            // Every client gets it, unasked: another keyboard layout was
            // chosen, and keys read at startup now send other keysyms.
            if (mappingEvent->request == XCB_MAPPING_KEYBOARD) {
                [self.overviewController keyboardMappingChanged];
                [self.showDesktopController keyboardMappingChanged];
                [self.keyboardManager keyboardMappingChanged];
            } else if (mappingEvent->request == XCB_MAPPING_MODIFIER) {
                // Alt can move to other keys too; its release ends Alt-Tab.
                [self.keyboardManager keyboardMappingChanged];
            }
            break;
        }
        case XCB_KEY_RELEASE: {
            xcb_key_release_event_t *keyReleaseEvent = (xcb_key_release_event_t *)event;
            if ([self.overviewController handleKeyRelease:keyReleaseEvent] ||
                [self.showDesktopController handleKeyRelease:keyReleaseEvent]) {
                break;
            }
            [self.keyboardManager handleKeyRelease:keyReleaseEvent];
            break;
        }
        case XCB_SELECTION_CLEAR: {
            xcb_selection_clear_event_t *selectionClearEvent = (xcb_selection_clear_event_t *)event;
            [self handleSelectionClear:selectionClearEvent];
            break;
        }
        default: {
            // Check for extension events (damage, etc.)
            // Only log truly unhandled events (not damage events)
            uint8_t responseType = event->response_type & ~0x80;
            uint8_t damageBase = self.compositingManager ? [self.compositingManager damageEventBase] : 0;
            if (responseType > 64 && responseType != damageBase) { // Extension events except DAMAGE
                //NSLog(@"[Event] Unhandled extension event: response_type=%u", responseType);
            }
            [self handleExtensionEvent:event];
            break;
        }
    }
    URS_PROFILE_END(eventDispatch);
}

- (void)registerChildWindowsForCompositor:(xcb_window_t)parentWindow depth:(NSUInteger)depth
{
    if (!self.compositingManager || ![self.compositingManager compositingActive]) {
        return;
    }
    if (depth == 0 || parentWindow == XCB_NONE) {
        return;
    }

    xcb_connection_t *xcbConn = [connection connection];
    xcb_query_tree_cookie_t tree_cookie = xcb_query_tree(xcbConn, parentWindow);
    xcb_query_tree_reply_t *tree_reply = xcb_query_tree_reply(xcbConn, tree_cookie, NULL);
    if (!tree_reply) {
        return;
    }

    xcb_window_t *children = xcb_query_tree_children(tree_reply);
    int num_children = xcb_query_tree_children_length(tree_reply);

    for (int i = 0; i < num_children; i++) {
        xcb_window_t child = children[i];
        [self.compositingManager registerWindow:child];
        [self registerChildWindowsForCompositor:child depth:depth - 1];
    }

    free(tree_reply);
}

- (BOOL)eventNeedsFlush:(xcb_generic_event_t*)event
{
    // Determine if event requires immediate flush (same logic as original)
    switch (event->response_type & ~0x80) {
        case XCB_EXPOSE:
        case XCB_BUTTON_PRESS:
        case XCB_BUTTON_RELEASE:
        case XCB_MAP_REQUEST:
        case XCB_DESTROY_NOTIFY:
        case XCB_CLIENT_MESSAGE:
        case XCB_CONFIGURE_REQUEST:
        case XCB_SELECTION_CLEAR:
        case XCB_ENTER_NOTIFY:
        case XCB_LEAVE_NOTIFY:
            return YES;
        default:
            return NO;
    }
}

- (void)setupRANDR
{
    xcb_connection_t *conn = [connection connection];
    if (!conn) return;

    const xcb_query_extension_reply_t *randr_ext =
        xcb_get_extension_data(conn, &xcb_randr_id);
    if (randr_ext && randr_ext->present) {
        _randrEventBase = randr_ext->first_event;

        XCBScreen *screen = [[connection screens] firstObject];
        if (screen) {
            xcb_window_t rootWindow = [screen screen]->root;
            xcb_randr_select_input(conn, rootWindow,
                XCB_RANDR_NOTIFY_MASK_SCREEN_CHANGE |
                XCB_RANDR_NOTIFY_MASK_CRTC_CHANGE |
                XCB_RANDR_NOTIFY_MASK_OUTPUT_CHANGE |
                XCB_RANDR_NOTIFY_MASK_OUTPUT_PROPERTY);
            [connection flush];
        }
        [[URSOutputScales sharedScales] reloadWithConnection:connection];
        [[URSPointerCursor sharedPointerCursor] startWithConnection:connection];
    }

    self.displayController =
        [[URSDisplayController alloc] initWithConnection:connection
                                         workareaManager:self.workareaManager
                                      titlebarController:self.titlebarController];
    // Login: the monitors connected now get their saved layout.
    [self.displayController screenChanged];
}

/* A monitor's DPI property or the monitor layout changed: read the factors
 * again and move every frame to the factor of the monitor it is on. */
- (void)outputScalesChanged
{
    URSOutputScales *scales = [URSOutputScales sharedScales];

    [scales reloadWithConnection:connection];
    [self updateFramesForOutputScales];
    [[URSPointerCursor sharedPointerCursor] outputScalesChanged];
}

- (void)updateFramesForOutputScales
{
    URSOutputScales *scales = [URSOutputScales sharedScales];

    for (XCBWindow *window in [[connection windowsMap] allValues]) {
        if (![window isKindOfClass:[XCBFrame class]])
            continue;
        XCBFrame *frame = (XCBFrame *)window;
        if ([frame childWindowForKey:ClientWindow] == nil)
            continue;
        XCBRect r = [frame windowRect];
        if ([scales updateFrame:frame forRect:NSMakeRect(r.position.x, r.position.y,
                                                         r.size.width, r.size.height)
                            force:YES])
            [frame decorationScaleChanged];
        else
            [frame updateCursorScale];
    }
}

- (void)handleRandrGeometryChange:(uint16_t)newW height:(uint16_t)newH
{
    XCBScreen *screen = [[connection screens] firstObject];
    if (!screen) return;

    if ([screen width] == newW && [screen height] == newH)
        return;

    NSLog(@"[WindowManager] Screen size changed: %ux%u -> %ux%u",
          [screen width], [screen height], newW, newH);

    [screen setWidth:newW];
    [screen setHeight:newH];

    // Windows left where no monitor is any more are brought back by the
    // display controller once the layout has settled, onto a monitor that
    // is lit rather than just inside the new screen size.

    // Invalidate workarea cache so it is recalculated on next query
    connection.workareaValid = NO;

    // Update _NET_DESKTOP_GEOMETRY
    {
        EWMHService *ewmh = [EWMHService sharedInstanceWithConnection:connection];
        XCBWindow *scrRootWin = [screen rootWindow];
        uint32_t geom[2] = {newW, newH};
        [ewmh changePropertiesForWindow:scrRootWin
                               withMode:XCB_PROP_MODE_REPLACE
                           withProperty:[ewmh EWMHDesktopGeometry]
                               withType:XCB_ATOM_CARDINAL
                             withFormat:32
                         withDataLength:2
                               withData:geom];
    }

    // Recalculate workarea (updates _NET_WORKAREA from new screen dims)
    [self.workareaManager recalculateWorkarea];

    // Notify compositor if active so it can recreate backing pixmaps etc.
    if (self.compositingManager && [self.compositingManager compositingActive]) {
        [self.compositingManager handleScreenSizeChange:newW height:newH];
    }
}

- (void)handleExtensionEvent:(xcb_generic_event_t*)event
{
    uint8_t responseType = event->response_type & ~0x80;

    // RANDR events are handled regardless of compositing state
    if (_randrEventBase > 0) {
        if (responseType == _randrEventBase + XCB_RANDR_SCREEN_CHANGE_NOTIFY) {
            xcb_randr_screen_change_notify_event_t *rEvent =
                (xcb_randr_screen_change_notify_event_t *)event;
            [self handleRandrGeometryChange:rEvent->width height:rEvent->height];
            [self.displayController screenChanged];
            [self outputScalesChanged];
            return;
        }
        if (responseType == _randrEventBase + XCB_RANDR_NOTIFY) {
            xcb_randr_notify_event_t *notify = (xcb_randr_notify_event_t *)event;
            /* Output properties are watched only for a monitor's scale; any
               other property (EDID, backlight, ...) is no layout change. */
            if (notify->subCode == XCB_RANDR_NOTIFY_OUTPUT_PROPERTY) {
                if (notify->u.op.atom == [[URSOutputScales sharedScales] scaleAtom] ||
                    [[URSOutputScales sharedScales] scaleAtom] == XCB_NONE)
                    [self outputScalesChanged];
                return;
            }
            [self outputScalesChanged];
            if (notify->subCode == XCB_RANDR_NOTIFY_OUTPUT_CHANGE) {
                [self.displayController output:notify->u.oc.output
                                     connected:notify->u.oc.connection ==
                                               XCB_RANDR_CONNECTION_CONNECTED];
            } else {
                [self.displayController screenChanged];
            }
            xcb_connection_t *conn = [connection connection];
            XCBScreen *screen = [[connection screens] firstObject];
            if (screen && conn) {
                xcb_window_t root = [screen screen]->root;
                xcb_get_geometry_cookie_t gc =
                    xcb_get_geometry(conn, root);
                xcb_get_geometry_reply_t *geom =
                    xcb_get_geometry_reply(conn, gc, NULL);
                if (geom) {
                    [self handleRandrGeometryChange:geom->width
                                             height:geom->height];
                    free(geom);
                }
            }
            return;
        }
    }

    // Remaining extension events (DAMAGE, Present) require compositing
    if (!self.compositingManager) {
        return;
    }

    uint8_t damageEventBase = [self.compositingManager damageEventBase];

    // Present has no core events; its notifications are generic events.
    if ([self.compositingManager handlePresentEvent:event]) {
        return;
    }

    uint8_t shapeEventBase = [self.compositingManager shapeEventBase];
    if (shapeEventBase > 0 && responseType == shapeEventBase + XCB_SHAPE_NOTIFY) {
        xcb_shape_notify_event_t *shapeEvent = (xcb_shape_notify_event_t *)event;
        if (shapeEvent->shape_kind == XCB_SHAPE_SK_BOUNDING) {
            [self.compositingManager handleShapeNotify:shapeEvent->affected_window];
        }
        return;
    }

    // DAMAGE notify events are at base_event + XCB_DAMAGE_NOTIFY (0)
    if (responseType == damageEventBase + XCB_DAMAGE_NOTIFY) {
        xcb_damage_notify_event_t *damageEvent = (xcb_damage_notify_event_t *)event;
        [self.compositingManager handleDamageNotify:damageEvent->drawable
                                               area:damageEvent->area];
        return;
    }
}

#pragma mark - GSTheme Integration (NEW)

- (void)handleWindowCreated:(XCBTitleBar*)titlebar {
    if (!titlebar) {
        return;
    }

    //NSLog(@"GSTheme: Applying theme to new titlebar for window: %@", titlebar.windowTitle);

    // Register with theme integration
    [[URSThemeIntegration sharedInstance] handleWindowCreated:titlebar];

    // Newly mapped windows almost always become the active (focused) window,
    // so render them as active immediately.  If they don't actually get focus,
    // the next FocusIn event will correct them.
    //BOOL success = [URSThemeIntegration renderGSThemeTitlebar:titlebar
    //                                                    title:titlebar.windowTitle
    //                                                   active:YES];

    //if (!success) {
        //NSLog(@"GSTheme rendering failed for titlebar, falling back to default titlebar path");
        // XCBTitleBar will fall back to its default titlebar rendering
    //}
}

- (void)handleFocusChange:(xcb_window_t)windowId isActive:(BOOL)isActive {
    @try {
        // Exactly one window may show active decorations.  When a window gains
        // focus we re-render EVERY other titlebar inactive instead of trusting a
        // single lastFocusedWindowId: focus can pass through undecorated/popup
        // windows that reset focus tracking to XCB_NONE, which would otherwise
        // leave the previously-focused window stuck on active chrome.

        // Find the window that received focus change
        XCBWindow *window = [connection windowForXCBId:windowId];
        if (!window) {
            // The focus event might be for a client window - search all frames
            NSDictionary *windowsMap = [connection windowsMap];
            for (NSString *mapWindowId in windowsMap) {
                XCBWindow *mapWindow = [windowsMap objectForKey:mapWindowId];
                if (mapWindow && [mapWindow isKindOfClass:[XCBFrame class]]) {
                    XCBFrame *testFrame = (XCBFrame*)mapWindow;
                    XCBWindow *clientWindow = [testFrame childWindowForKey:ClientWindow];
                    if (clientWindow && [clientWindow window] == windowId) {
                        window = testFrame;
                        break;
                    }
                }
            }
            // Second pass: check if windowId matches any frame directly
            if (!window) {
                for (NSString *mapWindowId in windowsMap) {
                    XCBWindow *mapWindow = [windowsMap objectForKey:mapWindowId];
                    if (mapWindow && [mapWindow isKindOfClass:[XCBFrame class]] &&
                        [mapWindow window] == windowId) {
                        window = mapWindow;
                        break;
                    }
                }
            }
            if (!window) {
                // Last resort: try to resolve via the focus manager which
                // maintains client→frame mappings
                xcb_window_t resolvedFrameId = XCB_NONE;
                XCBWindow *clientWin = [self.focusManager windowForClientWindowId:windowId];
                if (clientWin) {
                    if ([[clientWin parentWindow] isKindOfClass:[XCBFrame class]]) {
                        resolvedFrameId = [[clientWin parentWindow] window];
                    }
                    if (resolvedFrameId != XCB_NONE) {
                        window = [connection windowForXCBId:resolvedFrameId];
                    }
                }
            }
            if (!window) {
                NSLog(@"handleFocusChange: Could not resolve window %u for focus event", windowId);

                // If we deactivated the previous window above (isActive == YES)
                // but can't find the new one, clear lastFocusedWindowId so stale
                // focus doesn't linger.
                if (isActive) {
                    self.focusManager.lastFocusedWindowId = XCB_NONE;
                }
                return;
            }
        }

        // Find the frame and titlebar
        XCBFrame *frame = nil;
        XCBTitleBar *titlebar = nil;

        if ([window isKindOfClass:[XCBFrame class]]) {
            frame = (XCBFrame*)window;
        } else if ([window isKindOfClass:[XCBTitleBar class]]) {
            titlebar = (XCBTitleBar*)window;
            frame = (XCBFrame*)[titlebar parentWindow];
        } else if ([window parentWindow] && [[window parentWindow] isKindOfClass:[XCBFrame class]]) {
            frame = (XCBFrame*)[window parentWindow];
        }

        if (frame) {
            XCBWindow *titlebarWindow = [frame childWindowForKey:TitleBar];
            if (titlebarWindow && [titlebarWindow isKindOfClass:[XCBTitleBar class]]) {
                titlebar = (XCBTitleBar*)titlebarWindow;
            }
        }

        if (!titlebar) {
            //NSLog(@"handleFocusChange: No titlebar found for window %u", windowId);
            // If we deactivated the previous window above (isActive == YES)
            // but the current window has no titlebar, still clear stale focus.
            if (isActive) {
                self.focusManager.lastFocusedWindowId = XCB_NONE;
            }
            return;
        }

        //NSLog(@"GSTheme: Focus %@ for window %@", isActive ? @"gained" : @"lost", titlebar.windowTitle);

        if (isActive) {
            XCBWindow *clientWindow = [self.focusManager clientWindowForWindow:window fallbackFrame:frame];
            if (clientWindow) {
                xcb_window_t clientId = [clientWindow window];
                [self.focusManager trackFocusGain:clientId];
            }
        }

        // Every other window goes to the inactive state so only the focused
        // window shows active decorations.
        if (isActive) {
            [URSThemeIntegration showTitlebarsWithActiveFrame:frame
                                                   connection:connection];
            return;
        }

        // Re-render this titlebar with GSTheme using the correct active/inactive state
        [frame setIsAbove:isActive];
        [titlebar setIsAbove:isActive];
        [URSThemeIntegration renderGSThemeToWindow:frame
                                             frame:frame
                                             title:[titlebar windowTitle]
                                            active:isActive];

        // Update background pixmap and redraw
        [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];
        [titlebar drawArea:[titlebar windowRect]];
        [connection flush];
        
        // Notify compositor about the titlebar content change.
        // Explicitly invalidate the compositor's picture cache so the next
        // paint cycle reads fresh backing-pixmap content rather than stale
        // cached pixels.
        if (self.compositingManager && [self.compositingManager compositingActive]) {
            // Repaint every frame's extents: when the active window changes,
            // one titlebar becomes active and another inactive.  Window
            // pictures are live views of their drawables, so no snapshot
            // invalidation is needed — invalidateWindowPixmap just schedules
            // each frame for repaint (no full-screen damage required).
            NSDictionary *allWindows = [connection windowsMap];
            for (NSString *wid in allWindows) {
                XCBWindow *win = [allWindows objectForKey:wid];
                if (win && [win isKindOfClass:[XCBFrame class]]) {
                    [self.compositingManager invalidateWindowPixmap:[win window]];
                }
            }
            [self.compositingManager performRepairNow];
        }

    } @catch (NSException *exception) {
        NSLog(@"Exception in handleFocusChange: %@", exception.reason);
    }
}

- (void)handleWindowFocusChanged:(XCBTitleBar*)titlebar isActive:(BOOL)active {
    if (!titlebar) {
        return;
    }

    //NSLog(@"GSTheme: Focus changed for window %@ (active: %d)", titlebar.windowTitle, active);

    // Update theme integration
    [[URSThemeIntegration sharedInstance] handleWindowFocusChanged:titlebar isActive:active];

    // Re-render with new focus state
    [URSThemeIntegration renderGSThemeTitlebar:titlebar
                                         title:titlebar.windowTitle
                                        active:active];
}

- (void)refreshAllManagedWindows {
    //NSLog(@"GSTheme: Refreshing all managed windows with current theme");
    xcb_window_t focusedId = self.focusManager.lastFocusedWindowId;
    [URSThemeIntegration refreshAllTitlebarsWithFocusedWindow:focusedId];
}

- (void)handleMapRequestWithGSTheme:(xcb_map_request_event_t*)mapRequestEvent {
    @try {
        //NSLog(@"Intercepting map request for window %u - using GSTheme-only decoration", mapRequestEvent->window);

        // Let XCBConnection handle the map request BUT don't let it decorate with XCBKit
        // We need to duplicate XCBConnection's handleMapRequest logic but skip the decorateClientWindow call

        xcb_window_t requestWindow = mapRequestEvent->window;

        // Get window geometry
        xcb_get_geometry_cookie_t geom_cookie = xcb_get_geometry([connection connection], requestWindow);
        xcb_get_geometry_reply_t *geom_reply = xcb_get_geometry_reply([connection connection], geom_cookie, NULL);

        if (geom_reply) {
            //NSLog(@"Window geometry: %dx%d at %d,%d", geom_reply->width, geom_reply->height, geom_reply->x, geom_reply->y);

            // Create frame without XCBKit titlebar decoration
            XCBWindow *clientWindow = [connection windowForXCBId:requestWindow];
            if (!clientWindow) {
                // Create a basic client window object
                clientWindow = [[XCBWindow alloc] init];
                [clientWindow setWindow:requestWindow];
                [clientWindow setConnection:connection];
                [connection registerWindow:clientWindow];
            }

            // Create frame for the window (this will create the structure but we'll handle decoration)
            XCBFrame *frame = [[XCBFrame alloc] initWithClientWindow:clientWindow withConnection:connection];

            //NSLog(@"Created frame for client window, will apply GSTheme-only decoration");

            // Map the frame and client window
            [connection mapWindow:frame];
            [connection registerWindow:clientWindow];

            // Apply ONLY GSTheme decoration (no XCBKit titlebar drawing)
            [self performSelector:@selector(applyGSThemeOnlyDecoration:)
                       withObject:frame
                       afterDelay:0.1]; // Short delay to let frame be fully mapped

            free(geom_reply);
        } else {
            NSLog(@"Failed to get geometry for window %u, falling back to normal handling", requestWindow);
            // Fallback to normal XCBConnection handling
            [connection handleMapRequest:mapRequestEvent];
        }

    } @catch (NSException *exception) {
        NSLog(@"Exception in GSTheme map request handler: %@", exception.reason);
        // Fallback to normal handling
        [connection handleMapRequest:mapRequestEvent];
    }
}

- (void)applyGSThemeOnlyDecoration:(XCBFrame*)frame {
    @try {
        //NSLog(@"Applying GSTheme-only decoration to frame");

        // Get the titlebar from the frame
        XCBWindow *titlebarWindow = [frame childWindowForKey:TitleBar];
        if (titlebarWindow && [titlebarWindow isKindOfClass:[XCBTitleBar class]]) {
            XCBTitleBar *titlebar = (XCBTitleBar*)titlebarWindow;

            // Tell the client (via EWMH _NET_FRAME_EXTENTS) how much frame
            // decoration surrounds it, so GNUstep backends position their
            // content flush below the titlebar instead of guessing and
            // leaving a gap.  Mirrors the legacy XCBKit decoration path.
            {
                XCBWindow *client = [frame childWindowForKey:ClientWindow];
                if (client)
                {
                    EWMHService *ewmh = [EWMHService sharedInstanceWithConnection:self.connection];
                    [ewmh updateNetFrameExtentsForWindow:client];
                }
            }

            // Apply ONLY GSTheme rendering (no legacy/XCBKit drawing).
            // Newly mapped windows almost always get focus, so default active.
            BOOL success = [URSThemeIntegration renderGSThemeToWindow:frame
                                                                frame:frame
                                                                title:titlebar.windowTitle
                                                               active:YES];

            if (success) {
                //NSLog(@"GSTheme-only decoration applied successfully");

                // Add to managed list
                URSThemeIntegration *integration = [URSThemeIntegration sharedInstance];
                [integration.managedTitlebars addTitlebar:titlebar];
            } else {
                //NSLog(@"GSTheme-only decoration failed");
            }
        } else {
            //NSLog(@"No titlebar found in frame for GSTheme decoration");
        }

    } @catch (NSException *exception) {
        NSLog(@"Exception applying GSTheme-only decoration: %@", exception.reason);
    }
}

- (void)handleTitlebarExpose:(xcb_expose_event_t*)exposeEvent {
    @try {
        URSThemeIntegration *integration = [URSThemeIntegration sharedInstance];
        if (!integration.enabled) {
            return;
        }

        xcb_window_t exposedWindow = exposeEvent->window;

        // Check if the exposed window is a titlebar we're managing
        for (XCBTitleBar *titlebar in [integration.managedTitlebars titlebars]) {
            if ([titlebar window] == exposedWindow) {
                // This titlebar was exposed, re-apply GSTheme to override XCBKit redrawing
                // Find the frame by checking the titlebar's parent window
                XCBWindow *parentWindow = [titlebar parentWindow];
                XCBFrame *frame = nil;
                
                if (parentWindow && [parentWindow isKindOfClass:[XCBFrame class]]) {
                    frame = (XCBFrame*)parentWindow;
                }

                if (frame) {
                    //NSLog(@"Titlebar %u exposed, re-applying GSTheme", exposedWindow);

                    // Determine whether this window actually has keyboard focus
                    XCBWindow *exposeClient = [frame childWindowForKey:ClientWindow];
                    BOOL exposeIsActive = (self.focusManager.lastFocusedWindowId != XCB_NONE &&
                                           exposeClient != nil &&
                                           [exposeClient window] == self.focusManager.lastFocusedWindowId);

                    // Most Exposes, a burst of them after every step of a live
                    // resize among them, find the theme's drawing still in the
                    // pixmap; the connection has copied the exposed part from
                    // it already, so drawing the whole titlebar anew was pure
                    // cost (over a third of the CPU a resize took).
                    if ([URSThemeIntegration titlebar:titlebar
                                    isCurrentForFrame:frame
                                               active:exposeIsActive]) {
                        break;
                    }

                    // Re-apply GSTheme rendering to override the expose redraw
                    BOOL exposeSuccess = [URSThemeIntegration renderGSThemeToWindow:frame
                                                                             frame:frame
                                                                             title:titlebar.windowTitle
                                                                            active:exposeIsActive];

                    // Draw the updated pixmap into the window backing store so the
                    // compositor captures themed content (not blank) on its next paint.
                    if (exposeSuccess) {
                        [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];
                        [titlebar drawArea:[titlebar windowRect]];
                    }
                    // Compositor update is handled by the XCB_EXPOSE handler (updateWindow call)
                }
                break;
            }
        }
    } @catch (NSException *exception) {
        NSLog(@"Exception in titlebar expose handler: %@", exception.reason);
    }
}

- (void)adjustBorderForFixedSizeWindow:(xcb_window_t)clientWindowId {
    XCBWindow *ordinary = [connection windowForXCBId:clientWindowId];
    if ([ordinary framedAsOrdinary]) {
        // Its hints pin the size its borderless window had; the window
        // manager shows it as an ordinary, sizable window.
        [URSThemeIntegration unregisterFixedSizeWindow:clientWindowId];
        [ordinary setCanResize:YES];
        return;
    }
    @try {
        // Check if window has fixed size (min == max in WM_NORMAL_HINTS)
        xcb_size_hints_t sizeHints;
        if (xcb_icccm_get_wm_normal_hints_reply([connection connection],
                                                 xcb_icccm_get_wm_normal_hints([connection connection], clientWindowId),
                                                 &sizeHints,
                                                 NULL)) {
            BOOL isFixedSize = (sizeHints.flags & XCB_ICCCM_SIZE_HINT_P_MIN_SIZE) &&
                (sizeHints.flags & XCB_ICCCM_SIZE_HINT_P_MAX_SIZE) &&
                sizeHints.min_width == sizeHints.max_width &&
                sizeHints.min_height == sizeHints.max_height;

            if (!isFixedSize) {
                // A client's WM_NORMAL_HINTS can briefly say "fixed size" for
                // a window that is really resizable - gnustep-back publishes
                // that as a workaround for window managers that ignore other
                // non-resizable signals, before the client's real style is
                // known, and this method is called as early as MapRequest.
                // Once corrected hints arrive (this method is called again
                // from the WM_NORMAL_HINTS PropertyNotify handler below),
                // undo the registration - otherwise a window that was only
                // ever momentarily fixed-size stayed registered forever,
                // since nothing else ever reverses it, and Eau's zoom button
                // (URSThemeIntegration isFixedSizeWindow:) never came back.
                [URSThemeIntegration unregisterFixedSizeWindow:clientWindowId];
                XCBWindow *resizableClientW = [connection windowForXCBId:clientWindowId];
                if (resizableClientW) {
                    [resizableClientW setCanResize:YES];
                }
                return;
            }

            {
                //NSLog(@"Fixed-size window %u detected - removing border and extra buttons", clientWindowId);

                // Register as fixed-size window (for button hiding in GSTheme rendering)
                [URSThemeIntegration registerFixedSizeWindow:clientWindowId];

                // Also mark client window as non-resizable so WM won't offer resize or attempt programmatic resizes
                XCBWindow *clientW = [connection windowForXCBId:clientWindowId];
                if (clientW) {
                    [clientW setCanResize:NO];
                    //NSLog(@"Marked client window %u as non-resizable (canResize=NO)", clientWindowId);
                }

                // Find the frame for this client window and set its border to 0
                NSDictionary *windowsMap = [connection windowsMap];
                for (NSString *mapWindowId in windowsMap) {
                    XCBWindow *window = [windowsMap objectForKey:mapWindowId];

                    if (window && [window isKindOfClass:[XCBFrame class]]) {
                        XCBFrame *frame = (XCBFrame*)window;
                        XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];

                        if (clientWindow && [clientWindow window] == clientWindowId) {
                            // Set the frame's border width to 0
                            uint32_t borderWidth[] = {0};
                            xcb_configure_window([connection connection],
                                                 [frame window],
                                                 XCB_CONFIG_WINDOW_BORDER_WIDTH,
                                                 borderWidth);
                            [connection flush];
                            //NSLog(@"Removed border from frame %u for fixed-size window %u", [frame window], clientWindowId);
                            return;
                        }
                    }
                }
            }
        }
    } @catch (NSException *exception) {
        NSLog(@"Exception in adjustBorderForFixedSizeWindow: %@", exception.reason);
    }
}

- (void)resizeWindowTo70Percent:(xcb_window_t)clientWindowId {
    @try {
        // If the window is already managed by us (already decorated or currently minimized),
        // we must respect its existing geometry and state. Restoration from minimized state
        // is handled precisely by XCBConnection's handleMapRequest during the map sequence.
        XCBWindow *existingWindow = [connection windowForXCBId:clientWindowId];
        if (existingWindow && ([existingWindow decorated] || [existingWindow isMinimized])) {
            //NSLog(@"[WindowManager] Skipping automatic resize for already-managed window %u (decorated=%d, minimized=%d)", 
                  //clientWindowId, [existingWindow decorated], [existingWindow isMinimized]);
            return;
        }

        // Get the screen dimensions
        XCBScreen *screen = [[connection screens] objectAtIndex:0];
        uint16_t screenWidth = [screen width];
        uint16_t screenHeight = [screen height];
        
        // New windows open on the primary monitor, where the menu bar is,
        // within its usable area (struts of the menu bar and dock).
        NSRect workarea = [self.workareaManager usableRectOfPrimaryMonitor];
        
        // Golden ratio positioning (0.618) within the workarea
        // Position window at (1 - φ) ≈ 0.382 to lean left and top
        uint16_t goldenPosX = (uint16_t)(workarea.origin.x + workarea.size.width * 0.382);
        uint16_t goldenPosY = (uint16_t)(workarea.origin.y + workarea.size.height * 0.382);
        
        // Get current geometry to check if resizing is needed
        xcb_get_geometry_cookie_t geom_cookie = xcb_get_geometry([connection connection], clientWindowId);
        xcb_get_geometry_reply_t *geom_reply = xcb_get_geometry_reply([connection connection], geom_cookie, NULL);
        
        if (geom_reply) {
            // Respect ICCCM WM_NORMAL_HINTS: if the client is fixed-size, do not apply WM defaults
            xcb_size_hints_t sizeHints;
            BOOL appSpecifiedPosition = NO;
            if (xcb_icccm_get_wm_normal_hints_reply([connection connection],
                                                    xcb_icccm_get_wm_normal_hints([connection connection], clientWindowId),
                                                    &sizeHints,
                                                    NULL)) {
                if ((sizeHints.flags & XCB_ICCCM_SIZE_HINT_P_MIN_SIZE) &&
                    (sizeHints.flags & XCB_ICCCM_SIZE_HINT_P_MAX_SIZE) &&
                    sizeHints.min_width == sizeHints.max_width &&
                    sizeHints.min_height == sizeHints.max_height) {
                    //NSLog(@"resizeWindowTo70Percent: client %u is fixed-size; skipping WM defaults", clientWindowId);
                    free(geom_reply);
                    return;
                }
                // Same rule as ICCCMService -windowSpecifiesPosition: an
                // app-set screen position (USPosition, or PPosition away
                // from the origin) gets no WM default placement; XCBConnection
                // only keeps its frame out of struts.
                if (sizeHints.flags & XCB_ICCCM_SIZE_HINT_US_POSITION) {
                    appSpecifiedPosition = YES;
                } else if ((sizeHints.flags & XCB_ICCCM_SIZE_HINT_P_POSITION) &&
                           !(sizeHints.x == 0 && sizeHints.y == 0)) {
                    appSpecifiedPosition = YES;
                }
            }

            
            // Check window type
            EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
            XCBWindow *queryWindow = [[XCBWindow alloc] initWithXCBWindow:clientWindowId andConnection:connection];

            void *windowTypeReply = [ewmhService getProperty:[ewmhService EWMHWMWindowType]
                                                propertyType:XCB_ATOM_ATOM
                                                   forWindow:queryWindow
                                                      delete:NO
                                                      length:1];
            
            BOOL isDesktopWindow = NO;
            BOOL isDialogWindow = NO;
            if (windowTypeReply) {
                xcb_atom_t *atom = (xcb_atom_t *) xcb_get_property_value(windowTypeReply);
                if (atom) {
                    xcb_atom_t desktopAtom = [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeDesktop]];
                    xcb_atom_t dialogAtom = [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMWindowTypeDialog]];
                    if (*atom == desktopAtom) {
                        isDesktopWindow = YES;
                    } else if (*atom == dialogAtom) {
                        isDialogWindow = YES;
                    }
                }
                free(windowTypeReply);
            }
            
            // Check if window has fullscreen state
            BOOL isFullscreenState = NO;
            void *stateReply = [ewmhService getProperty:[ewmhService EWMHWMState]
                                           propertyType:XCB_ATOM_ATOM
                                              forWindow:queryWindow
                                                 delete:NO
                                                 length:UINT32_MAX];
            
            if (stateReply) {
                xcb_atom_t *atoms = (xcb_atom_t *) xcb_get_property_value(stateReply);
                uint32_t length = xcb_get_property_value_length(stateReply);
                xcb_atom_t fullscreenAtom = [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHWMStateFullscreen]];
                
                for (uint32_t i = 0; i < length; i++) {
                    if (atoms[i] == fullscreenAtom) {
                        isFullscreenState = YES;
                        break;
                    }
                }
                free(stateReply);
            }
            
            queryWindow = nil;
            // Use workarea as placement/clamping bounds so windows dodge struts
            // (menu bar at top, dock at bottom/side, etc.).
            uint16_t waY = (uint16_t)workarea.origin.y;
            uint16_t waW = (uint16_t)workarea.size.width;
            uint16_t waH = (uint16_t)workarea.size.height;

            // Clamp overly large windows before mapping.
            // Rule: if either dimension exceeds 90% of screen, resize to 80% of workarea
            BOOL exceedsNinetyPercent =
                ((uint32_t)geom_reply->width * 100 > (uint32_t)screenWidth * 90) ||
                ((uint32_t)geom_reply->height * 100 > (uint32_t)screenHeight * 90);

            /* A window the application placed itself and sized to fit the
               work area, title bar included, has the size it asked for on
               purpose (a document window using the whole usable height);
               only one that does not fit is too large for the screen. */
            uint16_t ordinaryTitleHeight = [[TitleBarSettingsService sharedInstance] heightForUtility:NO];
            BOOL fitsWorkarea = geom_reply->width <= waW &&
                (uint32_t)geom_reply->height + ordinaryTitleHeight <= waH;

            if (!isDesktopWindow && !isFullscreenState && exceedsNinetyPercent &&
                !(appSpecifiedPosition && fitsWorkarea)) {
                uint16_t clampedWidth = (uint16_t)(waW * 0.8);
                uint16_t clampedHeight = (uint16_t)(waH * 0.8);

                // Only resize; handleMapRequest will handle placement via cascade
                // (app-positioned dialogs keep their requested position).
                if (isDialogWindow && !appSpecifiedPosition) {
                    uint32_t sizeValues[] = {goldenPosX, goldenPosY, clampedWidth, clampedHeight};
                    xcb_configure_window([connection connection],
                                         clientWindowId,
                                 XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y |
                                 XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                         sizeValues);
                } else {
                    uint32_t sizeValues[] = {clampedWidth, clampedHeight};
                    xcb_configure_window([connection connection],
                                         clientWindowId,
                                 XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                                         sizeValues);
                }
                [connection flush];
            }

            // Only apply WM default placement for dialogs; normal windows are
            // placed by handleMapRequest using Classic HIG cascading.
            BOOL isAtOrigin = (geom_reply->x == 0 && geom_reply->y == 0);
            BOOL isFullScreenSize = (geom_reply->width >= screenWidth && geom_reply->height >= screenHeight);

            if (isAtOrigin && !appSpecifiedPosition &&
                (geom_reply->width < screenWidth) && !isDesktopWindow && !isFullscreenState) {
                if (isDialogWindow) {
                    uint16_t defaultX = goldenPosX;
                    uint16_t defaultY = goldenPosY;
                    uint32_t configValues[] = {defaultX, defaultY};
                    xcb_configure_window([connection connection],
                                         clientWindowId,
                                         XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y,
                                         configValues);
                    [connection flush];
                }
                // Non-dialog: leave at (0,0) - handleMapRequest cascade will position it.
            } else if (isDesktopWindow || isFullscreenState) {
                // Desktop/fullscreen windows: leave at their requested position.
            } else if (isAtOrigin && isFullScreenSize) {
                // Exactly full screen at origin: leave alone.
            } else if (!isDesktopWindow && !isFullscreenState && !appSpecifiedPosition &&
                       geom_reply->y < waY) {
                // WM-placed window overlaps top strut (e.g. menu bar).
                // Push it down so the title bar is accessible.  App-positioned
                // windows are kept out of struts when their frame is created.
                uint32_t configValues[] = {(uint32_t)geom_reply->x, waY};
                xcb_configure_window([connection connection],
                                     clientWindowId,
                                     XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y,
                                     configValues);
                [connection flush];
            }
            free(geom_reply);
        }
    } @catch (NSException *exception) {
        NSLog(@"Exception in resizeWindowTo70Percent: %@", exception.reason);
    }
}

- (void)applyGSThemeToRecentlyMappedWindow:(NSNumber*)windowIdNumber {
    @try {
        xcb_window_t windowId = [windowIdNumber unsignedIntValue];

        //NSLog(@"Applying GSTheme to recently mapped window: %u", windowId);

        // Find the frame for this client window
        NSDictionary *windowsMap = [self.connection windowsMap];

        for (NSString *mapWindowId in windowsMap) {
            XCBWindow *window = [windowsMap objectForKey:mapWindowId];

            if (window && [window isKindOfClass:[XCBFrame class]]) {
                XCBFrame *frame = (XCBFrame*)window;
                XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];

                // Check if this frame contains our client window
                if (clientWindow && [clientWindow window] == windowId) {
                    XCBWindow *titlebarWindow = [frame childWindowForKey:TitleBar];

                    if (titlebarWindow && [titlebarWindow isKindOfClass:[XCBTitleBar class]]) {
                        XCBTitleBar *titlebar = (XCBTitleBar*)titlebarWindow;

                        //NSLog(@"Found frame for client window %u, applying GSTheme to titlebar", windowId);

                        // Apply GSTheme rendering (this will override XCBKit's decoration).
                        // Newly mapped windows almost always get focus, so default active;
                        // windows adopted at startup do not.
                        BOOL adopting = self.connection.adoptingExistingWindows;
                        BOOL success = [URSThemeIntegration renderGSThemeToWindow:window
                                                                             frame:frame
                                                                             title:titlebar.windowTitle
                                                                            active:!adopting];

                        if (success) {
                            // Add to managed list so we can handle expose events
                            URSThemeIntegration *integration = [URSThemeIntegration sharedInstance];
                            [integration.managedTitlebars addTitlebar:titlebar];

                            //NSLog(@"Successfully applied GSTheme to titlebar for window %u: %@",
                                  //windowId, titlebar.windowTitle ?: @"(untitled)");

                            // Paint the GSTheme content into the titlebar's backing store NOW,
                            // before the compositor takes its first NameWindowPixmap snapshot.
                            // Without this, the compositor may capture the blank initial state
                            // (no drawArea has been called yet) and show a flash of undecorated
                            // content before the first Expose-driven redraw arrives.
                            [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];
                            [titlebar drawArea:[titlebar windowRect]];
                            [self.connection flush];

                            // Notify compositor about the new window content
                            if (self.compositingManager && [self.compositingManager compositingActive]) {
                                [self.compositingManager updateWindow:[frame window]];
                            }

                            // Auto-focus the client window - the frame and titlebar are now fully set up
                            // Focus after a small delay to ensure the window is properly rendered and ready
                            if (!adopting) {
                                [self performSelector:@selector(focusWindowAfterThemeApplied:)
                                           withObject:clientWindow
                                           afterDelay:0.1];
                            }
                        } else {
                            NSLog(@"Failed to apply GSTheme to titlebar for window %u", windowId);
                        }

                        return; // Found and processed
                    }
                }
            }
        }

        // If we couldn't find a frame, the window may be undecorated (dialogs, alerts, sheets, docks).
        // Undecorated windows have no titlebars, so GSTheme is not applicable — skip silently.
        XCBWindow *directWindow = [self.connection windowForXCBId:windowId];
        if (directWindow) {
            if (![directWindow decorated] || self.connection.adoptingExistingWindows) return;

            // Attempt a direct focus on the client window as a fallback.
            if ([self.focusManager isWindowFocusable:directWindow allowDesktop:NO]) {
                [self performSelector:@selector(focusWindowAfterThemeApplied:)
                           withObject:directWindow
                           afterDelay:0.1];
                return;
            }
        }

        NSLog(@"Could not find frame for client window %u", windowId);

    } @catch (NSException *exception) {
        NSLog(@"Exception applying GSTheme to recently mapped window: %@", exception.reason);
    }
}

- (void)reapplyGSThemeToTitlebar:(XCBTitleBar*)titlebar {
    @try {
        if (!titlebar) return;

        //NSLog(@"Reapplying GSTheme to titlebar: %@", titlebar.windowTitle);

        // Find the frame containing this titlebar
        NSDictionary *windowsMap = [self.connection windowsMap];

        for (NSString *windowId in windowsMap) {
            XCBWindow *window = [windowsMap objectForKey:windowId];

            if (window && [window isKindOfClass:[XCBFrame class]]) {
                XCBFrame *frame = (XCBFrame*)window;
                XCBWindow *frameTitle = [frame childWindowForKey:TitleBar];

                if (frameTitle && frameTitle == titlebar) {
                    // Determine whether this window actually has keyboard focus
                    XCBWindow *reapplyClient = [frame childWindowForKey:ClientWindow];
                    BOOL reapplyIsActive = (self.focusManager.lastFocusedWindowId != XCB_NONE &&
                                            reapplyClient != nil &&
                                            [reapplyClient window] == self.focusManager.lastFocusedWindowId);

                    // Reapply GSTheme rendering
                    [URSThemeIntegration renderGSThemeToWindow:window
                                                         frame:frame
                                                         title:titlebar.windowTitle
                                                        active:reapplyIsActive];
                    //NSLog(@"GSTheme reapplied to titlebar: %@", titlebar.windowTitle);
                    
                    // Notify compositor about the content change
                    if (self.compositingManager && [self.compositingManager compositingActive]) {
                        [self.compositingManager updateWindow:[frame window]];
                    }
                    return;
                }
            }
        }

        NSLog(@"Could not find frame for titlebar reapplication");

    } @catch (NSException *exception) {
        NSLog(@"Exception in GSTheme reapplication: %@", exception.reason);
    }
}

#pragma mark - Spatial Path Popup (modifier+click on titlebar)

/* Read a UTF-8 string property from an X11 window */
- (NSString *)readStringProperty:(xcb_atom_t)propertyAtom
                        forWindow:(xcb_window_t)windowId
{
    if (!propertyAtom || !windowId) return nil;

    xcb_connection_t *c = [self.connection connection];
    xcb_atom_t utf8Atom = [[XCBAtomService sharedInstanceWithConnection:self.connection]
                           atomFromCachedAtomsWithKey:@"UTF8_STRING"];
    if (!utf8Atom) {
        utf8Atom = [[XCBAtomService sharedInstanceWithConnection:self.connection]
                    cacheAtom:@"UTF8_STRING"];
    }

    xcb_get_property_cookie_t cookie = xcb_get_property(c, 0, windowId,
                                                         propertyAtom, utf8Atom,
                                                         0, 4096);
    xcb_generic_error_t *err = NULL;
    xcb_get_property_reply_t *reply = xcb_get_property_reply(c, cookie, &err);
    if (err) { free(err); return nil; }
    if (!reply) return nil;

    int len = xcb_get_property_value_length(reply);
    NSString *value = nil;
    if (len > 0) {
        value = [[NSString alloc] initWithBytes:xcb_get_property_value(reply)
                                         length:(NSUInteger)len
                                       encoding:NSUTF8StringEncoding];
    }
    free(reply);
    return value;
}

/* Handle a modifier+click on a titlebar that has _GW_SPATIAL_PATH set.
 * Returns YES if the event was consumed (popup shown). */
- (BOOL)handleSpatialPathTitleClick:(xcb_button_press_event_t *)pressEvent
{
    if (!pressEvent) return NO;

    /* Only left-click (button 1) with Control or Alt modifier */
    if (pressEvent->detail != XCB_BUTTON_INDEX_1)
        return NO;

    BOOL hasCtrl = (pressEvent->state & XCB_MOD_MASK_CONTROL) != 0;
    BOOL hasAlt  = (pressEvent->state & XCB_KEY_BUT_MASK_MOD_1) != 0;
    if (!hasCtrl && !hasAlt)
        return NO;

    /* Find the titlebar window */
    XCBWindow *window = [self.connection windowForXCBId:pressEvent->event];
    if (!window || ![window isKindOfClass:[XCBTitleBar class]])
        return NO;

    XCBTitleBar *titlebar = (XCBTitleBar *)window;
    XCBFrame *frame = (XCBFrame *)[titlebar parentWindow];
    if (!frame || ![frame isKindOfClass:[XCBFrame class]])
        return NO;

    XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];
    if (!clientWindow)
        return NO;

    xcb_window_t clientId = [clientWindow window];

    /* Read _GW_SPATIAL_PATH atom from the client window */
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:self.connection];
    xcb_atom_t spatialPathAtom = [atomService atomFromCachedAtomsWithKey:@"_GW_SPATIAL_PATH"];
    if (spatialPathAtom == XCB_ATOM_NONE) {
        spatialPathAtom = [atomService cacheAtom:@"_GW_SPATIAL_PATH"];
    }

    NSString *spatialPath = [self readStringProperty:spatialPathAtom
                                           forWindow:clientId];
    if (!spatialPath || [spatialPath length] == 0)
        return NO;

    //NSLog(@"[SpatialPath] Modifier+click on titlebar for client %u, path='%@'",
          //clientId, spatialPath);

    /* Release the implicit grab so the menu can track */
    xcb_allow_events([self.connection connection],
                     XCB_ALLOW_ASYNC_POINTER, pressEvent->time);

    /* Build path components matching GWViewerPathsPopUp's behavior.
     * NSString's -pathComponents returns the root "/" as a proper component,
     * unlike componentsSeparatedByString:@"/" which drops it to an empty string. */
    NSArray *components = [spatialPath pathComponents];
    NSString *progPath = nil;
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];

    for (NSString *comp in components) {
        if ([comp isEqualToString:@"/"]) {
            progPath = @"/";
        } else if (progPath == nil) {
            progPath = comp;
        } else if ([progPath isEqualToString:@"/"]) {
            progPath = [progPath stringByAppendingPathComponent:comp];
        } else {
            progPath = [progPath stringByAppendingPathComponent:comp];
        }

        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:comp
                                                       action:@selector(spatialPathMenuItemSelected:)
                                                keyEquivalent:@""];
        [item setTarget:self];
        [item setRepresentedObject:progPath];
        [menu addItem:item];
    }

    if ([menu numberOfItems] == 0) {
        return NO;
    }

    /* Show the menu centered on the titlebar */
    XCBRect titlebarRect = [titlebar windowRect];
    XCBRect frameRect = [frame windowRect];
    XCBScreen *screen = [[self.connection screens] objectAtIndex:0];
    uint16_t screenHeight = [screen height];

    /* Position at center of the titlebar, in GNUstep Y-flipped coordinates */
    CGFloat centerX = frameRect.position.x + (titlebarRect.size.width / 2.0);
    CGFloat centerY = screenHeight - frameRect.position.y - (titlebarRect.size.height / 2.0);
    NSPoint menuLocation = NSMakePoint(centerX, centerY);

    NSEvent *menuEvent = [NSEvent mouseEventWithType:NSLeftMouseDown
                                            location:menuLocation
                                       modifierFlags:0
                                           timestamp:0
                                        windowNumber:0
                                             context:nil
                                         eventNumber:0
                                          clickCount:1
                                            pressure:0];

    /* Store reference to the client window for the menu action */
    _spatialPathClientWindow = clientId;

    //NSLog(@"[SpatialPath] Showing path popup at (%.0f, %.0f) for '%@'",
          //menuLocation.x, menuLocation.y, spatialPath);

    [NSMenu popUpContextMenu:menu withEvent:menuEvent forView:nil];

    return YES;
}

/* Called when the user selects a path from the spatial path popup */
- (void)spatialPathMenuItemSelected:(NSMenuItem *)sender
{
    NSString *targetPath = [sender representedObject];
    if (!targetPath || _spatialPathClientWindow == XCB_NONE) {
        return;
    }

    //NSLog(@"[SpatialPath] User selected path '%@' for client window %u",
          //targetPath, _spatialPathClientWindow);

    /* Write the target path to _GW_SPATIAL_NAVIGATE on the client window */
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:self.connection];
    xcb_atom_t navAtom = [atomService atomFromCachedAtomsWithKey:@"_GW_SPATIAL_NAVIGATE"];
    if (navAtom == XCB_ATOM_NONE) {
        navAtom = [atomService cacheAtom:@"_GW_SPATIAL_NAVIGATE"];
    }

    xcb_atom_t utf8Atom = [atomService atomFromCachedAtomsWithKey:@"UTF8_STRING"];
    if (utf8Atom == XCB_ATOM_NONE) {
        utf8Atom = [atomService cacheAtom:@"UTF8_STRING"];
    }

    const char *cpath = [targetPath UTF8String];
    xcb_change_property([self.connection connection],
                        XCB_PROP_MODE_REPLACE,
                        _spatialPathClientWindow,
                        navAtom,
                        utf8Atom,
                        8,  /* 8-bit data */
                        (uint32_t)strlen(cpath),
                        cpath);
    [self.connection flush];

    //NSLog(@"[SpatialPath] Wrote '%@' to _GW_SPATIAL_NAVIGATE on window %u",
          //targetPath, _spatialPathClientWindow);

    _spatialPathClientWindow = XCB_NONE;
}

// Handle compositor updates during window drag or resize
- (void)handleCompositingDuringMotion:(xcb_motion_notify_event_t*)motionEvent {
    if (!self.compositingManager || ![self.compositingManager compositingActive]) {
        return;
    }
    
    @try {
        // Check if this is a drag operation (window being moved)
        if ([connection dragState]) {
            // Find the titlebar being dragged
            XCBWindow *window = [connection windowForXCBId:motionEvent->event];
            if (!window || ![window isKindOfClass:[XCBTitleBar class]]) {
                return;
            }
            
            XCBFrame *frame = (XCBFrame*)[window parentWindow];
            if (!frame || ![frame isKindOfClass:[XCBFrame class]]) {
                return;
            }
            
            // Get the frame's current position (after moveTo: was called)
            XCBRect frameRect = [frame windowRect];
            [self.wobblyWindowsController frameDragged:frame
                                               pointer:NSMakePoint(motionEvent->root_x,
                                                                   motionEvent->root_y)];
            
            // Notify compositor of window move (efficient - doesn't recreate picture)
            [self.compositingManager moveWindow:[frame window] 
                                              x:frameRect.position.x 
                                              y:frameRect.position.y];
            
            // Perform immediate repair during drag for responsive visual feedback
            [self.compositingManager performRepairNow];
        } else if ([connection resizeState]) {
            // Resize case - already handled by handleResizeDuringMotion, but ensure compositor updates
            XCBWindow *window = [connection windowForXCBId:motionEvent->event];
            XCBFrame *frame = nil;
            
            if ([window isKindOfClass:[XCBFrame class]]) {
                frame = (XCBFrame*)window;
            }
            
            if (frame) {
                XCBRect frameRect = [frame windowRect];
                [self.compositingManager resizeWindow:[frame window]
                                                    x:frameRect.position.x
                                                    y:frameRect.position.y
                                                width:frameRect.size.width
                                               height:frameRect.size.height];
                // Compositor repaints at its own cadence; no need to force full repair
                // on every motion pixel (that would stall the resize pipeline).
            }
        }
    } @catch (NSException *exception) {
        // Silently ignore exceptions during motion to avoid spam
    }
}

#pragma mark - Cleanup

- (void)cleanupRootWindowEventMask {
    //NSLog(@"[WindowManager] Cleaning up root window event mask");
    
    @try {
        XCBScreen *screen = [[connection screens] objectAtIndex:0];
        XCBWindow *rootWindow = [[XCBWindow alloc] initWithXCBWindow:[[screen rootWindow] window] 
                                                        andConnection:connection];
        
        uint32_t values[1];
        values[0] = XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY;
        
        BOOL success = [rootWindow changeAttributes:values 
                                           withMask:XCB_CW_EVENT_MASK 
                                            checked:NO];
        
        if (success) {
            //NSLog(@"[WindowManager] Successfully restored root window event mask");
        } else {
            NSLog(@"[WindowManager] Warning: Failed to restore root window event mask");
        }
        
        [connection flush];
        
    } @catch (NSException *exception) {
        NSLog(@"[WindowManager] Exception in cleanupRootWindowEventMask: %@", exception.reason);
    }
}

- (void)cleanupBeforeExit
{
    // Replaced, signalled and quitting all end here and then in
    // -applicationWillTerminate:.  A second pass would take the windows the
    // next window manager framed in the meantime back out of its frames.
    if (self.cleanedUpBeforeExit) {
        return;
    }
    self.cleanedUpBeforeExit = YES;

    //NSLog(@"[WindowManager] ========== Starting comprehensive cleanup ==========");
    
    @try {
        // Step 0: Clean up compositing if active
        if (self.compositingManager && [self.compositingManager compositingActive]) {
            //NSLog(@"[WindowManager] Step 0: Deactivating compositing");
            [self.compositingManager deactivateCompositing];
            [self.compositingManager cleanup];
            self.compositingManager = nil;
        }
        
        // Step 1: Clean up keyboard grabs
        //NSLog(@"[WindowManager] Step 1: Cleaning up keyboard grabs");
        [self.keyboardManager cleanupKeyboardGrabbing];
        [self.overviewController tearDown];
        [self.showDesktopController tearDown];
        [self.flipSideController windowManagerWillExit];
        
        // Step 2: Undecorate and restore all client windows
        //NSLog(@"[WindowManager] Step 2: Restoring all client windows");
        [self undecoratAllWindows];
        
        // Step 3: Clear EWMH properties
        //NSLog(@"[WindowManager] Step 3: Clearing EWMH properties");
        [self clearEWMHProperties];
        
        // Step 4: Release window manager selection ownership
        //NSLog(@"[WindowManager] Step 4: Releasing WM selection ownership");
        [self releaseWMSelection];
        
        // Step 5: Restore root window event mask
        //NSLog(@"[WindowManager] Step 5: Restoring root window event mask");
        [self cleanupRootWindowEventMask];
        
        // Step 6: Flush all changes to X server
        //NSLog(@"[WindowManager] Step 6: Flushing changes to X server");
        [connection flush];
        xcb_aux_sync([connection connection]);
        
        //NSLog(@"[WindowManager] ========== Cleanup completed successfully ==========");
        
    } @catch (NSException *exception) {
        NSLog(@"[WindowManager] Exception during cleanup: %@", exception.reason);
    }
}

- (void)undecoratAllWindows
{
    @try {
        if (!connection) {
            //NSLog(@"[WindowManager] No connection available for window cleanup");
            return;
        }
        
        NSDictionary *windowsMap = [connection windowsMap];
        if (!windowsMap || [windowsMap count] == 0) {
            //NSLog(@"[WindowManager] No windows to clean up");
            return;
        }
        
        //NSLog(@"[WindowManager] Cleaning up %lu managed windows", (unsigned long)[windowsMap count]);
        
        XCBScreen *screen = [[connection screens] objectAtIndex:0];
        XCBWindow *rootWindow = [screen rootWindow];
        
        // Collect all frames first to avoid modifying dictionary while iterating
        NSMutableArray *framesToCleanup = [NSMutableArray array];
        
        for (NSString *windowId in windowsMap) {
            XCBWindow *window = [windowsMap objectForKey:windowId];
            if (window && [window isKindOfClass:[XCBFrame class]]) {
                [framesToCleanup addObject:window];
            }
        }
        
        //NSLog(@"[WindowManager] Found %lu frames to clean up", (unsigned long)[framesToCleanup count]);
        
        // Preserve original stacking order before undecorating.
        // Query the current X tree to get bottom-to-top order of managed windows.
        NSMutableArray *clientStackOrder = [NSMutableArray array];
        {
            xcb_query_tree_cookie_t treeCookie = xcb_query_tree([connection connection], [rootWindow window]);
            xcb_query_tree_reply_t *treeReply = xcb_query_tree_reply([connection connection], treeCookie, NULL);
            if (treeReply) {
                xcb_window_t *children = xcb_query_tree_children(treeReply);
                int numChildren = xcb_query_tree_children_length(treeReply);
                for (int i = 0; i < numChildren; i++) {
                    XCBWindow *win = [connection windowForXCBId:children[i]];
                    if ([win isKindOfClass:[XCBFrame class]]) {
                        XCBWindow *client = [(XCBFrame *)win childWindowForKey:ClientWindow];
                        if (client)
                            [clientStackOrder addObject:client];
                    } else if (win) {
                        [clientStackOrder addObject:win];
                    }
                }
                free(treeReply);
            }
        }
        
        // Clean up each frame
        for (XCBFrame *frame in framesToCleanup) {
            @try {
                XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];
                
                if (clientWindow) {
                    //NSLog(@"[WindowManager] Restoring client window %u", [clientWindow window]);

                    // Translate client coordinates to root-space before reparenting.
                    // clientWindow.windowRect is relative to the frame and causes
                    // incorrect placement if used directly for root reparent.
                    int16_t rootX = 0;
                    int16_t rootY = 0;
                    xcb_translate_coordinates_reply_t *translated =
                        xcb_translate_coordinates_reply([connection connection],
                                                       xcb_translate_coordinates([connection connection],
                                                                                 [clientWindow window],
                                                                                 [rootWindow window],
                                                                                 0,
                                                                                 0),
                                                       NULL);

                    if (translated) {
                        rootX = translated->dst_x;
                        rootY = translated->dst_y;
                        free(translated);
                    } else {
                        XCBRect frameRect = [frame windowRect];
                        XCBRect clientRect = [clientWindow windowRect];
                        rootX = frameRect.position.x + clientRect.position.x;
                        rootY = frameRect.position.y + clientRect.position.y;
                    }

                    // Reparent client back to root window
                    xcb_reparent_window([connection connection],
                                      [clientWindow window],
                                      [rootWindow window],
                                      rootX,
                                      rootY);
                    
                    // Unmap the frame (this hides the decorations)
                    xcb_unmap_window([connection connection], [frame window]);
                    
                    // Mark client as not decorated
                    [clientWindow setDecorated:NO];
                    
                    //NSLog(@"[WindowManager] Client window %u restored to root at %d,%d", [clientWindow window], rootX, rootY);
                }
                
                // Destroy the frame window (this will also clean up titlebar and buttons)
                xcb_destroy_window([connection connection], [frame window]);
                
            } @catch (NSException *exception) {
                NSLog(@"[WindowManager] Exception cleaning up frame %u: %@", [frame window], exception.reason);
            }
        }
        
        // Restore original stacking order for client windows.
        // After reparenting, each window ends up on top, reversing their order.
        // Apply XCB_STACK_MODE_BELOW from bottom to top to restore the original layout.
        for (XCBWindow *client in clientStackOrder) {
            uint32_t values[] = {XCB_STACK_MODE_BELOW};
            xcb_configure_window([connection connection], [client window],
                                 XCB_CONFIG_WINDOW_STACK_MODE, values);
        }
        
        [connection flush];
        
    } @catch (NSException *exception) {
        NSLog(@"[WindowManager] Exception in undecoratAllWindows: %@", exception.reason);
    }
}

- (void)clearEWMHProperties
{
    @try {
        if (!connection) {
            //NSLog(@"[WindowManager] No connection available for EWMH cleanup");
            return;
        }
        
        XCBScreen *screen = [[connection screens] objectAtIndex:0];
        XCBWindow *rootWindow = [screen rootWindow];
        EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
        
        //NSLog(@"[WindowManager] Clearing EWMH properties from root window");
        
        // Clear _NET_SUPPORTING_WM_CHECK
        xcb_delete_property([connection connection],
                          [rootWindow window],
                          [[ewmhService atomService] atomFromCachedAtomsWithKey:@"_NET_SUPPORTING_WM_CHECK"]);
        
        // Clear _NET_ACTIVE_WINDOW
        xcb_delete_property([connection connection],
                          [rootWindow window],
                          [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHActiveWindow]]);
        
        // Clear _NET_CLIENT_LIST
        xcb_delete_property([connection connection],
                          [rootWindow window],
                          [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHClientList]]);
        
        // Clear _NET_CLIENT_LIST_STACKING
        xcb_delete_property([connection connection],
                          [rootWindow window],
                          [[ewmhService atomService] atomFromCachedAtomsWithKey:[ewmhService EWMHClientListStacking]]);
        
        [connection flush];
        //NSLog(@"[WindowManager] EWMH properties cleared");
        
    } @catch (NSException *exception) {
        NSLog(@"[WindowManager] Exception clearing EWMH properties: %@", exception.reason);
    }
}

- (void)releaseWMSelection
{
    @try {
        if (!connection) {
            //NSLog(@"[WindowManager] No connection available for selection release");
            return;
        }
        
        //NSLog(@"[WindowManager] Releasing WM_S0 selection ownership");
        
        XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:connection];
        xcb_atom_t wmS0Atom = [atomService cacheAtom:@"WM_S0"];
        
        // A replacing window manager already owns the selection by the time
        // this one shuts down; releasing it then would send the newcomer a
        // SelectionClear and make it quit too.
        xcb_get_selection_owner_reply_t *ownerReply =
            xcb_get_selection_owner_reply([connection connection],
                                          xcb_get_selection_owner([connection connection], wmS0Atom), NULL);
        BOOL stillOwner = ownerReply != NULL && selectionManagerWindow != nil
                          && ownerReply->owner == [selectionManagerWindow window];
        free(ownerReply);
        if (!stillOwner) {
            return;
        }

        // Set selection owner to None (releases ownership)
        xcb_set_selection_owner([connection connection],
                               XCB_NONE,
                               wmS0Atom,
                               XCB_CURRENT_TIME);
        
        [connection flush];
        
    } @catch (NSException *exception) {
        NSLog(@"[WindowManager] Exception releasing WM selection: %@", exception.reason);
    }
}

- (void)handleSelectionClear:(xcb_selection_clear_event_t *)event
{
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:connection];
    xcb_atom_t wmS0Atom = [atomService cacheAtom:@"WM_S0"];
    
    // Check if this is the WM_S0 selection being cleared (we're being replaced)
    if (event->selection == wmS0Atom) {
        //NSLog(@"[WindowManager] WM_S0 selection cleared - another WM is taking over");
        //NSLog(@"[WindowManager] Timestamp: %u, Owner: %u", event->time, event->owner);
        
        // Initiate clean shutdown
        [self cleanupBeforeExit];
        
        // Destroy our selection window if we have one
        if (selectionManagerWindow) {
            xcb_destroy_window([connection connection], [selectionManagerWindow window]);
            [connection flush];
            //NSLog(@"[WindowManager] Selection manager window destroyed");
        }
        
        // Terminate the application gracefully
        //NSLog(@"[WindowManager] Terminating to allow new WM to take over");
        [NSApp terminate:nil];
    } else {
        //NSString *selectionName = [atomService atomNameFromAtom:event->selection];
        ////NSLog(@"[WindowManager] SelectionClear for non-WM selection: %@", selectionName);
    }
}

#pragma mark - Window Title Updates

// The _CONTENT_ACTIVITY property is set by apps (gershwin-terminal)
// to report that their window content changed.  Unlike X Damage it fires
// regardless of visibility - crucial for WindowShaded windows, whose client is
// clipped by the shrunk frame and therefore emits no Damage.  The activity
// flag itself lives in XCBFrame (-noteContentChanged).
- (xcb_atom_t)gershwinContentActivityAtom
{
    static xcb_atom_t atom = XCB_NONE;
    static BOOL lookedUp = NO;
    if (!lookedUp) {
        lookedUp = YES;
        xcb_connection_t *conn = [connection connection];
        if (conn) {
            xcb_intern_atom_cookie_t c =
                xcb_intern_atom(conn, 0,
                                strlen("_CONTENT_ACTIVITY"),
                                "_CONTENT_ACTIVITY");
            xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(conn, c, NULL);
            if (r) { atom = r->atom; free(r); }
        }
    }
    return atom;
}

- (void)noteContentActivityFromProperty:(xcb_window_t)windowId
{
    // Resolve the owning managed frame by walking the tracked window
    // hierarchy (cheap, in-process).  The property is set on the client
    // window, whose parent is the frame.
    XCBWindow *cur = [connection windowForXCBId:windowId];
    XCBFrame *frame = nil;
    for (int i = 0; i < 16 && cur; i++) {
        if ([cur isKindOfClass:[XCBFrame class]]) {
            frame = (XCBFrame *)cur;
            break;
        }
        cur = [cur parentWindow];
    }
    if (frame)
        [frame noteContentChanged];
}

- (void)updateEditedDocumentFromProperty:(xcb_property_notify_event_t *)event
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
    NSString *name = [[XCBAtomService sharedInstanceWithConnection:connection]
                         atomNameFromAtom:event->atom];
    if (![name isEqualToString:[ewmhService GNUStepWmAttr]]) {
        return;
    }

    XCBWindow *client = [connection windowForXCBId:event->window];
    XCBWindow *frame = [client parentWindow];
    if (![frame isKindOfClass:[XCBFrame class]]
        || [(XCBFrame *)frame childWindowForKey:ClientWindow] != client) {
        return;
    }
    // The level and the style of a window arrive in the same property.
    BOOL edited = [ewmhService clientDeclaresEditedDocument:client];
    if (edited == [client documentEdited]) {
        return;
    }
    [client setDocumentEdited:edited];
    [URSThemeIntegration redrawTitlebarOfFrame:(XCBFrame *)frame];
    [connection flush];
}

- (void)handleWindowTitlePropertyChange:(xcb_property_notify_event_t*)event
{
    if (!event) {
        return;
    }

    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:connection];
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];

    NSString *atomName = [atomService atomNameFromAtom:event->atom];
    if (!atomName) {
        return;
    }

    BOOL isWmName = [atomName isEqualToString:[icccmService WMName]];
    BOOL isNetWmName = [atomName isEqualToString:[ewmhService EWMHWMName]];
    BOOL isNetWmVisibleName = [atomName isEqualToString:[ewmhService EWMHWMVisibleName]];

    if (!isWmName && !isNetWmName && !isNetWmVisibleName) {
        return;
    }

    XCBWindow *eventWindow = [connection windowForXCBId:event->window];
    if (!eventWindow) {
        return;
    }

    XCBFrame *frame = nil;
    XCBTitleBar *titlebar = nil;
    XCBWindow *clientWindow = nil;

    if ([eventWindow isKindOfClass:[XCBFrame class]]) {
        frame = (XCBFrame *)eventWindow;
        clientWindow = [frame childWindowForKey:ClientWindow];
    } else if ([eventWindow isKindOfClass:[XCBTitleBar class]]) {
        titlebar = (XCBTitleBar *)eventWindow;
        frame = (XCBFrame *)[titlebar parentWindow];
        if (frame) {
            clientWindow = [frame childWindowForKey:ClientWindow];
        }
    } else if ([eventWindow parentWindow] && [[eventWindow parentWindow] isKindOfClass:[XCBFrame class]]) {
        frame = (XCBFrame *)[eventWindow parentWindow];
        clientWindow = [frame childWindowForKey:ClientWindow];
    } else {
        NSDictionary *windowsMap = [connection windowsMap];
        for (NSString *mapWindowId in windowsMap) {
            XCBWindow *mapWindow = [windowsMap objectForKey:mapWindowId];
            if (mapWindow && [mapWindow isKindOfClass:[XCBFrame class]]) {
                XCBFrame *testFrame = (XCBFrame *)mapWindow;
                XCBWindow *testClient = [testFrame childWindowForKey:ClientWindow];
                if (testClient && [testClient window] == event->window) {
                    frame = testFrame;
                    clientWindow = testClient;
                    break;
                }
            }
        }
    }

    if (frame && !titlebar) {
        XCBWindow *titlebarWindow = [frame childWindowForKey:TitleBar];
        if (titlebarWindow && [titlebarWindow isKindOfClass:[XCBTitleBar class]]) {
            titlebar = (XCBTitleBar *)titlebarWindow;
        }
    }

    if (!titlebar) {
        return;
    }

    NSString *newTitle = [(clientWindow ? clientWindow : eventWindow) title];

    // One retitle arrives as several notifies (WM_NAME, _NET_WM_NAME, the
    // frame's copy of the name), and a titlebar rendered again with the title
    // it shows already cost a theme render and its round trips each time.
    if (newTitle != nil && [newTitle isEqualToString:[titlebar windowTitle]]) {
        return;
    }

    [titlebar setInternalTitle:newTitle];

    if ([titlebar isGSThemeActive] && [[URSThemeIntegration sharedInstance] enabled]) {
        // Use the focus manager to determine active state — frame.isFocused
        // is never actually set anywhere, so it's always NO.
        XCBWindow *titleClient = [frame childWindowForKey:ClientWindow];
        BOOL isActive = (self.focusManager.lastFocusedWindowId != XCB_NONE &&
                         titleClient != nil &&
                         [titleClient window] == self.focusManager.lastFocusedWindowId);
        [URSThemeIntegration renderGSThemeToWindow:frame
                                             frame:frame
                                             title:newTitle
                                            active:isActive];
        [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];
        [titlebar drawArea:[titlebar windowRect]];
        [connection flush];
    } else {
        [titlebar setWindowTitle:newTitle];
        [titlebar drawArea:[titlebar windowRect]];
        [connection flush];
    }
}


#pragma mark - Cleanup

- (void)dealloc
{
    // Clean up keyboard grabs first
    [self.keyboardManager cleanupKeyboardGrabbing];
    [self.overviewController tearDown];
    [self.showDesktopController tearDown];

    // Remove from run loop if integrated - must match all modes added in setupXCBEventIntegration
    [self teardownXCBEventIntegration];

    // Remove notification center observers
    [[NSNotificationCenter defaultCenter] removeObserver:self];

    // ARC handles memory management automatically
}

- (void)focusWindowAfterThemeApplied:(XCBWindow *)clientWindow
{
    [self.focusManager focusWindowAfterThemeApplied:clientWindow];
}

- (void)focusNewlyMappedWindow:(XCBWindow *)clientWindow
{
    [self.focusManager focusNewlyMappedWindow:clientWindow];
}

- (void)removeWindowFromRecentlyFocused:(NSNumber *)windowIdNum
{
    [self.focusManager removeWindowFromRecentlyFocused:windowIdNum];
}

@end