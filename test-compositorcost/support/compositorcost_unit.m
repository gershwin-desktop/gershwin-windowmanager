/* compositorcost_unit.m - ARC half of the compositor cost test.
 *
 * URSCompositingManager.m is ARC and the GNUstep ObjectTesting macros are
 * not, so this file drives the class under test and reports plain C values
 * back to compositorcost.m.
 *
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later OR BSD-2-Clause
 */
// First, as in the WindowManager build: it sets the feature macros the
// system headers are read with.
#include "../../WindowManager/URSCompositingManager.m"
#import "URSCompositorLookup.h"
#include <setjmp.h>
#include <signal.h>
#include <unistd.h>

static XCBConnection *CCConnection;
static URSCompositingManager *CCManager;
static xcb_window_t CCWindow;

// An override-redirect window, so a window manager running on the display
// does not frame it.
static xcb_window_t CCCreateWindow(void)
{
    xcb_connection_t *conn = [CCConnection connection];
    xcb_screen_t *screen = [[[CCConnection screens] firstObject] screen];
    xcb_window_t win = xcb_generate_id(conn);
    uint32_t values[] = { 1 };
    xcb_create_window(conn, XCB_COPY_FROM_PARENT, win, screen->root, 40, 40, 200, 120, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual,
                      XCB_CW_OVERRIDE_REDIRECT, values);
    xcb_map_window(conn, win);
    xcb_flush(conn);
    return win;
}

int CCReady(void)
{
    @autoreleasepool {
        NSString *display = [[[NSProcessInfo processInfo] environment] objectForKey:@"DISPLAY"];
        if (display == nil) {
            return 0;
        }
        CCConnection = [[XCBConnection alloc] initWithDisplay:display asWindowManager:NO];
        CCManager = [URSCompositingManager sharedManager];
        if (CCConnection == nil || ![CCManager initializeWithConnection:CCConnection]) {
            return 0;
        }
        CCManager.compositingActive = YES;
        CCWindow = CCCreateWindow();
        [CCManager registerWindow:CCWindow];
        return [CCManager findCWindow:CCWindow] != nil;
    }
}

int CCMoveKeepsStackingOrder(void)
{
    @autoreleasepool {
        [CCManager rebuildStackingOrderCache];
        CCManager.stackingOrderDirty = NO;
        [CCManager moveWindow:CCWindow x:60 y:50];
        return !CCManager.stackingOrderDirty;
    }
}

int CCRestackDirtiesStackingOrder(void)
{
    @autoreleasepool {
        [CCManager rebuildStackingOrderCache];
        CCManager.stackingOrderDirty = NO;
        [CCManager noteStackPosition:XCB_NONE forWindow:CCWindow];
        [CCManager noteStackPosition:CCWindow + 1 forWindow:CCWindow];
        return CCManager.stackingOrderDirty;
    }
}

int CCLookupFindsTheCompositor(void)
{
    @autoreleasepool {
        BOOL wasActive = CCManager.compositingActive;
        CCManager.compositingActive = NO;
        BOOL inactive = URSCompositor() == CCManager && URSActiveCompositor() == nil;
        CCManager.compositingActive = YES;
        BOOL active = URSActiveCompositor() == CCManager;
        CCManager.compositingActive = wasActive;
        return inactive && active;
    }
}

// One round trip: everything sent before it has been handled.
static void CCSync(xcb_connection_t *conn)
{
    free(xcb_get_input_focus_reply(conn, xcb_get_input_focus(conn), NULL));
}

// The other cases only need the bookkeeping; painting needs the root buffer
// and pictures that activating creates.
static BOOL CCActivate(void)
{
    if (CCManager.rootBuffer != XCB_NONE) {
        return YES;
    }
    CCManager.compositingActive = NO;
    return [CCManager activateCompositing] && CCManager.rootBuffer != XCB_NONE;
}

