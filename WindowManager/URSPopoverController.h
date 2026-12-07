/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSAttachmentController.h"

// Popovers (WM_WINDOW_ROLE "popover"; GershwinBehaviors marks every shown
// NSPopover's window).  A popover points at a control of its parent with an
// arrow, so it keeps the offset from its parent the client gave it: it
// moves with the parent, bends with it when it wobbles, and stays directly
// above the parent's frame.  Several may hang from one parent.  Unlike a
// sheet it does not slide and leaves the parent its focus.  Its outline
// (_WM_SHAPE_PATH: rounded body and arrow) changes when the arrow moves, so
// it is read again with every configure request.
@interface URSPopoverController : URSAttachmentController
@end
