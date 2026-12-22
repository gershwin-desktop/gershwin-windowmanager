//
//  URSTitlebarController.m
//  uroswm - Titlebar Interaction Controller
//
//  Handles titlebar button hit-testing, hover state, button press actions
//  (close/minimize/maximize), and resize-during-motion rendering updates.
//

#import "URSTitlebarController.h"
#import "URSZoomPlan.h"
#import "URSProfiler.h"
#import "URSThemeIntegration.h"
#import "URSCompositingManager.h"
#import "URSFocusManager.h"

// Zoom and unzoom take the same time, in both directions.
static const NSTimeInterval URSZoomAnimationDuration = 0.22;

@implementation URSTitlebarController

- (instancetype)initWithConnection:(XCBConnection *)aConnection
{
    self = [super init];
    if (!self) return nil;

    _connection = aConnection;
    _buttonPress = [[URSTitlebarButtonPress alloc] init];

    // Wake the spinner engine when any frame's hidden/shown content starts
    // changing after being idle (see XCBFrame -noteContentChanged).
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(spinnerActivityDetected:)
               name:URSWindowTitleContentChangedNotification
             object:nil];

    return self;
}

#pragma mark - Content-Activity Spinner Engine

- (void)spinnerActivityDetected:(NSNotification *)notification
{
    [self startSpinnerEngineIfNeeded];
}

// One tick advances every active spinner and maps/unmaps spinners as the
// 2-second activity window opens and closes.  Stops itself once nothing has
// been active for a full sweep - no timers while the desktop is quiet.
- (void)spinnerTick:(NSTimer *)timer
{
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL anyActive = NO;

    for (XCBWindow *w in [[self.connection windowsMap] allValues])
    {
        if (![w isKindOfClass:[XCBFrame class]])
            continue;
        XCBFrame *frame = (XCBFrame *)w;
        XCBTitleBar *titlebar = (XCBTitleBar *)[frame childWindowForKey:TitleBar];
        if (!titlebar || ![titlebar isKindOfClass:[XCBTitleBar class]])
            continue;

        // Only roll-up (WindowShade) windows show the activity spinner: a
        // visible window already displays its own content changing, so a
        // titlebar spinner would be redundant noise.  While shaded the client
        // is clipped out and the spinner is the only visible sign of activity.
        // A hover-peek keeps the window rolled-up-equivalent (shown faintly at
        // reduced opacity), so an already-spinning spinner keeps running - but
        // a peek must never start the spinner from cold.
        BOOL active = NO;
        if ([frame shaded] || [frame peeking])
          {
            BOOL spinning = frame.lastContentChange > 0 &&
                            (now - frame.lastContentChange) < 2.0;
            if ([frame peeking])
                active = spinning && frame.peekSpinnerWasActive;
            else
                active = spinning;
            if (active)
                anyActive = YES;
          }

        // Drive the spinner both ways (active AND inactive) so it can fade
        // out after the 2s activity window closes.  Non-shaded windows are
        // always driven inactive so any leftover spinner is cleared.
        [titlebar updateSpinnerForActivity:active];

        // Keep the engine alive while any spinner is still fading out.
        if (!anyActive && ([titlebar spinnerAlpha] > 0.001 || [titlebar spinnerFading]))
            anyActive = YES;
    }

    if (!anyActive)
    {
        [timer invalidate];
        self.spinnerTimer = nil;
    }
}

- (void)startSpinnerEngineIfNeeded
{
    if (self.spinnerTimer)
        return;

    self.spinnerTimer = [NSTimer timerWithTimeInterval:0.1
                                               target:self
                                             selector:@selector(spinnerTick:)
                                             userInfo:nil
                                              repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.spinnerTimer
                              forMode:NSDefaultRunLoopMode];
}

#pragma mark - Button Hit Detection

