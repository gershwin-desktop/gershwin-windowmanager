/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSOverviewController.h"
#import "URSOverviewLayout.h"
#import "URSOverviewTitleLabel.h"
#import "URSOverviewFindField.h"
#import "URSWindowFindFilter.h"
#import "URSSwitcherKeys.h"
#import "URSGlobalKey.h"
#import "URSHotCorner.h"
#import "URSPresentationTransition.h"
#import "URSScreenWindow.h"
#import "URSCompositingManager.h"
#import "URSFocusManager.h"
#import "URSWindowSwitcher.h"
#import "XCBConnection.h"
#import "XCBScreen.h"
#import "XCBFrame.h"
#import <X11/keysym.h>

NSString * const URSOverviewEnabledKey = @"URSOverviewEnabled";
NSString * const URSOverviewKeyKey = @"URSOverviewKey";
NSString * const URSOverviewHotCornerKey = @"URSOverviewHotCorner";
NSString * const URSOverviewUtilityWindowsKey = @"URSOverviewUtilityWindows";

// Filtered out of the tiled grid either way; this decides only whether they
// also fade with the Menu bar, Dock and utility panels.  Defaults to "hide"
// so a note and a palette behave alike, matching the existing, unconditional
// treatment of GNUstep utility panels.
static NSString * const URSOverviewUtilityWindowsHide = @"hide";
static NSString * const URSOverviewUtilityWindowsKeep = @"keep";

static const NSTimeInterval URSOverviewTransitionDuration = 0.3;
static const double URSOverviewBackdropDimming = 0.5;
// Windows found by typing glide to their new places a little quicker than
// the overview opens, so typing never waits for them.
static const NSTimeInterval URSOverviewRefilterDuration = 0.2;

@interface URSOverviewItem : URSScreenWindow
@property (assign, nonatomic) NSRect slot;
@property (copy, nonatomic) NSString *application;
// Kept by the typed text; the others fade out where they stand.
@property (assign, nonatomic) BOOL matches;
// Where the item was and how visible (0..1) when the typed text last
// changed, so it glides from there instead of jumping.
@property (assign, nonatomic) NSRect fromSlot;
@property (assign, nonatomic) double fromVisibility;
@end

@implementation URSOverviewItem
@end

@interface URSOverviewController ()
@property (weak, nonatomic) XCBConnection *connection;
@property (weak, nonatomic) URSFocusManager *focusManager;
@property (weak, nonatomic) URSWindowSwitcher *windowSwitcher;
@property (assign, nonatomic) xcb_window_t root;
@property (strong, nonatomic) URSGlobalKey *toggleKey;
@property (strong, nonatomic) URSHotCorner *hotCorner;
// Items by frame id while the overview is open or closing, else nil.
@property (strong, nonatomic) NSDictionary *items;
// Menu bar, Dock and other dock-type windows, faded out while it is open.
@property (strong, nonatomic) NSSet *dockWindows;
// Utility panels (palettes) excluded from the grid, faded out the same way
// as the dock windows so they do not clutter the overview; restored the
// instant it closes, since they are never part of self.items and so never
// get relaid out or moved.
@property (strong, nonatomic) NSSet *utilityPanelWindows;
// Floating windows that are not utility panels (Stickies notes and the
// like), also excluded from the grid; fading them too is controlled by
// URSOverviewUtilityWindowsKey rather than being unconditional.
@property (strong, nonatomic) NSSet *floatingWindows;
@property (strong, nonatomic) URSOverviewItem *selectedItem;
@property (assign, nonatomic) BOOL open;
@property (strong, nonatomic) URSPresentationTransition *transition;
@property (strong, nonatomic) URSOverviewTitleLabel *titleLabel;
// The items top of the stack first, the order matches are chosen in.
@property (strong, nonatomic) NSArray *orderedItems;
@property (copy, nonatomic) NSString *findText;
@property (strong, nonatomic) URSOverviewFindField *findField;
// From the places before the typed text last changed (0) to the new ones (1).
@property (strong, nonatomic) URSPresentationTransition *refilter;
@end

