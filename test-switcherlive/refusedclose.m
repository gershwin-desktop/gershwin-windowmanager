/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A window whose application refuses to close (the user cancels the Save
// dialog) stays a window to switch to: asking it to close must not take it
// out of Alt-Tab and the overview for good.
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
  xcb_window_t unsaved = liveOpen("Unsaved notes", "RefusedClose", LiveRefusesToClose);
  xcb_window_t other = liveOpen("Another window", "OtherApp", LiveClosesWhenAsked);
  PASS(liveWaitForActive(other), "the window opened last is active");

  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  livePress(XK_q);
  liveWait(200);
  liveKey(XK_Alt_L, NO);
  liveWait(300);
  PASS(liveDeleteRequestsOf(unsaved) == 1, "Q while switching asks the chosen window to close");
  PASS(liveDeleteRequestsOf(other) == 0, "and no other window");

  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  liveKey(XK_Alt_L, NO);
  PASS(liveWaitForActive(unsaved),
       "the window that refused to close is still there to switch to");

  liveCloseAll();
  [arp release];
  return 0;
}
