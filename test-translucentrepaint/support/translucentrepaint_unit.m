/* translucentrepaint_unit.m - ARC half of the translucent repaint test.
 *
 * URSCompositingManager.m is ARC and the GNUstep ObjectTesting macros are
 * not, so this file drives the class under test and reports plain C values
 * back to translucentrepaint.m.
 *
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */
// First, as in the WindowManager build: it sets the feature macros the
// system headers are read with.
#include "../../WindowManager/URSCompositingManager.m"
#import "URSBackgroundRender.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static XCBConnection *TRConnection;
static URSCompositingManager *TRManager;

// The translucent window, like a menu bar across the top of the screen.
static const xcb_rectangle_t TRWindowRect = { 40, 40, 400, 40 };
// Its left end, where the damage region reaches it ...
static const xcb_rectangle_t TRDamagedPart = { 40, 40, 100, 40 };
// ... and a place well away from it, so the bounding box of the two
// reaches the rest of the window while the region itself does not.
static const xcb_rectangle_t TRElsewhere = { 600, 300, 40, 40 };

static const int16_t TRDamagedX = 60, TRBoxedX = 400, TRSampleY = 60;
static uint32_t TRDamagedBefore, TRBoxedBefore, TRDamagedAfter, TRBoxedAfter;

static void TRSync(xcb_connection_t *conn)
{
    free(xcb_get_input_focus_reply(conn, xcb_get_input_focus(conn), NULL));
}

static xcb_visualid_t TRArgbVisual(xcb_screen_t *screen)
{
    xcb_depth_iterator_t d = xcb_screen_allowed_depths_iterator(screen);
    for (; d.rem; xcb_depth_next(&d)) {
        if (d.data->depth != 32) {
            continue;
        }
        xcb_visualtype_iterator_t v = xcb_depth_visuals_iterator(d.data);
        if (v.rem) {
            return v.data->visual_id;
        }
    }
    return 0;
}

// What the compositor painted at one point of the screen, read from the
// buffer it paints into.
static uint32_t TRPixelAt(int16_t x, int16_t y)
{
    xcb_connection_t *conn = [TRConnection connection];
    xcb_get_image_reply_t *reply = xcb_get_image_reply(
        conn, xcb_get_image(conn, XCB_IMAGE_FORMAT_Z_PIXMAP, TRManager.rootPixmap,
                            x, y, 1, 1, 0xffffffff), NULL);
    uint32_t pixel = 0;
    if (reply) {
        if (xcb_get_image_data_length(reply) >= 4) {
            memcpy(&pixel, xcb_get_image_data(reply), 4);
        }
        free(reply);
    }
    return pixel & 0xffffff;
}

// The compositor renders the desktop picture in a helper that runs this
// executable again, as it runs the window manager's.
int TRServeAsHelper(int argc, char **argv)
{
    if (argc == 5 && strcmp(argv[1], [URSRenderBackgroundFlag UTF8String]) == 0) {
        @autoreleasepool {
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"GSSuppressAppIcon"];
            [[NSUserDefaults standardUserDefaults] setObject:@[] forKey:@"GSAppKitUserBundles"];
            return URSRenderBackgroundMain([NSString stringWithUTF8String:argv[2]],
                                           (NSUInteger)strtoul(argv[3], NULL, 10),
                                           (NSUInteger)strtoul(argv[4], NULL, 10));
        }
    }
    return -1;
}

int TRReady(void)
{
    @autoreleasepool {
        NSString *display = [[[NSProcessInfo processInfo] environment] objectForKey:@"DISPLAY"];
        if (display == nil) {
            return 0;
        }
        TRConnection = [[XCBConnection alloc] initWithDisplay:display asWindowManager:NO];
        TRManager = [URSCompositingManager sharedManager];
        if (TRConnection == nil || ![TRManager initializeWithConnection:TRConnection]) {
            return 0;
        }
        if (![TRManager activateCompositing] || TRManager.rootBuffer == XCB_NONE
            || TRManager.rootPixmap == XCB_NONE) {
            return 0;
        }

        xcb_connection_t *conn = [TRConnection connection];
        xcb_screen_t *screen = [[[TRConnection screens] firstObject] screen];
        xcb_visualid_t visual = TRArgbVisual(screen);
        if (visual == 0) {
            return 0;
        }
        xcb_colormap_t colormap = xcb_generate_id(conn);
        xcb_create_colormap(conn, XCB_COLORMAP_ALLOC_NONE, colormap, screen->root, visual);
        // Half transparent gray, premultiplied.  Override-redirect, so a
        // window manager on the display leaves it where it is.
        xcb_window_t window = xcb_generate_id(conn);
        uint32_t values[] = { 0x80606060, 0, 1, colormap };
        xcb_create_window(conn, 32, window, screen->root,
                          TRWindowRect.x, TRWindowRect.y,
                          TRWindowRect.width, TRWindowRect.height, 0,
                          XCB_WINDOW_CLASS_INPUT_OUTPUT, visual,
                          XCB_CW_BACK_PIXEL | XCB_CW_BORDER_PIXEL
                          | XCB_CW_OVERRIDE_REDIRECT | XCB_CW_COLORMAP,
                          values);
        xcb_map_window(conn, window);
        TRSync(conn);

        [TRManager registerWindow:window];
        URSCompositeWindow *cw = [TRManager findCWindow:window];
        if (cw == nil) {
            return 0;
        }
        // Its content is there: the server filled it with its background.
        cw.damaged = YES;
        return 1;
    }
}

int TRPaintEverything(void)
{
    @autoreleasepool {
        xcb_connection_t *conn = [TRConnection connection];
        xcb_rectangle_t screen = { 0, 0, TRManager.screenWidth, TRManager.screenHeight };
        xcb_xfixes_region_t all = [TRManager getScreenRegion];
        [TRManager paintAll:all within:screen];
        xcb_xfixes_destroy_region(conn, all);
        TRSync(conn);
        TRDamagedBefore = TRPixelAt(TRDamagedX, TRSampleY);
        TRBoxedBefore = TRPixelAt(TRBoxedX, TRSampleY);
        return TRDamagedBefore != 0 || TRBoxedBefore != 0;
    }
}

int TRPaintLShapedDamage(void)
{
    @autoreleasepool {
        xcb_connection_t *conn = [TRConnection connection];
        xcb_rectangle_t parts[] = { TRDamagedPart, TRElsewhere };
        xcb_xfixes_region_t damage = xcb_generate_id(conn);
        xcb_xfixes_create_region(conn, damage, 2, parts);
        [TRManager paintAll:damage within:URSRectUnion(TRDamagedPart, TRElsewhere)];
        xcb_xfixes_destroy_region(conn, damage);
        TRSync(conn);
        TRDamagedAfter = TRPixelAt(TRDamagedX, TRSampleY);
        TRBoxedAfter = TRPixelAt(TRBoxedX, TRSampleY);
        return 1;
    }
}

int TRPixelsLike(const char *which, char *detail, size_t size)
{
    BOOL boxed = strcmp(which, "boxed") == 0;
    uint32_t before = boxed ? TRBoxedBefore : TRDamagedBefore;
    uint32_t after = boxed ? TRBoxedAfter : TRDamagedAfter;
    snprintf(detail, size, "0x%06x, was 0x%06x", after, before);
    return after == before;
}
