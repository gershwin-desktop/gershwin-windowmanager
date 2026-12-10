/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Activating the desktop window from a pager left _ACTIVE_APPLICATION on the
// application that was frontmost before, so Menu.app kept showing that
// application's menu over the desktop.  Headless.
// Run with:  gnustep-tests test-activeapplication

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "URSActiveApplicationPolicy.h"

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  PASS(URSActiveWindowMakesItsApplicationFrontmost(NO, NO),
       "An application window that gets the focus brings its application to the front");
  PASS(URSActiveWindowMakesItsApplicationFrontmost(NO, YES),
       "An application window a pager activates brings its application to the front");
  PASS(!URSActiveWindowMakesItsApplicationFrontmost(YES, NO),
       "The desktop getting the focus by itself keeps the frontmost application");
  PASS(URSActiveWindowMakesItsApplicationFrontmost(YES, YES),
       "The desktop a pager activates brings Workspace to the front");

  /* What the focus moving to a window does to _NET_ACTIVE_WINDOW.  Our own
     connection's ids here are 0x00400000-0x005fffff. */
  const uint32_t root = 0x21f, base = 0x00400000, mask = 0x001fffff;
  PASS(URSActiveWindowUpdateForFocus(0x01000005, root, base, mask) == URSActiveWindowPublish,
       "An application window that gets the focus becomes the active window");
  PASS(URSActiveWindowUpdateForFocus(root, root, base, mask) == URSActiveWindowPublishNone,
       "The focus on the root window means no window is active, not the root");
  PASS(URSActiveWindowUpdateForFocus(0, root, base, mask) == URSActiveWindowPublishNone,
       "No focus at all means no window is active");
  PASS(URSActiveWindowUpdateForFocus(0x00402250, root, base, mask) == URSActiveWindowKeep,
       "A window of the window manager itself never becomes the active window");
  PASS(URSActiveWindowUpdateForFocus(0x005fffff, root, base, mask) == URSActiveWindowKeep,
       "up to the last id of its connection");
  PASS(URSActiveWindowUpdateForFocus(0x00600001, root, base, mask) == URSActiveWindowPublish,
       "while the next client's first window is an application window again");

  [arp release];
  return 0;
}