@implementation URSOverviewController

+ (void)initialize {
    if (self == [URSOverviewController class]) {
        [[NSUserDefaults standardUserDefaults] registerDefaults:@{
            URSOverviewEnabledKey: @YES,
            URSOverviewKeyKey: @"F9",
            URSOverviewHotCornerKey: @"none",
            URSOverviewUtilityWindowsKey: URSOverviewUtilityWindowsHide
        }];
    }
}

- (instancetype)initWithConnection:(XCBConnection *)connection
                      focusManager:(URSFocusManager *)focusManager
                    windowSwitcher:(URSWindowSwitcher *)windowSwitcher {
    self = [super init];
    if (self) {
        _connection = connection;
        _focusManager = focusManager;
        _windowSwitcher = windowSwitcher;
        _root = [[[[connection screens] objectAtIndex:0] rootWindow] window];
        _transition = [[URSPresentationTransition alloc] initWithDuration:URSOverviewTransitionDuration
                                                                    target:self
                                                              closedAction:@selector(transitionClosed:)];
        _refilter = [[URSPresentationTransition alloc] initWithDuration:URSOverviewRefilterDuration
                                                                 target:nil
                                                           closedAction:NULL];
    }
    return self;
}

#pragma mark - Setup

- (void)setUp {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // Without compositing there is nothing to show the windows with, and a
    // grabbed key would only be taken away from the applications.
    if (![defaults boolForKey:URSOverviewEnabledKey] ||
        ![self.compositingManager compositingActive]) {
        return;
    }
    self.transition.compositingManager = self.compositingManager;
    self.refilter.compositingManager = self.compositingManager;
    self.toggleKey = [[URSGlobalKey alloc] initWithConnection:self.connection];
    [self.toggleKey grabKeyNamed:[defaults stringForKey:URSOverviewKeyKey]
                         setting:URSOverviewKeyKey];
    self.hotCorner = [[URSHotCorner alloc] initWithConnection:self.connection
                                                   cornerName:[defaults stringForKey:URSOverviewHotCornerKey]
                                                      setting:URSOverviewHotCornerKey
                                                       target:self
                                                       action:@selector(hotCornerHit:)];
    [self.hotCorner start];
}

- (void)keyboardMappingChanged {
    [self.toggleKey keyboardMappingChanged];
}

- (void)tearDown {
    [self.hotCorner stop];
    self.hotCorner = nil;
    [self.toggleKey ungrab];
    self.toggleKey = nil;
}

- (URSKeyInputState)inputState {
    if (self.open) {
        return URSKeyInputOverview;
    }
    return self.windowSwitcher.isSwitching ? URSKeyInputSwitching : URSKeyInputIdle;
}

- (void)hotCornerHit:(URSHotCorner *)hotCorner {
    if ([URSSwitcherKeys overviewMayToggleInState:[self inputState]]) {
        [self toggle];
    }
}

#pragma mark - Opening and closing

- (void)toggle {
    if (self.open) {
        [self closeActivating:nil];
    } else {
        [self openOverview];
    }
}

- (NSRect)screenArea {
    XCBScreen *screen = [[self.connection screens] objectAtIndex:0];
    return NSMakeRect(0, 0, [screen width], [screen height]);
}

// Room around the windows scales with the screen, like the windows do.
- (CGFloat)margin {
    NSRect area = [self screenArea];
    return round(MIN(NSWidth(area), NSHeight(area)) * 0.04);
}

- (void)layOutItems:(NSArray *)items {
    NSRect area = [self screenArea];
    CGFloat margin = [self margin];
    CGFloat spacing = round(MIN(NSWidth(area), NSHeight(area)) * 0.025);
    NSRect slotArea = NSInsetRect(area, margin, margin);
    if ([self.findText length] > 0 && self.findField) {
        // The windows make room under the find field rather than lie under it.
        CGFloat fieldRoom = [self.findField heightInPixels] + margin * 0.5;
        slotArea.origin.y += fieldRoom;
        slotArea.size.height = MAX(1.0, NSHeight(slotArea) - fieldRoom);
    }
    NSMutableArray *rects = [NSMutableArray array];
    for (URSOverviewItem *item in items) {
        [rects addObject:[NSValue valueWithRect:item.windowRect]];
    }
    NSArray *slots = [URSOverviewLayout slotsForWindowRects:rects
                                                     inArea:slotArea
                                                    spacing:spacing];
    for (NSUInteger i = 0; i < [items count]; i++) {
        [[items objectAtIndex:i] setSlot:[[slots objectAtIndex:i] rectValue]];
    }
}

