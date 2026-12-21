/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSFrameOffsets.h"

void URSFrameOffsetsFill(uint16_t offsets[URSFrameOffsetStyles * 4],
                         uint16_t titleHeight,
                         CGFloat scaleFactor,
                         BOOL compositorActive)
{
  uint16_t cb = compositorActive ? 0 : (uint16_t)scaleFactor;
  for (int i = 0; i < URSFrameOffsetStyles; i++) {
    offsets[i * 4 + 0] = cb;          /* left */
    offsets[i * 4 + 1] = cb;          /* right */
    offsets[i * 4 + 2] = titleHeight; /* top (titlebar) */
    offsets[i * 4 + 3] = cb;          /* bottom */
  }
}
