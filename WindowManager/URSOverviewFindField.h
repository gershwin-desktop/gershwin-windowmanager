/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

// The text typed to find a window in the overview, in a small field at the
// top of the screen, drawn like the Alt-Tab panel.
@interface URSOverviewFindField : NSWindow

// The field's height in root pixels, so the overview can leave room for it.
- (CGFloat)heightInPixels;
// area is in root pixels, y down; the field is centered at its top.
- (void)showText:(NSString *)text atTopOfArea:(NSRect)area;
- (void)hide;

@end
