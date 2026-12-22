/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Q in Alt-Tab on a window whose application asks whether to save: the
// dialog it opens gets the focus when Alt is released, not the window the
// choice moved on to, so the question is not buried.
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
  xcb_window_t story = liveOpen("Unsaved story", "AsksToSave", LiveAsksWithDialog);
  xcb_window_t other = liveOpen("Another window", "OtherApp", LiveClosesWhenAsked);
  PASS(liveWaitForActive(other), "the window opened last is active");

  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  livePress(XK_q);
  liveWait(600);
  PASS(liveDeleteRequestsOf(story) == 1, "Q asks the chosen window to close");
  PASS(liveDialog != XCB_WINDOW_NONE && liveIsClient(liveDialog),
       "its application opens a dialog transient for it");
  liveKey(XK_Alt_L, NO);
  PASS(liveWaitForActive(liveDialog), "releasing Alt gives the dialog the focus");
  liveDestroyAll();

  /* A sheet hangs from its window instead of getting a frame. */
  xcb_window_t letter = liveOpen("Unsaved letter", "AsksWithSheet", LiveAsksWithSheet);
  other = liveOpen("Another window", "OtherApp", LiveClosesWhenAsked);
  PASS(liveWaitForActive(other), "again the window opened last is active");
  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  livePress(XK_q);
  liveWait(600);
  PASS(liveDeleteRequestsOf(letter) == 1 && liveDialog != XCB_WINDOW_NONE,
       "Q on a window that asks with a sheet opens the sheet");
  liveKey(XK_Alt_L, NO);
  PASS(liveWaitForFocus(liveDialog), "releasing Alt gives the sheet the focus");

  liveCloseAll();
  [arp release];
  return 0;
}
