/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

// Number of window styles in _GNUSTEP_FRAME_OFFSETS, four values each.
#define URSFrameOffsetStyles 15

// Fills the 15 x (left, right, top, bottom) values of _GNUSTEP_FRAME_OFFSETS.
// Framed windows have a border of the scale factor around the client unless
// the compositor is active, which frames clients flush.  The GNUstep backend
// reads the property once, so this must only be called with the final answer
// to "is the compositor active".
void URSFrameOffsetsFill(uint16_t offsets[URSFrameOffsetStyles * 4],
                         uint16_t titleHeight,
                         CGFloat scaleFactor,
                         BOOL compositorActive);