- (GSThemeTitleBarButton)buttonAtPoint:(NSPoint)point
                          forTitlebar:(XCBTitleBar *)titlebar
{
    XCBRect titlebarRect = [titlebar windowRect];

    XCBFrame *frame = nil;
    if ([[titlebar parentWindow] isKindOfClass:[XCBFrame class]]) {
        frame = (XCBFrame *)[titlebar parentWindow];
    }

    // Utility panels always draw a single fixed-size close square (see
    // URSThemeIntegration renderUtilityTitlebarForTitlebar:), not the
    // theme's normal button layout - hit-test that fixed layout instead
    // of asking the theme, so clicks land where the pixels actually are.
    XCBWindow *clientWindow = frame ? [frame childWindowForKey:ClientWindow] : nil;
    if ([clientWindow isUtilityPanel]) {
        CGFloat h = titlebarRect.size.height;
        NSRect closeFrame = NSMakeRect(0, 0, h, h);
        return NSPointInRect(point, closeFrame) ? GSThemeTitleBarButtonClose
                                                  : GSThemeTitleBarButtonNone;
    }

    NSInteger index = [URSThemeIntegration buttonIndexAtPoint:point
                                                 titlebarSize:NSMakeSize(titlebarRect.size.width,
                                                                         titlebarRect.size.height)
                                                        frame:frame];
    return GSThemeTitleBarButtonForIndex(index);
}

#pragma mark - Double-Click Detection

// True when this press is the second click of a double-click on the same
// titlebar (same frame, close in time, cursor at the same SCREEN position).
// Always updates the tracker.
//
// Wall-clock time is used because X server timestamps cannot be trusted for
// click pacing - XTEST/synthetic input may repeat identical stamps, which
// would turn every click into a double-click.  Distance uses root
// coordinates because event_x/event_y are relative to the titlebar: grabbing
// the same spot twice yields identical relative coordinates even when the
// window (and the cursor) moved far in between, which made two quick
// consecutive window drags look like a double-click.
- (BOOL)isDoubleClickOnTitlebar:(xcb_button_press_event_t *)pressEvent
                          frame:(XCBFrame *)frame
{
    if (!frame) return NO;

    // handleButtonPress issues ALLOW_REPLAY_POINTER for every unconsumed
    // press, so the SAME press is delivered to us twice.  A redelivery
    // carries the identical X timestamp: never treat it as a second click
    // and do not let it corrupt the tracker.
    if (frame == self.lastTitleClickFrame &&
        pressEvent->time == self.lastTitleClickXTime)
        return NO;

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL doubleClick =
        self.lastTitleClickFrame == frame &&
        (now - self.lastTitleClickWallTime) <= 0.4 &&
        abs((int)pressEvent->root_x - (int)self.lastTitleClickRootX) <= 4 &&
        abs((int)pressEvent->root_y - (int)self.lastTitleClickRootY) <= 4;

    self.lastTitleClickWallTime = now;
    self.lastTitleClickXTime = pressEvent->time;
    self.lastTitleClickRootX = pressEvent->root_x;
    self.lastTitleClickRootY = pressEvent->root_y;
    self.lastTitleClickFrame = frame;

    return doubleClick;
}

#pragma mark - Button Press Handling

