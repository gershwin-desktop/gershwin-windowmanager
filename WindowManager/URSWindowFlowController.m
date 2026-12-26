/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSWindowFlowController.h"
#import "URSFlowLayout.h"
#import "URSDeckLayout.h"
#import "URSOverviewTitleLabel.h"
#import "URSPresentationTransition.h"
#import "URSScreenWindow.h"
#import "URSCompositingManager.h"
#import "URSWindowSwitcher.h"
#import "URSOutputScales.h"
#import "XCBConnection.h"
#import "XCBScreen.h"
#import "XCBFrame.h"

// As long as the window overview takes, so both modes feel alike.
static const NSTimeInterval URSFlowTransitionDuration = 0.3;
static const NSTimeInterval URSFlowSlideDuration = 0.25;
// The deck's step is the one of the reference animation.
static const NSTimeInterval URSDeckSlideDuration = 0.55;
static const double URSFlowBackdropDimming = 0.6;
// The room the title label needs under the bottom edge of a slot, in points.
static const CGFloat URSFlowTitleBottomMargin = 24.0;

@interface URSFlowItem : URSScreenWindow
@property (assign, nonatomic) NSUInteger index;
@end

@implementation URSFlowItem
@end

@interface URSWindowFlowController ()
@property (weak, nonatomic) XCBConnection *connection;
@property (weak, nonatomic) URSWindowSwitcher *windowSwitcher;
// Items in row order while the flow is shown or closing, else nil.
@property (strong, nonatomic) NSArray *items;
@property (strong, nonatomic) NSDictionary *itemsByFrame;
@property (strong, nonatomic) NSSet *fadedWindows;
@property (assign, nonatomic) NSUInteger selectedIndex;
@property (assign, nonatomic) BOOL shown;
// The geometry of the style the Alt-Tab was started with (URSFlowLayout or
// URSDeckLayout); a style changed meanwhile applies from the next Alt-Tab.
@property (assign, nonatomic) Class layout;
// From the windows' places (0) to the row (1).
@property (strong, nonatomic) URSPresentationTransition *transition;
// The row position: the index of the item in the middle, between two
// indexes while the row slides.
@property (strong, nonatomic) URSPresentationTransition *slide;
@property (strong, nonatomic) URSOverviewTitleLabel *titleLabel;
@end

@implementation URSWindowFlowController

- (instancetype)initWithConnection:(XCBConnection *)connection
                    windowSwitcher:(URSWindowSwitcher *)windowSwitcher {
    self = [super init];
    if (self) {
        _connection = connection;
        _windowSwitcher = windowSwitcher;
        _transition = [[URSPresentationTransition alloc] initWithDuration:URSFlowTransitionDuration
                                                                   target:self
                                                             closedAction:@selector(transitionClosed:)];
        // Reaching position 0 is not an end of anything.
        _slide = [[URSPresentationTransition alloc] initWithDuration:URSFlowSlideDuration
                                                              target:nil
                                                        closedAction:NULL];
    }
    return self;
}

- (void)setCompositingManager:(URSCompositingManager *)compositingManager {
    _compositingManager = compositingManager;
    self.transition.compositingManager = compositingManager;
    self.slide.compositingManager = compositingManager;
}

// The switcher belongs on the primary monitor, where the Menu bar and new
// windows are: its row fits the usable part of it, so it never reaches onto
// another monitor, and the windows of the other monitors come into the row
// while they stay where they are.  Without known monitors the screen is one.
- (NSRect)screenArea {
    id<XCBMonitorAreas> areas = self.connection.monitorAreas;
    if (areas) {
        return [areas usableRectOfPrimaryMonitor];
    }
    XCBScreen *screen = [[self.connection screens] objectAtIndex:0];
    return NSMakeRect(0, 0, [screen width], [screen height]);
}

- (NSRect)presentationArea {
    id<XCBMonitorAreas> areas = self.connection.monitorAreas;
    if (areas) {
        return [areas primaryMonitorRect];
    }
    XCBScreen *screen = [[self.connection screens] objectAtIndex:0];
    return NSMakeRect(0, 0, [screen width], [screen height]);
}

#pragma mark - Showing

- (BOOL)isShown {
    return self.shown;
}

- (XCBWindow *)showFrames:(NSArray *)frames selectedIndex:(NSUInteger)index {
    if (![self.compositingManager compositingActive]) {
        return nil;
    }
    NSMutableDictionary *onScreen = [NSMutableDictionary dictionary];
    for (URSFlowItem *item in [URSFlowItem windowsOnScreenOfConnection:self.connection
                                                        windowSwitcher:self.windowSwitcher]) {
        onScreen[@([item.frame window])] = item;
    }
    // Minimized windows have no picture to fly; the row holds the others in
    // the switcher's order, and the choice starts at the first of them from
    // the switcher's choice on.
    NSMutableArray *items = [NSMutableArray array];
    NSUInteger selected = NSNotFound;
    for (NSUInteger i = 0; i < [frames count]; i++) {
        XCBWindow *frame = [frames objectAtIndex:i];
        URSFlowItem *item = onScreen[@([frame window])];
        if (!item) {
            continue;
        }
        item.index = [items count];
        if (selected == NSNotFound && i >= index) {
            selected = item.index;
        }
        [items addObject:item];
    }
    if ([items count] < 2) {
        return nil;
    }
    if (selected == NSNotFound) {
        selected = 0;
    }

    NSMutableDictionary *byFrame = [NSMutableDictionary dictionary];
    for (URSFlowItem *item in items) {
        byFrame[@([item.frame window])] = item;
    }
    BOOL wasClosing = self.items != nil;
    if (!wasClosing) {
        BOOL deck = [URSWindowSwitcher deckStyleSelected];
        self.layout = deck ? [URSDeckLayout class] : [URSFlowLayout class];
        self.slide.duration = deck ? URSDeckSlideDuration : URSFlowSlideDuration;
    }
    self.items = items;
    self.itemsByFrame = byFrame;
    NSMutableSet *faded = [[URSScreenWindow dockWindowsOfConnection:self.connection] mutableCopy];
    [faded unionSet:[URSScreenWindow utilityPanelsOfConnection:self.connection]];
    self.fadedWindows = faded;
    self.selectedIndex = selected;
    self.shown = YES;
    [self.slide jumpTo:(double)selected];
    if (!wasClosing) {
        [self.compositingManager setPresentation:self];
    }
    [self.transition runTo:1.0];
    [self showTitle];
    URSFlowItem *chosen = [items objectAtIndex:selected];
    return chosen.frame;
}

