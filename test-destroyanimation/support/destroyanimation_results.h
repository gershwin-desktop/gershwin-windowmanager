/* destroyanimation_results.h - what the ARC half reports to the test.
 *
 * Copyright (c) 2026 Simon Peter
 * SPDX-License-Identifier: BSD-2-Clause
 */
typedef struct {
    int ready;
    int openRemoved, openCompletedOnce, openIdle, reusedIdIsFresh;
    int minimizeRemoved, minimizeCompletedOnce, minimizeIdle;
    int effectRemoved, effectCompletedOnce, effectIdle;
    int closePlaysOn, closeRemovedAtEnd, closeCompletedOnce, closeIdle;
    int successorIsFresh;
    int parentKeepsAnimating, parentCompletedOnce;
} DAResults;

int DARunDestroyTest(DAResults *results);
