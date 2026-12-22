/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

// Who has the keyboard.  Kept apart from the X code so that which key does
// what in which state can be checked without a server.
typedef NS_ENUM(NSInteger, URSKeyInputState) {
    // Neither the switcher nor the overview is open: the applications get
    // every key but the few global shortcuts grabbed on the root window.
    URSKeyInputIdle,
    // Alt-Tab is held.
    URSKeyInputSwitching,
    // The window overview is open.
    URSKeyInputOverview
};

typedef NS_ENUM(NSInteger, URSKeyRole) {
    // Not one of ours in this state.
    URSKeyRoleNone,
    // The switcher's actions on the chosen window.
    URSKeyRoleCloseWindow,
    URSKeyRoleMinimizeWindow,
    URSKeyRoleHideApplication,
    // Escape: ends the switcher; in the overview clears the typed text
    // first (URSWindowFindFilter).
    URSKeyRoleCancel,
    // The overview's keys.
    URSKeyRolePick,
    URSKeyRoleMove,
    URSKeyRoleType,
    URSKeyRoleDeleteBackward
};

@interface URSSwitcherKeys : NSObject

// YES while the window manager holds the whole keyboard.  Only then may the
// letter keys mean anything to it, so that typing in an application is
// never taken away.
+ (BOOL)keyboardGrabbedInState:(URSKeyInputState)state;

// Whether the overview's key (or hot corner) opens or closes it.  Not while
// Alt-Tab holds the keyboard: the overview would grab it too, and the
// switcher ending on Alt's release would take the grab from both.
+ (BOOL)overviewMayToggleInState:(URSKeyInputState)state;

// What the key (an X keysym, the one its key sends in the column the
// modifiers pick) does.  findText is the overview's typed text, nil or
// empty for none.
+ (URSKeyRole)roleOfKeysym:(uint32_t)keysym
                   inState:(URSKeyInputState)state
                  findText:(NSString *)findText;

// The character a printing keysym types, nil for any other key.
+ (NSString *)textOfKeysym:(uint32_t)keysym;

@end
