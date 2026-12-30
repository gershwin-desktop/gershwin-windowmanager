/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>

/* The events that libxcb has read from the socket but nobody has handled.
 *
 * Every wait for a reply reads what is on the socket, events included, and
 * keeps those in memory.  The run loop only watches the socket, which is
 * empty then: an event read while a reply was awaited, after the queue was
 * last drained, waited there until the server sent something else.  A click
 * was answered only when the next one came.
 *
 * Added to a run loop, this object keeps the loop from sleeping while such
 * an event is there and has it handled at once. */
@interface URSQueuedEvents : NSObject

- (instancetype)initWithConnection:(xcb_connection_t *)connection
                           handler:(void (^)(void))handler;

- (void)addToRunLoop:(NSRunLoop *)runLoop forModes:(NSArray *)modes;
- (void)removeFromRunLoop:(NSRunLoop *)runLoop forModes:(NSArray *)modes;

/* The next event in the order they came, from memory or from the socket;
 * the caller frees it.  NULL when there is none. */
- (xcb_generic_event_t *)nextEvent;

@end
