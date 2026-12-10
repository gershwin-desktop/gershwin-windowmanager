/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef URS_ACTIVE_APPLICATION_POLICY_H
#define URS_ACTIVE_APPLICATION_POLICY_H

#import <Foundation/Foundation.h>

/* EWMH _NET_ACTIVE_WINDOW source indication of a pager, a task list or a
 * test driver: the user picked that window directly. */
#define URS_ACTIVATION_SOURCE_PAGER 2

/* Whether a window that becomes the active one makes its application the
 * frontmost one (_ACTIVE_APPLICATION).  The desktop also gets the focus
 * when the active window went away (its application's last window closed
 * or was minimized) and when a click into the Dock activates Workspace;
 * the frontmost application has to stay then, or a windowless application
 * loses its menu.  A pager asking for the desktop is the user choosing it,
 * like a click on it, so Workspace becomes frontmost and Menu.app shows its
 * menu. */
static inline BOOL
URSActiveWindowMakesItsApplicationFrontmost(BOOL isDesktop,
                                            BOOL requestedByPager)
{
  return !isDesktop || requestedByPager;
}

/* What a window getting the input focus does to _NET_ACTIVE_WINDOW, which
 * names an application window or None (EWMH).  The root window getting the
 * focus means no window has it.  A window of the window manager itself (an
 * overlay, a frame part) is no application's: naming it would leave Menu
 * and the Dock with a window that is gone once the overlay closes, so the
 * property keeps the application window instead.  ownIdBase and ownIdMask
 * are the window manager connection's resource id base and mask, from the
 * connection setup: every window it creates has an id in that range. */
typedef NS_ENUM(NSInteger, URSActiveWindowUpdate) {
  URSActiveWindowPublish,      // the window is the active window now
  URSActiveWindowPublishNone,  // no window is active
  URSActiveWindowKeep          // the active window stays as it is
};

static inline URSActiveWindowUpdate
URSActiveWindowUpdateForFocus(uint32_t focused,
                              uint32_t root,
                              uint32_t ownIdBase,
                              uint32_t ownIdMask)
{
  if (focused == 0 || focused == root) {
    return URSActiveWindowPublishNone;
  }
  if ((focused & ~ownIdMask) == ownIdBase) {
    return URSActiveWindowKeep;
  }
  return URSActiveWindowPublish;
}

#endif
