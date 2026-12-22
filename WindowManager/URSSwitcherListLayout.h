/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

// Where the Alt-Tab list puts its icons (pure geometry, points, x from the
// panel's left edge).  The icons shrink to fit the widest panel the screen
// allows, down to half their size; beyond that the row shows the part
// around the chosen window, so no icon and no highlight is cut at an edge.
@interface URSSwitcherListLayout : NSObject

@property (readonly, nonatomic) CGFloat panelWidth;
@property (readonly, nonatomic) CGFloat iconSize;
// The first window shown and how many are shown from it on.
@property (readonly, nonatomic) NSRange shownRange;

+ (instancetype)layoutForCount:(NSUInteger)count
                 selectedIndex:(NSUInteger)selected
               maxPanelWidth:(CGFloat)maxWidth;

// The left edge of the icon of a window in shownRange.
- (CGFloat)iconXAtIndex:(NSUInteger)index;

@end

// The icon size and spacing at full size, the padding to the panel's edge
// and around the chosen icon's highlight.
extern const CGFloat URSSwitcherListIconSize;
extern const CGFloat URSSwitcherListIconSpacing;
extern const CGFloat URSSwitcherListPadding;
extern const CGFloat URSSwitcherListSelectionPadding;
extern const CGFloat URSSwitcherListMinPanelWidth;
