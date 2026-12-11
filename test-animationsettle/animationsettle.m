/* animationsettle.m - pins where a window is painted once an animation that
 * moved or scaled it is over.
 *
 * The rect an animation aims at is read when it starts.  The window can be
 * moved or resized while it runs: a GNUstep application that is started
 * before the window manager only learns the size of the title bar once its
 * first window has been framed, and then moves and grows that frame while
 * the open animation is still playing.  Painting the window at the rect read
 * at the start afterwards put the title bar into the client's place and cut
 * off as much of the client's bottom as the title bar is tall, until the
 * window was next moved.
 *
 * The ARC-compiled unit under test lives in support/animationsettle_unit.m
 * (Testing.h's PASS macro is not ARC-safe, so it cannot share a translation
 * unit with the #included URSCompositingManager.m).  Needs a live X server
 * (DISPLAY set).
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#import "Testing.h"

extern int ASRunSettleTest(int *outReady, int *outMovedDuringAnimation,
                           int *outConfiguredByCompletion);

int main(void)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];

  int ready = 0, movedDuringAnimation = 0, configuredByCompletion = 0;
  ASRunSettleTest(&ready, &movedDuringAnimation, &configuredByCompletion);

  PASS(ready, "the compositor initializes against the display");
  PASS(movedDuringAnimation,
       "a window moved and grown while it animated is painted where X has it");
  PASS(configuredByCompletion,
       "a window the completion gives its final geometry is painted with it");

  [pool release];
  return 0;
}
