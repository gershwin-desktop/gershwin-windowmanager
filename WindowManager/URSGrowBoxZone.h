/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// The drag zone over a window's grow box for themes without resize zones of
// their own (they answer no -resizeZoneCornerSize).  The grow box itself is
// drawn by the theme inside the application's window; the zone is the
// window manager's, an InputOnly child of the frame in its bottom right
// corner.  Foundation only, so it is tested headless (test-growbox).

#import <Foundation/Foundation.h>

// Side of the zone in device pixels: what the theme says its grow box zone
// is (-resizeZoneGrowBoxSize, asked only when -resizeZoneHasGrowBox says YES)
// rounded up to whole pixels, otherwise the scroll bar width as before.
uint16_t URSGrowBoxZoneSize(BOOL themeHasGrowBox, CGFloat themeGrowBoxSize,
                            CGFloat scrollerWidth);

// The zone in frame coordinates (X: origin top left), never larger than the
// frame itself.
NSRect URSGrowBoxZoneRect(NSSize frameSize, uint16_t size);
