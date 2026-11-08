/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A mouse press on a title bar widget (close, minimize, zoom), tracked like a
// button: shown pressed while the pointer is inside the widget, shown up while
// it is outside, performed only when the button is released inside.
// Foundation only, so it is tested headless (test-titlebarpress).  Widgets
// are numbered as the theme numbers them (0 close, 1 minimize, 2 zoom) and
// -1 means no widget.

#import <Foundation/Foundation.h>

@interface URSTitlebarButtonPress : NSObject

@property (readonly, nonatomic) BOOL tracking;
// The title bar window the press began on, 0 when none.
@property (readonly, nonatomic) uint32_t titlebar;
// The widget pressed, -1 when none.
@property (readonly, nonatomic) NSInteger button;
@property (readonly, nonatomic) BOOL inside;

// Starts tracking a press of `mouseButton` on `button`.  NO (and nothing
// tracked) for a press beside the widgets or while another press is held.
- (BOOL)beginOnTitlebar:(uint32_t)titlebar
                 button:(NSInteger)button
            mouseButton:(uint8_t)mouseButton;

// The pointer moved; `buttonAtPointer` is the widget under it.  YES when the
// pressed widget's look changes (it went out or came back in).
- (BOOL)pointerOverButton:(NSInteger)buttonAtPointer;

// `mouseButton` was released over `buttonAtPointer`.  Ends the press if it is
// the button that pressed and returns the widget to perform, -1 for none.
- (NSInteger)releaseOverButton:(NSInteger)buttonAtPointer
                   mouseButton:(uint8_t)mouseButton;

// Ends the press without performing anything (its window went away).
- (void)cancel;

// The widget of `titlebar` to draw pressed now, -1 for none.
- (NSInteger)pressedButtonForTitlebar:(uint32_t)titlebar;

@end
