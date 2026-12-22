/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// The window manager's own windows (the Alt-Tab panel, the overview's
// title and find field) are never listed as clients in _NET_CLIENT_LIST,
// where the Dock and pagers would take them for applications' windows.
// Needs a live X server with the window manager running, with compositing.
// Run with:  gnustep-tests test-switcherlive

#import "Testing.h"
#import "livesupport.h"

// Every window in _NET_CLIENT_LIST is one of the given ones.
static BOOL onlyClients(xcb_window_t a, xcb_window_t b)
{
  xcb_get_property_reply_t *r = xcb_get_property_reply(
      conn, xcb_get_property(conn, 0, screen->root, liveAtom("_NET_CLIENT_LIST"),
                             XCB_ATOM_WINDOW, 0, 1024), NULL);
  BOOL only = YES;
  int i, n;

  if (r) {
    n = xcb_get_property_value_length(r) / (int)sizeof(xcb_window_t);
    xcb_window_t *ids = xcb_get_property_value(r);
    for (i = 0; i < n; i++) {
      if (ids[i] != a && ids[i] != b) {
        printf("listed: 0x%x\n", ids[i]);
        only = NO;
      }
    }
  }
  free(r);
  return only;
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  if (!liveConnect()) {
    [arp release];
    return 0;
  }
  xcb_window_t first = liveOpen("First window", "FirstApp", LiveClosesWhenAsked);
  xcb_window_t second = liveOpen("Second window", "SecondApp", LiveClosesWhenAsked);

  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  liveWait(600);
  PASS(onlyClients(first, second), "the Alt-Tab panel is not listed as a client");
  liveKey(XK_Alt_L, NO);
  liveWait(500);

  livePress(XK_F9);
  liveWait(600);
  livePress(XK_s);
  liveWait(400);
  PASS(onlyClients(first, second), "nor are the overview's title and find field");
  livePress(XK_Escape);
  livePress(XK_Escape);
  liveWait(500);
  PASS(onlyClients(first, second), "nor do they stay listed once hidden");

  liveCloseAll();
  [arp release];
  return 0;
}
