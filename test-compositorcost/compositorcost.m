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
 * A buffer of the flip chain misses only what was damaged since its last
 * turn.  Losing track of that copied the whole screen for every frame.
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
#import "URSBackgroundRender.h"
#include <stdlib.h>
#include <string.h>

extern int CCReady(void);
extern int CCMoveKeepsStackingOrder(void);
extern int CCRestackDirtiesStackingOrder(void);
extern int CCLookupFindsTheCompositor(void);
extern int CCPresentCopiesOnlyDamage(void);
extern int CCDragKeepsBackdrop(void);
extern int CCPaintAsksTheServerNothing(void);

int main(int argc, char **argv)
{
  /* Turning compositing on renders the desktop picture in a helper: this
   * program run again with the flag, as the window manager is.  Without
   * answering it here, that run went through the tests a second time,
   * found the screen already redirected and reported a failure. */
  if (argc == 5 && strcmp(argv[1], [URSRenderBackgroundFlag UTF8String]) == 0) {
    NSAutoreleasePool *helperPool = [NSAutoreleasePool new];
    int status;
    [[NSUserDefaults standardUserDefaults] setBool: YES forKey: @"GSSuppressAppIcon"];
    status = URSRenderBackgroundMain([NSString stringWithUTF8String: argv[2]],
                                     (NSUInteger)strtoul(argv[3], NULL, 10),
                                     (NSUInteger)strtoul(argv[4], NULL, 10));
    [helperPool release];
    return status;
  }

  NSAutoreleasePool *pool = [NSAutoreleasePool new];

  START_SET("compositor cost")
  if (!CCReady()) {
    SKIP("no X server")
  }
  PASS(CCMoveKeepsStackingOrder(), "moving a window keeps the cached stacking order");
  PASS(CCRestackDirtiesStackingOrder(), "restacking a window still refreshes it");
  PASS(CCLookupFindsTheCompositor(), "the xcb layer finds the compositor, and whether it composites");
  PASS(CCPresentCopiesOnlyDamage(), "a presented frame copies the damage, not the whole screen");
  int drag = CCDragKeepsBackdrop();
  PASS(drag & 1, "a frame of a drag leaves the windows underneath alone");
  PASS(drag & 2, "a drag shows what a full repaint shows");
  PASS(drag & 4, "a change under the dragged window shows during the drag");
  PASS(drag & 8, "nothing is kept once the drag is over");
  PASS(CCPaintAsksTheServerNothing(), "painting damage does not wait for the X server");
  END_SET("compositor cost")

  [pool release];
  return 0;
}
