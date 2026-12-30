/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#import "Testing.h"
#import "URSWindowAnimation.h"

static BOOL near(double a, double b)
{
    return fabs(a - b) < 0.001;
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];

    START_SET("progress follows the clock, not the frame count")
    PASS(near([URSWindowAnimation progressFromStart: 100.0 duration: 0.2 now: 100.0], 0.0),
         "starts at 0");
    PASS(near([URSWindowAnimation progressFromStart: 100.0 duration: 0.2 now: 100.1], 0.5),
         "half way after half the duration");
    PASS(near([URSWindowAnimation progressFromStart: 100.0 duration: 0.2 now: 100.9], 1.0),
         "a late frame skips to the end");
    PASS(near([URSWindowAnimation progressFromStart: 100.0 duration: 0.2 now: 99.0], 0.0),
         "never below 0");
    PASS(near([URSWindowAnimation progressFromStart: 100.0 duration: 0.0 now: 100.0], 1.0),
         "no duration is already done");
    END_SET("progress follows the clock, not the frame count")

    NSRect icon = NSMakeRect(100, 900, 64, 64);
    NSRect window = NSMakeRect(300, 150, 800, 600);

    START_SET("frames")
    NSRect r = [URSWindowAnimation frameFrom: icon to: window progress: 1.0
                                       style: URSWindowAnimationOpening];
    PASS(NSEqualRects(r, window), "opening ends on the window");
    r = [URSWindowAnimation frameFrom: window to: icon progress: 0.0
                                style: URSWindowAnimationClosing];
    PASS(NSEqualRects(r, window), "closing starts on the window");
    r = [URSWindowAnimation frameFrom: window to: icon progress: 1.0
                                style: URSWindowAnimationClosing];
    PASS(near(r.size.width / r.size.height, 800.0 / 600.0)
         && r.size.width <= 64.001, "closing keeps the shape inside the icon");
    r = [URSWindowAnimation frameFrom: window to: icon progress: 1.0
                                style: URSWindowAnimationResizing];
    PASS(NSEqualRects(r, icon), "resizing lands exactly on its end rect");
    END_SET("frames")

    START_SET("opacity")
    PASS(near([URSWindowAnimation opacityAtProgress: 0.0 style: URSWindowAnimationOpening], 0.0)
         && near([URSWindowAnimation opacityAtProgress: 1.0 style: URSWindowAnimationOpening], 1.0),
         "opening fades in");
    PASS(near([URSWindowAnimation opacityAtProgress: 0.0 style: URSWindowAnimationClosing], 1.0)
         && near([URSWindowAnimation opacityAtProgress: 1.0 style: URSWindowAnimationClosing], 0.0),
         "closing fades out");
    END_SET("opacity")

    START_SET("duration")
    PASS(near(URSWindowOpenCloseDuration, 0.15), "open and close take 150 ms");
    END_SET("duration")

    [pool release];
    return 0;
}
