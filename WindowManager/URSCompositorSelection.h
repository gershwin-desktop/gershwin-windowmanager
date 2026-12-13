/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#include <xcb/xcb.h>

/* Owns the EWMH _NET_WM_CM_S<screen> selection while the compositor runs.
 *
 * Applications (GTK, Qt, the GNUstep X11 backend) give a window an alpha
 * channel only when this selection has an owner, because without a
 * compositor the transparent parts of such a window show up black. */
@interface URSCompositorSelection : NSObject

- (instancetype)initWithConnection:(xcb_connection_t *)connection
                              root:(xcb_window_t)root
                            screen:(int)screen;

/* YES when we own the selection afterwards; NO when another compositing
 * manager already owns it (we never take it from one). */
- (BOOL)claim;

/* Gives the selection up if we own it. */
- (void)releaseSelection;

/* The window that owns the selection while we hold it, else XCB_NONE. */
- (xcb_window_t)ownerWindow;

@end
