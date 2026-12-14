/* rootproperties.m - the window manager keeps its root window properties
 * without waking every application.
 *
 * It publishes them again every few seconds, in case another program
 * overwrote them, and the client lists every time a window is raised.
 * Every application watches the root window, so writing an unchanged value
 * there woke each of them for nothing.
 *
 * The ARC-compiled half lives in support/rootproperties_unit.m (Testing.h's
 * PASS macro is not ARC-safe).  Needs a live X server (DISPLAY set) without
 * a window manager.
 *
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later OR BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#import "Testing.h"

extern int RPReady(void);
extern int RPRepublishingChangesNothing(void);
extern int RPRepublishingRepairsTheCheck(void);
extern int RPRepublishingRepairsTheOffsets(void);
extern int RPRestackingKeepsTheClientLists(void);

int main(void)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];

  START_SET("root properties")
  if (!RPReady()) {
    SKIP("no X server")
  }
  PASS(RPRepublishingChangesNothing(), "publishing unchanged properties again notifies nobody");
  PASS(RPRepublishingRepairsTheCheck(), "a supporting window check someone overwrote is put back");
  PASS(RPRepublishingRepairsTheOffsets(), "frame offsets someone deleted are put back");
  PASS(RPRestackingKeepsTheClientLists(), "client lists that did not change are not written again");
  END_SET("root properties")

  [pool release];
  return 0;
}
