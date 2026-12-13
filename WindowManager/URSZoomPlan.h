/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// What the zoom button of a title bar does.  An application that zooms its
// windows itself (it lists _GNUSTEP_WM_ZOOM_WINDOW in WM_PROTOCOLS) is asked
// to, so its own idea of the right size is used: a text window zooms to the
// height of the screen but only as wide as its text.  Other windows are
// maximized by the window manager.  Foundation only, tested headless
// (test-zoomplan).

#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, URSZoomAction) {
    URSZoomActionAskClient,
    URSZoomActionMaximize,
    URSZoomActionRestore,
};

// maximizedByWindowManager: the window manager maximized this window and
// remembers the size it had before.  clientZoomsItself: the client takes
// the zoom request.
URSZoomAction URSZoomActionForWindow(BOOL maximizedByWindowManager,
                                     BOOL clientZoomsItself);
