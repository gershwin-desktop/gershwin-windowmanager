/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#include <sys/types.h>

// The program a procfs executable link names.  A program replaced on disk
// since the process started (an update) is shown with " (deleted)" after
// its path; that process still runs the program at the path before it.
NSString *URSExecutablePathFromLink(NSString *link);

// Canonical path of the program a process runs, or nil when it cannot be read
// (process gone, other user, no procfs).
NSString *URSExecutablePathForProcess(pid_t pid);

// The user a process runs as, or (uid_t)-1 when it cannot be read.
uid_t URSUserOfProcess(pid_t pid);

// YES when the window manager that owned WM_Sn on our display is another
// copy of this program run by the same user: a new start then takes over
// from it without being asked, and a copy that hangs instead of handing over
// may be terminated.  ownerPID is that owner's _NET_WM_PID (0 when there was
// none), so window managers on other displays are never matched even when
// they run the same program as the same user.
BOOL URSIsOwnWindowManagerInstance(pid_t ownerPID,
                                   pid_t ownPID,
                                   uid_t ownUser,
                                   NSString *ownExecutable,
                                   NSString *(^executableForPID)(pid_t pid),
                                   uid_t (^userForPID)(pid_t pid));

// SIGTERM, then SIGKILL if the process is still there after two seconds.
void URSTerminateProcess(pid_t pid);
