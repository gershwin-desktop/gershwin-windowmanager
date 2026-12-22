/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// The overview key pressed while Alt-Tab is held: only one of the two may
// own the keyboard, so the switcher goes on and the overview stays shut,
// rather than an overview left on the screen that no key reaches.
// Needs a live X server with the window manager running, with compositing.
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
  xcb_window_t first = liveOpen("First window", "FirstApp", LiveClosesWhenAsked);
  xcb_window_t second = liveOpen("Second window", "SecondApp", LiveClosesWhenAsked);
  PASS(liveWaitForActive(second), "the window opened last is active");

  /* The overview opens and closes with its key when nothing else is open. */
  livePress(XK_F9);
  liveWait(500);
  PASS(livePointerGrabbed(), "the overview key opens the overview");
  livePress(XK_F9);
  liveWait(500);
  PASS(!livePointerGrabbed(), "and closes it again");

  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  livePress(XK_F9);
  liveWait(500);
  liveKey(XK_Alt_L, NO);
  liveWait(500);
  PASS(liveWaitForActive(first), "Alt-Tab switches as if the overview key had not been pressed");
  PASS(!livePointerGrabbed(), "and no overview is left open without the keyboard");

  liveCloseAll();
  [arp release];
  return 0;
}