- (BOOL)handleTitlebarButtonPress:(xcb_button_press_event_t *)pressEvent
{
    @try {
        XCBWindow *window = [self.connection windowForXCBId:pressEvent->event];
        if (!window || ![window isKindOfClass:[XCBTitleBar class]]) {
            return NO;
        }

        XCBTitleBar *titlebar = (XCBTitleBar *)window;

        // Right-click is handled by the tiling menu controller, not here
        if (pressEvent->detail == 3) {
            return NO;
        }

        NSPoint clickPoint = NSMakePoint(pressEvent->event_x, pressEvent->event_y);
        GSThemeTitleBarButton button = [self buttonAtPoint:clickPoint
                                             forTitlebar:titlebar];

        if (button == GSThemeTitleBarButtonNone) {
            // Double-click on the empty titlebar area toggles WindowShade.
            XCBFrame *clickedFrame = nil;
            if ([[titlebar parentWindow] isKindOfClass:[XCBFrame class]]) {
                clickedFrame = (XCBFrame *)[titlebar parentWindow];
            }
            if (pressEvent->detail == 1 &&
                [self isDoubleClickOnTitlebar:pressEvent frame:clickedFrame]) {
                xcb_allow_events([self.connection connection],
                                 XCB_ALLOW_ASYNC_POINTER, pressEvent->time);
                [titlebar ungrabPointer];
                self.connection.dragState = NO;
                self.connection.resizeState = NO;

                [clickedFrame toggleShade];

                [self.connection flush];
                return YES;
            }
            return NO;
        }

        // Release the implicit grab
        xcb_allow_events([self.connection connection],
                         XCB_ALLOW_ASYNC_POINTER, pressEvent->time);

        XCBFrame *frame = (XCBFrame *)[titlebar parentWindow];
        if (!frame || ![frame isKindOfClass:[XCBFrame class]]) {
            NSLog(@"GSTheme: Could not find frame for titlebar button action");
            return NO;
        }

        // The wheel over a button does not press it.
        if (pressEvent->detail > 3) {
            return YES;
        }
        // A second mouse button while one is held changes nothing.
        if (![self.buttonPress beginOnTitlebar:[titlebar window]
                                        button:GSThemeTitleBarButtonIndex(button)
                                   mouseButton:pressEvent->detail]) {
            return YES;
        }
        // The pointer may leave the title bar while the button is held; the
        // grab keeps its motion and the release coming here.
        [titlebar grabPointer];
        self.connection.dragState = NO;
        self.connection.resizeState = NO;
        [self showButtonPressOnTitlebar:titlebar];
        return YES;

    } @catch (NSException *exception) {
        NSLog(@"Exception handling titlebar button press: %@", exception.reason);
        return NO;
    }
}

- (void)showButtonPressOnTitlebar:(XCBTitleBar *)titlebar
{
    xcb_window_t titlebarId = [titlebar window];
    NSInteger pressed = [self.buttonPress pressedButtonForTitlebar:titlebarId];

    // Outside the held button nothing on this title bar looks hovered either:
    // the pointer is only where it is because the button is still down.
    [URSThemeIntegration setPressedTitlebar:titlebarId buttonIndex:pressed];
    [URSThemeIntegration setHoveredTitlebar:titlebarId buttonIndex:pressed];
    [self redrawTitlebar:titlebar inFrame:(XCBFrame *)[titlebar parentWindow]];
}

// The button under a point in a title bar's own coordinates, -1 for none.
- (NSInteger)buttonIndexAtX:(int16_t)x y:(int16_t)y onTitlebar:(XCBTitleBar *)titlebar
{
    return GSThemeTitleBarButtonIndex([self buttonAtPoint:NSMakePoint(x, y)
                                              forTitlebar:titlebar]);
}

- (XCBTitleBar *)pressedTitlebar
{
    XCBWindow *window = [self.connection windowForXCBId:[self.buttonPress titlebar]];

    if (![window isKindOfClass:[XCBTitleBar class]] ||
        ![[window parentWindow] isKindOfClass:[XCBFrame class]]) {
        return nil;
    }
    return (XCBTitleBar *)window;
}

- (BOOL)handleButtonPressMotion:(xcb_motion_notify_event_t *)motionEvent
{
    if (![self.buttonPress tracking]) {
        return NO;
    }
    XCBTitleBar *titlebar = [self pressedTitlebar];
    if (!titlebar) {
        [self.buttonPress cancel];
        [URSThemeIntegration clearPressedState];
        return YES;
    }
    // The grab is on the title bar, so its own coordinates come with the
    // event; anywhere else counts as outside.
    NSInteger under = (motionEvent->event == [titlebar window])
        ? [self buttonIndexAtX:motionEvent->event_x y:motionEvent->event_y onTitlebar:titlebar]
        : -1;
    if ([self.buttonPress pointerOverButton:under]) {
        [self showButtonPressOnTitlebar:titlebar];
    }
    return YES;
}