- (BOOL)grabInput {
    xcb_connection_t *conn = [self.connection connection];
    xcb_grab_pointer_reply_t *pointer = xcb_grab_pointer_reply(conn,
        xcb_grab_pointer(conn, 0, self.root,
                         XCB_EVENT_MASK_BUTTON_PRESS | XCB_EVENT_MASK_BUTTON_RELEASE |
                         XCB_EVENT_MASK_POINTER_MOTION,
                         XCB_GRAB_MODE_ASYNC, XCB_GRAB_MODE_ASYNC,
                         XCB_NONE, XCB_NONE, XCB_CURRENT_TIME), NULL);
    BOOL pointerGrabbed = pointer && pointer->status == XCB_GRAB_STATUS_SUCCESS;
    free(pointer);
    xcb_grab_keyboard_reply_t *keyboard = xcb_grab_keyboard_reply(conn,
        xcb_grab_keyboard(conn, 0, self.root, XCB_CURRENT_TIME,
                          XCB_GRAB_MODE_ASYNC, XCB_GRAB_MODE_ASYNC), NULL);
    BOOL keyboardGrabbed = keyboard && keyboard->status == XCB_GRAB_STATUS_SUCCESS;
    free(keyboard);
    if (pointerGrabbed && keyboardGrabbed) {
        return YES;
    }
    // Another client holds a grab (a menu is open, a drag is running); the
    // overview must not open half deaf.
    NSLog(@"[Overview] Not opening: grabbing the pointer %@, the keyboard %@",
          pointerGrabbed ? @"worked" : @"failed", keyboardGrabbed ? @"worked" : @"failed");
    [self releaseInput];
    return NO;
}

- (void)releaseInput {
    xcb_connection_t *conn = [self.connection connection];
    xcb_ungrab_pointer(conn, XCB_CURRENT_TIME);
    xcb_ungrab_keyboard(conn, XCB_CURRENT_TIME);
    [self.connection flush];
}

- (void)openOverview {
    if (![self.compositingManager compositingActive]) {
        NSLog(@"[Overview] Not opening: it needs compositing");
        return;
    }
    // Still closing: turn around from where the windows are.
    if (self.items) {
        if (![self grabInput]) {
            return;
        }
        self.open = YES;
        // The search belonged to the overview being closed.
        [self setFindTextAndRefilter:nil];
        [self.transition runTo:1.0];
        return;
    }

    NSArray *items = [URSOverviewItem windowsOnScreenOfConnection:self.connection
                                                   windowSwitcher:self.windowSwitcher];
    if ([items count] == 0 || ![self grabInput]) {
        return;
    }
    self.findText = nil;
    [self layOutItems:items];
    NSMutableDictionary *byFrame = [NSMutableDictionary dictionary];
    for (URSOverviewItem *item in items) {
        byFrame[@([item.frame window])] = item;
        item.application = [self.windowSwitcher applicationForFrame:item.frame];
        item.matches = YES;
        item.fromSlot = item.slot;
        item.fromVisibility = 1.0;
    }
    self.items = byFrame;
    self.orderedItems = [[items reverseObjectEnumerator] allObjects];
    [self.refilter jumpTo:1.0];
    self.dockWindows = [URSScreenWindow dockWindowsOfConnection:self.connection];
    self.utilityPanelWindows = [URSScreenWindow utilityPanelsOfConnection:self.connection];
    self.floatingWindows = [URSScreenWindow floatingWindowsOfConnection:self.connection];
    self.selectedItem = nil;
    self.open = YES;
    [self.compositingManager setPresentation:self];
    [self.transition runTo:1.0];
}

