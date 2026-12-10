/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Which process a newly registered window manager may terminate.  Headless.
// Run with:  gnustep-tests test-previouswm

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "../WindowManager/URSPreviousWindowManager.m"

static NSString *const ownExe = @"/System/Library/CoreServices/Applications/WindowManager.app/WindowManager";

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  // Two WindowManagers of the same user: pid 100 manages another display,
  // pid 300 is the one that owned WM_S0 on our own display.  Pid 600 runs
  // our program for another user, pid 700 a copy that was replaced on disk
  // by an update.
  NSDictionary *processes = @{ @100: ownExe, @300: ownExe, @400: @"/usr/bin/twm",
                               @600: ownExe, @700: ownExe };
  NSDictionary *users = @{ @100: @1001, @300: @1001, @400: @1001, @600: @1002, @700: @1001 };
  NSString *(^exe)(pid_t) = ^NSString *(pid_t pid) { return processes[@(pid)]; };
  uid_t (^user)(pid_t) = ^uid_t(pid_t pid) {
    NSNumber *uid = users[@(pid)];
    return uid ? (uid_t)[uid unsignedIntValue] : (uid_t)-1;
  };

  PASS(URSIsOwnWindowManagerInstance(300, 200, 1001, ownExe, exe, user),
       "the same program of the same user that owned the selection on our display is ours");
  PASS(!URSIsOwnWindowManagerInstance(0, 200, 1001, ownExe, exe, user),
       "no selection owner on our display: the WindowManager on another display is left alone");
  PASS(!URSIsOwnWindowManagerInstance(200, 200, 1001, ownExe, exe, user),
       "we are never our own predecessor");
  PASS(!URSIsOwnWindowManagerInstance(400, 200, 1001, ownExe, exe, user),
       "a different window manager is not ours");
  PASS(!URSIsOwnWindowManagerInstance(500, 200, 1001, ownExe, exe, user),
       "a process that is gone or unreadable is not ours");
  PASS(!URSIsOwnWindowManagerInstance(300, 200, 1001, nil, exe, user),
       "without our own executable nothing can be matched");
  PASS(!URSIsOwnWindowManagerInstance(600, 200, 1001, ownExe, exe, user),
       "our program running for another user is not ours");
  PASS(URSIsOwnWindowManagerInstance(700, 200, 1001, ownExe, exe, user),
       "a copy whose program was since updated on disk is still ours");

  PASS_EQUAL(URSExecutablePathFromLink([ownExe stringByAppendingString: @" (deleted)"]), ownExe,
             "the program of a process whose file was replaced is the path it was started from");
  PASS_EQUAL(URSExecutablePathFromLink(ownExe), ownExe,
             "the program of an ordinary process is its link");
  PASS(URSExecutablePathFromLink(nil) == nil, "no link, no program");

  NSString *mine = URSExecutablePathForProcess(getpid());
  PASS(mine != nil && [mine hasSuffix: @"previouswm"],
       "the executable of a live process is found");
  PASS(URSUserOfProcess(getpid()) == getuid(), "the user of a live process is found");
  PASS(URSUserOfProcess(0x7ffffff0) == (uid_t)-1, "a process that does not exist has no user");

  [arp release];
  return 0;
}
