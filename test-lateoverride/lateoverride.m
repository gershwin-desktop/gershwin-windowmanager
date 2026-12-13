/* lateoverride.m - a window that turns override-redirect after it was made.
 *
 * GNUstep's X11 backend creates every window managed, so an application
 * that wants an override-redirect window, such as the window of a dragged
 * picture, changes the attribute before it shows the window. The
 * compositor read the attribute only when it first heard of the window,
 * took such a window for a managed one, and drew a shadow around its whole
 * rectangle while only the picture in it showed.
 *
 * The ARC-compiled unit under test lives in support/lateoverride_unit.m
 * (Testing.h's PASS macro is not ARC-safe, so it cannot share a translation
 * unit with the #included URSCompositingManager.m). Needs a live X server
 * (DISPLAY set).
 *
 * Copyright (c) 2026 Simon Peter
 * SPDX-License-Identifier: BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#import "Testing.h"
#include "support/lateoverride_results.h"

int main(void)
{
  NSAutoreleasePool *pool = [NSAutoreleasePool new];

  LOResults r = { 0 };
  LORunLateOverrideTest(&r);

  PASS(r.ready, "the compositor initializes against the display");
  PASS(r.managedHasShadow, "a managed window gets a shadow");
  PASS(r.lateIsOverrideRedirect,
       "a window made override-redirect before it shows is taken for one");
  PASS(r.lateHasNoShadow, "and gets no shadow");
  PASS(r.turnedIsOverrideRedirect,
       "a window shown managed and then made override-redirect is taken for one when shown again");
  PASS(r.turnedLostShadow, "and loses the shadow it had");

  [pool release];
  return 0;
}
