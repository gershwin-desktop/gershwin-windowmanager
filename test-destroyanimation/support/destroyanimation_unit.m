/* destroyanimation_unit.m - ARC half of the destroyed-while-animating test.
 *
 * URSCompositingManager.m is ARC and the GNUstep ObjectTesting macros
 * (Testing.h) are not, so this file does everything that needs the class
 * under test and reports plain C values back to destroyanimation.m.
 *
 * Copyright (c) 2026 Simon Peter
 * SPDX-License-Identifier: BSD-2-Clause
 */
#import <Foundation/Foundation.h>
#include "../../WindowManager/URSCompositingManager.m"
#include "destroyanimation_results.h"
#include <xcb/xcb_aux.h>

// An override-redirect window, so a window manager running on the display
// does not frame it.  A nonzero wantedId recreates a window under an id that
// was freed before, the way X hands a freed id to the next window.
static xcb_window_t DACreateWindow(xcb_connection_t *conn, xcb_window_t parent,
                                   xcb_window_t wantedId, XCBRect rect)
{
    xcb_window_t win = wantedId != XCB_NONE ? wantedId : xcb_generate_id(conn);
    uint32_t values[] = { 1 };
    xcb_create_window(conn, XCB_COPY_FROM_PARENT, win, parent,
                      (int16_t)rect.position.x, (int16_t)rect.position.y,
                      (uint16_t)rect.size.width, (uint16_t)rect.size.height, 0,
                      XCB_WINDOW_CLASS_INPUT_OUTPUT, XCB_COPY_FROM_PARENT,
                      XCB_CW_OVERRIDE_REDIRECT, values);
    xcb_map_window(conn, win);
    xcb_aux_sync(conn);
    return win;
}

// What the event handler does for a destroyed window: X unmaps a mapped
// window before it destroys it, and reports both.
static void DADestroy(URSCompositingManager *cm, xcb_connection_t *conn, xcb_window_t win)
{
    xcb_destroy_window(conn, win);
    xcb_aux_sync(conn);
    [cm unmapWindow:win];
    [cm unregisterWindow:win destroyed:YES];
}

static BOOL DAIdle(URSCompositingManager *cm, NSUInteger baseline)
{
    return cm.activeAnimations == baseline && cm.animationTimer == nil;
}

