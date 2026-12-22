/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#import "URSSwitcherKeys.h"

// What a key pressed while Alt-Tab is held does to the switcher's list: a
// closed window leaves it, a minimized one (and with hide, every window of
// its application) stays, shown as minimized, and the choice moves on to a
// neighbor so the next press acts on another window.  Pure logic; the
// switcher does the X work.
@interface URSSwitcherActionPlan : NSObject

// Indexes into the list before the action.
@property (readonly, nonatomic) NSIndexSet *closedIndexes;
@property (readonly, nonatomic) NSIndexSet *minimizedIndexes;
// Index into the list after the closed windows left it, NSNotFound when the
// list is empty.
@property (readonly, nonatomic) NSUInteger chosenIndex;

// minimized: NSNumber BOOLs, one per window in switcher order.
// applications: the WM_CLASS class of each, NSNull for none; with none a
// window is its own application.  After minimizing or hiding, the choice
// goes to a window still shown while one is left.  After closing, it goes
// to the neighbor; skipsMinimized is YES where minimized windows are not
// shown (the flow), so it never lands on one there while another is left.
// nil for a role that is no action.
+ (instancetype)planForAction:(URSKeyRole)action
                  chosenIndex:(NSUInteger)chosen
                    minimized:(NSArray *)minimized
                 applications:(NSArray *)applications
               skipsMinimized:(BOOL)skipsMinimized;

// Where the choice goes when the windows at left (indexes before) exited
// while Alt-Tab is held: the chosen window keeps the choice at its new
// index, else it goes as for a window closed with Q.  NSNotFound when no
// window is left.
+ (NSUInteger)chosenIndexAfterWindowsLeft:(NSIndexSet *)left
                              chosenIndex:(NSUInteger)chosen
                                minimized:(NSArray *)minimized
                           skipsMinimized:(BOOL)skipsMinimized;

// Where the focus goes when Alt is released after windows were asked to
// close (askedClients, client ids): an application that asks whether to
// save opens a dialog transient for the window, and the question must not
// be buried under the window the choice moved on to.  transientOwners maps
// frame ids to the client their window is transient for; stacking lists
// frame ids top first.  nil leaves the focus to the choice.
+ (NSNumber *)dialogFrameAfterCloseOfClients:(NSSet *)askedClients
                             transientOwners:(NSDictionary *)transientOwners
                            stackingTopFirst:(NSArray *)stacking;

@end
