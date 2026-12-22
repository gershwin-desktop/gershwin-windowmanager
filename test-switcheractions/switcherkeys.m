/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Which keys the window manager takes in which state: the letters act on
// windows only while Alt-Tab is held or the overview is open, never while
// someone types in an application.  Headless.
// Run with:  gnustep-tests test-switcheractions

#import <Foundation/Foundation.h>
#import <X11/keysym.h>
#import "Testing.h"
#include "../WindowManager/URSSwitcherKeys.m"

static BOOL noneIdle(uint32_t keysym)
{
  return [URSSwitcherKeys roleOfKeysym: keysym inState: URSKeyInputIdle findText: nil]
    == URSKeyRoleNone;
}

static URSKeyRole sw(uint32_t keysym)
{
  return [URSSwitcherKeys roleOfKeysym: keysym inState: URSKeyInputSwitching findText: nil];
}

static URSKeyRole ov(uint32_t keysym, NSString *text)
{
  return [URSSwitcherKeys roleOfKeysym: keysym inState: URSKeyInputOverview findText: text];
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  PASS(![URSSwitcherKeys keyboardGrabbedInState: URSKeyInputIdle],
       "the keyboard is the applications' while nothing is open");
  PASS([URSSwitcherKeys keyboardGrabbedInState: URSKeyInputSwitching],
       "the keyboard is held while Alt-Tab is held");
  PASS([URSSwitcherKeys keyboardGrabbedInState: URSKeyInputOverview],
       "the keyboard is held while the overview is open");

  PASS([URSSwitcherKeys overviewMayToggleInState: URSKeyInputIdle],
       "the overview key opens the overview while nothing else is open");
  PASS([URSSwitcherKeys overviewMayToggleInState: URSKeyInputOverview],
       "and closes it while it is open");
  PASS(![URSSwitcherKeys overviewMayToggleInState: URSKeyInputSwitching],
       "but does nothing while Alt-Tab holds the keyboard");

  PASS(noneIdle(XK_q) && noneIdle(XK_w) && noneIdle(XK_m) && noneIdle(XK_h)
       && noneIdle(XK_a) && noneIdle(XK_BackSpace) && noneIdle(XK_Return)
       && noneIdle(XK_Escape) && noneIdle(XK_space),
       "no letter, Backspace, Return or Escape is taken while nothing is open");

  PASS(sw(XK_q) == URSKeyRoleCloseWindow && sw(XK_Q) == URSKeyRoleCloseWindow,
       "Q closes the chosen window while switching");
  PASS(sw(XK_w) == URSKeyRoleCloseWindow && sw(XK_W) == URSKeyRoleCloseWindow,
       "W closes the chosen window while switching, with Shift too");
  PASS(sw(XK_m) == URSKeyRoleMinimizeWindow && sw(XK_M) == URSKeyRoleMinimizeWindow,
       "M minimizes the chosen window while switching");
  PASS(sw(XK_h) == URSKeyRoleHideApplication && sw(XK_H) == URSKeyRoleHideApplication,
       "H hides the chosen window's application while switching");
  PASS(sw(XK_Escape) == URSKeyRoleCancel, "Escape ends the switcher without switching");
  PASS(sw(XK_a) == URSKeyRoleNone && sw(XK_BackSpace) == URSKeyRoleNone
       && sw(XK_Return) == URSKeyRoleNone,
       "other keys do nothing while switching (Alt is held, so they type nothing)");

  PASS(ov(XK_a, nil) == URSKeyRoleType && ov(XK_Q, @"") == URSKeyRoleType
       && ov(XK_m, @"x") == URSKeyRoleType && ov(XK_7, nil) == URSKeyRoleType,
       "letters and digits type in the overview, the switcher's letters too");
  PASS(ov(XK_BackSpace, @"ab") == URSKeyRoleDeleteBackward,
       "Backspace edits the typed text");
  PASS(ov(XK_Escape, @"ab") == URSKeyRoleCancel && ov(XK_Escape, nil) == URSKeyRoleCancel,
       "Escape cancels in the overview, with or without text");
  PASS(ov(XK_Return, nil) == URSKeyRolePick && ov(XK_KP_Enter, @"ab") == URSKeyRolePick,
       "Return and Enter pick the chosen window");
  PASS(ov(XK_space, nil) == URSKeyRolePick && ov(XK_space, @"") == URSKeyRolePick,
       "space still picks before anything is typed");
  PASS(ov(XK_space, @"my") == URSKeyRoleType,
       "space types once text is being typed, since titles hold spaces");
  PASS(ov(XK_Left, nil) == URSKeyRoleMove && ov(XK_Down, @"ab") == URSKeyRoleMove,
       "the arrows move the choice");
  PASS(ov(XK_F9, nil) == URSKeyRoleNone && ov(XK_Shift_L, nil) == URSKeyRoleNone,
       "function and modifier keys type nothing");

  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_a], @"a", "a keysym types its letter");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_A], @"A", "a shifted keysym types the capital");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_period], @".", "punctuation types itself");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_eacute], @"\u00e9", "Latin-1 letters type");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: 0x10003b1], @"\u03b1",
             "Unicode keysyms type their character");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_Cyrillic_a], @"\u0430",
             "a Cyrillic keysym types its letter");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_Greek_OMEGA], @"\u03a9",
             "a Greek keysym types its letter");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_hebrew_aleph], @"\u05d0",
             "a Hebrew keysym types its letter");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_kana_A], @"\u30a2",
             "a kana keysym types its letter");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_lstroke], @"\u0142",
             "a Latin-2 keysym types its letter");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_EuroSign], @"\u20ac",
             "the euro sign types");
  PASS_EQUAL([URSSwitcherKeys textOfKeysym: XK_KP_5], @"5",
             "a keypad digit types its digit");
  PASS([URSSwitcherKeys textOfKeysym: XK_KP_Tab] == nil
       && [URSSwitcherKeys textOfKeysym: XK_dead_acute] == nil,
       "keys that type a control character or wait for the next key type nothing");
  PASS([URSSwitcherKeys textOfKeysym: XK_Return] == nil
       && [URSSwitcherKeys textOfKeysym: XK_F9] == nil
       && [URSSwitcherKeys textOfKeysym: 0] == nil,
       "keys that print nothing type nothing");

  [arp release];
  return 0;
}
