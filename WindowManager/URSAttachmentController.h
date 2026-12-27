/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>
#import "URSAttachmentSlideEffect.h"

@class XCBConnection;
@class XCBFrame;
@class URSCompositingManager;
@class URSAttachmentRegistry;

// Windows that are shown in another window's place without a frame of their
// own (the terminal on the back of a turned window).
@protocol URSAttachmentHosting <NSObject>
// The client whose frame shows window in its place right now, or XCB_NONE.
- (xcb_window_t)clientShowingWindow:(xcb_window_t)window;
@end

// Windows that hang from a decorated parent window instead of being framed
// themselves: sheets and drawers.  A client marks such a window with its
// ICCCM WM_WINDOW_ROLE (see URSWindowRole) and names the parent in
// WM_TRANSIENT_FOR.  The window is never framed; it is placed against its
// parent, moves and resizes along with it, keeps its place in the stacking
// order next to it, is hidden with it, and slides out from under it when
// shown and back when dismissed.  Subclasses say where it goes.
//
// Placement and stacking work with or without compositing; the slide needs
// the compositor.
@interface URSAttachmentController : NSObject

@property (weak, nonatomic) URSCompositingManager *compositingManager;
// A window that names an unframed parent shown in a client's place hangs
// from that client's frame instead, kept directly above the parent it
// named: a sheet of the terminal on a window's back hangs from the window.
@property (weak, nonatomic) id<URSAttachmentHosting> host;

- (instancetype)initWithConnection:(XCBConnection *)connection;

// The WM_WINDOW_ROLE this controller attaches.
@property (readonly, nonatomic) NSString *role;
// YES when a newly shown window of this kind is what the user answers
// next, so it gets the focus (a sheet, not a drawer).
@property (readonly, nonatomic) BOOL focusesOnMap;

// YES when the window has been attached, placed and mapped; the map
// request must then not be handled any further.
- (BOOL)handleMapRequest:(xcb_map_request_event_t *)event;
// YES when the window carries this controller's role and a parent (whether
// or not it can be attached to it).
- (BOOL)isAttachedKind:(xcb_window_t)window;
// For a window already mapped when the window manager starts: YES when it
// has been attached to its (by then decorated) parent and must not be
// framed.
- (BOOL)adoptMappedWindow:(xcb_window_t)window;
// Before any window is adopted: notes where the parent of a window of this
// kind is, so that the window keeps its place relative to the parent even
// when adopting moves the parent.
- (void)rememberParentBeforeAdoptionOfWindow:(xcb_window_t)window;
// The client an attached window hangs from, or XCB_NONE.
- (xcb_window_t)parentOfWindow:(xcb_window_t)window;
// The attached windows hanging from a frame or its client.
- (NSArray<NSNumber *> *)attachedWindowsOfWindow:(xcb_window_t)window;
// YES when an attached window hangs from the client, or names it as the
// parent it hangs from through the host.
- (BOOL)hasAttachedWindowNamingWindow:(xcb_window_t)window;
// The unframed window an attached window named as its parent when it hangs
// from the client that window is shown for, or XCB_NONE.
- (xcb_window_t)namedParentOfWindow:(xcb_window_t)window;
// YES when the window, a client or its frame, has an attached window that
// takes its input, which has then been given the focus.
- (BOOL)passFocusToAttachedWindowOfWindow:(xcb_window_t)window;

// YES when the window is attached; its position is not the client's to set.
- (BOOL)handleConfigureRequest:(xcb_configure_request_event_t *)event;

// The frame was moved or resized by the window manager itself (a drag, an
// interactive resize): its attached windows go along at once, in the same
// batch of requests and before the compositor paints, instead of one
// round trip later on the ConfigureNotify.
- (void)followFrame:(XCBFrame *)frame;

// Also for parents: a restored parent brings its hidden windows back.
- (void)windowMapped:(xcb_window_t)window;
// Call before the compositor learns of the unmap: the slide back starts
// while it still has the window's picture.  Also for parents: a minimised
// parent hides its attached windows.
- (void)windowWillUnmap:(xcb_window_t)window;
- (void)windowDestroyed:(xcb_window_t)window;
- (void)windowConfigured:(xcb_configure_notify_event_t *)event;

