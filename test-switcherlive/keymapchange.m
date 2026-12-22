/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// A key given a new letter after the window manager started (another
// keyboard layout chosen) types that letter in the overview's find field.
// Needs a live X server with the window manager running, with compositing.
// Run with:  gnustep-tests test-switcherlive

#import "Testing.h"
#import "livesupport.h"

// A keycode that sends nothing, to give a letter to.
static KeyCode unusedKeycode(void)
{
  int min, max, perCode, code;

  XDisplayKeycodes(dpy, &min, &max);
  for (code = max; code >= min; code--) {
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

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  if (!liveConnect()) {
    [arp release];
    return 0;
  }
  xcb_window_t zeta = liveOpen("Zeta notes", "LetterApp", LiveClosesWhenAsked);
  xcb_window_t other = liveOpen("Other window", "OtherApp", LiveClosesWhenAsked);
  PASS(liveWaitForActive(other), "the window opened last is active");

  KeyCode code = unusedKeycode();
  PASS(code != 0, "the keyboard has a key without a letter");
  setKeysym(code, XK_z);

  livePress(XK_F9);
  liveWait(600);
  XTestFakeKeyEvent(dpy, code, True, CurrentTime);
  XTestFakeKeyEvent(dpy, code, False, CurrentTime);
  XSync(dpy, False);
  liveWait(400);
  livePress(XK_Return);
  PASS(liveWaitForActive(zeta), "the newly mapped letter finds the window and Return picks it");
  liveWait(500);
  if (livePointerGrabbed()) {
    livePress(XK_Escape);
    livePress(XK_Escape);
  }

  setKeysym(code, NoSymbol);
  liveCloseAll();
  [arp release];
  return 0;
}