- (BOOL)handleTitlebarButtonRelease:(xcb_button_release_event_t *)releaseEvent
{
    if (![self.buttonPress tracking]) {
        return NO;
    }
    XCBTitleBar *titlebar = [self pressedTitlebar];
    NSInteger under = -1;
    if (titlebar && releaseEvent->event == [titlebar window]) {
        under = [self buttonIndexAtX:releaseEvent->event_x
                                   y:releaseEvent->event_y
                          onTitlebar:titlebar];
    }
    NSInteger perform = [self.buttonPress releaseOverButton:under
                                                mouseButton:releaseEvent->detail];
    if ([self.buttonPress tracking]) {
        // Another mouse button came up; the held one still decides.
        return YES;
    }
    [URSThemeIntegration clearPressedState];
    if (!titlebar) {
        return YES;
    }
    [titlebar ungrabPointer];
    [URSThemeIntegration setHoveredTitlebar:[titlebar window] buttonIndex:under];
    [self redrawTitlebar:titlebar inFrame:(XCBFrame *)[titlebar parentWindow]];
    if (perform >= 0) {
        [self performButton:GSThemeTitleBarButtonForIndex(perform) onTitlebar:titlebar];
    }
    return YES;
}

- (void)performButton:(GSThemeTitleBarButton)button onTitlebar:(XCBTitleBar *)titlebar
{
    @try {
        XCBFrame *frame = (XCBFrame *)[titlebar parentWindow];
        XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];

        switch (button) {
            case GSThemeTitleBarButtonClose:
                // Not marked as going until it is destroyed: an application
                // that asks to save and is told Cancel keeps the window, and
                // a frame marked as going is left out of Alt-Tab and the
                // overview for good.
                [clientWindow close];
                break;

            case GSThemeTitleBarButtonMiniaturize:
                [frame minimize];
                break;

            case GSThemeTitleBarButtonZoom:
                [self handleZoomForFrame:frame
                                titlebar:titlebar
                            clientWindow:clientWindow];
                break;

            default:
                return;
        }

        // Clean up grab/drag state
        self.connection.dragState = NO;
        self.connection.resizeState = NO;

        [self.connection flush];

    } @catch (NSException *exception) {
        NSLog(@"Exception performing titlebar button: %@", exception.reason);
    }
}

- (void)handleZoomForFrame:(XCBFrame *)frame
                  titlebar:(XCBTitleBar *)titlebar
              clientWindow:(XCBWindow *)clientWindow
{
    XCBRect startRect = [frame windowRect];

    URSZoomAction action = URSZoomActionForWindow(
        [frame isMaximized], clientWindow != nil && [clientWindow zoomsItself]);
    if (action == URSZoomActionAskClient) {
        // The application picks the zoomed size and resizes the window
        // itself; the window manager follows its configure requests.
        [clientWindow askClientToZoom];
        return;
    }

    if (action == URSZoomActionRestore) {
        XCBRect restoredRect = [frame oldRect];

        /* The window still shows its maximized content while it shrinks, so
         * the compositor scales that picture down and the real geometry
         * follows when the animation is over.  Resizing first left the
         * compositor with a picture already at the restored size, which it
         * never scales up: the window snapped to its final size in the very
         * first frame and only slid into place. */
        if (self.compositingManager &&
            [self.compositingManager compositingActive] &&
            [self.compositingManager respondsToSelector:
                @selector(animateWindowShrink:fromRect:toRect:duration:completion:)]) {
            [self.compositingManager animateWindowShrink:[frame window]
                                                fromRect:startRect
                                                  toRect:restoredRect
                                                duration:URSZoomAnimationDuration
                                              completion:^{
                [self applyZoomRect:restoredRect
                            toFrame:frame
                           titlebar:titlebar
                       clientWindow:clientWindow
                          maximized:NO];
            }];
            return;
        }

        [self applyZoomRect:restoredRect
                    toFrame:frame
                   titlebar:titlebar
               clientWindow:clientWindow
                  maximized:NO];
        return;
    }

    [frame setOldRect:startRect];
    [titlebar setOldRect:[titlebar windowRect]];
    if (clientWindow) {
        [clientWindow setOldRect:[clientWindow windowRect]];
    }

    /* Maximized fills the monitor the window is on, not the whole screen
     * across every monitor. */
    NSRect workarea = [self.workareaManager usableRectForRect:
        NSMakeRect(startRect.position.x, startRect.position.y,
                   startRect.size.width, startRect.size.height)];
    XCBRect targetRect = XCBMakeRect(
        XCBMakePoint((int32_t)workarea.origin.x,
                     (int32_t)workarea.origin.y),
        XCBMakeSize((uint32_t)workarea.size.width,
                    (uint32_t)workarea.size.height));

    /* Growing works the other way round: the window is made maximized first
     * and the compositor scales that picture down to the small rect it
     * starts from. */
    [self applyZoomRect:targetRect
                toFrame:frame
               titlebar:titlebar
           clientWindow:clientWindow
              maximized:YES];

    [self animateTransition:frame
                   fromRect:startRect
                     toRect:[frame windowRect]];
}

