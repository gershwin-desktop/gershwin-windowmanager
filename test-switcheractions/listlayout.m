/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// The icons of the Alt-Tab list stay inside the panel however many
// windows there are, highlight included.  Headless.
// Run with:  gnustep-tests test-switcheractions

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "../WindowManager/URSSwitcherListLayout.m"

// Every shown icon and the chosen one's highlight inside the panel, the
// icons apart, the chosen one shown.
static BOOL fits(NSUInteger count, NSUInteger selected, CGFloat maxWidth)
{
  URSSwitcherListLayout *l = [URSSwitcherListLayout layoutForCount: count
                                                     selectedIndex: selected
                                                     maxPanelWidth: maxWidth];
  NSUInteger i;
  CGFloat previousRight = -1;

  if (l == nil || l.panelWidth > maxWidth + 0.01 || !NSLocationInRange(selected, l.shownRange)
      || NSMaxRange(l.shownRange) > count) {
    return NO;
  }
  for (i = l.shownRange.location; i < NSMaxRange(l.shownRange); i++) {
    CGFloat x = [l iconXAtIndex: i];
    if (x - URSSwitcherListSelectionPadding < 0
        || x + l.iconSize + URSSwitcherListSelectionPadding > l.panelWidth
        || x < previousRight) {
      return NO;
    }
    previousRight = x + l.iconSize;
  }
  return YES;
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  URSSwitcherListLayout *l;
  NSUInteger i;
  BOOL all = YES;

  l = [URSSwitcherListLayout layoutForCount: 3 selectedIndex: 1 maxPanelWidth: 800];
  PASS(l != nil && l.iconSize == URSSwitcherListIconSize, "a few windows get full size icons");
  PASS(l != nil && NSEqualRanges(l.shownRange, NSMakeRange(0, 3)), "and are all shown");
  PASS(l != nil && l.panelWidth >= URSSwitcherListMinPanelWidth, "the panel keeps its smallest width");
  PASS(fits(3, 1, 800), "three windows fit");
  PASS(fits(8, 7, 800), "eight windows fit");

  l = [URSSwitcherListLayout layoutForCount: 12 selectedIndex: 0 maxPanelWidth: 800];
  PASS(l != nil && l.iconSize < URSSwitcherListIconSize
       && NSEqualRanges(l.shownRange, NSMakeRange(0, 12)),
       "twelve windows shrink their icons and are all shown");
  PASS(fits(12, 0, 800) && fits(12, 11, 800), "with the first and last highlight inside");

  for (i = 0; i < 40; i++) {
    all = all && fits(40, i, 800);
  }
  PASS(all, "forty windows show the part around whichever is chosen");
  l = [URSSwitcherListLayout layoutForCount: 40 selectedIndex: 39 maxPanelWidth: 800];
  PASS(l != nil && l.iconSize >= URSSwitcherListIconSize * 0.5, "icons never shrink below half size");
  PASS(fits(9, 4, 400), "a narrow screen still holds the panel");
  PASS(fits(1, 0, 800), "a single window fits");

  // Shrunk icons stay on the 2 px grid and on whole pixels, so they are
  // drawn sharp, also for a screen of odd or fractional width.
  all = YES;
  for (i = 1; i <= 40; i++) {
    CGFloat widths[] = { 800, 637.5, 401 };
    NSUInteger w;
    for (w = 0; w < 3; w++) {
      NSUInteger j;
      l = [URSSwitcherListLayout layoutForCount: i selectedIndex: i - 1 maxPanelWidth: widths[w]];
      all = all && l != nil && fmod(l.iconSize, 2.0) == 0 && fmod(l.panelWidth, 2.0) == 0;
      for (j = l.shownRange.location; j < NSMaxRange(l.shownRange); j++) {
        all = all && fmod([l iconXAtIndex: j], 1.0) == 0;
      }
    }
  }
  PASS(all, "icons are an even number of pixels and start on whole pixels");

  [arp release];
  return 0;
}
