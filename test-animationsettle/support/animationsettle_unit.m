/* animationsettle_unit.m - ARC half of the animation settle test.
 *
 * URSCompositingManager.m is ARC and the GNUstep ObjectTesting macros
 * (Testing.h) are not, so this file does everything that needs the class
 * under test and reports plain C values back to animationsettle.m.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#include "../../WindowManager/URSCompositingManager.m"

static BOOL ASGeometryIs(URSCompositeWindow *cw, int16_t x, int16_t y, uint16_t w, uint16_t h)
{
    return cw.x == x && cw.y == y && cw.width == w && cw.height == h;
}

// An override-redirect window, so a window manager running on the display
// does not frame it and the coordinates stay the test's own.
static xcb_window_t ASCreateWindow(xcb_connection_t *conn, xcb_screen_t *screen, XCBRect rect)
{
    xcb_window_t win = xcb_generate_id(conn);
    uint32_t values[] = { 1 };
    xcb_create_window(conn, XCB_COPY_FROM_PARENT, win, screen->root,
                      (int16_t)rect.position.x, (int16_t)rect.position.y,
                      (uint16_t)rect.size.width, (uint16_t)rect.size.height, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual,
                      XCB_CW_OVERRIDE_REDIRECT, values);
    xcb_map_window(conn, win);
    xcb_flush(conn);
    return win;
}

static void ASConfigure(xcb_connection_t *conn, xcb_window_t win, XCBRect rect)
{
    uint32_t values[] = { (uint32_t)rect.position.x, (uint32_t)rect.position.y,
                          (uint32_t)rect.size.width, (uint32_t)rect.size.height };
    xcb_configure_window(conn, win,
                         XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y |
                         XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                         values);
}

static URSCompositeWindow *ASAnimatingWindow(xcb_window_t win, XCBRect start, XCBRect end)
{
    URSCompositeWindow *cw = [[URSCompositeWindow alloc] init];
    cw.windowId = win;
    cw.x = (int16_t)start.position.x;
    cw.y = (int16_t)start.position.y;
    cw.width = (uint16_t)start.size.width;
    cw.height = (uint16_t)start.size.height;
    cw.viewable = YES;
    cw.animating = YES;
    cw.animationStartRect = start;
    cw.animationEndRect = end;
    return cw;
}

int ASRunSettleTest(int *outReady, int *outMovedDuringAnimation, int *outConfiguredByCompletion)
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
    *outReady = 1;
    xcb_connection_t *conn = [connection connection];

    // Opened where the application asked, without its title bar ...
    XCBRect opened = XCBMakeRect(XCBMakePoint(110, 131), XCBMakeSize(700, 564));
    // ... then moved up and grown once it knows the title bar's height.
    XCBRect framed = XCBMakeRect(XCBMakePoint(110, 109), XCBMakeSize(700, 586));

    xcb_window_t win = ASCreateWindow(conn, screen, opened);
    URSCompositeWindow *cw = ASAnimatingWindow(win, opened, opened);
    ASConfigure(conn, win, framed);
    xcb_flush(conn);
    [cm settleGeometryAfterAnimation:cw];
    *outMovedDuringAnimation = ASGeometryIs(cw, 110, 109, 700, 586);
    xcb_destroy_window(conn, win);

    // Shrinking from zoomed: the real geometry is applied by the completion.
    XCBRect zoomed = XCBMakeRect(XCBMakePoint(0, 22), XCBMakeSize(1280, 700));
    XCBRect restored = XCBMakeRect(XCBMakePoint(200, 150), XCBMakeSize(500, 400));
    xcb_window_t shrinking = ASCreateWindow(conn, screen, zoomed);
    URSCompositeWindow *scw = ASAnimatingWindow(shrinking, zoomed, restored);
    scw.animationCompletion = ^{
        ASConfigure(conn, shrinking, restored);
    };
    [cm settleGeometryAfterAnimation:scw];
    *outConfiguredByCompletion = ASGeometryIs(scw, 200, 150, 500, 400);
    xcb_destroy_window(conn, shrinking);
    xcb_flush(conn);
  }
  return 1;
}
