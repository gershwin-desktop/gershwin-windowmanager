/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Which windows the compositor watches with an X Damage object.  Headless.
// Run with:  gnustep-tests test-damagepolicy

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "../WindowManager/URSDamagePolicy.m"

static URSDamageCandidate candidate(BOOL viewable, BOOL overrideRedirect,
                                    BOOL ours, BOOL childOfRoot)
{
  URSDamageCandidate c;
  c.viewable = viewable;
  c.overrideRedirect = overrideRedirect;
  c.createdByWindowManager = ours;
  c.childOfRoot = childOfRoot;
  return c;
}

int main(void)
{
  START_SET("damage objects")

  PASS(!URSWindowNeedsDamageObject(candidate(NO, NO, NO, YES)),
       "an unmapped client top-level waits for its MapRequest");
  PASS(URSWindowNeedsDamageObject(candidate(YES, NO, NO, YES)),
       "a client top-level already on screen is watched");
  PASS(URSWindowNeedsDamageObject(candidate(NO, YES, NO, YES)),
       "an unmapped override-redirect window is watched before it maps itself");
  PASS(URSWindowNeedsDamageObject(candidate(NO, NO, YES, YES)),
       "the window manager's own frame is watched before it maps it");
  PASS(URSWindowNeedsDamageObject(candidate(NO, NO, NO, NO)),
       "a window inside another window is mapped without a MapRequest, so it is watched");
  PASS(URSWindowNeedsDamageObject(candidate(YES, YES, YES, NO)),
       "any viewable window is watched");

  /* What the user's desktop held: 1335 unmapped client top-levels (image
   * caches of Workspace and Menu), 25 override-redirect, a few frames. */
  int watched = 0;
  for (int i = 0; i < 1335; i++) {
    watched += URSWindowNeedsDamageObject(candidate(NO, NO, NO, YES)) ? 1 : 0;
  }
  PASS(watched == 0, "1335 never mapped image cache windows cost no Damage object (%d)", watched);

  END_SET("damage objects")
  return 0;
}
