/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSGrowBoxZone.h"

uint16_t URSGrowBoxZoneSize(BOOL themeHasGrowBox, CGFloat themeGrowBoxSize,
                            CGFloat scrollerWidth)
{
    CGFloat size = scrollerWidth;

    if (themeHasGrowBox && themeGrowBoxSize > 0) {
        // The zone must cover the whole box, never stop a pixel short of it.
        size = ceil(themeGrowBoxSize - 0.001);
    }
    return (uint16_t)MAX(1.0, size);
}

NSRect URSGrowBoxZoneRect(NSSize frameSize, uint16_t size)
{
    CGFloat w = MIN((CGFloat)size, frameSize.width);
    CGFloat h = MIN((CGFloat)size, frameSize.height);

    if (w <= 0 || h <= 0) {
        return NSZeroRect;
    }
    return NSMakeRect(frameSize.width - w, frameSize.height - h, w, h);
}
