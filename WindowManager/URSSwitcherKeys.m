/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSSwitcherKeys.h"
#import <X11/keysym.h>

// Keysyms from here on carry a Unicode code point in their low bits.
static const uint32_t URSUnicodeKeysymBase = 0x01000000;

@implementation URSSwitcherKeys

+ (BOOL)keyboardGrabbedInState:(URSKeyInputState)state {
    return state != URSKeyInputIdle;
}

+ (BOOL)overviewMayToggleInState:(URSKeyInputState)state {
    return state != URSKeyInputSwitching;
}

+ (URSKeyRole)switchingRoleOfKeysym:(uint32_t)keysym {
    switch (keysym) {
        case XK_Escape:
            return URSKeyRoleCancel;
        // Q as in quit, W as in the close shortcut: both are where the left
        // hand already is while it holds Alt and Tab.
        case XK_q:
        case XK_Q:
        case XK_w:
        case XK_W:
            return URSKeyRoleCloseWindow;
        case XK_m:
        case XK_M:
            return URSKeyRoleMinimizeWindow;
        case XK_h:
        case XK_H:
            return URSKeyRoleHideApplication;
        default:
            return URSKeyRoleNone;
    }
}

+ (URSKeyRole)overviewRoleOfKeysym:(uint32_t)keysym findText:(NSString *)findText {
    switch (keysym) {
        case XK_Escape:
            return URSKeyRoleCancel;
        case XK_Return:
        case XK_KP_Enter:
            return URSKeyRolePick;
        case XK_space:
            // Space picked before typing existed; it still does until a
            // search is under way, where it is part of a title.
            return [findText length] > 0 ? URSKeyRoleType : URSKeyRolePick;
        case XK_BackSpace:
            return URSKeyRoleDeleteBackward;
        case XK_Left:
        case XK_Right:
        case XK_Up:
        case XK_Down:
            return URSKeyRoleMove;
        default:
            return [self textOfKeysym:keysym] ? URSKeyRoleType : URSKeyRoleNone;
    }
}

+ (URSKeyRole)roleOfKeysym:(uint32_t)keysym
                   inState:(URSKeyInputState)state
                  findText:(NSString *)findText {
    switch (state) {
        case URSKeyInputSwitching:
            return [self switchingRoleOfKeysym:keysym];
        case URSKeyInputOverview:
            return [self overviewRoleOfKeysym:keysym findText:findText];
        default:
            return URSKeyRoleNone;
    }
}

+ (NSString *)textOfKeysym:(uint32_t)keysym {
    uint32_t character = 0;
    // Latin-1 keysyms are their own code points.
    if ((keysym >= 0x20 && keysym <= 0x7e) || (keysym >= 0xa0 && keysym <= 0xff)) {
        character = keysym;
    } else if (keysym > URSUnicodeKeysymBase && keysym <= URSUnicodeKeysymBase + 0x10ffff) {
        character = keysym - URSUnicodeKeysymBase;
        if (character < 0x20 || (character >= 0x7f && character < 0xa0) ||
            (character >= 0xd800 && character <= 0xdfff)) {
            return nil;
        }
    } else {
        return nil;
    }
    uint32_t little = NSSwapHostIntToLittle(character);
    return [[NSString alloc] initWithBytes:&little
                                    length:sizeof(little)
                                  encoding:NSUTF32LittleEndianStringEncoding];
}

@end
