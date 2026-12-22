/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// What closing, minimizing and hiding while Alt-Tab is held do to the
// switcher's list, and where the choice goes next.  Headless.
// Run with:  gnustep-tests test-switcheractions

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "../WindowManager/URSSwitcherActionPlan.m"

static NSArray *noneMinimized(NSUInteger n)
{
  NSMutableArray *a = [NSMutableArray array];
  for (NSUInteger i = 0; i < n; i++) {
    [a addObject: @NO];
  }
  return a;
}

static URSSwitcherActionPlan *plan(URSKeyRole action, NSUInteger chosen,
                                   NSArray *minimized, NSArray *apps, BOOL skips)
{
  return [URSSwitcherActionPlan planForAction: action chosenIndex: chosen
                                    minimized: minimized applications: apps
                               skipsMinimized: skips];
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  NSArray *apps4 = @[ @"Terminal", @"TextEdit", @"Mail", @"TextEdit" ];
  URSSwitcherActionPlan *p;

  p = plan(URSKeyRoleCloseWindow, 1, noneMinimized(4), apps4, NO);
  PASS_EQUAL(p.closedIndexes, [NSIndexSet indexSetWithIndex: 1], "the closed window leaves the list");
  PASS_EQUAL(p.minimizedIndexes, [NSIndexSet indexSet], "closing minimizes nothing");
  PASS(p.chosenIndex == 1, "the window after the closed one takes its place as the choice");

  p = plan(URSKeyRoleCloseWindow, 3, noneMinimized(4), apps4, NO);
  PASS(p.chosenIndex == 2, "closing the last window chooses the one before it, its neighbor");

  p = plan(URSKeyRoleCloseWindow, 2, @[ @NO, @NO, @NO, @YES ], apps4, YES);
  PASS(p.chosenIndex == 1, "in the flow the choice goes back past a minimized last window");

  p = plan(URSKeyRoleCloseWindow, 0, noneMinimized(1), @[ @"Mail" ], NO);
  PASS(p.chosenIndex == NSNotFound, "closing the only window leaves nothing chosen");

  p = plan(URSKeyRoleCloseWindow, 1, @[ @NO, @NO, @YES, @NO ], apps4, YES);
  PASS(p.chosenIndex == 2, "in the flow the choice passes over a minimized window");
  p = plan(URSKeyRoleCloseWindow, 1, @[ @NO, @NO, @YES, @NO ], apps4, NO);
  PASS(p.chosenIndex == 1, "in the list the choice may land on a minimized window");
  p = plan(URSKeyRoleCloseWindow, 0, @[ @NO, @YES ], @[ @"A", @"B" ], YES);
  PASS(p.chosenIndex == 0, "with only minimized windows left the flow still chooses one");

  p = plan(URSKeyRoleMinimizeWindow, 1, noneMinimized(4), apps4, NO);
  PASS_EQUAL(p.closedIndexes, [NSIndexSet indexSet], "a minimized window stays in the list");
  PASS_EQUAL(p.minimizedIndexes, [NSIndexSet indexSetWithIndex: 1], "only the chosen window is minimized");
  PASS(p.chosenIndex == 2, "the choice moves to the next window");

  p = plan(URSKeyRoleMinimizeWindow, 3, noneMinimized(4), apps4, NO);
  PASS(p.chosenIndex == 0, "minimizing the last window moves the choice round to the first");

  p = plan(URSKeyRoleMinimizeWindow, 0, @[ @NO, @YES, @NO ], @[ @"A", @"B", @"C" ], YES);
  PASS(p.chosenIndex == 2, "in the flow the choice passes over windows minimized before");

  p = plan(URSKeyRoleMinimizeWindow, 0, @[ @NO, @YES, @NO ], @[ @"A", @"B", @"C" ], NO);
  PASS(p.chosenIndex == 2, "in the list too the choice passes over minimized windows to a shown one");

  p = plan(URSKeyRoleHideApplication, 0, @[ @NO, @NO, @YES, @NO ], @[ @"A", @"A", @"B", @"C" ], NO);
  PASS(p.chosenIndex == 3, "after hiding, the choice goes to a shown window of another application");

  p = plan(URSKeyRoleHideApplication, 0, @[ @NO, @YES ], @[ @"A", @"B" ], NO);
  PASS(p.chosenIndex == 1, "with only minimized windows left, one of them is chosen");

  p = plan(URSKeyRoleMinimizeWindow, 1, @[ @NO, @YES, @NO ], @[ @"A", @"B", @"C" ], NO);
  PASS_EQUAL(p.minimizedIndexes, [NSIndexSet indexSet], "a window already minimized is not minimized again");
  PASS(p.chosenIndex == 1, "and the choice stays on it");

  p = plan(URSKeyRoleMinimizeWindow, 0, noneMinimized(1), @[ @"A" ], NO);
  PASS(p.chosenIndex == 0, "the only window stays chosen when minimized");

  p = plan(URSKeyRoleHideApplication, 1, noneMinimized(4), apps4, NO);
  NSMutableIndexSet *textEdit = [NSMutableIndexSet indexSetWithIndex: 1];
  [textEdit addIndex: 3];
  PASS_EQUAL(p.minimizedIndexes, textEdit, "hiding minimizes every window of the application");
  PASS_EQUAL(p.closedIndexes, [NSIndexSet indexSet], "hiding closes nothing");
  PASS(p.chosenIndex == 2, "the choice moves to the next window of another application");

  p = plan(URSKeyRoleHideApplication, 3, noneMinimized(4), apps4, NO);
  PASS(p.chosenIndex == 0, "the next window of another application is looked for round the end");

  p = plan(URSKeyRoleHideApplication, 0, @[ @NO, @YES, @NO ], @[ @"A", @"A", @"A" ], NO);
  NSMutableIndexSet *a = [NSMutableIndexSet indexSetWithIndex: 0];
  [a addIndex: 2];
  PASS_EQUAL(p.minimizedIndexes, a, "windows of the application minimized before are left as they are");
  PASS(p.chosenIndex == 0, "with only that application the choice stays where it was");

  p = plan(URSKeyRoleHideApplication, 0, noneMinimized(3),
           @[ [NSNull null], [NSNull null], @"B" ], NO);
  PASS_EQUAL(p.minimizedIndexes, [NSIndexSet indexSetWithIndex: 0],
             "a window without an application name is hidden alone");
  PASS(p.chosenIndex == 1, "and the choice moves to the next window");

  p = plan(URSKeyRoleHideApplication, 1, noneMinimized(3), @[ @"A", @"B" ], NO);
  PASS_EQUAL(p.minimizedIndexes, [NSIndexSet indexSetWithIndex: 1],
             "fewer application names than windows count as none for the rest");

  PASS(plan(URSKeyRolePick, 0, noneMinimized(2), @[ @"A", @"B" ], NO) == nil,
       "a key that is no action makes no plan");
  PASS(plan(URSKeyRoleCloseWindow, 5, noneMinimized(2), @[ @"A", @"B" ], NO) == nil,
       "a choice outside the list makes no plan");

  /* Windows that exit while Alt-Tab is held. */
  NSMutableIndexSet *gone = [NSMutableIndexSet indexSetWithIndex: 0];
  [gone addIndex: 3];
  PASS([URSSwitcherActionPlan chosenIndexAfterWindowsLeft: gone chosenIndex: 2
                                                minimized: noneMinimized(5) skipsMinimized: NO] == 1,
       "the chosen window stays chosen when others exit, at its new place");
  PASS([URSSwitcherActionPlan chosenIndexAfterWindowsLeft: [NSIndexSet indexSetWithIndex: 2] chosenIndex: 2
                                                minimized: noneMinimized(4) skipsMinimized: NO] == 2,
       "when the chosen window exits, the one sliding into its place is chosen");
  PASS([URSSwitcherActionPlan chosenIndexAfterWindowsLeft: gone chosenIndex: 3
                                                minimized: noneMinimized(4) skipsMinimized: NO] == 1,
       "when the last window exits, the one before it is chosen");
  PASS([URSSwitcherActionPlan chosenIndexAfterWindowsLeft: [NSIndexSet indexSetWithIndexesInRange: NSMakeRange(0, 2)]
                                              chosenIndex: 0
                                                minimized: noneMinimized(2) skipsMinimized: NO] == NSNotFound,
       "nothing is chosen when every window exited");

  /* Releasing Alt after Q on a window that asks whether to save: frames
   * 10, 11, 12 hold clients 100, 110, 120; frame 13 holds a dialog
   * transient for client 100, frame 14 one for client 110. */
  NSDictionary *owners = @{ @13: @100, @14: @110 };
  NSArray *stack = @[ @14, @13, @12, @11, @10 ];
  PASS_EQUAL([URSSwitcherActionPlan dialogFrameAfterCloseOfClients: [NSSet setWithObject: @100]
                                                  transientOwners: owners
                                                 stackingTopFirst: stack],
             @13, "the dialog of the window asked to close is focused on release");
  NSSet *both = [NSSet setWithObjects: @100, @110, nil];
  PASS_EQUAL([URSSwitcherActionPlan dialogFrameAfterCloseOfClients: both
                                                  transientOwners: owners
                                                 stackingTopFirst: stack],
             @14, "of several such dialogs the top one");
  PASS([URSSwitcherActionPlan dialogFrameAfterCloseOfClients: [NSSet setWithObject: @120]
                                              transientOwners: owners
                                             stackingTopFirst: stack] == nil,
       "a window that closed without asking leaves the choice as it is");
  PASS([URSSwitcherActionPlan dialogFrameAfterCloseOfClients: [NSSet set]
                                              transientOwners: owners
                                             stackingTopFirst: stack] == nil,
       "without a close asked, a dialog of another window changes nothing");

  [arp release];
  return 0;
}