- (XCBWindow *)moveSelectionBy:(NSInteger)step {
    if (!self.shown) {
        return nil;
    }
    self.selectedIndex = [self.layout indexFrom:self.selectedIndex step:step count:[self.items count]];
    // The deck goes round without end, always on in the direction of the
    // step, so its position goes on past the ends; the flow slides back
    // along the row from the last item to the first.
    BOOL deck = self.layout == [URSDeckLayout class];
    [self.slide runTo:deck ? [self.slide targetProgress] + (double)step : (double)self.selectedIndex];
    [self showTitle];
    URSFlowItem *chosen = [self.items objectAtIndex:self.selectedIndex];
    return chosen.frame;
}

- (void)close {
    if (!self.shown) {
        return;
    }
    self.shown = NO;
    [self.titleLabel hide];
    [self.transition runTo:0.0];
}

- (void)transitionClosed:(URSPresentationTransition *)transition {
    [self forget];
    [self.compositingManager removePresentation:self];
}

- (void)forget {
    self.items = nil;
    self.itemsByFrame = nil;
    self.fadedWindows = nil;
    self.shown = NO;
}

// The title goes under the middle of the row, where the chosen window
// ends up.
- (void)showTitle {
    URSFlowItem *item = [self.items objectAtIndex:self.selectedIndex];
    NSRect slot = [self.layout slotForWindowSize:item.windowRect.size
                                           atIndex:item.index
                                             count:[self.items count]
                                          position:(double)item.index
                                            inArea:[self screenArea]];
    // The label straddles the bottom edge of the slot, so a window that
    // reaches the bottom of the screen (the deck's front window) has it
    // taken up to where the whole label shows.
    NSRect area = [self screenArea];
    slot = NSIntersectionRect(slot, area);
    CGFloat lowest = NSMaxY(area) -
        URSFlowTitleBottomMargin * [[URSOutputScales sharedScales] primaryScaleFactor];
    if (NSMaxY(slot) > lowest) {
        slot.size.height = MAX(0.0, lowest - NSMinY(slot));
    }
    if (!self.titleLabel) {
        self.titleLabel = [[URSOverviewTitleLabel alloc] init];
    }
    [self.titleLabel showTitle:item.title centeredOnBottomOfSlot:slot];
}

#pragma mark - URSWindowPresentation

- (BOOL)getPaintRect:(NSRect *)paintRect
           forWindow:(xcb_window_t)windowId
          windowRect:(NSRect)windowRect {
    URSFlowItem *item = self.itemsByFrame[@(windowId)];
    if (!item) {
        return NO;
    }
    NSRect slot = [self.layout slotForWindowSize:item.windowRect.size
                                           atIndex:item.index
                                             count:[self.items count]
                                          position:[self.slide progress]
                                            inArea:[self screenArea]];
    *paintRect = URSInterpolateRect(windowRect, slot, [self.transition progress]);
    return YES;
}

- (NSArray *)paintOrderForWindows:(NSArray *)windowIds {
    // Near their places the windows keep their stacking; the row's order
    // takes over half way, while they are apart and moving, so no window
    // jumps in front of another at rest.
    if ([self.transition progress] < 0.5) {
        return windowIds;
    }
    NSSet *painted = [NSSet setWithArray:windowIds];
    NSMutableArray *order = [NSMutableArray arrayWithCapacity:[self.items count]];
    for (NSNumber *index in [self.layout paintOrderForCount:[self.items count]
                                                     position:[self.slide progress]]) {
        URSFlowItem *item = [self.items objectAtIndex:[index unsignedIntegerValue]];
        NSNumber *frameId = @([item.frame window]);
        // A window closed or unmapped meanwhile is not painted at all.
        if ([painted containsObject:frameId]) {
            [order addObject:frameId];
        }
    }
    return [self.layout stack:windowIds reorderedAs:order];
}

- (double)opacityForWindow:(xcb_window_t)windowId {
    // The Menu bar, the Dock and palettes of the primary monitor make way for
    // the row (the compositor leaves those of the other monitors alone).
    return [self.fadedWindows containsObject:@(windowId)] ? 1.0 - [self.transition progress] : 1.0;
}

- (double)backdropDimming {
    return URSFlowBackdropDimming * [self.transition progress];
}

- (BOOL)isAnimating {
    return [self.transition isAnimating] || [self.slide isAnimating];
}

- (void)presentationWasReplaced {
    [self.transition cancel];
    [self.slide cancel];
    [self.titleLabel hide];
    [self forget];
}

@end
