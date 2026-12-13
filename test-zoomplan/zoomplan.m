/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// What the zoom button does for each kind of window.
// Run with:  gnustep-tests test-zoomplan

#import <Foundation/Foundation.h>
#import "Testing.h"
#import "URSZoomPlan.h"

int main(void)
{
  START_SET("zoom button")

  PASS(URSZoomActionForWindow(NO, YES) == URSZoomActionAskClient,
       "an application that zooms its own windows is asked to");
  PASS(URSZoomActionForWindow(NO, NO) == URSZoomActionMaximize,
       "other windows are maximized by the window manager");
  PASS(URSZoomActionForWindow(YES, NO) == URSZoomActionRestore,
       "a window the window manager maximized is restored");
  PASS(URSZoomActionForWindow(YES, YES) == URSZoomActionRestore,
       "even when its application zooms itself: the window manager kept its size");

  END_SET("zoom button")
  return 0;
}
