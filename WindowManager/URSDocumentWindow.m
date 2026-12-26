/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSDocumentWindow.h"
#import "XCBConnection.h"
#import "XCBAtomService.h"

@implementation XCBWindow (URSDocumentWindow)

- (XCBWindow *)documentClient {
    if ([self isKindOfClass:[XCBFrame class]]) {
        return [(XCBFrame *)self childWindowForKey:ClientWindow];
    }
    return self;
}

- (XCBTitleBar *)documentTitleBar {
    if (![self isKindOfClass:[XCBFrame class]]) {
        return nil;
    }
    XCBWindow *titleBar = [(XCBFrame *)self childWindowForKey:TitleBar];
    return [titleBar isKindOfClass:[XCBTitleBar class]] ? (XCBTitleBar *)titleBar : nil;
}

- (void)raiseAsDocument {
    // A frame knows to stay below the Dock; a window on its own would go to
    // the very top, over the Dock and the menu bar.
    XCBWindow *dock = [self isKindOfClass:[XCBFrame class]] || [self fullScreen]
        ? nil : [[self connection] lowestMappedDock];
    if (!dock) {
        [self stackAbove];
        return;
    }
    uint32_t values[2] = { [dock window], XCB_STACK_MODE_BELOW };
    xcb_configure_window([[self connection] connection], [self window],
                         XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE, values);
}

- (BOOL)isDocumentWindow {
    if ([self isKindOfClass:[XCBFrame class]]) {
        return [self documentTitleBar] != nil;
    }
    // A frame's own children are listed as their frame.
    if ([self decorated] || [[self parentWindow] isKindOfClass:[XCBFrame class]]) {
        return NO;
    }

    xcb_connection_t *conn = [[self connection] connection];
    xcb_atom_t atom = [[XCBAtomService sharedInstanceWithConnection:[self connection]]
                          cacheAtom:@"_GERSHWIN_DOCUMENT_WINDOW"];
    xcb_get_property_reply_t *property = xcb_get_property_reply(conn,
        xcb_get_property(conn, 0, [self window], atom, XCB_ATOM_CARDINAL, 0, 1), NULL);
    BOOL asks = property && property->format == 32 &&
        xcb_get_property_value_length(property) >= (int)sizeof(uint32_t) &&
        *(uint32_t *)xcb_get_property_value(property) != 0;
    free(property);
    if (!asks) {
        return NO;
    }

    // Nothing minimizes it, so one that is not on the screen is gone.
    xcb_get_window_attributes_reply_t *attributes = xcb_get_window_attributes_reply(conn,
        xcb_get_window_attributes(conn, [self window]), NULL);
    BOOL shown = attributes && attributes->map_state == XCB_MAP_STATE_VIEWABLE;
    free(attributes);
    return shown;
}

@end
