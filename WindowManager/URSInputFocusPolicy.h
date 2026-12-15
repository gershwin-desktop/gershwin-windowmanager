/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef URS_INPUT_FOCUS_POLICY_H
#define URS_INPUT_FOCUS_POLICY_H

#import <Foundation/Foundation.h>
#include <xcb/xcb.h>

/* ICCCM 4.1.7: a window that sets WM_HINTS input to False and does not
 * take part in WM_TAKE_FOCUS uses the "No Input" model, and the window
 * manager must never give it the focus.  Menu.app's bar is such a window:
 * focusing it on a click took the focus away from the frontmost
 * application, which then deactivated and hid its palettes.
 * inputHint is the WM_HINTS input value, YES when the hint is absent. */
static inline BOOL
URSWindowAcceptsInputFocus(BOOL inputHint, BOOL takesFocusProtocol)
{
  return inputHint || takesFocusProtocol;
}

/* Where the keyboard goes when no window can take it: the desktop window
 * if there is one, else the window under the pointer (PointerRoot).  Never
 * None: the X server throws every key away while the focus is None, global
 * shortcuts grabbed on the root window included, until a window is clicked. */
static inline xcb_window_t
URSFallbackFocusTarget(xcb_window_t desktopWindow)
{
  return desktopWindow != XCB_NONE ? desktopWindow : XCB_INPUT_FOCUS_POINTER_ROOT;
}

/* A desktop that starts in the background (Workspace at login) makes its
 * window the key window and so takes the input focus from the application
 * the user is looking at, which then gets no key until it is clicked.  That
 * first grab is not the user's: no click has been seen yet.  Every later
 * one (a click on the desktop, the Dock activating Workspace, the last
 * window closing) stays honored. */
static inline BOOL
URSDesktopGrabIsStartupActivation(BOOL desktopHadFocusBefore,
                                  BOOL inputSeen,
                                  BOOL otherWindowHasFocus)
{
  return !desktopHadFocusBefore && !inputSeen && otherWindowHasFocus;
}

#endif
