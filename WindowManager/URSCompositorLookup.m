/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later OR BSD-2-Clause
 */

#import "URSCompositorLookup.h"

@protocol URSCompositorLookupState <NSObject>
+ (instancetype)sharedManager;
- (BOOL)compositingActive;
@end

id URSCompositor(void)
{
    // Looked up once: some callers run on every damage event, and the
    // shared compositor never changes.
    static id compositor = nil;
    static BOOL lookedUp = NO;
    if (!lookedUp) {
        Class compositorClass = NSClassFromString(@"URSCompositingManager");
        compositor = [(Class<URSCompositorLookupState>)compositorClass sharedManager];
        lookedUp = YES;
    }
    return compositor;
}

id URSActiveCompositor(void)
{
    id<URSCompositorLookupState> compositor = URSCompositor();
    return [compositor compositingActive] ? compositor : nil;
}
