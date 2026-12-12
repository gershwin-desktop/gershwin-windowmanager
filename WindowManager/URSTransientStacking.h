/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#ifndef URS_TRANSIENT_STACKING_H
#define URS_TRANSIENT_STACKING_H

#import <Foundation/Foundation.h>

/* A window transient for another (WM_TRANSIENT_FOR: a dialog, a tool
 * window such as QGIS's Measure) belongs above its owner; raising the owner
 * put the dialog's frame under it, out of sight.
 *
 * ownerOf maps each transient to its owner, both as ids of windows in
 * order (bottom-most first, as the X server stacks them).  Returns the
 * transients that are below their owner and must each be stacked directly
 * above it, in the sequence to do so: owners before their own transients
 * (a dialog of a dialog), and of several transients of one owner the
 * top-most first, so they keep their order among themselves.  A transient
 * already above its owner stays where it is, so one the user raised over
 * other windows is not lowered.  Cycles and owners not in order are left
 * alone. */
static inline NSArray<NSNumber *> *
URSTransientsToStackAboveOwners(NSDictionary<NSNumber *, NSNumber *> *ownerOf,
                                NSArray<NSNumber *> *order)
{
  NSMutableArray<NSNumber *> *stack = [order mutableCopy];
  NSMutableDictionary<NSNumber *, NSNumber *> *depths = [NSMutableDictionary dictionary];

  for (NSNumber *transient in ownerOf)
    {
      NSUInteger depth = 0;
      NSNumber *current = transient;
      BOOL usable = YES;
      while ([ownerOf objectForKey: current] != nil)
        {
          current = [ownerOf objectForKey: current];
          depth++;
          if ([current isEqual: transient] || depth > [ownerOf count])
            {
              usable = NO;
              break;
            }
        }
      if (usable && [stack containsObject: transient]
          && [stack containsObject: [ownerOf objectForKey: transient]])
        {
          [depths setObject: @(depth) forKey: transient];
        }
    }

  NSArray<NSNumber *> *candidates = [[depths allKeys] sortedArrayUsingComparator:
    ^NSComparisonResult(NSNumber *a, NSNumber *b) {
      NSComparisonResult byDepth = [[depths objectForKey: a] compare: [depths objectForKey: b]];
      if (byDepth != NSOrderedSame)
        {
          return byDepth;
        }
      /* Top-most first. */
      NSUInteger ia = [order indexOfObject: a];
      NSUInteger ib = [order indexOfObject: b];
      return ia > ib ? NSOrderedAscending : (ia < ib ? NSOrderedDescending : NSOrderedSame);
    }];

  NSMutableArray<NSNumber *> *moves = [NSMutableArray array];
  for (NSNumber *transient in candidates)
    {
      NSNumber *owner = [ownerOf objectForKey: transient];
      NSUInteger t = [stack indexOfObject: transient];
      NSUInteger o = [stack indexOfObject: owner];
      if (t > o)
        {
          continue;
        }
      [stack removeObjectAtIndex: t];
      [stack insertObject: transient atIndex: [stack indexOfObject: owner] + 1];
      [moves addObject: transient];
    }
  return moves;
}

#endif
