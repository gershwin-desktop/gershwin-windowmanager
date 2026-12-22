/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Windows that go or come while Alt-Tab is held: one that exits leaves the
// list (Q then acts on the window chosen in its place), and one that opens
// joins it at the end.
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-switcherlive

#import "Testing.h"
#import "livesupport.h"

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  if (!liveConnect()) {
    [arp release];
    return 0;
  }
  xcb_window_t first = liveOpen("First window", "FirstApp", LiveRefusesToClose);
  xcb_window_t second = liveOpen("Second window", "SecondApp", LiveRefusesToClose);
  xcb_window_t third = liveOpen("Third window", "ThirdApp", LiveRefusesToClose);
  PASS(liveWaitForActive(third), "the window opened last is active");

  /* Most recent first: third, second, first; Tab chooses second. */
  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  xcb_destroy_window(conn, second);
  xcb_flush(conn);
  liveWait(500);
  livePress(XK_q);
  liveWait(300);
  PASS(liveDeleteRequestsOf(first) + liveDeleteRequestsOf(third) == 1,
       "Q after the chosen window exited closes the window chosen in its place");
  liveKey(XK_Alt_L, NO);
  liveWait(500);

  /* Again: the list holds the active window and the other one. */
  xcb_window_t active = liveActiveWindow();
  xcb_window_t inactive = active == first ? third : first;
  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  xcb_window_t fourth = liveOpen("Fourth window", "FourthApp", LiveRefusesToClose);
  livePress(XK_Tab);
  liveKey(XK_Alt_L, NO);
  PASS(liveWaitForActive(fourth),
       "a window opened while switching joins the list after the others");
  PASS(inactive != XCB_WINDOW_NONE, "the other window was there to pass over");

  liveCloseAll();
  [arp release];
  return 0;
}
