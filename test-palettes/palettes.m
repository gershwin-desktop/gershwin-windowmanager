/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A palette belongs to the document it works on.  While one of its text
// fields has the keyboard, the document's title bar must stay active: the
// palettes of a GNUstep application say DIALOG, not UTILITY, in
// _NET_WM_WINDOW_TYPE, and only their window style tells what they are, so
// the document dimmed as if another application had come to the front.
//
// A sheet (an alert, a save panel) stops the application until it is
// answered, so no palette of that application may cover it.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-palettes

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>
#import <string.h>
#import <unistd.h>

#import "Testing.h"

static xcb_connection_t *conn;
static xcb_screen_t *screen;

// NSPanel.h and NSWindow.h, as GNUstep publishes them in _GNUSTEP_WM_ATTR.
static const uint32_t kTitled = 1;
static const uint32_t kClosable = 2;
static const uint32_t kUtility = 16;
static const uint32_t kFloatingLevel = 3;

static xcb_atom_t atom(const char *name)
{
  xcb_intern_atom_reply_t *r =
      xcb_intern_atom_reply(conn, xcb_intern_atom(conn, 0, strlen(name), name), NULL);
  xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;
  free(r);
  return a;
}

static void setAtom(xcb_window_t w, const char *property, const char *value)
{
  xcb_atom_t a = atom(value);

  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom(property), XCB_ATOM_ATOM, 32, 1, &a);
}

/* A window as GNUstep makes one; all of them belong to this process. */
static xcb_window_t makeWindow(xcb_rectangle_t r, const char *type, uint32_t style, uint32_t level)
{
  xcb_window_t w = xcb_generate_id(conn);
  uint32_t background = screen->white_pixel;
  uint32_t attr[9] = { 0x83, style, level, 0, 0, 0, 0, 0, 0 };
  uint32_t pid = (uint32_t)getpid();

  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, r.x, r.y, r.width, r.height, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, XCB_CW_BACK_PIXEL,
                    &background);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8,
                      sizeof("palettes\0Palettes"), "palettes\0Palettes");
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_NET_WM_PID"), XCB_ATOM_CARDINAL, 32,
                      1, &pid);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_GNUSTEP_WM_ATTR"),
                      atom("_GNUSTEP_WM_ATTR"), 32, 9, attr);
  setAtom(w, "_NET_WM_WINDOW_TYPE", type);
  setAtom(w, "WM_PROTOCOLS", "WM_DELETE_WINDOW");
  return w;
}

static void show(xcb_window_t w)
{
  xcb_map_window(conn, w);
  xcb_flush(conn);
  usleep(600000);
}

static xcb_window_t parentOf(xcb_window_t w)
{
  xcb_query_tree_reply_t *r = xcb_query_tree_reply(conn, xcb_query_tree(conn, w), NULL);
  xcb_window_t parent = r ? r->parent : XCB_WINDOW_NONE;
  free(r);
  return parent;
}

/* Where a window of the root is stacked, counted from the bottom. */
static int stackPosition(xcb_window_t w)
{
  xcb_query_tree_reply_t *r = xcb_query_tree_reply(conn, xcb_query_tree(conn, screen->root), NULL);
  xcb_window_t *children = xcb_query_tree_children(r);
  int count = xcb_query_tree_children_length(r);
  int position = -1;
  int i;

  for (i = 0; i < count; i++) {
    if (children[i] == w) {
      position = i;
    }
  }
  free(r);
  return position;
}

/* The pixels of the title bar of a framed client. */
static NSData *titleBarPixels(xcb_window_t client)
{
  xcb_window_t frame = parentOf(client);
  xcb_translate_coordinates_reply_t *at = xcb_translate_coordinates_reply(
      conn, xcb_translate_coordinates(conn, client, frame, 0, 0), NULL);
  xcb_get_image_reply_t *image = xcb_get_image_reply(
      conn,
      xcb_get_image(conn, XCB_IMAGE_FORMAT_Z_PIXMAP, frame, 0, 0, 300, (uint16_t)at->dst_y, ~0u),
      NULL);
  NSData *pixels = nil;

  if (image != NULL) {
    pixels = [NSData dataWithBytes:xcb_get_image_data(image)
                            length:(NSUInteger)xcb_get_image_data_length(image)];
  }
  free(image);
  free(at);
  return pixels;
}

