/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A client whose menus are in the menu bar asks with _GERSHWIN_CROP_TOP to
// hide its own row of them.  The window manager then shows the client from
// below that row: the frame stays as it is, the client gets the hidden rows
// in addition, and the pointer still meets what is seen under it.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-croptop

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>
#import <xcb/xcb_icccm.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

#import "Testing.h"

#define CROP 32

static xcb_connection_t *conn;
static xcb_screen_t *screen;

static xcb_atom_t atom(const char *name)
{
  xcb_intern_atom_reply_t *r =
      xcb_intern_atom_reply(conn, xcb_intern_atom(conn, 0, strlen(name), name), NULL);
  xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;
  free(r);
  return a;
}

static xcb_window_t parentOf(xcb_window_t w)
{
  xcb_query_tree_reply_t *r = xcb_query_tree_reply(conn, xcb_query_tree(conn, w), NULL);
  xcb_window_t parent = r ? r->parent : XCB_WINDOW_NONE;
  free(r);
  return parent;
}

static xcb_get_geometry_reply_t geometryOf(xcb_window_t w)
{
  xcb_get_geometry_reply_t *r = xcb_get_geometry_reply(conn, xcb_get_geometry(conn, w), NULL);
  xcb_get_geometry_reply_t g;
  memset(&g, 0, sizeof(g));
  if (r != NULL) {
    g = *r;
  }
  free(r);
  return g;
}

/* The window manager has taken a window in once its frame is in place. */
static xcb_window_t waitForFrame(xcb_window_t w)
{
  for (int i = 0; i < 40; i++) {
    xcb_window_t parent = parentOf(w);
    if (parent != XCB_WINDOW_NONE && parent != screen->root) {
      usleep(500000);
      return parent;
    }
    usleep(50000);
  }
  return XCB_WINDOW_NONE;
}

static void settle(void)
{
  xcb_flush(conn);
  usleep(400000);
}

static void setCrop(xcb_window_t w, uint32_t crop)
{
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_GERSHWIN_CROP_TOP"),
                      XCB_ATOM_CARDINAL, 32, 1, &crop);
}

static xcb_window_t makeWindow(int height)
{
  xcb_window_t w = xcb_generate_id(conn);
  xcb_size_hints_t hints;
  memset(&hints, 0, sizeof(hints));
  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, 60, 80, 300, height, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, 0, NULL);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8,
                      sizeof("croptop\0CropTop"), "croptop\0CropTop");
  xcb_icccm_size_hints_set_position(&hints, 1, 60, 80);
  xcb_icccm_set_wm_normal_hints(conn, w, &hints);
  return w;
}

static void setFullScreen(xcb_window_t w, uint32_t on)
{
  xcb_client_message_event_t e;
  memset(&e, 0, sizeof(e));
  e.response_type = XCB_CLIENT_MESSAGE;
  e.format = 32;
  e.window = w;
  e.type = atom("_NET_WM_STATE");
  e.data.data32[0] = on;
  e.data.data32[1] = atom("_NET_WM_STATE_FULLSCREEN");
  e.data.data32[3] = 1;
  xcb_send_event(conn, 0, screen->root,
                 XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY,
                 (const char *)&e);
  settle();
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  conn = xcb_connect(NULL, NULL);
  if (xcb_connection_has_error(conn)) {
    printf("No X server\n");
    [arp release];
    return 0;
  }
  screen = xcb_setup_roots_iterator(xcb_get_setup(conn)).data;

  xcb_window_t w = makeWindow(240);
  xcb_map_window(conn, w);
  xcb_flush(conn);
  xcb_window_t frame = waitForFrame(w);
  PASS(frame != XCB_WINDOW_NONE, "the window manager frames the window");
  if (frame == XCB_WINDOW_NONE) {
    [arp release];
    return 0;
  }
  xcb_get_geometry_reply_t f = geometryOf(frame), c = geometryOf(w);

  START_SET("hiding and showing")
    setCrop(w, CROP);
    settle();
    xcb_get_geometry_reply_t f2 = geometryOf(frame), c2 = geometryOf(w);
    PASS(f2.x == f.x && f2.y == f.y && f2.width == f.width && f2.height == f.height,
         "the frame stays where and as it is");
    PASS(c2.y == c.y - CROP && c2.height == c.height + CROP && c2.width == c.width,
         "the client starts above its place and is as much taller (y %d, height %d)", c2.y,
         c2.height);

    uint32_t size[] = { 400, 300 };
    xcb_configure_window(conn, w, XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT, size);
    settle();
    c2 = geometryOf(w);
    f2 = geometryOf(frame);
    PASS(c2.width == 400 && c2.height == 300 && c2.y == c.y - CROP,
         "a size the client asks for is the size it gets (%dx%d)", c2.width, c2.height);
    PASS(f2.height == f.height - c.height + 300 - CROP, "and the frame fits what is seen of it");

    setFullScreen(w, 1);
    c2 = geometryOf(w);
    PASS(c2.y == 0 && c2.height == screen->height_in_pixels,
         "full screen shows the whole client (y %d, height %d)", c2.y, c2.height);
    setFullScreen(w, 0);
    c2 = geometryOf(w);
    PASS(c2.height == 300 && c2.y == c.y - CROP, "and hides the rows again afterwards");

    xcb_delete_property(conn, w, atom("_GERSHWIN_CROP_TOP"));
    settle();
    c2 = geometryOf(w);
    PASS(c2.y == c.y && c2.height == 300 - CROP, "without the property the rows are back");

    setCrop(w, 5000);
    settle();
    c2 = geometryOf(w);
    PASS(c2.y == c.y && c2.height == 300 - CROP, "a client cannot hide most of itself");
  END_SET("hiding and showing")

  START_SET("a window that comes with the property")
    /* As after a restart of the window manager: the size it has counts the
       hidden rows, so it must not grow by them each time. */
    xcb_window_t second = makeWindow(240 + CROP);
    setCrop(second, CROP);
    xcb_map_window(conn, second);
    xcb_flush(conn);
    xcb_window_t secondFrame = waitForFrame(second);
    xcb_get_geometry_reply_t f2 = geometryOf(secondFrame), c2 = geometryOf(second);
    PASS(c2.height == 240 + CROP, "keeps its size (%d)", c2.height);
    PASS(f2.height == f.height - c.height + 240, "in a frame for what is seen of it (%d)",
         f2.height);
    PASS(f2.y == f.y + CROP, "which is as much lower (%d)", f2.y);
    xcb_destroy_window(conn, second);
  END_SET("a window that comes with the property")

  xcb_destroy_window(conn, w);
  xcb_flush(conn);
  xcb_disconnect(conn);
  [arp release];
  return 0;
}