// frame nil closes without picking a window.
- (void)closeActivating:(XCBFrame *)frame {
    if (!self.open) {
        return;
    }
    self.open = NO;
    [self releaseInput];
    [self.titleLabel hide];
    [self.findField hide];
    // The window may have closed while the overview was open.
    if (frame && [self.connection windowForXCBId:[frame window]] != frame) {
        frame = nil;
    }
    if (frame) {
        // Raised before the windows fly back, so the picked one lands on top.
        [self.focusManager activateFrame:frame];
    }
    [self.transition runTo:0.0];
}

- (void)transitionClosed:(URSPresentationTransition *)transition {
    self.items = nil;
    self.orderedItems = nil;
    self.findText = nil;
    self.dockWindows = nil;
    self.utilityPanelWindows = nil;
    self.floatingWindows = nil;
    self.selectedItem = nil;
    [self.compositingManager removePresentation:self];
}

#pragma mark - URSWindowPresentation

- (BOOL)getPaintRect:(NSRect *)paintRect
           forWindow:(xcb_window_t)windowId
          windowRect:(NSRect)windowRect {
    URSOverviewItem *item = self.items[@(windowId)];
    if (!item) {
        return NO;
    }
    NSRect slot = URSInterpolateRect(item.fromSlot, item.slot, [self.refilter progress]);
    *paintRect = URSInterpolateRect(windowRect, slot, [self.transition progress]);
    return YES;
}

- (double)visibilityOfItem:(URSOverviewItem *)item {
    double target = item.matches ? 1.0 : 0.0;
    return item.fromVisibility + (target - item.fromVisibility) * [self.refilter progress];
}

- (double)opacityForWindow:(xcb_window_t)windowId {
    URSOverviewItem *item = self.items[@(windowId)];
    if (item) {
        // A window the typed text left out comes back as the overview
        // closes, at its own place, like the Menu bar and the Dock.
        return 1.0 - (1.0 - [self visibilityOfItem:item]) * [self.transition progress];
    }
    // Palettes fade with the Menu bar and Dock: hidden from the overview's
    // own scene without ever being unmapped, so they reappear exactly as
    // they were - including mid-fade, if a document is picked before the
    // fade-out finishes - the instant progress heads back to 0.  A floating
    // window that is not a utility panel (a Stickies note) fades the same
    // way only when URSOverviewUtilityWindowsKey says "hide"; with "keep" it
    // is left out of this set entirely and simply keeps painting at its own
    // place, since it was never added to self.items.
    BOOL utilityWindowsHide = [[[NSUserDefaults standardUserDefaults]
        stringForKey:URSOverviewUtilityWindowsKey] isEqualToString:URSOverviewUtilityWindowsHide];
    BOOL fadesOut = [self.dockWindows containsObject:@(windowId)] ||
                    [self.utilityPanelWindows containsObject:@(windowId)] ||
                    (utilityWindowsHide && [self.floatingWindows containsObject:@(windowId)]);
    return fadesOut ? 1.0 - [self.transition progress] : 1.0;
}

- (double)backdropDimming {
    return URSOverviewBackdropDimming * [self.transition progress];
}

- (BOOL)isAnimating {
    return [self.transition isAnimating] || [self.refilter isAnimating];
}

#pragma mark - Selection

- (URSOverviewItem *)itemAtX:(int16_t)x y:(int16_t)y {
    for (URSOverviewItem *item in [self.items allValues]) {
        if (item.matches && NSPointInRect(NSMakePoint(x, y), item.slot)) {
            return item;
        }
    }
    return nil;
}

- (void)select:(URSOverviewItem *)item {
    if (item == self.selectedItem) {
        return;
    }
    self.selectedItem = item;
    if (!item) {
        [self.titleLabel hide];
        return;
    }
    if (!self.titleLabel) {
        self.titleLabel = [[URSOverviewTitleLabel alloc] init];
    }
    [self.titleLabel showTitle:item.title centeredOnBottomOfSlot:item.slot];
}

