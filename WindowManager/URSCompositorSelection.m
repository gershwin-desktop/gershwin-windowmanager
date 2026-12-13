/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSCompositorSelection.h"

@implementation URSCompositorSelection
{
    xcb_connection_t *_connection;
    xcb_window_t _root;
    xcb_atom_t _atom;
    xcb_window_t _owner;
}

- (instancetype)initWithConnection:(xcb_connection_t *)connection
                              root:(xcb_window_t)root
                            screen:(int)screen
{
    self = [super init];
    if (self) {
        char name[32];
        snprintf(name, sizeof(name), "_NET_WM_CM_S%d", screen);
        _connection = connection;
        _root = root;
        xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(connection,
            xcb_intern_atom(connection, 0, strlen(name), name), NULL);
        _atom = r ? r->atom : XCB_NONE;
        free(r);
    }
    return self;
}

- (xcb_window_t)currentOwner
{
    xcb_get_selection_owner_reply_t *r = xcb_get_selection_owner_reply(_connection,
        xcb_get_selection_owner(_connection, _atom), NULL);
    xcb_window_t owner = r ? r->owner : XCB_NONE;
    free(r);
    return owner;
}

- (BOOL)claim
{
    if (_atom == XCB_NONE) {
        return NO;
    }
    if (_owner != XCB_NONE) {
        return YES;
    }
    // Two compositors redirecting the same screen fight over every frame;
    // the one that is already there wins.
    if ([self currentOwner] != XCB_NONE) {
        return NO;
    }
    // EWMH wants a window of our own as the owner; an unmapped InputOnly one
    // costs the server nothing.
    _owner = xcb_generate_id(_connection);
    xcb_create_window(_connection, XCB_COPY_FROM_PARENT, _owner, _root,
                      -1, -1, 1, 1, 0, XCB_WINDOW_CLASS_INPUT_ONLY,
                      XCB_COPY_FROM_PARENT, 0, NULL);
    xcb_set_selection_owner(_connection, _owner, _atom, XCB_CURRENT_TIME);
    if ([self currentOwner] != _owner) {
        xcb_destroy_window(_connection, _owner);
        _owner = XCB_NONE;
        return NO;
    }
    return YES;
}

- (void)releaseSelection
{
    if (_owner == XCB_NONE) {
        return;
    }
    if ([self currentOwner] == _owner) {
        xcb_set_selection_owner(_connection, XCB_NONE, _atom, XCB_CURRENT_TIME);
    }
    xcb_destroy_window(_connection, _owner);
    _owner = XCB_NONE;
    // A round trip, so other clients asking right after see it free.
    free(xcb_get_input_focus_reply(_connection, xcb_get_input_focus(_connection), NULL));
}

- (xcb_window_t)ownerWindow
{
    return _owner;
}

@end
