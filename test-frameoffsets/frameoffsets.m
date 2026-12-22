/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

// The _GNUSTEP_FRAME_OFFSETS values for the final compositing decision.
// Headless.  Run with:  gnustep-tests test-frameoffsets

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "../WindowManager/URSFrameOffsets.m"

static BOOL AllStyles(uint16_t *o, uint16_t l, uint16_t r, uint16_t t, uint16_t b)
{
  for (int i = 0; i < URSFrameOffsetStyles; i++)
    if (o[i*4] != l || o[i*4+1] != r || o[i*4+2] != t || o[i*4+3] != b)
      return NO;
  return YES;
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  uint16_t o[URSFrameOffsetStyles * 4];

  URSFrameOffsetsFill(o, 22, 1.0, YES);
  PASS(AllStyles(o, 0, 0, 22, 0), "active compositor: clients are flush, 0,0,22,0 for every style");

  URSFrameOffsetsFill(o, 22, 1.0, NO);
  PASS(AllStyles(o, 1, 1, 22, 1), "no compositor (not requested or failed): 1 px borders, 1,1,22,1");

  URSFrameOffsetsFill(o, 44, 2.0, NO);
  PASS(AllStyles(o, 2, 2, 44, 2), "borders follow the scale factor");

  [arp release];
  return 0;
}
