/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Closing a document from its "Save?" sheet destroys the sheet and unmaps
// the document at once. By the time the window manager handles the sheet's
// unmap, the sheet's X window is gone, so its _NET_WM_PID can no longer be
// read, and the document is no longer viewable. The focus then went to the
// desktop instead of the application's other window.
//
// Replacing a window opens the new one and then closes the old one, which
// still has the focus. The focus went to whichever window of the
// application came first in a dictionary, not to the new one on top, and an
// application that saw that window take the focus made it key.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-focusafterclose

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>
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

static void setWindowProperty(xcb_window_t w, xcb_atom_t property, xcb_atom_t type,
                              uint32_t value)
{
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, property, type, 32, 1, &value);
}

/* A top-level window of this process, as GNUstep creates them. */
static xcb_window_t makeWindow(int16_t x, const char *windowType, xcb_window_t transientFor)
{
  xcb_window_t w = xcb_generate_id(conn);

  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, x, 100, 300, 200, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, 0, NULL);
  setWindowProperty(w, atom("_NET_WM_PID"), XCB_ATOM_CARDINAL, (uint32_t)getpid());
  setWindowProperty(w, atom("_NET_WM_WINDOW_TYPE"), XCB_ATOM_ATOM, atom(windowType));
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8,
                      sizeof("focusafterclose\0FocusAfterClose"),
                      "focusafterclose\0FocusAfterClose");
  if (transientFor != XCB_WINDOW_NONE) {
    setWindowProperty(w, XCB_ATOM_WM_TRANSIENT_FOR, XCB_ATOM_WINDOW, transientFor);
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

/* Waits for the window manager to make a window active. */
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

/* Every window the window manager makes active within @p seconds, in turn,
 * as an application sees them offered the focus. */
static NSArray *activeWindowsFor(double seconds)
{
  NSMutableArray *seen = [NSMutableArray array];
  int i;

  for (i = 0; i < (int)(seconds * 100); i++) {
    NSNumber *w = [NSNumber numberWithUnsignedInt:activeWindow()];

    if ([w unsignedIntValue] != XCB_WINDOW_NONE && ![[seen lastObject] isEqual:w]) {
      [seen addObject:w];
    }
    usleep(10000);
  }
  return seen;
}

static void destroyWindows(xcb_window_t *windows, int count)
{
  int i;

  for (i = 0; i < count; i++) {
    xcb_destroy_window(conn, windows[i]);
  }
  xcb_flush(conn);
  usleep(300000);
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

  xcb_window_t other = makeWindow(100, "_NET_WM_WINDOW_TYPE_NORMAL", XCB_WINDOW_NONE);
  PASS(waitForActive(other), "the window manager activates a new window");
  xcb_window_t document = makeWindow(450, "_NET_WM_WINDOW_TYPE_NORMAL", XCB_WINDOW_NONE);
  PASS(waitForActive(document), "the second window becomes active");
  xcb_window_t sheet = makeWindow(450, "_NET_WM_WINDOW_TYPE_DIALOG", document);
  PASS(waitForActive(sheet), "the sheet becomes active");

  /* The sheet goes away with the document, in one burst. */
  xcb_destroy_window(conn, sheet);
  xcb_unmap_window(conn, document);
  xcb_flush(conn);

  PASS(waitForActive(other), "the application's remaining window gets the focus");

  xcb_destroy_window(conn, document);
  xcb_destroy_window(conn, other);
  xcb_flush(conn);
  usleep(300000);

  {
    /* Several older windows of the application, then the one to replace,
     * which has the focus. */
    xcb_window_t windows[8];
    xcb_window_t old;
    xcb_window_t replacement;
    NSArray *seen;
    int i;

    for (i = 0; i < 6; i++) {
      windows[i] = makeWindow(20 + 40 * i, "_NET_WM_WINDOW_TYPE_NORMAL", XCB_WINDOW_NONE);
      waitForActive(windows[i]);
    }
    old = makeWindow(300, "_NET_WM_WINDOW_TYPE_NORMAL", XCB_WINDOW_NONE);
    PASS(waitForActive(old), "the window to be replaced is active");

    /* Its replacement opens on top of it, then the old one closes. */
    replacement = makeWindow(300, "_NET_WM_WINDOW_TYPE_NORMAL", XCB_WINDOW_NONE);
    usleep(20000);
    xcb_unmap_window(conn, old);
    xcb_flush(conn);
    seen = activeWindowsFor(0.6);
    PASS([seen count] >= 1 && [[seen lastObject] unsignedIntValue] == replacement,
         "the replacement ends up active");
    for (i = 0; i < (int)[seen count]; i++) {
      xcb_window_t w = [[seen objectAtIndex:i] unsignedIntValue];

      if (w != replacement && w != old) {
        break;
      }
    }
    PASS(i == (int)[seen count],
         "no older window of the application is made active on the way: the"
         " application would make it key");

    windows[6] = old;
    windows[7] = replacement;
    destroyWindows(windows, 8);
  }

  xcb_disconnect(conn);
  [arp release];
  return 0;
}
