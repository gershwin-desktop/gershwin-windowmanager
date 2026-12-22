/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

// Type to find in the window overview: the text typed so far keeps the
// windows whose title or application name contains it, ignoring case.
@interface URSWindowFindFilter : NSObject

// Empty or nil text keeps every window.
+ (BOOL)windowWithTitle:(NSString *)title
            application:(NSString *)application
          matchesText:(NSString *)text;

// titles and applications run in parallel (NSNull or missing for none).
+ (NSIndexSet *)indexesOfWindowsWithTitles:(NSArray *)titles
                              applications:(NSArray *)applications
                              matchingText:(NSString *)text;

+ (NSString *)text:(NSString *)text byTyping:(NSString *)typed;
// One character off the end; a character made of several code units
// (an accented letter typed as two, a surrogate pair) goes as a whole.
+ (NSString *)textByDeletingBackward:(NSString *)text;

// Escape clears typed text first and closes only once there is none, so a
// mistyped search is not the end of the overview.
+ (BOOL)escapeClosesWithText:(NSString *)text;

// The window chosen after the text changed: the chosen one while it still
// matches, else the first match, NSNotFound when nothing matches.
+ (NSUInteger)selectionAfterFilteringWithSelected:(NSUInteger)selected
                                          matches:(NSIndexSet *)matches;

// What the overview says in place of a window's title when the typed text
// matches no window, nil while there is a match or nothing is typed.
+ (NSString *)hintForText:(NSString *)text matches:(NSIndexSet *)matches;

// Whether Return closes the overview.  Without typed text it always does
// (with or without a window chosen, as before typing existed); with text it
// does only when a window is left to pick, so Return on a search that
// found nothing leaves the overview for the next try.
+ (BOOL)returnClosesWithText:(NSString *)text matches:(NSIndexSet *)matches;

@end
