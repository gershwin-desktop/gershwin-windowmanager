/* translucentrepaint.m - pins that a translucent window looks the same
 * wherever a paint pass reaches it.
 *
 * A window that is not opaque (an application's menu bar is) is blended
 * over what lies under it.  A pass repaints the bounding box of the damage,
 * so what lies under the window has to be repainted across that same box:
 * with the desktop refilled only where the damage region itself is, the
 * window was blended once more over its own previous pixels in the rest of
 * the box and came out lighter there.  An item of a menu bar highlighted
 * and closed again (the item's rect plus its menu's rect: an L-shaped
 * damage) left a band of another shade across the bar.
 *
 * The ARC-compiled unit under test lives in support/translucentrepaint_unit.m
 * (Testing.h's PASS macro is not ARC-safe).  Needs a live X server with no
 * compositor running (DISPLAY set).
 *
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#import "Testing.h"

extern int TRServeAsHelper(int argc, char **argv);
extern int TRReady(void);
extern int TRPaintEverything(void);
extern int TRPaintLShapedDamage(void);
extern int TRPixelsLike(const char *which, char *detail, size_t size);

int main(int argc, char **argv)
{
  int helper = TRServeAsHelper(argc, argv);
  if (helper >= 0) {
    return helper;
  }

  NSAutoreleasePool *pool = [NSAutoreleasePool new];
  char detail[256];

  START_SET("translucent window repaint")
  if (!TRReady()) {
    SKIP("no X server, or another compositor runs on it")
  }
  PASS(TRPaintEverything(), "a first pass paints the whole screen");
  PASS(TRPaintLShapedDamage(), "a pass paints an L-shaped damage");
  PASS(TRPixelsLike("damaged", detail, sizeof detail),
       "where the damage region reaches the window, it looks as before (%s)", detail);
  PASS(TRPixelsLike("boxed", detail, sizeof detail),
       "where only the damage's bounding box reaches it, it looks as before too (%s)",
       detail);
  PASS(TRPaintLShapedDamage() && TRPixelsLike("boxed", detail, sizeof detail),
       "and again after one more such pass (%s)", detail);
  END_SET("translucent window repaint")

  [pool release];
  return 0;
}
