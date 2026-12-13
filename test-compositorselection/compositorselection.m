/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// While the compositor runs it must own _NET_WM_CM_S<screen>: that is how
// applications decide whether a window with an alpha channel will be
// blended.  It must give the selection up again when compositing stops, and
// must not take it from another compositing manager.
// Needs an X server: DISPLAY=:<n> gnustep-tests test-compositorselection

#import <Foundation/Foundation.h>
#import "Testing.h"

#include "../WindowManager/URSCompositorSelection.m"

static xcb_atom_t atomNamed(xcb_connection_t *c, const char *name)
{
    xcb_intern_atom_reply_t *r =
        xcb_intern_atom_reply(c, xcb_intern_atom(c, 0, strlen(name), name), NULL);
    xcb_atom_t a = r ? r->atom : XCB_NONE;
    free(r);
    return a;
}

static xcb_window_t ownerOf(xcb_connection_t *c, xcb_atom_t a)
{
    xcb_get_selection_owner_reply_t *r =
        xcb_get_selection_owner_reply(c, xcb_get_selection_owner(c, a), NULL);
    xcb_window_t w = r ? r->owner : XCB_NONE;
    free(r);
    return w;
}

int main(void)
{
    NSAutoreleasePool *pool = [NSAutoreleasePool new];

    xcb_connection_t *c = xcb_connect(NULL, NULL);
    if (xcb_connection_has_error(c)) {
        NSLog(@"No X server; set DISPLAY to a private Xvfb");
        PASS(0, "an X server is reachable");
        [pool release];
        return 0;
    }
    xcb_connection_t *other = xcb_connect(NULL, NULL);
    xcb_screen_t *s = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
    xcb_atom_t cm = atomNamed(c, "_NET_WM_CM_S0");

    START_SET("compositor selection")

    PASS(ownerOf(c, cm) == XCB_NONE, "nobody owns _NET_WM_CM_S0 at the start");

    URSCompositorSelection *sel =
        [[URSCompositorSelection alloc] initWithConnection:c root:s->root screen:0];
    PASS([sel claim], "claiming a free selection succeeds");
    xcb_window_t owner = ownerOf(other, cm);
    PASS(owner != XCB_NONE && owner == [sel ownerWindow],
         "other clients see the compositor's window as the owner");
    PASS([sel claim], "claiming again while owning it is harmless");

    [sel releaseSelection];
    PASS(ownerOf(other, cm) == XCB_NONE, "releasing leaves the selection free");

    // Another compositing manager already runs: leave it alone.
    xcb_window_t foreign = xcb_generate_id(other);
    xcb_create_window(other, XCB_COPY_FROM_PARENT, foreign, s->root, 0, 0, 1, 1, 0,
                      XCB_WINDOW_CLASS_INPUT_ONLY, XCB_COPY_FROM_PARENT, 0, NULL);
    xcb_set_selection_owner(other, foreign, cm, XCB_CURRENT_TIME);
    free(xcb_get_input_focus_reply(other, xcb_get_input_focus(other), NULL));
    PASS(![sel claim], "a selection owned by another compositor is not taken");
    PASS(ownerOf(c, cm) == foreign, "the other compositor keeps it");
    [sel releaseSelection];
    PASS(ownerOf(c, cm) == foreign, "releasing what we never got does not touch it");

    [sel release];

    END_SET("compositor selection")

    xcb_disconnect(other);
    xcb_disconnect(c);
    [pool release];
    return 0;
}
