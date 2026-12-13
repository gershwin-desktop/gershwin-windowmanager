/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSZoomPlan.h"

URSZoomAction URSZoomActionForWindow(BOOL maximizedByWindowManager,
                                     BOOL clientZoomsItself)
{
    // A window the window manager maximized (from the keyboard, say) is
    // given back the size the window manager kept, whoever drew it.
    if (maximizedByWindowManager) {
        return URSZoomActionRestore;
    }
    if (clientZoomsItself) {
        return URSZoomActionAskClient;
    }
    return URSZoomActionMaximize;
}