static BOOL CCRegionLiesWithin(xcb_xfixes_region_t region, xcb_rectangle_t box)
{
    xcb_connection_t *conn = [CCConnection connection];
    if (region == XCB_NONE) {
        return NO;
    }
    xcb_xfixes_fetch_region_reply_t *reply =
        xcb_xfixes_fetch_region_reply(conn, xcb_xfixes_fetch_region(conn, region), NULL);
    if (reply == NULL) {
        return NO;
    }
    xcb_rectangle_t e = reply->extents;
    free(reply);
    return e.width == 0 || e.height == 0 ||
        (e.x >= box.x && e.y >= box.y &&
         e.x + e.width <= box.x + box.width && e.y + e.height <= box.y + box.height);
}

// Once both buffers of the flip chain have been filled, each one misses only
// what was damaged since its last turn.
int CCPresentCopiesOnlyDamage(void)
{
    @autoreleasepool {
        if (!CCActivate() || !CCManager.presentAvailable) {
            return 0;
        }
        xcb_connection_t *conn = [CCConnection connection];
        xcb_rectangle_t small = { 10, 10, 30, 20 };
        for (int i = 0; i < 4; i++) {
            xcb_xfixes_region_t damage = xcb_generate_id(conn);
            xcb_xfixes_create_region(conn, damage, 1, &small);
            [CCManager paintAll:damage within:small];
            xcb_xfixes_destroy_region(conn, damage);
        }
        return CCRegionLiesWithin(CCManager.presentPendingDamage0, small) &&
            CCRegionLiesWithin(CCManager.presentPendingDamage1, small);
    }
}

static void CCFill(xcb_window_t win, uint32_t pixel)
{
    xcb_connection_t *conn = [CCConnection connection];
    xcb_change_window_attributes(conn, win, XCB_CW_BACK_PIXEL, &pixel);
    xcb_clear_area(conn, 0, win, 0, 0, 0, 0);
    [CCManager findCWindow:win].damaged = YES;
}

static NSData *CCScreenPicture(void)
{
    xcb_connection_t *conn = [CCConnection connection];
    xcb_get_image_reply_t *reply = xcb_get_image_reply(conn,
        xcb_get_image(conn, XCB_IMAGE_FORMAT_Z_PIXMAP, CCManager.rootPixmap, 0, 0,
                      CCManager.screenWidth, CCManager.screenHeight, ~0u), NULL);
    if (reply == NULL) {
        return nil;
    }
    NSData *data = [NSData dataWithBytes:xcb_get_image_data(reply)
                                  length:xcb_get_image_data_length(reply)];
    free(reply);
    return data;
}

// Paints what is damaged now, as performRepair does but without its frame cap.
static void CCPaintDamage(void)
{
    xcb_xfixes_region_t damage = CCManager.allDamage;
    if (damage == XCB_NONE) {
        return;
    }
    CCManager.allDamage = XCB_NONE;
    [CCManager paintAll:damage within:CCManager.allDamageBounds];
    xcb_xfixes_destroy_region([CCConnection connection], damage);
}

// The picture after a pass of the drag against the one a full repaint gives.
static BOOL CCDragShowsWhatARepaintShows(void)
{
    CCPaintDamage();
    NSData *dragged = CCScreenPicture();
    xcb_window_t window = CCManager.draggedWindow;
    CCManager.draggedWindow = XCB_NONE;
    [CCManager damageScreen];
    CCPaintDamage();
    NSData *repainted = CCScreenPicture();
    CCManager.draggedWindow = window;
    return dragged != nil && [dragged isEqual:repainted];
}

