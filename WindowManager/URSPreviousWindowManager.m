/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSPreviousWindowManager.h"
#include <limits.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *URSReadLink(NSString *linkPath)
{
    char buffer[PATH_MAX];
    ssize_t len = readlink([linkPath fileSystemRepresentation], buffer, sizeof(buffer) - 1);
    if (len == -1) {
        return nil;
    }
    buffer[len] = '\0';
    return [NSString stringWithUTF8String:buffer];
}

NSString *URSExecutablePathFromLink(NSString *link)
{
    static NSString *const replacedSuffix = @" (deleted)";
    if ([link hasSuffix:replacedSuffix]) {
        return [link substringToIndex:[link length] - [replacedSuffix length]];
    }
    return link;
}

NSString *URSExecutablePathForProcess(pid_t pid)
{
    // Linux procfs names it exe, the BSD procfs file.
    NSString *linked = URSReadLink([NSString stringWithFormat:@"/proc/%d/exe", (int)pid]);
    if (!linked) {
        linked = URSReadLink([NSString stringWithFormat:@"/proc/%d/file", (int)pid]);
    }
    linked = URSExecutablePathFromLink(linked);
    if (!linked) {
        return nil;
    }
    char resolved[PATH_MAX];
    if (realpath([linked fileSystemRepresentation], resolved) == NULL) {
        return linked;
    }
    return [NSString stringWithUTF8String:resolved];
}

uid_t URSUserOfProcess(pid_t pid)
{
    // A process directory in procfs belongs to the user the process runs as.
    struct stat info;
    NSString *path = [NSString stringWithFormat:@"/proc/%d", (int)pid];
    if (stat([path fileSystemRepresentation], &info) != 0) {
        return (uid_t)-1;
    }
    return info.st_uid;
}

BOOL URSIsOwnWindowManagerInstance(pid_t ownerPID,
                                   pid_t ownPID,
                                   uid_t ownUser,
                                   NSString *ownExecutable,
                                   NSString *(^executableForPID)(pid_t pid),
                                   uid_t (^userForPID)(pid_t pid))
{
    if (ownerPID <= 0 || ownerPID == ownPID || ownExecutable == nil) {
        return NO;
    }
    // Another user's session, even of this program, is not ours to end.
    if (userForPID(ownerPID) != ownUser) {
        return NO;
    }
    // Another window manager program is replaced only on request.
    return [executableForPID(ownerPID) isEqualToString:ownExecutable];
}

void URSTerminateProcess(pid_t pid)
{
    NSLog(@"[WindowManager] Terminating previous window manager with PID %d", (int)pid);
    kill(pid, SIGTERM);
    for (int waitedMs = 0; waitedMs < 2000; waitedMs += 100) {
        usleep(100000);
        if (kill(pid, 0) != 0) {
            return;
        }
    }
    NSLog(@"[WindowManager] Force killing previous window manager with PID %d", (int)pid);
    kill(pid, SIGKILL);
}
