/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSAttachedWindowPresentation.h"

@interface URSAttachedWindowPresentation ()
@property (strong, nonatomic) id<URSWindowPresentation> presentation;
@property (copy, nonatomic) xcb_window_t (^parentOfWindow)(xcb_window_t);
@property (copy, nonatomic) NSRect (^rectOfWindow)(xcb_window_t);
@end

@implementation URSAttachedWindowPresentation

- (instancetype)initWithPresentation:(id<URSWindowPresentation>)presentation
                      parentOfWindow:(xcb_window_t (^)(xcb_window_t window))parentOfWindow
                        rectOfWindow:(NSRect (^)(xcb_window_t window))rectOfWindow {
    self = [super init];
    if (self) {
        self.presentation = presentation;
        self.parentOfWindow = parentOfWindow;
        self.rectOfWindow = rectOfWindow;
    }
    return self;
}

- (xcb_window_t)parentOf:(xcb_window_t)windowId {
    return self.parentOfWindow ? self.parentOfWindow(windowId) : XCB_NONE;
}

- (BOOL)getPaintRect:(NSRect *)paintRect
           forWindow:(xcb_window_t)windowId
          windowRect:(NSRect)windowRect {
    if ([self.presentation getPaintRect:paintRect forWindow:windowId windowRect:windowRect]) {
        return YES;
    }
    xcb_window_t parent = [self parentOf:windowId];
    if (parent == XCB_NONE || !self.rectOfWindow) {
        return NO;
    }
    NSRect parentRect = self.rectOfWindow(parent);
    NSRect parentShown;
    if (NSIsEmptyRect(parentRect) ||
        ![self.presentation getPaintRect:&parentShown forWindow:parent windowRect:parentRect]) {
        return NO;
    }
    // The same scale and offset as the window it hangs from, so it stays
    // where it hangs on the thumbnail.
    CGFloat sx = NSWidth(parentShown) / NSWidth(parentRect);
    CGFloat sy = NSHeight(parentShown) / NSHeight(parentRect);
    *paintRect = NSMakeRect(NSMinX(parentShown) + (NSMinX(windowRect) - NSMinX(parentRect)) * sx,
                            NSMinY(parentShown) + (NSMinY(windowRect) - NSMinY(parentRect)) * sy,
                            NSWidth(windowRect) * sx, NSHeight(windowRect) * sy);
    return YES;
}

- (double)backdropDimming {
    return [self.presentation backdropDimming];
}

- (double)opacityForWindow:(xcb_window_t)windowId {
    xcb_window_t parent = [self parentOf:windowId];
    return [self.presentation opacityForWindow:parent != XCB_NONE ? parent : windowId];
}

- (BOOL)isAnimating {
    return [self.presentation isAnimating];
}

- (BOOL)respondsToSelector:(SEL)selector {
    // Ordering is always offered: the windows hanging from others need it.
    if (selector == @selector(presentationArea) || selector == @selector(presentationWasReplaced)) {
        return [self.presentation respondsToSelector:selector];
    }
    return [super respondsToSelector:selector];
}

- (NSRect)presentationArea {
    return [self.presentation presentationArea];
}

- (void)presentationWasReplaced {
    [self.presentation presentationWasReplaced];
}

- (NSArray *)paintOrderForWindows:(NSArray *)windowIds {
    // Windows hanging from one in the list are left out of the order the
    // presentation chooses and put back right above their window.
    NSMutableDictionary *attachedByParent = [NSMutableDictionary dictionary];
    NSMutableArray *others = [NSMutableArray arrayWithCapacity:[windowIds count]];
    for (NSNumber *windowId in windowIds) {
        xcb_window_t parent = [self parentOf:[windowId unsignedIntValue]];
        if (parent != XCB_NONE && [windowIds containsObject:@(parent)]) {
            NSMutableArray *attached = attachedByParent[@(parent)];
            if (!attached) {
                attached = [NSMutableArray array];
                attachedByParent[@(parent)] = attached;
            }
            [attached addObject:windowId];
        } else {
            [others addObject:windowId];
        }
    }
    NSArray *ordered = [self.presentation respondsToSelector:@selector(paintOrderForWindows:)]
        ? [self.presentation paintOrderForWindows:others] : others;
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:[windowIds count]];
    for (NSNumber *windowId in ordered) {
        [result addObject:windowId];
        NSArray *attached = attachedByParent[windowId];
        if (attached) {
            [result addObjectsFromArray:attached];
        }
    }
    return result;
}

@end
