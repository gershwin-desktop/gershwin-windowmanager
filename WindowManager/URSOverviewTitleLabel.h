/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <AppKit/AppKit.h>

// The title of the window under the pointer in the window overview, shown on
// the lower edge of its shrunk picture where the eye already is.
// The string with its middle replaced by "..." until it fits the width:
// the text system's own truncation is not applied when these windows draw.
NSString *URSStringTruncatedInMiddle(NSString *string, NSDictionary *attributes, CGFloat width);

@interface URSOverviewTitleLabel : NSWindow

// slot is in root pixels, y down.
- (void)showTitle:(NSString *)title centeredOnBottomOfSlot:(NSRect)slot;
- (void)hide;

@end