// Bit 0: frames of a drag leave the windows underneath alone.  Bit 1: the
// screen shows the same as after a full repaint.  Bit 2: also once a window
// underneath has changed.  Bit 3: nothing is kept when the drag is over.
int CCDragKeepsBackdrop(void)
{
    @autoreleasepool {
        if (!CCActivate()) {
            return 0;
        }
        int result = 0;
        xcb_connection_t *conn = [CCConnection connection];
        xcb_window_t top = CCCreateWindow();
        [CCManager registerWindow:top];
        CCFill(CCWindow, 0x3366cc);
        CCFill(top, 0xcc6633);
        CCSync(conn);
        [CCManager rebuildStackingOrderCache];
        [CCManager damageScreen];
        CCPaintDamage();
        CCPaintDamage();

        CCConnection.dragState = YES;
        CCManager.draggedWindow = top;
        [CCManager moveWindow:top x:70 y:60];
        CCPaintDamage();
        CCPaintDamage();
        [CCManager moveWindow:top x:90 y:75];
        if (CCManager.backdropWindow == top && CCManager.backdropStale.width == 0) {
            result |= 1;
        }
        if (CCDragShowsWhatARepaintShows()) {
            result |= 2;
        }

        [CCManager moveWindow:top x:100 y:80];
        CCPaintDamage();
        CCPaintDamage();
        [CCManager moveWindow:top x:110 y:90];
        CCFill(CCWindow, 0x22aa44);
        [CCManager repairWindowFully:[CCManager findCWindow:CCWindow]];
        CCPaintDamage();
        [CCManager moveWindow:top x:200 y:150];
        if (CCDragShowsWhatARepaintShows()) {
            result |= 4;
        }

        [CCManager moveWindow:top x:120 y:90];
        CCPaintDamage();
        BOOL kept = CCManager.backdropPicture != XCB_NONE;
        CCConnection.dragState = NO;
        [CCManager moveWindow:top x:130 y:90];
        CCPaintDamage();
        if (kept && CCManager.backdropPicture == XCB_NONE && CCManager.backdropPixmap == XCB_NONE) {
            result |= 8;
        }
        [CCManager unregisterWindow:top destroyed:YES];
        xcb_destroy_window(conn, top);
        CCSync(conn);
        return result;
    }
}

static sigjmp_buf CCWaitedOnServer;

static void CCGaveUpWaiting(int sig)
{
    (void)sig;
    siglongjmp(CCWaitedOnServer, 1);
}

// While another client holds the server grab, the server answers nobody
// else: a pass that waits for a reply never returns, and the alarm reports
// it.  Runs last, because a pass interrupted that way leaves the connection
// unusable.
int CCPaintAsksTheServerNothing(void)
{
    @autoreleasepool {
        URSCompositeWindow *cw = [CCManager findCWindow:CCWindow];
        if (!CCActivate()) {
            return 0;
        }
        // A first pass settles what is created once (pictures, the stacking
        // order cache), which is allowed to ask.
        xcb_rectangle_t screen = { 0, 0, CCManager.screenWidth, CCManager.screenHeight };
        xcb_xfixes_region_t first = [CCManager getScreenRegion];
        [CCManager paintAll:first within:screen];
        xcb_xfixes_destroy_region([CCConnection connection], first);
        CCSync([CCConnection connection]);

        xcb_connection_t *grabber = xcb_connect(NULL, NULL);
        if (xcb_connection_has_error(grabber)) {
            return 0;
        }
        xcb_grab_server(grabber);
        CCSync(grabber);

        xcb_rectangle_t extents = [CCManager windowExtentsRect:cw];
        xcb_xfixes_region_t damage = xcb_generate_id([CCConnection connection]);
        xcb_xfixes_create_region([CCConnection connection], damage, 1, &extents);
        int answered = 0;
        struct sigaction alarmAction = { 0 };
        alarmAction.sa_handler = CCGaveUpWaiting;
        sigaction(SIGALRM, &alarmAction, NULL);
        if (sigsetjmp(CCWaitedOnServer, 1) == 0) {
            alarm(3);
            [CCManager paintAll:damage within:extents];
            alarm(0);
            answered = 1;
        }
        xcb_ungrab_server(grabber);
        xcb_flush(grabber);
        xcb_disconnect(grabber);
        return answered;
    }
}