// The window at its new size, with the titlebar drawn for it.
- (void)applyZoomRect:(XCBRect)rect
              toFrame:(XCBFrame *)frame
             titlebar:(XCBTitleBar *)titlebar
         clientWindow:(XCBWindow *)clientWindow
            maximized:(BOOL)maximized
{
    // A zoom ends after its animation, by which time the window may be gone.
    if (![self.connection stillManages:frame]) {
        return;
    }
    [frame programmaticResizeToRect:rect];
    [frame setIsMaximized:maximized];

    [titlebar destroyPixmap];
    [titlebar createPixmap];

    BOOL isActive = [self titlebarIsActiveForFrame:frame clientWindow:clientWindow];
    [URSThemeIntegration renderGSThemeToWindow:frame
                                         frame:frame
                                         title:[titlebar windowTitle]
                                        active:isActive];

    [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];
    [titlebar drawArea:[titlebar windowRect]];

    [frame updateAllResizeZonePositions];
    [frame applyRoundedCornersShapeMask];
}

- (void)applyFrameRect:(XCBRect)rect toFrame:(XCBFrame *)frame
{
    XCBWindow *titlebarWindow = [frame childWindowForKey:TitleBar];
    if (![titlebarWindow isKindOfClass:[XCBTitleBar class]]) return;
    [self applyZoomRect:rect
                toFrame:frame
               titlebar:(XCBTitleBar *)titlebarWindow
           clientWindow:[frame childWindowForKey:ClientWindow]
              maximized:[frame isMaximized]];
}

- (BOOL)titlebarIsActiveForFrame:(XCBFrame *)frame clientWindow:(XCBWindow *)clientWindow
{
    if (!self.focusManager || self.focusManager.lastFocusedWindowId == XCB_NONE) {
        return NO;
    }
    return (clientWindow != nil &&
            [clientWindow window] == self.focusManager.lastFocusedWindowId);
}

- (void)animateTransition:(XCBFrame *)frame
                 fromRect:(XCBRect)startRect
                   toRect:(XCBRect)endRect
{
    if (self.compositingManager &&
        [self.compositingManager compositingActive] &&
        [self.compositingManager respondsToSelector:
            @selector(animateWindowTransition:fromRect:toRect:duration:fade:)]) {
        [self.compositingManager animateWindowTransition:[frame window]
                                               fromRect:startRect
                                                 toRect:endRect
                                               duration:URSZoomAnimationDuration
                                                   fade:NO];
    }
}

#pragma mark - Hover Handling

