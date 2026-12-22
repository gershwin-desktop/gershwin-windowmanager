/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSSwitcherListLayout.h"

const CGFloat URSSwitcherListIconSize = 48.0;
const CGFloat URSSwitcherListIconSpacing = 20.0;
const CGFloat URSSwitcherListPadding = 24.0;
const CGFloat URSSwitcherListSelectionPadding = 6.0;
const CGFloat URSSwitcherListMinPanelWidth = 400.0;

@interface URSSwitcherListLayout ()
@property (readwrite, assign, nonatomic) CGFloat panelWidth;
@property (readwrite, assign, nonatomic) CGFloat iconSize;
@property (readwrite, assign, nonatomic) NSRange shownRange;
@property (assign, nonatomic) CGFloat spacing;
@end

@implementation URSSwitcherListLayout

// Down to an even number of pixels: the desktop lays everything out on a
// 2 px grid, and a shrunk icon on whole pixels stays sharp where one at
// 35.04 px would be resampled across pixel edges.
static CGFloat URSEvenFloor(CGFloat value) {
    return 2.0 * floor(value / 2.0);
}

static CGFloat URSRowWidth(NSUInteger count, CGFloat icon, CGFloat spacing) {
    return count == 0 ? 0.0 : count * icon + (count - 1) * spacing;
}

+ (instancetype)layoutForCount:(NSUInteger)count
                 selectedIndex:(NSUInteger)selected
               maxPanelWidth:(CGFloat)maxWidth {
    if (count == 0) {
        return nil;
    }
    URSSwitcherListLayout *layout = [[URSSwitcherListLayout alloc] init];
    CGFloat edge = URSSwitcherListPadding + URSSwitcherListSelectionPadding;
    CGFloat available = MAX(0.0, maxWidth - 2 * edge);
    CGFloat scale = MIN(1.0, available / URSRowWidth(count, URSSwitcherListIconSize,
                                                     URSSwitcherListIconSpacing));
    NSUInteger shown = count;
    NSUInteger first = 0;
    if (scale < 0.5) {
        // Smaller icons could no longer be told apart; the row shows the
        // windows around the chosen one instead.
        scale = 0.5;
        CGFloat step = (URSSwitcherListIconSize + URSSwitcherListIconSpacing) * scale;
        shown = (NSUInteger)floor((available + URSSwitcherListIconSpacing * scale) / step);
        shown = MAX((NSUInteger)1, MIN(shown, count));
        NSUInteger half = shown / 2;
        first = selected > half ? selected - half : 0;
        first = MIN(first, count - shown);
    }
    // Rounding down only ever narrows the row, so what fit still fits.
    layout.iconSize = URSEvenFloor(URSSwitcherListIconSize * scale);
    layout.spacing = URSEvenFloor(URSSwitcherListIconSpacing * scale);
    layout.shownRange = NSMakeRange(first, shown);
    CGFloat needed = URSRowWidth(shown, layout.iconSize, layout.spacing) + 2 * edge;
    // Even, like the row, so the row is centered on whole pixels.
    layout.panelWidth = MIN(URSEvenFloor(maxWidth), MAX(needed, URSSwitcherListMinPanelWidth));
    return layout;
}

- (CGFloat)iconXAtIndex:(NSUInteger)index {
    CGFloat row = URSRowWidth(self.shownRange.length, self.iconSize, self.spacing);
    CGFloat start = (self.panelWidth - row) / 2.0;
    return start + (CGFloat)(index - self.shownRange.location) * (self.iconSize + self.spacing);
}

@end
