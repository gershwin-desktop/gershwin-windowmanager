/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Notices a monitor plugged in or out where the X server cannot.
//
// On Linux the server learns of a hotplug from udev, probes the outputs and
// sends RandR output change events.  On FreeBSD and NextBSD the modesetting
// driver has no such backend: the kernel's DRM driver sees the cable move
// (by interrupt or by polling the connector) but the server keeps its old
// view until somebody asks it to probe again, so a monitor moved to another
// port stays dark.  The kernel publishes each connector's state under
// sys.class.drm.<card>-<connector>.status; this watches those cheap
// sysctls and reports when the set of states changes, so that only then
// the server is asked for the expensive full probe.

#import <Foundation/Foundation.h>

@interface URSConnectorWatcher : NSObject

// Starts watching where the kernel publishes connector states; nil where
// it does not (Linux, OpenBSD, no KMS driver), where there is nothing to do.
- (instancetype)initWithHandler:(void (^)(void))changed;

- (void)invalidate;

// The states of all connectors as one comparable string, "" if none.
+ (NSString *)connectorStates;

@end
