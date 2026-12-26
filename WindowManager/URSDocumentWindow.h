/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "XCBFrame.h"
#import "XCBTitleBar.h"

// The windows the F9 overview and the Alt-Tab switcher list are of two
// kinds: a frame with a title bar around a client, and a window without a
// frame that draws its own decorations and asks to be listed all the same,
// with _GERSHWIN_DOCUMENT_WINDOW (CARDINAL, 1) on it.  Blue does that for
// the windows of the Mac applications it runs.
@interface XCBWindow (URSDocumentWindow)

// The application's window: a frame's client, or the window itself.
- (XCBWindow *)documentClient;

// A frame's title bar, else nil.
- (XCBTitleBar *)documentTitleBar;

// To the front of the ordinary windows, right below the Dock, whether there
// is a frame or not.
- (void)raiseAsDocument;

// A frame with a title bar, or a window without one that is on the screen
// and carries the property.
- (BOOL)isDocumentWindow;

@end
