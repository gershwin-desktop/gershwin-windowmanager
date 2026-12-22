/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Type to find in the window overview: which windows the typed text keeps,
// how the text is edited, and what Escape and Return do with it.  Headless.
// Run with:  gnustep-tests test-switcheractions

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "../WindowManager/URSWindowFindFilter.m"

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  Class F = [URSWindowFindFilter class];

  PASS([F windowWithTitle: @"Quarterly Report.txt" application: @"TextEdit"
              matchesText: @"report"],
       "the title matches whatever the case of the typed text");
  PASS([F windowWithTitle: @"Quarterly Report.txt" application: @"TextEdit"
              matchesText: @"TERLY"],
       "the text matches in the middle of a word as well");
  PASS([F windowWithTitle: @"Quarterly Report.txt" application: @"TextEdit"
              matchesText: @"textE"],
       "the application name matches as well as the title");
  PASS(![F windowWithTitle: @"Quarterly Report.txt" application: @"TextEdit"
               matchesText: @"terminal"],
       "a window matching neither in title nor application is left out");
  PASS([F windowWithTitle: @"Quarterly Report.txt" application: nil
              matchesText: @""],
       "empty text keeps every window");
  PASS([F windowWithTitle: nil application: nil matchesText: nil],
       "no text keeps even a window without title or application");
  PASS(![F windowWithTitle: nil application: nil matchesText: @"a"],
       "a window without title or application matches no typed text");
  PASS([F windowWithTitle: @"Notes - Shopping list" application: @"Stickies"
              matchesText: @"g l"],
       "a space typed is part of the text, matched across words");
  PASS([F windowWithTitle: @"\u00c9t\u00e9 photos" application: @"Preview"
              matchesText: @"\u00e9T\u00c9"],
       "case is ignored beyond plain ASCII letters too");

  NSArray *titles = @[ @"Terminal", @"Quarterly Report.txt", @"Inbox", @"Untitled" ];
  NSArray *apps = @[ @"Terminal", @"TextEdit", @"Mail", [NSNull null] ];
  PASS_EQUAL([F indexesOfWindowsWithTitles: titles applications: apps matchingText: @"i"],
             [NSIndexSet indexSetWithIndexesInRange: NSMakeRange(0, 4)],
             "a single letter found in every window keeps them all");
  NSMutableIndexSet *te = [NSMutableIndexSet indexSetWithIndex: 0];
  [te addIndex: 1];
  PASS_EQUAL([F indexesOfWindowsWithTitles: titles applications: apps matchingText: @"te"],
             te, "Terminal by its title and TextEdit by its application");
  PASS_EQUAL([F indexesOfWindowsWithTitles: titles applications: apps matchingText: @"mail"],
             [NSIndexSet indexSetWithIndex: 2], "the application name alone finds a window");
  PASS_EQUAL([F indexesOfWindowsWithTitles: titles applications: apps matchingText: @"xyz"],
             [NSIndexSet indexSet], "text found nowhere keeps no window");
  PASS_EQUAL([F indexesOfWindowsWithTitles: titles applications: @[] matchingText: @"inbox"],
             [NSIndexSet indexSetWithIndex: 2], "missing application names do not stop the titles matching");

  PASS_EQUAL([F text: @"" byTyping: @"r"], @"r", "typing starts the text");
  PASS_EQUAL([F text: nil byTyping: @"r"], @"r", "typing starts the text from none");
  PASS_EQUAL([F text: @"re" byTyping: @"p"], @"rep", "typing adds at the end");
  PASS_EQUAL([F text: @"re" byTyping: nil], @"re", "a key that types nothing leaves the text");
  PASS_EQUAL([F textByDeletingBackward: @"rep"], @"re", "Backspace takes the last character");
  PASS_EQUAL([F textByDeletingBackward: @""], @"", "Backspace on no text leaves no text");
  PASS_EQUAL([F textByDeletingBackward: nil], @"", "Backspace on nil leaves no text");
  PASS_EQUAL([F textByDeletingBackward: @"Cafe\u0301"], @"Caf",
             "Backspace takes a letter and its combining accent together");
  PASS_EQUAL([F textByDeletingBackward: @"a\U0001F600"], @"a",
             "Backspace takes a character outside the basic plane whole");

  PASS([[F hintForText: @"zq" matches: [NSIndexSet indexSet]] isEqual: @"No windows match"],
       "a search that found nothing says so");
  PASS([F hintForText: @"zq" matches: [NSIndexSet indexSetWithIndex: 0]] == nil,
       "a search that found a window needs no hint");
  PASS([F hintForText: nil matches: [NSIndexSet indexSet]] == nil,
       "nor does an overview of no windows before anything is typed");

  PASS(![F escapeClosesWithText: @"rep"], "Escape with typed text only clears it");
  PASS([F escapeClosesWithText: @""], "Escape without typed text closes the overview");
  PASS([F escapeClosesWithText: nil], "Escape with no text at all closes the overview");

  NSMutableIndexSet *m = [NSMutableIndexSet indexSetWithIndex: 1];
  [m addIndex: 3];
  PASS([F selectionAfterFilteringWithSelected: 3 matches: m] == 3,
       "the chosen window stays chosen while it still matches");
  PASS([F selectionAfterFilteringWithSelected: 2 matches: m] == 1,
       "a chosen window that no longer matches gives way to the first match");
  PASS([F selectionAfterFilteringWithSelected: NSNotFound matches: m] == 1,
       "with none chosen the first match is chosen, so Return picks it");
  PASS([F selectionAfterFilteringWithSelected: 1 matches: [NSIndexSet indexSet]] == NSNotFound,
       "nothing is chosen when nothing matches");

  PASS([F returnClosesWithText: @"" matches: [NSIndexSet indexSet]],
       "Return without typed text closes as it always did");
  PASS([F returnClosesWithText: @"rep" matches: m],
       "Return with matches closes on the chosen window");
  PASS(![F returnClosesWithText: @"xyz" matches: [NSIndexSet indexSet]],
       "Return on a search that found nothing keeps the overview open");

  [arp release];
  return 0;
}