// What a subclass decides; the base class does not attach anything by
// itself.  Rects are root pixels, y down; parentFrame is the parent's
// frame, parentContent its client window.

@property (readonly, nonatomic) URSAttachmentRegistry *registry;

// A parent can have only one (a sheet) rather than several (drawers).
- (BOOL)attachesExclusively;
// Directly above the parent's frame (a sheet over the content) or directly
// below it (a drawer behind the parent's edge).
- (BOOL)stacksAboveParent;
// The same for one window, for a kind that changes sides (a flip side goes
// above its parent while the parent shows its back); stacksAboveParent by
// default.
- (BOOL)stacksAboveParentForWindow:(xcb_window_t)window;
// YES when it stops the whole application, so that the application's palettes
// must not cover it either (a sheet); NO by default.
- (BOOL)coversPalettes;
// A focus the parent gets belongs to its attached window (a sheet).
- (BOOL)takesParentFocus;
// The same for one window; takesParentFocus by default.
- (BOOL)takesParentFocusOfWindow:(xcb_window_t)window;
// YES (the default) when the window slides out from under its parent when
// shown and back when dismissed; NO for one that is never seen as itself.
- (BOOL)slidesWindow:(xcb_window_t)window;
// The window has been attached to its parent and is about to be placed and
// mapped.
- (void)willShowAttachedWindow:(xcb_window_t)window parent:(xcb_window_t)parent;
// The way the window comes out of its parent.
- (URSAttachmentEdge)slideEdgeOfWindow:(xcb_window_t)window;

// Called before the window is attached, with the rect its client gave it:
// NO when it cannot hang from this parent and is shown as an ordinary
// window.
- (BOOL)prepareAttachmentOfWindow:(xcb_window_t)window
                             rect:(NSRect)rect
                      parentFrame:(NSRect)parentFrame
                    parentContent:(NSRect)parentContent;
// The size an attached window asks for in a configure request, given its
// current one; what the window manager does not take from the client is
// left as it is.
- (NSSize)sizeOfWindow:(xcb_window_t)window
            forRequest:(xcb_configure_request_event_t *)event
           currentSize:(NSSize)size;
- (NSRect)rectForWindow:(xcb_window_t)window
                   size:(NSSize)size
            parentFrame:(NSRect)parentFrame
          parentContent:(NSRect)parentContent
                 screen:(NSRect)screen;
// The window is no longer attached.
- (void)forgetAttachmentOfWindow:(xcb_window_t)window;

// For subclasses.
@property (readonly, nonatomic) XCBConnection *connection;
- (XCBFrame *)frameOfClient:(xcb_window_t)client;
// The client a window names in WM_TRANSIENT_FOR when it carries this
// controller's role, or XCB_NONE.
- (xcb_window_t)markedParentOfWindow:(xcb_window_t)window;
// Attaches, places and maps a window that carries the role only after its
// map request was seen; NO when it cannot hang from its parent.
- (BOOL)attachMarkedWindow:(xcb_window_t)window;
// Puts an attached window where it belongs now, also in the stacking order.
- (void)placeWindow:(xcb_window_t)window;
// Gives the parent the focus if the attached window had it.
- (void)returnFocusFromWindow:(xcb_window_t)window toParent:(xcb_window_t)parent;
// The window stops hanging from its parent and is left as it is, mapped
// where it is, for the caller to show some other way.
- (void)releaseAttachedWindow:(xcb_window_t)window;
// YES when the window carries this controller's role but names no parent.
- (BOOL)carriesRoleWithoutParent:(xcb_window_t)window;
// The parent's frame and client window and the attached window's own
// rect, root pixels, y down; NO when the parent is not shown.
- (BOOL)getParentFrame:(NSRect *)parentFrame
         parentContent:(NSRect *)parentContent
            windowRect:(NSRect *)windowRect
             forWindow:(xcb_window_t)window
                parent:(xcb_window_t)parent;
// Reads the window's _WM_SHAPE_PATH again and gives it to the compositor
// (a popover whose arrow moved).
- (void)applyOutlineOfWindow:(xcb_window_t)window;

@end
