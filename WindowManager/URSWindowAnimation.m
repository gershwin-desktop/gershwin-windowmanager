/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSWindowAnimation.h"

#include <math.h>

const NSTimeInterval URSWindowOpenCloseDuration = 0.15;

static double URSClampUnit(double value)
{
    return fmin(fmax(value, 0.0), 1.0);
}

static double URSEaseOutCubic(double t)
{
    double rest = 1.0 - t;
    return 1.0 - (rest * rest * rest);
}

static double URSEaseSmooth(double t)
{
    return t * t * (3.0 - (2.0 * t));
}

@implementation URSWindowAnimation

+ (double)progressFromStart:(NSTimeInterval)start
                   duration:(NSTimeInterval)duration
                        now:(NSTimeInterval)now
{
    if (duration <= 0.0) {
        return 1.0;
    }
    return URSClampUnit((now - start) / duration);
}

+ (NSRect)frameFrom:(NSRect)startRect
                 to:(NSRect)endRect
           progress:(double)progress
              style:(URSWindowAnimationStyle)style
{
    double ease = style == URSWindowAnimationMinimizing
        ? URSEaseSmooth(progress) : URSEaseOutCubic(progress);

    double startW = fmax(1.0, startRect.size.width);
    double startH = fmax(1.0, startRect.size.height);
    double endW = fmax(1.0, endRect.size.width);
    double endH = fmax(1.0, endRect.size.height);

    double startCenterX = startRect.origin.x + startW * 0.5;
    double endCenterX = endRect.origin.x + endW * 0.5;
    double centerX = startCenterX + (endCenterX - startCenterX) * ease;

    double startBottom = startRect.origin.y + startH;
    double endBottom = endRect.origin.y + endH;
    double bottom = startBottom + (endBottom - startBottom) * ease;

    double width = startW + (endW - startW) * ease;
    double height = startH + (endH - startH) * ease;

    if (style != URSWindowAnimationResizing) {
        // The window keeps its own shape whatever the shape of the other
        // rect (an icon), and never grows past its own size.  Its own size is
        // the end rect while it opens, the start rect while it goes away.
        BOOL opening = style == URSWindowAnimationOpening;
        double naturalW = opening ? endW : startW;
        double naturalH = opening ? endH : startH;
        double scale = fmin(width / naturalW, height / naturalH);
        scale = fmin(1.0, fmax(0.01, scale));
        width = naturalW * scale;
        height = naturalH * scale;
    }

    width = fmax(1.0, width);
    height = fmax(1.0, height);
    return NSMakeRect(centerX - width * 0.5, bottom - height, width, height);
}

+ (double)opacityAtProgress:(double)progress
                      style:(URSWindowAnimationStyle)style
{
    double t = URSClampUnit(progress);
    if (style == URSWindowAnimationClosing || style == URSWindowAnimationMinimizing) {
        return 1.0 - (t * t);
    }
    // Opaque early, so an opening window does not linger as a ghost.
    return URSEaseOutCubic(t);
}

@end
