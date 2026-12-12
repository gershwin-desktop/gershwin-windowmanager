/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A window behind others comes forward when a click into it ends, not when
// it starts, if the view under the pointer asks for that: an item can then
// be dragged out of the window behind into the one in front, and the
// window behind stays where it is.  Only the application knows what is
// under the pointer, so a window carrying _GW_ORDERS_ON_CLICK is ordered by
// its application, and the window manager must not raise or focus it on
// the press into its content.  A click on its title bar still raises it at
// once, and a window without the property is raised on the press as before.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-clickordering

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>
#import <X11/Xlib.h>
#import <X11/extensions/XTest.h>
#import <string.h>
#import <unistd.h>

#import "Testing.h"

static xcb_connection_t *conn;
static xcb_screen_t *screen;
static Display *dpy;

static xcb_atom_t atom(const char *name)
{
  xcb_intern_atom_reply_t *r =
      xcb_intern_atom_reply(conn, xcb_intern_atom(conn, 0, strlen(name), name), NULL);
  xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;
  free(r);
  return a;
}

static xcb_window_t makeWindow(int16_t x, int16_t y, BOOL ordersOnClick)
{
  xcb_window_t w = xcb_generate_id(conn);
  uint32_t one = 1;

  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, x, y, 300, 200, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, 0, NULL);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8,
                      sizeof("clickordering\0ClickOrdering"), "clickordering\0ClickOrdering");
  if (ordersOnClick) {
    xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_GW_ORDERS_ON_CLICK"),
                        XCB_ATOM_CARDINAL, 32, 1, &one);
  }
  xcb_map_window(conn, w);
  xcb_flush(conn);
  return w;
}

static xcb_window_t activeWindow(void)
{
  xcb_get_property_reply_t *r = xcb_get_property_reply(
      conn,
      xcb_get_property(conn, 0, screen->root, atom("_NET_ACTIVE_WINDOW"), XCB_ATOM_WINDOW, 0, 1),
      NULL);
  xcb_window_t w = XCB_WINDOW_NONE;

  if (r && xcb_get_property_value_length(r) >= (int)sizeof(xcb_window_t)) {
    w = *(xcb_window_t *)xcb_get_property_value(r);
  }
  free(r);
  return w;
}

static BOOL waitForActive(xcb_window_t w)
{
  int i;

  for (i = 0; i < 40; i++) {
    if (activeWindow() == w) {
      return YES;
    }
    usleep(50000);
  }
  return NO;
}

/* The child of the root a window is in: its frame. */
static xcb_window_t topLevelOf(xcb_window_t w)
{
  while (w != XCB_WINDOW_NONE) {
    xcb_query_tree_reply_t *r = xcb_query_tree_reply(conn, xcb_query_tree(conn, w), NULL);
    if (!r) {
      return XCB_WINDOW_NONE;
    }
    xcb_window_t parent = r->parent;
    free(r);
    if (parent == screen->root) {
      return w;
    }
    w = parent;
  }
  return XCB_WINDOW_NONE;
}

/* Whether the frame of a is stacked above the frame of b. */
static BOOL isAbove(xcb_window_t a, xcb_window_t b)
{
  xcb_window_t fa = topLevelOf(a), fb = topLevelOf(b);
  xcb_query_tree_reply_t *r =
      xcb_query_tree_reply(conn, xcb_query_tree(conn, screen->root), NULL);
  int ia = -1, ib = -1, i, n;
  xcb_window_t *kids;

  if (!r) {
    return NO;
  }
  n = xcb_query_tree_children_length(r);
  kids = xcb_query_tree_children(r);
  for (i = 0; i < n; i++) {
    if (kids[i] == fa) ia = i;
    if (kids[i] == fb) ib = i;
  }
  free(r);
  return ia >= 0 && ib >= 0 && ia > ib;
}

/* Where a point of a window is on the screen. */
static void rootPoint(xcb_window_t w, int16_t x, int16_t y, int *rx, int *ry)
{
  xcb_translate_coordinates_reply_t *r = xcb_translate_coordinates_reply(
      conn, xcb_translate_coordinates(conn, w, screen->root, x, y), NULL);
  *rx = r ? r->dst_x : 0;
  *ry = r ? r->dst_y : 0;
  free(r);
}

/* As an application moves its window: the frame goes where it asks. */
static void moveTo(xcb_window_t w, uint32_t x, uint32_t y)
{
  uint32_t values[] = { x, y };

  xcb_configure_window(conn, w, XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y, values);
  xcb_flush(conn);
  usleep(300000);
}

static void hover(xcb_window_t w)
{
  int x, y;

  rootPoint(w, 20, 20, &x, &y);
  XTestFakeMotionEvent(dpy, -1, x, y, CurrentTime);
  XSync(dpy, False);
  usleep(200000);
}

static void click(int x, int y)
{
  XTestFakeMotionEvent(dpy, -1, x, y, CurrentTime);
  XSync(dpy, False);
  /* The window manager takes the click of a window as the pointer enters
   * it; a press at once would arrive before it does. */
  usleep(300000);
  XTestFakeButtonEvent(dpy, 1, True, CurrentTime);
  XSync(dpy, False);
  usleep(100000);
  XTestFakeButtonEvent(dpy, 1, False, CurrentTime);
  XSync(dpy, False);
  usleep(300000);
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  int x, y, eventBase, errorBase, major, minor;

  conn = xcb_connect(NULL, NULL);
  dpy = XOpenDisplay(NULL);
  if (xcb_connection_has_error(conn) || dpy == NULL ||
      !XTestQueryExtension(dpy, &eventBase, &errorBase, &major, &minor)) {
    printf("No X server with XTest\n");
    [arp release];
    return 0;
  }
  screen = xcb_setup_roots_iterator(xcb_get_setup(conn)).data;

  /* A window that orders itself, partly covered by another one. */
  xcb_window_t behind = makeWindow(100, 150, YES);
  PASS(waitForActive(behind), "the window manager activates a new window");
  xcb_window_t front = makeWindow(300, 250, NO);
  PASS(waitForActive(front), "the window opened later is active and in front");
  PASS(isAbove(front, behind), "it is stacked above the first one");
  /* New windows open cascaded; the front one covers only part of the
   * other one here. */
  moveTo(behind, 100, 150);
  moveTo(front, 300, 250);

  /* The window manager takes the clicks of a window from the second time
   * the pointer enters it on (a newly mapped window is skipped once). */
  hover(behind);
  hover(front);
  hover(behind);
  hover(front);

  /* Into the uncovered part of the window behind. */
  rootPoint(behind, 50, 100, &x, &y);
  click(x, y);
  PASS(isAbove(front, behind),
       "a click into a window that orders itself does not raise it");
  PASS(activeWindow() == front, "nor does it make the window active");

  /* Its title bar, a little above its content. */
  rootPoint(behind, 100, -8, &x, &y);
  click(x, y);
  PASS(isAbove(behind, front), "a click on its title bar raises it at once");
  PASS(waitForActive(behind), "and makes it active");

  /* A window without the property, now behind. */
  rootPoint(front, 250, 150, &x, &y);

  click(x, y);
  PASS(isAbove(front, behind), "any other window is raised on a click into it");
  PASS(waitForActive(front), "and made active");

  xcb_destroy_window(conn, behind);
  xcb_destroy_window(conn, front);
  xcb_flush(conn);
  XCloseDisplay(dpy);
  xcb_disconnect(conn);
  [arp release];
  return 0;
}
