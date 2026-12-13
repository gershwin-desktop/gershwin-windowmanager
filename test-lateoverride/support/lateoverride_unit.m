/* lateoverride_unit.m - ARC half of the late override-redirect test.
 *
 * URSCompositingManager.m is ARC and the GNUstep ObjectTesting macros
 * (Testing.h) are not, so this file does everything that needs the class
 * under test and reports plain C values back to lateoverride.m.
 *
 * Copyright (c) 2026 Simon Peter
 * SPDX-License-Identifier: BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#include "../../WindowManager/URSCompositingManager.m"
#include "lateoverride_results.h"
#include <xcb/xcb_aux.h>

// A window created the way the compositor first hears of it: managed, not
// mapped yet, so it is tracked from its creation as the event handler does.
static xcb_window_t LOCreateWindow(URSCompositingManager *cm, xcb_connection_t *conn,
                                   xcb_window_t parent, XCBRect rect)
{
    xcb_window_t win = xcb_generate_id(conn);
    uint32_t values[] = { 0 };
    xcb_create_window(conn, XCB_COPY_FROM_PARENT, win, parent,
                      (int16_t)rect.position.x, (int16_t)rect.position.y,
                      (uint16_t)rect.size.width, (uint16_t)rect.size.height, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, XCB_COPY_FROM_PARENT,
                      XCB_CW_OVERRIDE_REDIRECT, values);
    xcb_aux_sync(conn);
    [cm registerWindow:win];
    return win;
}

static void LOSetOverrideRedirect(xcb_connection_t *conn, xcb_window_t win, uint32_t on)
{
    xcb_change_window_attributes(conn, win, XCB_CW_OVERRIDE_REDIRECT, &on);
    xcb_aux_sync(conn);
}

static void LOMap(URSCompositingManager *cm, xcb_connection_t *conn, xcb_window_t win)
{
    xcb_map_window(conn, win);
    xcb_aux_sync(conn);
    [cm mapWindow:win];
}

static void LOUnmap(URSCompositingManager *cm, xcb_connection_t *conn, xcb_window_t win)
{
    xcb_unmap_window(conn, win);
    xcb_aux_sync(conn);
    [cm unmapWindow:win];
}

int LORunLateOverrideTest(LOResults *r)
{
  @autoreleasepool {
    NSString *display = [[[NSProcessInfo processInfo] environment] objectForKey:@"DISPLAY"];
    XCBConnection *connection = [[XCBConnection alloc] initWithDisplay:display
                                                        asWindowManager:NO];
    xcb_screen_t *screen = [[[connection screens] firstObject] screen];
    URSCompositingManager *cm = [URSCompositingManager sharedManager];
    if (!connection || !screen || ![cm initializeWithConnection:connection]) {
        return 0;
    }
    cm.compositingActive = YES;
    r->ready = 1;
    xcb_connection_t *conn = [connection connection];
    xcb_window_t root = screen->root;
    XCBRect rect = XCBMakeRect(XCBMakePoint(100, 100), XCBMakeSize(300, 200));

    // A managed window gets a shadow, as the control.
    xcb_window_t managed = LOCreateWindow(cm, conn, root, rect);
    LOMap(cm, conn, managed);
    r->managedHasShadow = [cm findCWindow:managed].shadowPicture != XCB_NONE;

    // Made override-redirect after it was created, before it is shown: the
    // way a toolkit that creates every window managed makes a drag image.
    xcb_window_t late = LOCreateWindow(cm, conn, root, rect);
    LOSetOverrideRedirect(conn, late, 1);
    LOMap(cm, conn, late);
    r->lateIsOverrideRedirect = [cm findCWindow:late].overrideRedirect;
    r->lateHasNoShadow = [cm findCWindow:late].shadowPicture == XCB_NONE;

    // Shown managed once, then hidden, made override-redirect and shown
    // again: the shadow it had goes.
    xcb_window_t turned = LOCreateWindow(cm, conn, root, rect);
    LOMap(cm, conn, turned);
    LOUnmap(cm, conn, turned);
    LOSetOverrideRedirect(conn, turned, 1);
    LOMap(cm, conn, turned);
    r->turnedIsOverrideRedirect = [cm findCWindow:turned].overrideRedirect;
    r->turnedLostShadow = [cm findCWindow:turned].shadowPicture == XCB_NONE;

    return 1;
  }
}
