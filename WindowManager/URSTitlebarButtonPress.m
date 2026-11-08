/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSTitlebarButtonPress.h"

@implementation URSTitlebarButtonPress
{
    uint8_t _mouseButton;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _button = -1;
    }
    return self;
}

- (BOOL)beginOnTitlebar:(uint32_t)titlebar
                 button:(NSInteger)button
            mouseButton:(uint8_t)mouseButton
{
    if (_tracking || button < 0) {
        return NO;
    }
    _tracking = YES;
    _titlebar = titlebar;
    _button = button;
    _inside = YES;
    _mouseButton = mouseButton;
    return YES;
}

- (BOOL)pointerOverButton:(NSInteger)buttonAtPointer
{
    BOOL inside;

    if (!_tracking) {
        return NO;
    }
    inside = (buttonAtPointer == _button);
    if (inside == _inside) {
        return NO;
    }
    _inside = inside;
    return YES;
}

- (NSInteger)releaseOverButton:(NSInteger)buttonAtPointer
                   mouseButton:(uint8_t)mouseButton
{
    NSInteger perform;

    if (!_tracking || mouseButton != _mouseButton) {
        return -1;
    }
    perform = (buttonAtPointer == _button) ? _button : -1;
    [self cancel];
    return perform;
}

- (void)cancel
{
    _tracking = NO;
    _titlebar = 0;
    _button = -1;
    _inside = NO;
    _mouseButton = 0;
}

- (NSInteger)pressedButtonForTitlebar:(uint32_t)titlebar
{
    if (!_tracking || !_inside || titlebar != _titlebar) {
        return -1;
    }
    return _button;
}

@end
