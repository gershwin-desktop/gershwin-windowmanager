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
#import <Foundation/Foundation.h>
#include "../../WindowManager/URSCompositingManager.m"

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
