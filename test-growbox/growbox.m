/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// The drag zone over a theme's grow box when the theme has no resize zones
// of its own: where in the frame it goes and how big it is.  Headless.
// Run with:  gnustep-tests test-growbox

#import <Foundation/Foundation.h>
#import "Testing.h"
#import "URSGrowBoxZone.h"

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  START_SET("size")
    PASS(URSGrowBoxZoneSize(NO, 0, 16.0) == 16,
         "without a grow box of the theme the zone is a scroll bar wide, as before");
    PASS(URSGrowBoxZoneSize(NO, 44.0, 16.0) == 16,
         "a size the theme did not claim is ignored");
    PASS(URSGrowBoxZoneSize(YES, 22.0, 16.0) == 22,
         "a theme with a grow box gives its size (1x)");
    PASS(URSGrowBoxZoneSize(YES, 26.0, 16.0) == 26, "at 1.25x");
    PASS(URSGrowBoxZoneSize(YES, 44.0, 16.0) == 44, "at 2x");
    PASS(URSGrowBoxZoneSize(YES, 25.5, 16.0) == 26,
         "a fractional size is rounded up to cover the whole box");
    PASS(URSGrowBoxZoneSize(YES, 0, 16.0) == 16,
         "a theme that answers 0 keeps the scroll bar width");
  END_SET("size")

  START_SET("place")
    NSRect r = URSGrowBoxZoneRect(NSMakeSize(400, 300), 22);

    PASS(NSEqualRects(r, NSMakeRect(378, 278, 22, 22)),
         "the zone sits in the frame's bottom right corner (X coordinates)");
    r = URSGrowBoxZoneRect(NSMakeSize(30, 10), 22);
    PASS(NSEqualRects(r, NSMakeRect(8, 0, 22, 10)),
         "it never reaches outside a frame smaller than itself");
    r = URSGrowBoxZoneRect(NSMakeSize(0, 0), 22);
    PASS(NSIsEmptyRect(r), "a frame without area has none");
  END_SET("place")

  [arp release];
  return 0;
}