- (void)handleHoverDuringMotion:(xcb_motion_notify_event_t *)motionEvent
{
    URS_PROFILE_BEGIN(titlebarHover);
    @try {
        if ([self.connection dragState] || [self.connection resizeState]) {
            return;
        }

        XCBWindow *window = [self.connection windowForXCBId:motionEvent->event];
        if (!window) return;

        if (![window isKindOfClass:[XCBTitleBar class]]) {
            if ([URSThemeIntegration hoveredTitlebarWindow] != 0) {
                xcb_window_t prevTitlebar =
                    [URSThemeIntegration hoveredTitlebarWindow];
                [URSThemeIntegration clearHoverState];
                [self redrawTitlebarById:prevTitlebar];
            }
            return;
        }

        XCBTitleBar *titlebar = (XCBTitleBar *)window;
        xcb_window_t titlebarId = [titlebar window];
        XCBFrame *frame = (XCBFrame *)[titlebar parentWindow];
        if (!frame) return;

        // Reset cursor to normal arrow when over titlebar
        if (![[frame cursor] leftPointerSelected]) {
            [frame showLeftPointerCursor];
        }

        XCBRect frameRect = [frame windowRect];
        XCBRect titlebarRect = [titlebar windowRect];
        NSSize titlebarSize = NSMakeSize(frameRect.size.width, titlebarRect.size.height);

        XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];
        NSInteger newButtonIndex;
        if ([clientWindow isUtilityPanel]) {
            // The compact utility titlebar always draws a single fixed
            // close square (see renderUtilityTitlebarForTitlebar:), not the
            // theme's normal button layout - compute hover the same fixed
            // way so the highlight lines up with the pixels actually drawn.
            CGFloat h = titlebarRect.size.height;
            NSRect closeFrame = NSMakeRect(0, 0, h, h);
            newButtonIndex = NSPointInRect(NSMakePoint(motionEvent->event_x,
                                                        motionEvent->event_y),
                                            closeFrame) ? 0 : -1;
        } else {
            newButtonIndex =
                [URSThemeIntegration buttonIndexAtPoint:NSMakePoint(motionEvent->event_x,
                                                                    motionEvent->event_y)
                                           titlebarSize:titlebarSize
                                                  frame:frame];
        }

        xcb_window_t prevTitlebar = [URSThemeIntegration hoveredTitlebarWindow];
        NSInteger prevButtonIndex = [URSThemeIntegration hoveredButtonIndex];

        if (titlebarId != prevTitlebar || newButtonIndex != prevButtonIndex) {
            [URSThemeIntegration setHoveredTitlebar:titlebarId
                                        buttonIndex:newButtonIndex];

            [self redrawTitlebar:titlebar inFrame:frame];

            if (prevTitlebar != 0 && prevTitlebar != titlebarId) {
                [self redrawTitlebarById:prevTitlebar];
            }
        }

    } @catch (NSException *exception) {
        // Silently ignore exceptions during hover handling
    }
    URS_PROFILE_END(titlebarHover);
}

- (void)handleTitlebarLeave:(xcb_leave_notify_event_t *)leaveEvent
{
    @try {
        xcb_window_t leavingWindow = leaveEvent->event;
        xcb_window_t hoveredTitlebar =
            [URSThemeIntegration hoveredTitlebarWindow];

        if (leavingWindow == hoveredTitlebar && hoveredTitlebar != 0) {
            [URSThemeIntegration clearHoverState];
            [self redrawTitlebarById:leavingWindow];
        }
    } @catch (NSException *exception) {
        // Silently ignore
    }
}

#pragma mark - Titlebar Redraw

