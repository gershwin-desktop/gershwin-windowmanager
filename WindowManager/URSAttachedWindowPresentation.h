/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSWindowPresentation.h"

// The window a presentation shows windows through: windows attached to
// another one without a frame of their own (a document's sheet, a drawer,
// a popover) go with the window they hang from.  They are painted where it
// is painted, scaled with it, as opaque as it and right above it, so the
// overview, Alt-Tab's deck and flow and Show Desktop never leave one full
// size and undimmed in front of the thumbnails.
@interface URSAttachedWindowPresentation : NSObject <URSWindowPresentation>

@property (readonly, nonatomic) id<URSWindowPresentation> presentation;

// parentOfWindow answers the window (as the presentation knows it, a
// frame) another window hangs from, or XCB_NONE; rectOfWindow where a
// window is, in root pixels, y down, borders included.
- (instancetype)initWithPresentation:(id<URSWindowPresentation>)presentation
                      parentOfWindow:(xcb_window_t (^)(xcb_window_t window))parentOfWindow
                        rectOfWindow:(NSRect (^)(xcb_window_t window))rectOfWindow;

@end
