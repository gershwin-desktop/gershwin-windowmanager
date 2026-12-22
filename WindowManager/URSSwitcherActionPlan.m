/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSSwitcherActionPlan.h"

@interface URSSwitcherActionPlan ()
@property (readwrite, strong, nonatomic) NSIndexSet *closedIndexes;
@property (readwrite, strong, nonatomic) NSIndexSet *minimizedIndexes;
@property (readwrite, assign, nonatomic) NSUInteger chosenIndex;
@end

@implementation URSSwitcherActionPlan

static id URSApplicationAt(NSArray *applications, NSUInteger index) {
    id application = index < [applications count] ? [applications objectAtIndex:index] : nil;
    return [application isKindOfClass:[NSString class]] && [application length] > 0 ? application : nil;
}

static BOOL URSMinimizedAt(NSArray *minimized, NSUInteger index) {
    return index < [minimized count] && [[minimized objectAtIndex:index] boolValue];
}

// The first of the candidates (indexes into minimized) that is not
// excluded and, where minimized windows are not shown, not minimized;
// failing that the first one not excluded at all.
static NSUInteger URSFirstChoice(NSArray *candidates, NSIndexSet *excluded,
                                 NSArray *minimized, BOOL skipsMinimized) {
    for (int pass = skipsMinimized ? 0 : 1; pass < 2; pass++) {
        for (NSNumber *candidate in candidates) {
            NSUInteger index = [candidate unsignedIntegerValue];
            if ([excluded containsIndex:index]) {
                continue;
            }
            if (pass == 0 && URSMinimizedAt(minimized, index)) {
                continue;
            }
            return index;
        }
    }
    return NSNotFound;
}

+ (instancetype)planForAction:(URSKeyRole)action
                  chosenIndex:(NSUInteger)chosen
                    minimized:(NSArray *)minimized
                 applications:(NSArray *)applications
               skipsMinimized:(BOOL)skipsMinimized {
    NSUInteger count = [minimized count];
    if (chosen >= count) {
        return nil;
    }
    URSSwitcherActionPlan *plan = [[URSSwitcherActionPlan alloc] init];
    plan.closedIndexes = [NSIndexSet indexSet];
    plan.minimizedIndexes = [NSIndexSet indexSet];
    plan.chosenIndex = chosen;

    switch (action) {
        case URSKeyRoleCloseWindow: {
            plan.closedIndexes = [NSIndexSet indexSetWithIndex:chosen];
            plan.chosenIndex = [self chosenIndexAfterWindowsLeft:plan.closedIndexes
                                                     chosenIndex:chosen
                                                       minimized:minimized
                                                  skipsMinimized:skipsMinimized];
            break;
        }
        case URSKeyRoleMinimizeWindow:
        case URSKeyRoleHideApplication: {
            NSMutableIndexSet *affected = [NSMutableIndexSet indexSetWithIndex:chosen];
            id application = URSApplicationAt(applications, chosen);
            if (action == URSKeyRoleHideApplication && application) {
                for (NSUInteger i = 0; i < count; i++) {
                    if ([application isEqual:URSApplicationAt(applications, i)]) {
                        [affected addIndex:i];
                    }
                }
            }
            NSMutableIndexSet *newlyMinimized = [NSMutableIndexSet indexSet];
            [affected enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
                if (!URSMinimizedAt(minimized, i)) {
                    [newlyMinimized addIndex:i];
                }
            }];
            plan.minimizedIndexes = newlyMinimized;
            if ([newlyMinimized count] == 0) {
                break;
            }
            // On round the list, as Tab goes, past the windows just put away.
            NSMutableArray *candidates = [NSMutableArray array];
            for (NSUInteger step = 1; step < count; step++) {
                [candidates addObject:@((chosen + step) % count)];
            }
            // A window just put away is not where the next key should
            // act, nor one put away before while a shown one is left.
            NSUInteger next = URSFirstChoice(candidates, affected, minimized, YES);
            if (next != NSNotFound) {
                plan.chosenIndex = next;
            }
            break;
        }
        default:
            return nil;
    }
    return plan;
}

+ (NSUInteger)chosenIndexAfterWindowsLeft:(NSIndexSet *)left
                              chosenIndex:(NSUInteger)chosen
                                minimized:(NSArray *)minimized
                           skipsMinimized:(BOOL)skipsMinimized {
    NSUInteger count = [minimized count];
    NSUInteger next = chosen;
    if (chosen >= count || [left containsIndex:chosen]) {
        // The window that slides into the place of the one that went, else
        // the one before it: the choice stays where the eye is.
        NSMutableArray *candidates = [NSMutableArray array];
        for (NSUInteger i = chosen + 1; i < count; i++) {
            [candidates addObject:@(i)];
        }
        for (NSUInteger i = MIN(chosen, count); i > 0; i--) {
            [candidates addObject:@(i - 1)];
        }
        next = URSFirstChoice(candidates, left, minimized, skipsMinimized);
        if (next == NSNotFound) {
            return NSNotFound;
        }
    }
    return next - [left countOfIndexesInRange:NSMakeRange(0, next)];
}

+ (NSNumber *)dialogFrameAfterCloseOfClients:(NSSet *)askedClients
                             transientOwners:(NSDictionary *)transientOwners
                            stackingTopFirst:(NSArray *)stacking {
    for (NSNumber *frame in stacking) {
        NSNumber *owner = transientOwners[frame];
        if (owner && [askedClients containsObject:owner]) {
            return frame;
        }
    }
    return nil;
}

@end