- (void)redrawTitlebar:(XCBTitleBar *)titlebar inFrame:(XCBFrame *)frame
{
    if (!titlebar || !frame) return;

    XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];
    NSString *title = [titlebar windowTitle];

    // Determine active state from the focus manager, not from stacking order.
    // Stacking order (isAbove) can differ from keyboard focus; the titlebar
    // MUST always reflect which window actually has keyboard input.
    BOOL isActive = NO;
    if (self.focusManager) {
        xcb_window_t focusedClientId = self.focusManager.lastFocusedWindowId;
        if (focusedClientId != XCB_NONE && clientWindow) {
            isActive = ([clientWindow window] == focusedClientId);
        }
    }
    // Fallback to isAbove if no focus manager is available (should not happen)
    if (!self.focusManager) {
        isActive = [titlebar isAbove];
    }

    [URSThemeIntegration renderGSThemeToWindow:clientWindow
                                         frame:frame
                                         title:title
                                        active:isActive];

    XCBRect rect = [titlebar windowRect];
    [titlebar drawArea:rect];
    [self.connection flush];

    // Repaint every frame's extents — any titlebar change (hover, active
    // state, etc.) affects that titlebar's appearance.  Window pictures are
    // live views of their drawables, so no snapshot invalidation is needed;
    // invalidateWindowPixmap just schedules each frame for repaint.
    if (self.compositingManager && [self.compositingManager compositingActive]) {
        NSDictionary *allWindows = [self.connection windowsMap];
        for (NSString *wid in allWindows) {
            XCBWindow *win = [allWindows objectForKey:wid];
            if (win && [win isKindOfClass:[XCBFrame class]]) {
                [self.compositingManager invalidateWindowPixmap:[win window]];
            }
        }
        [self.compositingManager performRepairNow];
    }
}

- (void)redrawTitlebarById:(xcb_window_t)titlebarId
{
    @try {
        XCBWindow *window = [self.connection windowForXCBId:titlebarId];
        if (!window || ![window isKindOfClass:[XCBTitleBar class]]) return;
        XCBTitleBar *titlebar = (XCBTitleBar *)window;
        XCBFrame *frame = (XCBFrame *)[titlebar parentWindow];
        [self redrawTitlebar:titlebar inFrame:frame];
    } @catch (NSException *exception) {
        // Silently ignore
    }
}

- (void)rerenderTitlebarForFrame:(XCBFrame *)frame active:(BOOL)isActive
{
    if (!frame) return;

    @try {
        XCBWindow *titlebarWindow = [frame childWindowForKey:TitleBar];
        if (!titlebarWindow ||
            ![titlebarWindow isKindOfClass:[XCBTitleBar class]]) {
            return;
        }
        XCBTitleBar *titlebar = (XCBTitleBar *)titlebarWindow;

        [URSThemeIntegration renderGSThemeToWindow:frame
                                             frame:frame
                                             title:[titlebar windowTitle]
                                            active:isActive];

        [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];
        [titlebar drawArea:[titlebar windowRect]];
        [self.connection flush];

        // Repaint every frame's extents — active state changes affect each
        // titlebar's appearance.  Window pictures are live views, so no
        // snapshot invalidation is needed; invalidateWindowPixmap just
        // schedules each frame for repaint.
        if (self.compositingManager && [self.compositingManager compositingActive]) {
            NSDictionary *allWindows = [self.connection windowsMap];
            for (NSString *wid in allWindows) {
                XCBWindow *win = [allWindows objectForKey:wid];
                if (win && [win isKindOfClass:[XCBFrame class]]) {
                    [self.compositingManager invalidateWindowPixmap:[win window]];
                }
            }
            [self.compositingManager performRepairNow];
        }

    } @catch (NSException *exception) {
        NSLog(@"Exception in rerenderTitlebarForFrame: %@", exception.reason);
    }
}

#pragma mark - Resize Rendering

