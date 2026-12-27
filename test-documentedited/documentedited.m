/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A window whose document has unsaved changes shows a dot in its close
// button.  GNUstep says so in extra_flags of _GNUSTEP_WM_ATTR, and leaves the
// asterisk out of the title when the window manager lists
// _GNUSTEP_WM_DOCUMENT_EDITED in _NET_SUPPORTED.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-documentedited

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

/* extra_flags as GNUstep sets them: no icon of its own, and the document. */
static void setEdited(xcb_window_t w, BOOL edited)
{
  uint32_t attr[9] = { 0x83, kTitled | kClosable, 0, 0, 0, 0, 0, 0, (1u << 5) | (edited ? 1u : 0u) };

  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_GNUSTEP_WM_ATTR"),
                      atom("_GNUSTEP_WM_ATTR"), 32, 9, attr);
}

static void changeEdited(xcb_window_t w, BOOL edited)
{
  setEdited(w, edited);
  xcb_flush(conn);
  usleep(600000);
}

/* A window as GNUstep makes one; all of them belong to this process. */
static xcb_window_t makeWindow(xcb_rectangle_t r, BOOL edited)
{
  xcb_window_t w = xcb_generate_id(conn);
  uint32_t background = screen->white_pixel;
  uint32_t pid = (uint32_t)getpid();

  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, r.x, r.y, r.width, r.height, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, XCB_CW_BACK_PIXEL,
                    &background);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8,
                      sizeof("edited\0Edited"), "edited\0Edited");
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_NET_WM_PID"), XCB_ATOM_CARDINAL, 32,
                      1, &pid);
  setEdited(w, edited);
  setAtom(w, "_NET_WM_WINDOW_TYPE", "_NET_WM_WINDOW_TYPE_NORMAL");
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

static BOOL windowManagerSupports(const char *feature)
{
  xcb_atom_t wanted = atom(feature);
  xcb_get_property_reply_t *r = xcb_get_property_reply(
      conn, xcb_get_property(conn, 0, screen->root, atom("_NET_SUPPORTED"), XCB_ATOM_ATOM, 0, 1024),
      NULL);
  xcb_atom_t *atoms = r ? xcb_get_property_value(r) : NULL;
  int count = r ? xcb_get_property_value_length(r) / (int)sizeof(xcb_atom_t) : 0;
  BOOL found = NO;
  int i;

  for (i = 0; i < count; i++) {
    if (atoms[i] == wanted) {
      found = YES;
    }
  }
  free(r);
  return found;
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

  conn = xcb_connect(NULL, NULL);
  if (xcb_connection_has_error(conn)) {
    printf("No X server\n");
    [arp release];
    return 0;
  }
  screen = xcb_setup_roots_iterator(xcb_get_setup(conn)).data;

  START_SET("documentedited")
  if (!windowManagerRuns()) {
    SKIP("no window manager runs on the display: start WindowManager on it first")
  }

  PASS(windowManagerSupports("_GNUSTEP_WM_DOCUMENT_EDITED"),
       "the window manager says that it shows unsaved changes");

  xcb_window_t document = makeWindow((xcb_rectangle_t){ 200, 200, 400, 300 }, NO);
  show(document);
  focus(document);
  NSData *saved = titleBarPixels(document);
  PASS([saved length] > 0, "a saved document has a title bar");

  changeEdited(document, YES);
  NSData *edited = titleBarPixels(document);
  PASS([edited isEqual:saved] == NO, "unsaved changes show in the title bar");
  changeEdited(document, NO);
  PASS([titleBarPixels(document) isEqual:saved], "and no longer once they are saved");

  xcb_window_t other = makeWindow((xcb_rectangle_t){ 700, 200, 300, 300 }, NO);
  show(other);
  focus(other);
  NSData *inactive = titleBarPixels(document);
  changeEdited(document, YES);
  PASS([titleBarPixels(document) isEqual:inactive] == NO,
       "they show in an inactive window too");
  focus(document);
  PASS([titleBarPixels(document) isEqual:edited], "and stay when it becomes active again");
  xcb_destroy_window(conn, other);
  xcb_destroy_window(conn, document);

  xcb_window_t recovered = makeWindow((xcb_rectangle_t){ 200, 200, 400, 300 }, YES);
  show(recovered);
  focus(recovered);
  PASS([titleBarPixels(recovered) isEqual:edited],
       "a document that opens with unsaved changes shows them from the start");
  xcb_destroy_window(conn, recovered);
  xcb_flush(conn);
  END_SET("documentedited")

  xcb_disconnect(conn);
  [arp release];
  return 0;
}
