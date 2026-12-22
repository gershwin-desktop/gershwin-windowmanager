/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSWindowFindFilter.h"

@implementation URSWindowFindFilter

static BOOL URSContainsIgnoringCase(id string, NSString *text) {
    if (![string isKindOfClass:[NSString class]]) {
        return NO;
    }
    return [(NSString *)string rangeOfString:text options:NSCaseInsensitiveSearch].location
        != NSNotFound;
}

+ (BOOL)windowWithTitle:(NSString *)title
            application:(NSString *)application
            matchesText:(NSString *)text {
    if ([text length] == 0) {
        return YES;
    }
    return URSContainsIgnoringCase(title, text) || URSContainsIgnoringCase(application, text);
}

+ (NSIndexSet *)indexesOfWindowsWithTitles:(NSArray *)titles
                              applications:(NSArray *)applications
                              matchingText:(NSString *)text {
    NSMutableIndexSet *matches = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < [titles count]; i++) {
        id application = i < [applications count] ? [applications objectAtIndex:i] : nil;
        if ([self windowWithTitle:[titles objectAtIndex:i]
                      application:application
                      matchesText:text]) {
            [matches addIndex:i];
        }
    }
    return matches;
}

+ (NSString *)text:(NSString *)text byTyping:(NSString *)typed {
    return [text ?: @"" stringByAppendingString:typed ?: @""];
}

+ (NSString *)textByDeletingBackward:(NSString *)text {
    if ([text length] == 0) {
        return @"";
    }
    NSRange last = [text rangeOfComposedCharacterSequenceAtIndex:[text length] - 1];
    return [text substringToIndex:last.location];
}

+ (BOOL)escapeClosesWithText:(NSString *)text {
    return [text length] == 0;
}

+ (NSUInteger)selectionAfterFilteringWithSelected:(NSUInteger)selected
                                          matches:(NSIndexSet *)matches {
    if (selected != NSNotFound && [matches containsIndex:selected]) {
        return selected;
    }
    return [matches firstIndex];
}

+ (NSString *)hintForText:(NSString *)text matches:(NSIndexSet *)matches {
    if ([text length] == 0 || [matches count] > 0) {
        return nil;
    }
    return @"No windows match";
}

+ (BOOL)returnClosesWithText:(NSString *)text matches:(NSIndexSet *)matches {
    return [text length] == 0 || [matches count] > 0;
}

@end
