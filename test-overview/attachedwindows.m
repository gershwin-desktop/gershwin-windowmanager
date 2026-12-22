/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Sheets and other windows hanging from a window without a frame of their
// own go with that window wherever a presentation (the overview, Alt-Tab's
// deck and flow, Show Desktop) shows it.  Headless.
// Run with:  gnustep-tests test-overview

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "../WindowManager/URSAttachedWindowPresentation.m"

// Shows window 10 (at 100,100 400x300) at half size at 0,0, fades out
// window 20, and paints 10 above everything else.
@interface StubPresentation : NSObject <URSWindowPresentation>
@end

@implementation StubPresentation
- (BOOL)getPaintRect:(NSRect *)paintRect forWindow:(xcb_window_t)windowId windowRect:(NSRect)windowRect
{
  if (windowId != 10) {
    return NO;
  }
  *paintRect = NSMakeRect(0, 0, windowRect.size.width / 2, windowRect.size.height / 2);
  return YES;
}
- (double)backdropDimming
{
  return 0.6;
}
- (double)opacityForWindow:(xcb_window_t)windowId
{
  return windowId == 20 ? 0.25 : 1.0;
}
- (BOOL)isAnimating
{
  return YES;
}
- (NSArray *)paintOrderForWindows:(NSArray *)windowIds
{
  NSMutableArray *order = [NSMutableArray arrayWithArray: windowIds];
  if ([order containsObject: @10]) {
    [order removeObject: @10];
    [order addObject: @10];
  }
  return order;
}
@end

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  StubPresentation *stub = [[StubPresentation new] autorelease];
  // 11 hangs from 10, 21 from 20, 31 from 30; 30 is not presented.
  URSAttachedWindowPresentation *p = [[[URSAttachedWindowPresentation alloc]
    initWithPresentation: stub
          parentOfWindow: ^xcb_window_t (xcb_window_t w) {
            return (w == 11 || w == 21 || w == 31) ? w - 1 : XCB_NONE;
          }
            rectOfWindow: ^NSRect (xcb_window_t w) {
            return w == 10 ? NSMakeRect(100, 100, 400, 300) : NSMakeRect(0, 0, 50, 50);
          }] autorelease];
  NSRect r = NSZeroRect;
  BOOL shown;

  PASS(p.presentation == stub, "the presentation it shows windows through is kept");
  shown = [p getPaintRect: &r forWindow: 10 windowRect: NSMakeRect(100, 100, 400, 300)];
  PASS(shown && NSEqualRects(r, NSMakeRect(0, 0, 200, 150)), "a presented window is painted where the presentation says");

  r = NSZeroRect;
  shown = [p getPaintRect: &r forWindow: 11 windowRect: NSMakeRect(200, 130, 160, 80)];
  PASS(shown && NSEqualRects(r, NSMakeRect(50, 15, 80, 40)),
       "a sheet is painted on its window's thumbnail, scaled with it");
  PASS(![p getPaintRect: &r forWindow: 31 windowRect: NSMakeRect(0, 0, 10, 10)],
       "a sheet of a window left in place stays in place");
  PASS(![p getPaintRect: &r forWindow: 40 windowRect: NSMakeRect(0, 0, 10, 10)],
       "a window hanging from none is left to the presentation");

  PASS([p opacityForWindow: 21] == 0.25, "a sheet fades with its window");
  PASS([p opacityForWindow: 20] == 0.25 && [p opacityForWindow: 40] == 1.0,
       "other windows are as opaque as the presentation says");
  PASS([p backdropDimming] == 0.6 && [p isAnimating], "the veil and the animation are the presentation's");

  NSArray *order = [p paintOrderForWindows: @[ @11, @10, @40, @21, @20 ]];
  NSArray *expected = @[ @40, @20, @21, @10, @11 ];
  PASS_EQUAL(order, expected, "a sheet is painted right above its window, wherever that goes");
  PASS(![p respondsToSelector: @selector(presentationArea)],
       "a presentation of the whole screen stays one");
  PASS([p respondsToSelector: @selector(paintOrderForWindows:)],
       "one that orders the windows still does");

  [arp release];
  return 0;
}
