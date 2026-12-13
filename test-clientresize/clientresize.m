/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// When an application resizes its own window, the frame follows, and so must
// everything the frame lays out for its size: the resize zones along its
// edges and in its corners, and the outline that rounds its corners.  They
// were laid out for the size the frame had before, so after a window grew
// its grow box sat somewhere inside the window, the new edges could not be
// grabbed, and the outline cut the grown window off at its old size.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-clientresize

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>
#import <xcb/shape.h>
#import <string.h>
#import <unistd.h>

#import "Testing.h"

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

static xcb_get_geometry_reply_t *geometryOf(xcb_window_t w)
{
  return xcb_get_geometry_reply(conn, xcb_get_geometry(conn, w), NULL);
}

/* The window manager has taken a window in once its frame is in place. */
static xcb_window_t waitForFrame(xcb_window_t w)
{
  int i;

  for (i = 0; i < 40; i++) {
    xcb_window_t parent = parentOf(w);
    if (parent != XCB_WINDOW_NONE && parent != screen->root) {
      usleep(500000);
      return parent;
    }
    usleep(50000);
  }
  return XCB_WINDOW_NONE;
}

/* How far right and down the frame's own input windows reach, the client
 * and the title bar aside: the resize zones. */
static void zoneExtent(xcb_window_t frame, xcb_window_t client, int *right, int *bottom,
                       int *count)
{
  xcb_query_tree_reply_t *r = xcb_query_tree_reply(conn, xcb_query_tree(conn, frame), NULL);
  xcb_window_t *kids;
  int i, n;

  *right = 0;
  *bottom = 0;
  *count = 0;
  if (!r) {
    return;
  }
  n = xcb_query_tree_children_length(r);
  kids = xcb_query_tree_children(r);
  for (i = 0; i < n; i++) {
    xcb_get_geometry_reply_t *g;
    xcb_get_window_attributes_reply_t *a;
    BOOL inputOnly;

    if (kids[i] == client) {
      continue;
    }
    a = xcb_get_window_attributes_reply(conn, xcb_get_window_attributes(conn, kids[i]), NULL);
    inputOnly = (a && a->_class == XCB_WINDOW_CLASS_INPUT_ONLY);
    free(a);
    if (!inputOnly) {
      continue; /* the title bar draws; the zones only take the pointer */
    }
    g = geometryOf(kids[i]);
    if (g) {
      *right = MAX(*right, g->x + g->width);
      *bottom = MAX(*bottom, g->y + g->height);
      (*count)++;
    }
    free(g);
  }
  free(r);
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  xcb_window_t w, frame;
  xcb_get_geometry_reply_t *g;
  uint32_t size[] = { 520, 380 };
  int right, bottom, zones;

  conn = xcb_connect(NULL, NULL);
  if (xcb_connection_has_error(conn)) {
    printf("No X server\n");
    [arp release];
    return 0;
  }
  screen = xcb_setup_roots_iterator(xcb_get_setup(conn)).data;

  w = xcb_generate_id(conn);
  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, 60, 80, 300, 200, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, 0, NULL);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8,
                      sizeof("clientresize\0ClientResize"), "clientresize\0ClientResize");
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_NET_WM_NAME"),
                      atom("UTF8_STRING"), 8, strlen("clientresize"), "clientresize");
  xcb_map_window(conn, w);
  xcb_flush(conn);

  frame = waitForFrame(w);
  PASS(frame != XCB_WINDOW_NONE, "the window manager frames the window");
  if (frame == XCB_WINDOW_NONE) {
    [arp release];
    return 0;
  }

  /* As an application resizes its own window. */
  xcb_configure_window(conn, w, XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT, size);
  xcb_flush(conn);
  usleep(500000);

  g = geometryOf(frame);
  PASS(g != NULL && g->width >= 520 && g->height >= 380, "the frame grows with the window");

  zoneExtent(frame, w, &right, &bottom, &zones);
  PASS(zones > 0, "the frame has resize zones");
  PASS(g != NULL && right == g->width,
       "the resize zones reach the right edge of the grown frame (%d of %d)", right,
       g ? g->width : 0);
  PASS(g != NULL && bottom == g->height,
       "the resize zones reach the bottom edge of the grown frame (%d of %d)", bottom,
       g ? g->height : 0);

  {
    xcb_shape_query_extents_reply_t *e = xcb_shape_query_extents_reply(
        conn, xcb_shape_query_extents(conn, frame), NULL);
    BOOL whole = YES;

    if (e && e->bounding_shaped) {
      whole = (e->bounding_shape_extents_width == g->width &&
               e->bounding_shape_extents_height == g->height);
    }
    PASS(g != NULL && whole, "the outline of the frame is the grown frame's");
    free(e);
  }
  free(g);

  xcb_destroy_window(conn, w);
  xcb_flush(conn);
  xcb_disconnect(conn);
  [arp release];
  return 0;
}
