/* destroyanimation.m - a window destroyed while the compositor animates it.
 *
 * Applications destroy windows whenever they like: right after mapping
 * them, while they are minimized to the Dock, while an effect plays on them
 * or while they close.  The compositor skipped animating windows when they
 * were destroyed so that a child window going away would not cut short the
 * animation of the window it was in; but a window that was itself destroyed
 * then stayed recorded for good.  Its completion never ran when it was not
 * painted any more, the animation timer kept running, and the next window
 * given the same id inherited its animation.
 *
 * The ARC-compiled unit under test lives in support/destroyanimation_unit.m
 * (Testing.h's PASS macro is not ARC-safe, so it cannot share a translation
 * unit with the #included URSCompositingManager.m).  Needs a live X server
 * (DISPLAY set).
 *
 * Copyright (c) 2026 Simon Peter
 * SPDX-License-Identifier: BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#import "Testing.h"
#include "support/destroyanimation_results.h"

int main(void)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];

  DAResults r = { 0 };
  DARunDestroyTest(&r);

  PASS(r.ready, "the compositor initializes against the display");
  PASS(r.openRemoved, "a window destroyed while it opens is forgotten");
  PASS(r.openCompletedOnce, "what was to follow its open animation runs once");
  PASS(r.openIdle, "no animation is left running for it");
  PASS(r.reusedIdIsFresh, "the next window with its id does not inherit the animation");
  PASS(r.minimizeRemoved, "a window destroyed while it minimizes is forgotten");
  PASS(r.minimizeCompletedOnce, "what was to follow its minimize runs once");
  PASS(r.minimizeIdle, "no minimize animation is left running for it");
  PASS(r.effectRemoved, "a window destroyed during an effect is forgotten");
  PASS(r.effectCompletedOnce, "what was to follow the effect runs once");
  PASS(r.effectIdle, "no effect is left running for it");
  PASS(r.closePlaysOn, "a closing window destroyed meanwhile plays its close to the end");
  PASS(r.closeRemovedAtEnd, "and is forgotten when the close is over");
  PASS(r.closeCompletedOnce, "what was to follow the close runs once");
  PASS(r.closeIdle, "no close animation is left running for it");
  PASS(r.successorIsFresh,
       "a new window with the id of one still closing gets a record of its own");
  PASS(r.parentKeepsAnimating,
       "a child window destroyed does not stop the animation of its window");
  PASS(r.parentCompletedOnce, "that animation then ends once");

  [pool release];
  return 0;
}
