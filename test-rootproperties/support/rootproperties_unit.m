/* rootproperties_unit.m - ARC half of the root properties test.
 *
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later OR BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#import "XCBConnection.h"
#import "XCBScreen.h"
#import "XCBWindow.h"
#import "EWMHService.h"

static XCBConnection *RPConnection;
static EWMHService *RPService;
static XCBWindow *RPRoot;
static XCBWindow *RPCheckWindow;
// A second client, watching the root window like every application does.
static xcb_connection_t *RPWatcher;

static xcb_atom_t RPAtom(xcb_connection_t *conn, const char *name)
{
    xcb_intern_atom_reply_t *reply =
        xcb_intern_atom_reply(conn, xcb_intern_atom(conn, 0, (uint16_t)strlen(name), name), NULL);
    xcb_atom_t atom = reply ? reply->atom : XCB_NONE;
    free(reply);
    return atom;
}

// One round trip: everything sent before it has been handled.
static void RPSync(xcb_connection_t *conn)
{
    free(xcb_get_input_focus_reply(conn, xcb_get_input_focus(conn), NULL));
}

static void RPPublish(void)
{
    [RPService putPropertiesForRootWindow:RPRoot andWmWindow:RPCheckWindow];
    [RPService updateGNUStepFrameOffsetsForRootWindow:RPRoot];
    RPSync([RPConnection connection]);
}

static int RPNotificationsPending(void)
{
    RPSync(RPWatcher);
    int count = 0;
    xcb_generic_event_t *event;
    while ((event = xcb_poll_for_event(RPWatcher)) != NULL) {
        if ((event->response_type & ~0x80) == XCB_PROPERTY_NOTIFY) {
            count++;
        }
        free(event);
    }
    return count;
}

int RPReady(void)
{
    @autoreleasepool {
        NSString *display = [[[NSProcessInfo processInfo] environment] objectForKey:@"DISPLAY"];
        if (display == nil) {
            return 0;
        }
        RPConnection = [[XCBConnection alloc] initWithDisplay:display asWindowManager:NO];
        if (RPConnection == nil) {
            return 0;
        }
        RPService = [EWMHService sharedInstanceWithConnection:RPConnection];
        XCBScreen *screen = [[RPConnection screens] firstObject];
        RPRoot = [screen rootWindow];
        XCBVisual *visual = [[XCBVisual alloc] initWithVisualId:[screen screen]->root_visual];
        [visual setVisualTypeForScreen:screen];
        RPCheckWindow = [RPConnection createWindowWithDepth:[screen screen]->root_depth
                                           withParentWindow:RPRoot
                                              withXPosition:-1
                                              withYPosition:-1
                                                  withWidth:1
                                                 withHeight:1
                                           withBorrderWidth:0
                                               withXCBClass:XCB_COPY_FROM_PARENT
                                               withVisualId:visual
                                              withValueMask:0
                                              withValueList:NULL
                                             registerWindow:YES];
        RPWatcher = xcb_connect([display UTF8String], NULL);
        if (xcb_connection_has_error(RPWatcher)) {
            return 0;
        }
        uint32_t mask = XCB_EVENT_MASK_PROPERTY_CHANGE;
        xcb_window_t root = [RPRoot window];
        xcb_window_t check = [RPCheckWindow window];
        xcb_change_window_attributes(RPWatcher, root, XCB_CW_EVENT_MASK, &mask);
        xcb_change_window_attributes(RPWatcher, check, XCB_CW_EVENT_MASK, &mask);
        RPPublish();
        RPNotificationsPending();
        return 1;
    }
}

int RPRepublishingChangesNothing(void)
{
    @autoreleasepool {
        RPPublish();
        int pending = RPNotificationsPending();
        if (pending != 0) {
            fprintf(stderr, "%d property notifications\n", pending);
        }
        return pending == 0;
    }
}

int RPRepublishingRepairsTheCheck(void)
{
    @autoreleasepool {
        xcb_atom_t check = RPAtom(RPWatcher, "_NET_SUPPORTING_WM_CHECK");
        xcb_window_t none = XCB_NONE;
        xcb_change_property(RPWatcher, XCB_PROP_MODE_REPLACE, [RPRoot window], check,
                            XCB_ATOM_WINDOW, 32, 1, &none);
        RPSync(RPWatcher);
        RPPublish();
        xcb_get_property_reply_t *reply = xcb_get_property_reply(
            RPWatcher, xcb_get_property(RPWatcher, 0, [RPRoot window], check, XCB_ATOM_WINDOW, 0, 1),
            NULL);
        int repaired = reply && xcb_get_property_value_length(reply) == 4 &&
                       *(xcb_window_t *)xcb_get_property_value(reply) == [RPCheckWindow window];
        free(reply);
        return repaired;
    }
}

int RPRepublishingRepairsTheOffsets(void)
{
    @autoreleasepool {
        xcb_atom_t offsets = RPAtom(RPWatcher, "_GNUSTEP_FRAME_OFFSETS");
        xcb_delete_property(RPWatcher, [RPRoot window], offsets);
        RPSync(RPWatcher);
        RPPublish();
        xcb_get_property_reply_t *reply = xcb_get_property_reply(
            RPWatcher,
            xcb_get_property(RPWatcher, 0, [RPRoot window], offsets, XCB_ATOM_CARDINAL, 0, 30),
            NULL);
        int repaired = reply && reply->format == 16 && xcb_get_property_value_length(reply) == 120;
        free(reply);
        return repaired;
    }
}

int RPRestackingKeepsTheClientLists(void)
{
    @autoreleasepool {
        [RPService updateNetClientList];
        RPSync([RPConnection connection]);
        RPNotificationsPending();
        [RPService updateNetClientList];
        RPSync([RPConnection connection]);
        int pending = RPNotificationsPending();
        if (pending != 0) {
            fprintf(stderr, "%d property notifications\n", pending);
        }
        return pending == 0;
    }
}