static void focus(xcb_window_t w)
{
  xcb_set_input_focus(conn, XCB_INPUT_FOCUS_PARENT, w, XCB_CURRENT_TIME);
  xcb_flush(conn);
  usleep(600000);
}

/* Whether a window manager runs on the display: it names its check
 * window on the root (EWMH _NET_SUPPORTING_WM_CHECK). */
static BOOL windowManagerRuns(void)
{
  xcb_get_property_reply_t *r = xcb_get_property_reply(
      conn,
      xcb_get_property(conn, 0, screen->root, atom("_NET_SUPPORTING_WM_CHECK"), XCB_ATOM_WINDOW, 0,
                       1),
      NULL);
  BOOL runs = r && xcb_get_property_value_length(r) >= (int)sizeof(xcb_window_t);
  free(r);
  return runs;
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  uint32_t above = XCB_STACK_MODE_ABOVE;

  conn = xcb_connect(NULL, NULL);
  if (xcb_connection_has_error(conn)) {
    printf("No X server\n");
    [arp release];
    return 0;
  }
  screen = xcb_setup_roots_iterator(xcb_get_setup(conn)).data;

  START_SET("palettes")
  if (!windowManagerRuns()) {
    SKIP("no window manager runs on the display: start WindowManager on it first")
  }

  xcb_window_t document = makeWindow((xcb_rectangle_t){ 200, 200, 400, 300 },
                                     "_NET_WM_WINDOW_TYPE_NORMAL", kTitled | kClosable, 0);
  xcb_window_t palette = makeWindow((xcb_rectangle_t){ 300, 250, 200, 200 },
                                    "_NET_WM_WINDOW_TYPE_DIALOG", kTitled | kClosable | kUtility,
                                    kFloatingLevel);
  setAtom(palette, "_NET_WM_STATE", "_NET_WM_STATE_ABOVE");
  show(document);
  focus(document);
  show(palette);
  focus(document);
  PASS(stackPosition(parentOf(palette)) > stackPosition(parentOf(document)),
       "the palette floats over the document");

  NSData *active = titleBarPixels(document);
  focus(palette);
  PASS([active length] > 0 && [titleBarPixels(document) isEqual:active],
       "the document's title bar stays active while the palette has the keyboard");

  xcb_window_t other = makeWindow((xcb_rectangle_t){ 700, 200, 300, 200 },
                                  "_NET_WM_WINDOW_TYPE_NORMAL", kTitled | kClosable, 0);
  show(other);
  focus(other);
  PASS([titleBarPixels(document) isEqual:active] == NO,
       "it is inactive while another document has the keyboard");
  xcb_destroy_window(conn, other);
  focus(document);

  xcb_window_t sheet = makeWindow((xcb_rectangle_t){ 250, 220, 300, 150 },
                                  "_NET_WM_WINDOW_TYPE_DIALOG", 0, 0);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, sheet, atom("WM_WINDOW_ROLE"), XCB_ATOM_STRING,
                      8, 5, "sheet");
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, sheet, XCB_ATOM_WM_TRANSIENT_FOR,
                      XCB_ATOM_WINDOW, 32, 1, &document);
  setAtom(sheet, "_NET_WM_STATE", "_NET_WM_STATE_MODAL");
  show(sheet);
  PASS(stackPosition(sheet) > stackPosition(parentOf(document)), "a sheet covers its document");
  PASS(stackPosition(sheet) > stackPosition(parentOf(palette)),
       "a sheet covers the palettes of its application");

  xcb_configure_window(conn, palette, XCB_CONFIG_WINDOW_STACK_MODE, &above);
  xcb_flush(conn);
  usleep(600000);
  PASS(stackPosition(sheet) > stackPosition(parentOf(palette)),
       "a palette that asks to come to the front stays below the sheet");

  xcb_destroy_window(conn, sheet);
  xcb_destroy_window(conn, palette);
  xcb_destroy_window(conn, document);
  xcb_flush(conn);
  END_SET("palettes")

  xcb_disconnect(conn);
  [arp release];
  return 0;
}