int DARunDestroyTest(DAResults *r)
{
  @autoreleasepool {
    NSString *display = [[[NSProcessInfo processInfo] environment] objectForKey:@"DISPLAY"];
    XCBConnection *connection = [[XCBConnection alloc] initWithDisplay:display
                                                        asWindowManager:NO];
    xcb_screen_t *screen = [[[connection screens] firstObject] screen];
    URSCompositingManager *cm = [URSCompositingManager sharedManager];
    if (!connection || !screen || ![cm initializeWithConnection:connection]) {
        return 0;
    }
    cm.compositingActive = YES;
    r->ready = 1;
    xcb_connection_t *conn = [connection connection];
    xcb_window_t root = screen->root;
    NSUInteger baseline = cm.activeAnimations;
    XCBRect rect = XCBMakeRect(XCBMakePoint(100, 100), XCBMakeSize(300, 200));
    XCBRect icon = XCBMakeRect(XCBMakePoint(600, 700), XCBMakeSize(48, 48));
    __block int completions = 0;

    // The open animation of a window that goes away at once.
    xcb_window_t opening = DACreateWindow(conn, root, XCB_NONE, rect);
    [cm mapWindow:opening];
    [cm animateWindowTransition:opening fromRect:icon toRect:rect duration:0.22
                           fade:YES completion:^{ completions++; }];
    DADestroy(cm, conn, opening);
    r->openRemoved = [cm findCWindow:opening] == nil;
    r->openCompletedOnce = completions == 1;
    r->openIdle = DAIdle(cm, baseline);

    // Its id given to the next window: a window of its own, not the
    // animation of the one before.
    xcb_window_t reused = DACreateWindow(conn, root, opening, rect);
    [cm mapWindow:reused];
    URSCompositeWindow *fresh = [cm findCWindow:reused];
    r->reusedIdIsFresh = fresh != nil && !fresh.animating && fresh.viewable;
    DADestroy(cm, conn, reused);

    // Minimized, and quit before the window reached the Dock.
    completions = 0;
    xcb_window_t minimizing = DACreateWindow(conn, root, XCB_NONE, rect);
    [cm mapWindow:minimizing];
    [cm animateWindowMinimize:minimizing fromRect:rect toRect:icon
                   completion:^{ completions++; }];
    DADestroy(cm, conn, minimizing);
    r->minimizeRemoved = [cm findCWindow:minimizing] == nil;
    r->minimizeCompletedOnce = completions == 1;
    r->minimizeIdle = DAIdle(cm, baseline);

    // An effect playing on the window where it stands.
    completions = 0;
    xcb_window_t effected = DACreateWindow(conn, root, XCB_NONE, rect);
    [cm mapWindow:effected];
    BOOL played = [cm playEffect:[[URSHoldLastFrameEffect alloc] initWithDuration:0.3]
                        onWindow:effected
                      completion:^{ completions++; }];
    DADestroy(cm, conn, effected);
    r->effectRemoved = played && [cm findCWindow:effected] == nil;
    r->effectCompletedOnce = completions == 1;
    r->effectIdle = DAIdle(cm, baseline);

    // A closing window paints from the snapshot taken before it closed, so
    // its animation plays to the end after the window is gone - and only
    // then is the window forgotten.
    completions = 0;
    xcb_window_t closing = DACreateWindow(conn, root, XCB_NONE, rect);
    [cm mapWindow:closing];
    [cm captureCloseSnapshotNowForWindow:closing];
    [cm animateWindowTransition:closing fromRect:rect toRect:icon duration:0.2
                           fade:YES completion:^{ completions++; }];
    DADestroy(cm, conn, closing);
    URSCompositeWindow *closed = [cm findCWindow:closing];
    r->closePlaysOn = closed != nil && closed.animating && completions == 0
        && closed.picture != XCB_NONE;
    [cm finishAnimationForWindow:closed];
    r->closeRemovedAtEnd = [cm findCWindow:closing] == nil;
    r->closeCompletedOnce = completions == 1;
    r->closeIdle = DAIdle(cm, baseline);

    // A new window under the id of one whose close animation still plays.
    completions = 0;
    xcb_window_t closing2 = DACreateWindow(conn, root, XCB_NONE, rect);
    [cm mapWindow:closing2];
    [cm captureCloseSnapshotNowForWindow:closing2];
    [cm animateWindowTransition:closing2 fromRect:rect toRect:icon duration:0.2
                           fade:YES completion:^{ completions++; }];
    DADestroy(cm, conn, closing2);
    URSCompositeWindow *gone = [cm findCWindow:closing2];
    xcb_window_t successor = DACreateWindow(conn, root, closing2, rect);
    [cm mapWindow:successor];
    URSCompositeWindow *next = [cm findCWindow:successor];
    r->successorIsFresh = next != nil && next != gone && !next.animating
        && next.viewable && completions == 1 && DAIdle(cm, baseline);
    DADestroy(cm, conn, successor);

    // A window inside an opening window goes away; the outer window keeps
    // opening.
    completions = 0;
    xcb_window_t parent = DACreateWindow(conn, root, XCB_NONE, rect);
    [cm mapWindow:parent];
    xcb_window_t child = DACreateWindow(conn, parent, XCB_NONE,
                                        XCBMakeRect(XCBMakePoint(10, 10), XCBMakeSize(50, 20)));
    [cm mapWindow:child];
    [cm animateWindowTransition:parent fromRect:icon toRect:rect duration:0.22
                           fade:YES completion:^{ completions++; }];
    DADestroy(cm, conn, child);
    URSCompositeWindow *outer = [cm findCWindow:parent];
    r->parentKeepsAnimating = outer != nil && outer.animating && completions == 0
        && [cm findCWindow:child] == nil;
    [cm finishAnimationForWindow:outer];
    r->parentCompletedOnce = completions == 1 && DAIdle(cm, baseline);
    DADestroy(cm, conn, parent);
    xcb_flush(conn);
  }
  return 1;
}
