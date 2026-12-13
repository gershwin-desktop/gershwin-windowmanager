/* lateoverride_results.h - what the ARC half reports to the test.
 *
 * Copyright (c) 2026 Simon Peter
 * SPDX-License-Identifier: BSD-2-Clause
 */
typedef struct {
    int ready;
    int managedHasShadow;
    int lateIsOverrideRedirect, lateHasNoShadow;
    int turnedIsOverrideRedirect, turnedLostShadow;
} LOResults;

int LORunLateOverrideTest(LOResults *results);
