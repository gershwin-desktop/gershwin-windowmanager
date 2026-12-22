/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A click on Menu.app's bar gave that window the focus although it uses
// ICCCM's No Input model (WM_HINTS input False, no WM_TAKE_FOCUS), so the
// frontmost application lost the focus and hid its palettes.  After the
// last window closed the focus stayed None, where the X server drops every
// key, global shortcuts included.  Headless.
// Run with:  gnustep-tests test-inputfocus

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "URSInputFocusPolicy.h"

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  PASS(!URSWindowAcceptsInputFocus(NO, NO),
       "No Input (input False, no WM_TAKE_FOCUS) never gets the focus");
  PASS(URSWindowAcceptsInputFocus(YES, NO),
       "Passive (input True) gets the focus");
  PASS(URSWindowAcceptsInputFocus(YES, YES),
       "Locally Active gets the focus");
  PASS(URSWindowAcceptsInputFocus(NO, YES),
       "Globally Active (GNUstep's windows) is focused through WM_TAKE_FOCUS");

  PASS(!URSClickFocusesUnframedWindow(YES, YES, URSMainMenuWindowLevel),
       "A click on an application's own menu bar leaves the focus in its key window");
  PASS(!URSClickFocusesUnframedWindow(NO, YES, 21),
       "A click on Menu.app's bar (No Input) leaves the focus where it is");
  PASS(URSClickFocusesUnframedWindow(YES, YES, 21),
       "A dock window that takes keys (the search box) gets the focus");
  PASS(URSClickFocusesUnframedWindow(YES, NO, 0),
       "A window that published no level gets the focus as before");

  PASS(URSFallbackFocusTarget(XCB_NONE) == XCB_INPUT_FOCUS_POINTER_ROOT,
       "With no window left the keys go to the window under the pointer, never None");
  PASS(URSFallbackFocusTarget(0x400026) == 0x400026,
       "With no window left the desktop window takes the keys");

  PASS(URSDesktopGrabIsStartupActivation(NO, NO, YES),
       "The desktop's first grab with a window focused and no click yet is its startup activation");
  PASS(!URSDesktopGrabIsStartupActivation(NO, YES, YES),
       "After a click the desktop may take the focus");
  PASS(!URSDesktopGrabIsStartupActivation(YES, NO, YES),
       "Only the first grab is ignored, a later one is the user's");
  PASS(!URSDesktopGrabIsStartupActivation(NO, NO, NO),
       "With no window to give the focus back to the desktop keeps it");

  [arp release];
  return 0;
}
