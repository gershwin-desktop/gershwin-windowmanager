/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSPopoverController.h"
#import "URSWindowRole.h"
#import "XCBConnection.h"

@implementation URSPopoverController
{
    // Popover -> NSPoint, its top left minus its parent frame's, root pixels.
    NSMutableDictionary<NSNumber *, NSValue *> *_offsets;
}

- (instancetype)initWithConnection:(XCBConnection *)connection
{
    self = [super initWithConnection:connection];
    if (self) {
        _offsets = [NSMutableDictionary new];
    }
    return self;
}

- (NSString *)role
{
    return URSWindowRolePopover;
}

- (BOOL)stacksAboveParent
{
    return YES;
}

- (BOOL)takesParentFocus
{
    return NO;
}

- (BOOL)slidesWindow:(xcb_window_t)window
{
    return NO;
}

- (void)setOffset:(NSPoint)offset ofWindow:(xcb_window_t)window
{
    _offsets[@(window)] = [NSValue valueWithPoint:offset];
}

- (BOOL)prepareAttachmentOfWindow:(xcb_window_t)window
                             rect:(NSRect)rect
                      parentFrame:(NSRect)parentFrame
                    parentContent:(NSRect)parentContent
{
    [self setOffset:NSMakePoint(NSMinX(rect) - NSMinX(parentFrame), NSMinY(rect) - NSMinY(parentFrame))
           ofWindow:window];
    return YES;
}

// The client sizes the popover to its content and places it at its anchor,
// flipping it to another side when there is no room.  Its position is
// taken while the parent stands still; while the parent is dragged or
// resized the client computes it from where it last heard the parent was,
// so then the offset the window manager keeps wins.
- (NSSize)sizeOfWindow:(xcb_window_t)window
            forRequest:(xcb_configure_request_event_t *)event
           currentSize:(NSSize)size
{
    if (event->value_mask & XCB_CONFIG_WINDOW_WIDTH) {
        size.width = event->width;
    }
    if (event->value_mask & XCB_CONFIG_WINDOW_HEIGHT) {
        size.height = event->height;
    }
    BOOL moving = [self.connection dragState] || [self.connection resizeState];
    if (!moving && (event->value_mask & (XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y))) {
        NSRect parentFrame, parentContent, current;
        xcb_window_t parent = [self parentOfWindow:window];
        if ([self getParentFrame:&parentFrame parentContent:&parentContent
                      windowRect:&current forWindow:window parent:parent]) {
            NSPoint origin = current.origin;
            if (event->value_mask & XCB_CONFIG_WINDOW_X) {
                origin.x = event->x;
            }
            if (event->value_mask & XCB_CONFIG_WINDOW_Y) {
                origin.y = event->y;
            }
            [self setOffset:NSMakePoint(origin.x - NSMinX(parentFrame), origin.y - NSMinY(parentFrame))
                   ofWindow:window];
        }
    }
    // The client wrote the outline for its new size and arrow before asking.
    [self applyOutlineOfWindow:window];
    return size;
}

- (NSRect)rectForWindow:(xcb_window_t)window
                   size:(NSSize)size
            parentFrame:(NSRect)parentFrame
          parentContent:(NSRect)parentContent
                 screen:(NSRect)screen
{
    NSValue *value = _offsets[@(window)];
    if (value == nil) {
        return NSZeroRect;
    }
    NSPoint offset = [value pointValue];
    return NSMakeRect(NSMinX(parentFrame) + offset.x, NSMinY(parentFrame) + offset.y, size.width,
                      size.height);
}

- (void)forgetAttachmentOfWindow:(xcb_window_t)window
{
    [_offsets removeObjectForKey:@(window)];
}

@end
