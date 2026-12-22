/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSSwitcherKeys.h"
#import <X11/keysym.h>
#import "URSKeysymUnicode.h"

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

// The character a keysym below the Unicode ones stands for, 0 for none.
static uint32_t URSLegacyKeysymCharacter(uint32_t keysym) {
    // Latin-1 keysyms are their own code points.
    if ((keysym >= 0x20 && keysym <= 0x7e) || (keysym >= 0xa0 && keysym <= 0xff)) {
        return keysym;
    }
    size_t low = 0;
    size_t high = sizeof(URSKeysymUnicodeTable) / sizeof(URSKeysymUnicodeTable[0]);
    while (low < high) {
        size_t middle = low + (high - low) / 2;
        if (URSKeysymUnicodeTable[middle].keysym < keysym) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    if (low < sizeof(URSKeysymUnicodeTable) / sizeof(URSKeysymUnicodeTable[0]) &&
        URSKeysymUnicodeTable[low].keysym == keysym) {
        return URSKeysymUnicodeTable[low].character;
    }
    return 0;
}

+ (NSString *)textOfKeysym:(uint32_t)keysym {
    uint32_t character = 0;
    if (keysym > URSUnicodeKeysymBase && keysym <= URSUnicodeKeysymBase + 0x10ffff) {
        character = keysym - URSUnicodeKeysymBase;
    } else {
        character = URSLegacyKeysymCharacter(keysym);
    }
    // Control characters (the keypad's Tab and Enter) and lone surrogates
    // type nothing into a line of text.
    if (character < 0x20 || (character >= 0x7f && character < 0xa0) ||
        (character >= 0xd800 && character <= 0xdfff)) {
        return nil;
    }
    uint32_t little = NSSwapHostIntToLittle(character);
    return [[NSString alloc] initWithBytes:&little
                                    length:sizeof(little)
                                  encoding:NSUTF32LittleEndianStringEncoding];
}

@end
