/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A press on an application's own menu bar must leave the input focus in
// the application's key window.  The bar of a GNUstep application without
// Menu.app is a dock window at the main menu level that takes part in
// WM_TAKE_FOCUS; giving it the focus on the press made the focus pass
// through the root window, the application deactivated and hid its bar
// while its menu opened.  Menu.app's bar (No Input) keeps the focus where
// it is too, and a dock window that does take keys (Menu.app's search
// box) still gets the focus when it is clicked.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-menubarfocus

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

// NSWindow.h levels, as GNUstep publishes them in _GNUSTEP_WM_ATTR.
static const uint32_t kMainMenuLevel = 20;
static const uint32_t kStatusLevel = 21;

static xcb_atom_t atom(const char *name)
{
  xcb_intern_atom_reply_t *r =
      xcb_intern_atom_reply(conn, xcb_intern_atom(conn, 0, strlen(name), name), NULL);
  xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;
  free(r);
  return a;
}

static void setClass(xcb_window_t w)
{
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8,
                      sizeof("menubarfocus\0MenuBarFocus"), "menubarfocus\0MenuBarFocus");
}

static xcb_window_t makeDocument(void)
{
  xcb_window_t w = xcb_generate_id(conn);

  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, 200, 200, 300, 200, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, 0, NULL);
  setClass(w);
  xcb_map_window(conn, w);
  xcb_flush(conn);
  return w;
}

/* A bar along the top of the screen, as GNUstep or Menu.app make one. */
static xcb_window_t makeBar(int16_t x, uint16_t width, BOOL input, BOOL takesFocus,
                            uint32_t level)
{
  xcb_window_t w = xcb_generate_id(conn);
  xcb_atom_t dock = atom("_NET_WM_WINDOW_TYPE_DOCK");
  // flags (InputHint), input, then the unused fields.
  uint32_t hints[9] = { 1, input ? 1 : 0, 0, 0, 0, 0, 0, 0, 0 };
  // flags, window_style, window_level, the rest unused.
  uint32_t attr[9] = { 0x83, 0, level, 0, 0, 0, 0, 0, 0 };
  xcb_atom_t takeFocus = atom("WM_TAKE_FOCUS");

  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, x, 0, width, 22, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, 0, NULL);
  setClass(w);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_NET_WM_WINDOW_TYPE"),
                      XCB_ATOM_ATOM, 32, 1, &dock);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_HINTS, XCB_ATOM_WM_HINTS,
                      32, 9, hints);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("_GNUSTEP_WM_ATTR"),
                      atom("_GNUSTEP_WM_ATTR"), 32, 9, attr);
  if (takesFocus) {
    xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, atom("WM_PROTOCOLS"), XCB_ATOM_ATOM,
                        32, 1, &takeFocus);
  }
  xcb_map_window(conn, w);
  xcb_flush(conn);
  usleep(300000);
  return w;
}

/* Whether a window manager runs on the display: it names its check
 * window on the root (EWMH _NET_SUPPORTING_WM_CHECK). */
static BOOL windowManagerRuns(void)
{
  xcb_get_property_reply_t *r = xcb_get_property_reply(
      conn,
      xcb_get_property(conn, 0, screen->root, atom("_NET_SUPPORTING_WM_CHECK"),
                       XCB_ATOM_WINDOW, 0, 1),
      NULL);
  BOOL runs = r && xcb_get_property_value_length(r) >= (int)sizeof(xcb_window_t);
  free(r);
  return runs;
}

static xcb_window_t inputFocus(void)
{
  xcb_get_input_focus_reply_t *r =
      xcb_get_input_focus_reply(conn, xcb_get_input_focus(conn), NULL);
  xcb_window_t w = r ? r->focus : XCB_WINDOW_NONE;
  free(r);
  return w;
}

static BOOL waitForFocus(xcb_window_t w)
{
  int i;

  for (i = 0; i < 40; i++) {
    if (inputFocus() == w) {
      return YES;
    }
    usleep(50000);
  }
  return NO;
}

static void moveTo(int x, int y)
{
  XTestFakeMotionEvent(dpy, -1, x, y, CurrentTime);
  XSync(dpy, False);
  usleep(200000);
}

/* The window manager takes the clicks of a window from the second time
 * the pointer enters it on (a newly mapped window is skipped once). */
static void enterTwice(int x, int y)
{
  moveTo(x, y);
  moveTo(640, 600);
  moveTo(x, y);
  moveTo(640, 600);
}

static void click(int x, int y)
{
  XTestFakeMotionEvent(dpy, -1, x, y, CurrentTime);
  XSync(dpy, False);
  usleep(300000);
  XTestFakeButtonEvent(dpy, 1, True, CurrentTime);
  XSync(dpy, False);
  usleep(100000);
  XTestFakeButtonEvent(dpy, 1, False, CurrentTime);
  XSync(dpy, False);
  usleep(400000);
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  int eventBase, errorBase, major, minor;

  conn = xcb_connect(NULL, NULL);
  dpy = XOpenDisplay(NULL);
  if (xcb_connection_has_error(conn) || dpy == NULL ||
      !XTestQueryExtension(dpy, &eventBase, &errorBase, &major, &minor)) {
    printf("No X server with XTest\n");
    [arp release];
    return 0;
  }
  screen = xcb_setup_roots_iterator(xcb_get_setup(conn)).data;

  START_SET("menu bar focus")
  if (!windowManagerRuns()) {
    SKIP("no window manager runs on the display: start WindowManager on it first")
  }

  xcb_window_t appBar = makeBar(0, 400, NO, YES, kMainMenuLevel);
  xcb_window_t menuAppBar = makeBar(400, 400, NO, NO, kStatusLevel);
  xcb_window_t searchBox = makeBar(900, 200, YES, NO, kStatusLevel);
  xcb_window_t document = makeDocument();
  PASS(waitForFocus(document), "the window manager focuses the application's window");
  enterTwice(100, 10);
  enterTwice(500, 10);
  enterTwice(1000, 10);
  PASS(inputFocus() == document, "moving the pointer over the bars keeps the focus");

  click(100, 10);
  PASS(inputFocus() == document,
       "a press on the application's own menu bar leaves the focus in its window (0x%x)",
       inputFocus());
  PASS(inputFocus() != appBar, "the bar does not take the focus");

  click(500, 10);
  PASS(inputFocus() == document,
       "a press on Menu.app's bar leaves the focus in the application's window (0x%x)",
       inputFocus());
  PASS(inputFocus() != menuAppBar, "Menu.app's bar does not take the focus");

  click(1000, 10);
  PASS(waitForFocus(searchBox),
       "a dock window that takes keys gets the focus when clicked (0x%x)", inputFocus());

  xcb_destroy_window(conn, appBar);
  xcb_destroy_window(conn, menuAppBar);
  xcb_destroy_window(conn, searchBox);
  xcb_destroy_window(conn, document);
  xcb_flush(conn);
  END_SET("menu bar focus")

  XCloseDisplay(dpy);
  xcb_disconnect(conn);
  [arp release];
  return 0;
}