// The nearest window in the arrow's direction; sideways distance counts
// double so the move stays in its row or column.
- (URSOverviewItem *)itemFrom:(URSOverviewItem *)from inDirection:(xcb_keysym_t)arrow {
    NSPoint origin = NSMakePoint(NSMidX(from.slot), NSMidY(from.slot));
    URSOverviewItem *best = nil;
    double bestScore = INFINITY;
    for (URSOverviewItem *item in [self.items allValues]) {
        if (!item.matches) {
            continue;
        }
        double dx = NSMidX(item.slot) - origin.x;
        double dy = NSMidY(item.slot) - origin.y;
        double ahead, aside;
        switch (arrow) {
            case XK_Left:  ahead = -dx; aside = dy; break;
            case XK_Right: ahead = dx;  aside = dy; break;
            case XK_Up:    ahead = -dy; aside = dx; break;
            default:       ahead = dy;  aside = dx; break;
        }
        if (ahead <= 0) {
            continue;
        }
        double score = ahead + 2.0 * fabs(aside);
        if (score < bestScore) {
            bestScore = score;
            best = item;
        }
    }
    return best;
}

- (void)moveSelection:(xcb_keysym_t)arrow {
    if (!self.selectedItem) {
        // Start from the window in front, where the eye was.
        URSOverviewItem *front = self.items[@(self.focusManager.lastFocusedWindowId)];
        if (!front) {
            for (URSOverviewItem *item in self.orderedItems) {
                if ([[item.frame childWindowForKey:ClientWindow] window]
                    == self.focusManager.lastFocusedWindowId) {
                    front = item;
                    break;
                }
            }
        }
        if (!front.matches) {
            front = nil;
            for (URSOverviewItem *item in self.orderedItems) {
                if (item.matches) {
                    front = item;
                    break;
                }
            }
        }
        [self select:front];
        return;
    }
    URSOverviewItem *next = [self itemFrom:self.selectedItem inDirection:arrow];
    if (next) {
        [self select:next];
    }
}

#pragma mark - Input

- (BOOL)handleKeyPress:(xcb_key_press_event_t *)event {
    if (self.toggleKey.keycode != 0 && event->detail == self.toggleKey.keycode) {
        if ([URSSwitcherKeys overviewMayToggleInState:[self inputState]]) {
            [self toggle];
        }
        return YES;
    }
    if (!self.open) {
        return NO;
    }
    xcb_keysym_t keysym = [self.toggleKey keysymForKeycode:event->detail];
    switch ([URSSwitcherKeys roleOfKeysym:keysym inState:URSKeyInputOverview findText:self.findText]) {
        case URSKeyRoleCancel:
            if ([URSWindowFindFilter escapeClosesWithText:self.findText]) {
                [self closeActivating:nil];
            } else {
                [self setFindTextAndRefilter:nil];
            }
            break;
        case URSKeyRolePick:
            if ([URSWindowFindFilter returnClosesWithText:self.findText matches:[self matchingIndexes]]) {
                [self closeActivating:self.selectedItem.frame];
            }
            break;
        case URSKeyRoleMove:
            [self moveSelection:keysym];
            break;
        case URSKeyRoleDeleteBackward:
            [self setFindTextAndRefilter:[URSWindowFindFilter textByDeletingBackward:self.findText]];
            break;
        case URSKeyRoleType: {
            // Shift picks the second column; Alt and Control keys never get
            // here as text, so a shortcut typed by habit does not search.
            if (event->state & (XCB_MOD_MASK_CONTROL | XCB_MOD_MASK_1)) {
                break;
            }
            BOOL shifted = (event->state & XCB_MOD_MASK_SHIFT) != 0;
            xcb_keysym_t typed = shifted ? [self.toggleKey shiftedKeysymForKeycode:event->detail] : keysym;
            NSString *text = [URSSwitcherKeys textOfKeysym:typed];
            if (text) {
                [self setFindTextAndRefilter:[URSWindowFindFilter text:self.findText byTyping:text]];
            }
            break;
        }
        default:
            break;
    }
    return YES;
}

