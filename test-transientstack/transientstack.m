/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A dialog transient for its main window (QGIS's Measure tool) went under
// that window as soon as the main window was clicked.  Which transients
// go back above their owners, and in which sequence.  Headless.
// Run with:  gnustep-tests test-transientstack

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "URSTransientStacking.h"

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  NSArray *moves;

  /* Window ids: 1 main window, 2 its dialog, 3 another program's window,
     4 a dialog of the dialog, 5 a second dialog of the main window. */

  moves = URSTransientsToStackAboveOwners(@{@2: @1}, @[@2, @1]);
  PASS([moves isEqual: @[@2]], "A dialog under its main window goes back above it");

  moves = URSTransientsToStackAboveOwners(@{@2: @1}, @[@1, @2]);
  PASS([moves count] == 0, "A dialog above its main window stays");

  moves = URSTransientsToStackAboveOwners(@{@2: @1}, @[@1, @3, @2]);
  PASS([moves count] == 0,
       "A dialog the user raised over another program is not lowered to its main window");

  moves = URSTransientsToStackAboveOwners(@{@2: @1}, @[@2, @1, @3]);
  PASS([moves isEqual: @[@2]],
       "Only the main window is covered: the dialog goes directly above it, not above every window");

  moves = URSTransientsToStackAboveOwners(@{@2: @1, @4: @2}, @[@4, @2, @1]);
  PASS([moves isEqual: (@[@2, @4])],
       "A dialog of a dialog goes above its own dialog, after that one is placed");

  moves = URSTransientsToStackAboveOwners(@{@2: @1, @5: @1}, @[@2, @5, @1]);
  PASS([moves isEqual: (@[@5, @2])],
       "Two dialogs of one window keep their order: the upper one is placed first");

  moves = URSTransientsToStackAboveOwners(@{@2: @1, @1: @2}, @[@2, @1]);
  PASS([moves count] == 0, "Windows transient for each other are left alone");

  moves = URSTransientsToStackAboveOwners(@{@2: @9}, @[@2, @1]);
  PASS([moves count] == 0, "A dialog whose owner is not shown is left alone");

  moves = URSTransientsToStackAboveOwners(@{}, @[@1, @2]);
  PASS([moves count] == 0, "No transients, nothing to do");

  [arp release];
  return 0;
}
