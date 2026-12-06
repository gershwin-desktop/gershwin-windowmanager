/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>

@class URSShapePath;

/* What a window or its frame asks of the compositor, which it finds by name:
   to paint a window through the outline its client gave with _WM_SHAPE_PATH.
   The origin is where the client lies in the window the compositor paints:
   inside a frame that is below the titlebar, for a window without a frame it
   is 0, 0. */
@protocol URSShapePathCompositing <NSObject>
- (BOOL)compositingActive;
- (void)setShapePath:(URSShapePath *)path
       clientOriginX:(int16_t)x
                   y:(int16_t)y
           forWindow:(xcb_window_t)windowId;
@end
