/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

// How long a window takes to open or close; the time desktops with a lively
// feel use (GNOME Shell: 150 ms), one value so the two stay mirror images.
extern const NSTimeInterval URSWindowOpenCloseDuration;

typedef NS_ENUM(NSInteger, URSWindowAnimationStyle) {
    URSWindowAnimationOpening,      // grows into the end rect and fades in
    URSWindowAnimationClosing,      // shrinks from the start rect, fades out
    URSWindowAnimationMinimizing,   // as closing, eased at both ends
    URSWindowAnimationResizing,     // width and height follow both rects
};

// Where a window is drawn while it opens, closes, minimizes or resizes.
// Everything is a function of the clock, so a slow machine shows fewer
// frames instead of a longer animation.  Rects are in X screen coordinates.
// Foundation only, tested headless (test-windowanimation).
@interface URSWindowAnimation : NSObject

// 0 to 1.
+ (double)progressFromStart:(NSTimeInterval)start
                   duration:(NSTimeInterval)duration
                        now:(NSTimeInterval)now;

+ (NSRect)frameFrom:(NSRect)startRect
                 to:(NSRect)endRect
           progress:(double)progress
              style:(URSWindowAnimationStyle)style;

+ (double)opacityAtProgress:(double)progress
                      style:(URSWindowAnimationStyle)style;

@end