- (void)handleResizeDuringMotion:(xcb_motion_notify_event_t *)motionEvent
{
    URS_PROFILE_BEGIN(titlebarResize);
    @try {
        XCBWindow *window = [self.connection windowForXCBId:motionEvent->event];
        if (!window) return;

        XCBFrame *frame = nil;
        if ([window isKindOfClass:[XCBFrame class]]) {
            frame = (XCBFrame *)window;
        }
        if (!frame) return;

        XCBWindow *titlebarWindow = [frame childWindowForKey:TitleBar];
        if (!titlebarWindow ||
            ![titlebarWindow isKindOfClass:[XCBTitleBar class]]) {
            return;
        }
        XCBTitleBar *titlebar = (XCBTitleBar *)titlebarWindow;

        XCBRect titlebarRect = [titlebar windowRect];
        XCBSize pixmapSize = [titlebar pixmapSize];

        if (pixmapSize.width != titlebarRect.size.width) {
            xcb_pixmap_t oldPixmap = [titlebar pixmap];
            xcb_pixmap_t oldDPixmap = [titlebar dPixmap];

            [titlebar createPixmap];

            XCBWindow *resizeClient = [frame childWindowForKey:ClientWindow];
            BOOL resizeIsActive = [self titlebarIsActiveForFrame:frame
                                                    clientWindow:resizeClient];
            [URSThemeIntegration renderGSThemeToWindow:frame
                                                 frame:frame
                                                 title:[titlebar windowTitle]
                                                active:resizeIsActive];

            [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];

            if (oldPixmap != 0) {
                xcb_free_pixmap([self.connection connection], oldPixmap);
            }
            if (oldDPixmap != 0) {
                xcb_free_pixmap([self.connection connection], oldDPixmap);
            }

            [titlebar drawArea:titlebarRect];

            if (self.compositingManager &&
                [self.compositingManager compositingActive]) {
                [self.compositingManager updateWindow:[frame window]];
            }
        } else {
            [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];
            [titlebar drawArea:titlebarRect];
        }
    } @catch (NSException *exception) {
        // Silently ignore exceptions during resize motion
    }
    URS_PROFILE_END(titlebarResize);
}

- (void)handleResizeComplete:(xcb_button_release_event_t *)releaseEvent
{
    @try {
        XCBWindow *window = [self.connection windowForXCBId:releaseEvent->event];
        if (!window) return;

        XCBFrame *frame = nil;
        if ([window isKindOfClass:[XCBFrame class]]) {
            frame = (XCBFrame *)window;
        } else if ([window parentWindow] &&
                   [[window parentWindow] isKindOfClass:[XCBFrame class]]) {
            frame = (XCBFrame *)[window parentWindow];
        }
        if (!frame) return;

        XCBWindow *titlebarWindow = [frame childWindowForKey:TitleBar];
        if (!titlebarWindow ||
            ![titlebarWindow isKindOfClass:[XCBTitleBar class]]) {
            return;
        }
        XCBTitleBar *titlebar = (XCBTitleBar *)titlebarWindow;

        XCBRect titlebarRect = [titlebar windowRect];
        XCBSize pixmapSize = [titlebar pixmapSize];

        if (pixmapSize.width != titlebarRect.size.width ||
            pixmapSize.height != titlebarRect.size.height) {
            [titlebar destroyPixmap];
            [titlebar createPixmap];

            XCBWindow *resizeClient = [frame childWindowForKey:ClientWindow];
            BOOL resizeIsActive = [self titlebarIsActiveForFrame:frame
                                                    clientWindow:resizeClient];
            [URSThemeIntegration renderGSThemeToWindow:frame
                                                 frame:frame
                                                 title:[titlebar windowTitle]
                                                active:resizeIsActive];

            [titlebar putWindowBackgroundWithPixmap:[titlebar pixmap]];
            [titlebar drawArea:[titlebar windowRect]];
            [self.connection flush];

            if (self.compositingManager &&
                [self.compositingManager compositingActive]) {
                [self.compositingManager updateWindow:[frame window]];
                [self.compositingManager damageScreen];
                [self.compositingManager performRepairNow];
            }
        }
    } @catch (NSException *exception) {
        NSLog(@"Exception in handleResizeComplete: %@", exception.reason);
    }
}

@end
