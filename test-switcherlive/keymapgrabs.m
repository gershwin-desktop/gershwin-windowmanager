/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Keys moved to other keycodes after the window manager started (another
// keyboard layout chosen) still switch windows and open the overview: the
// window manager grabs them again where they are now.
// Needs a live X server with the window manager running, with compositing.
// Run with:  gnustep-tests test-switcherlive

#import "Testing.h"
#import "livesupport.h"

// Keycodes that send nothing, to move keys to.
static KeyCode unusedKeycode(KeyCode below)
{
  int min, max, perCode, code;

  XDisplayKeycodes(dpy, &min, &max);
  for (code = below ? below - 1 : max; code >= min; code--) {
    KeySym *syms = XGetKeyboardMapping(dpy, (KeyCode)code, 1, &perCode);
    BOOL unused = YES;
    int i;
    for (i = 0; i < perCode; i++) {
      if (syms[i] != NoSymbol) {
        unused = NO;
      }
    }
    XFree(syms);
    if (unused) {
      return (KeyCode)code;
    }
  }
  return 0;
}

static void setKeysym(KeyCode code, KeySym keysym)
{
  KeySym syms[2] = { keysym, keysym };

  XChangeKeyboardMapping(dpy, code, 2, syms, 1);
  XSync(dpy, False);
  liveWait(500);
}

static void pressCode(KeyCode code)
{
  XTestFakeKeyEvent(dpy, code, True, CurrentTime);
  XTestFakeKeyEvent(dpy, code, False, CurrentTime);
  XSync(dpy, False);
  liveWait(100);
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  if (!liveConnect()) {
    [arp release];
    return 0;
  }
  xcb_window_t first = liveOpen("First window", "FirstApp", LiveClosesWhenAsked);
  xcb_window_t second = liveOpen("Second window", "SecondApp", LiveClosesWhenAsked);
  PASS(liveWaitForActive(second), "the window opened last is active");

  KeyCode oldTab = XKeysymToKeycode(dpy, XK_Tab);
  KeyCode oldF9 = XKeysymToKeycode(dpy, XK_F9);
  KeyCode newTab = unusedKeycode(0);
  KeyCode newF9 = unusedKeycode(newTab);
  PASS(oldTab != 0 && oldF9 != 0 && newTab != 0 && newF9 != 0,
       "the keyboard has keys without a symbol to move Tab and F9 to");

  setKeysym(newTab, XK_Tab);
  setKeysym(oldTab, NoSymbol);
  liveKey(XK_Alt_L, YES);
  pressCode(newTab);
  liveKey(XK_Alt_L, NO);
  PASS(liveWaitForActive(first), "Alt and Tab on its new key switch windows");

  setKeysym(newF9, XK_F9);
  setKeysym(oldF9, NoSymbol);
  pressCode(newF9);
  liveWait(600);
  PASS(livePointerGrabbed(), "F9 on its new key opens the overview");
  livePress(XK_Escape);
  liveWait(500);

  setKeysym(oldTab, XK_Tab);
  setKeysym(newTab, NoSymbol);
  setKeysym(oldF9, XK_F9);
  setKeysym(newF9, NoSymbol);
  liveKey(XK_Alt_L, YES);
  livePress(XK_Tab);
  liveKey(XK_Alt_L, NO);
  PASS(liveWaitForActive(second), "and Tab switches again once back on its own key");

  liveCloseAll();
  [arp release];
  return 0;
}
