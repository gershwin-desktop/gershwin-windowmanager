/* compositorcost.m - pins work the compositor must not repeat for every
 * frame of a window drag.
 *
 * Moving a window leaves the stacking order as it was: X reports a restack
 * with its own above-sibling in the ConfigureNotify, which the compositor
 * already tracks.  Marking the order dirty on every move made each frame of
 * a drag ask the X server for the whole window tree again.
 *
 * Painting a frame only sends requests.  Asking the server for the bounds
 * of the damage made every frame wait for the server to catch up first.
 *
 * The ARC-compiled unit under test lives in support/compositorcost_unit.m
 * (Testing.h's PASS macro is not ARC-safe).  Needs a live X server (DISPLAY
 * set).
 *
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later OR BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#import "Testing.h"

extern int CCReady(void);
extern int CCMoveKeepsStackingOrder(void);
extern int CCRestackDirtiesStackingOrder(void);
extern int CCLookupFindsTheCompositor(void);
extern int CCPaintAsksTheServerNothing(void);

int main(void)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];

  START_SET("compositor cost")
  if (!CCReady()) {
    SKIP("no X server")
  }
  PASS(CCMoveKeepsStackingOrder(), "moving a window keeps the cached stacking order");
  PASS(CCRestackDirtiesStackingOrder(), "restacking a window still refreshes it");
  PASS(CCLookupFindsTheCompositor(), "the xcb layer finds the compositor, and whether it composites");
  PASS(CCPaintAsksTheServerNothing(), "painting damage does not wait for the X server");
  END_SET("compositor cost")

  [pool release];
  return 0;
}