#pragma mark - Type to find

- (NSIndexSet *)matchingIndexes {
    NSMutableArray *titles = [NSMutableArray array];
    NSMutableArray *applications = [NSMutableArray array];
    for (URSOverviewItem *item in self.orderedItems) {
        [titles addObject:item.title ?: (id)[NSNull null]];
        [applications addObject:item.application ?: (id)[NSNull null]];
    }
    return [URSWindowFindFilter indexesOfWindowsWithTitles:titles
                                              applications:applications
                                              matchingText:self.findText];
}

- (void)setFindTextAndRefilter:(NSString *)text {
    if ([text length] == 0) {
        text = nil;
    }
    if (text == self.findText || [text isEqualToString:self.findText]) {
        return;
    }
    self.findText = text;
    if (!self.orderedItems) {
        return;
    }
    if (text) {
        if (!self.findField) {
            self.findField = [[URSOverviewFindField alloc] init];
        }
        NSRect top = NSInsetRect([self screenArea], 0, [self margin] * 0.5);
        [self.findField showText:text atTopOfArea:top];
    } else {
        [self.findField hide];
    }

    // Every item glides on from wherever it is now.
    NSIndexSet *matches = [self matchingIndexes];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSUInteger i = 0; i < [self.orderedItems count]; i++) {
        URSOverviewItem *item = [self.orderedItems objectAtIndex:i];
        item.fromSlot = URSInterpolateRect(item.fromSlot, item.slot, [self.refilter progress]);
        item.fromVisibility = [self visibilityOfItem:item];
        item.matches = [matches containsIndex:i];
        if (item.matches) {
            [kept insertObject:item atIndex:0];
        }
    }
    // The layout code is handed the kept windows bottom to top, as at opening.
    [self layOutItems:kept];
    [self.refilter jumpTo:0.0];
    [self.refilter runTo:1.0];

    URSOverviewItem *selected = self.selectedItem;
    NSUInteger selectedIndex = selected ? [self.orderedItems indexOfObject:selected] : NSNotFound;
    if (text) {
        selectedIndex = [URSWindowFindFilter selectionAfterFilteringWithSelected:selectedIndex
                                                                         matches:matches];
    }
    URSOverviewItem *next = selectedIndex == NSNotFound ? nil : [self.orderedItems objectAtIndex:selectedIndex];
    // Selected again even when unchanged: its slot moved, and the title
    // goes with it, or goes away when nothing is left.
    self.selectedItem = nil;
    [self.titleLabel hide];
    [self select:next];

    // An empty screen alone would not tell a search that found nothing
    // from an overview that is slow to draw.
    NSString *hint = [URSWindowFindFilter hintForText:text matches:matches];
    if (hint) {
        if (!self.titleLabel) {
            self.titleLabel = [[URSOverviewTitleLabel alloc] init];
        }
        NSRect area = [self screenArea];
        NSRect middle = NSMakeRect(NSMinX(area), NSMinY(area), NSWidth(area), NSHeight(area) / 2.0);
        [self.titleLabel showTitle:hint centeredOnBottomOfSlot:middle];
    }
}

- (BOOL)handleKeyRelease:(xcb_key_release_event_t *)event {
    return self.open || (self.toggleKey.keycode != 0 && event->detail == self.toggleKey.keycode);
}

- (BOOL)handleButtonPress:(xcb_button_press_event_t *)event {
    return self.open;
}

- (BOOL)handleButtonRelease:(xcb_button_release_event_t *)event {
    if (!self.open) {
        return NO;
    }
    if (event->detail == XCB_BUTTON_INDEX_1) {
        // A click beside every window closes the overview and changes nothing.
        [self closeActivating:[self itemAtX:event->root_x y:event->root_y].frame];
    }
    return YES;
}

- (BOOL)handleMotion:(xcb_motion_notify_event_t *)event {
    if (!self.open) {
        return NO;
    }
    [self select:[self itemAtX:event->root_x y:event->root_y]];
    return YES;
}

@end
