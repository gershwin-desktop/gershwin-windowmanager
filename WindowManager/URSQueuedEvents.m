/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSQueuedEvents.h"
#import <stdlib.h>

@interface URSQueuedEvents () <RunLoopEvents>
@end

@implementation URSQueuedEvents {
    xcb_connection_t *_connection;
    void (^_handler)(void);
    // libxcb can only be asked for a queued event by taking it, so the one
    // that was found is kept here until it is handled.
    xcb_generic_event_t *_found;
}

- (instancetype)initWithConnection:(xcb_connection_t *)connection
                           handler:(void (^)(void))handler
{
    self = [super init];
    if (self) {
        _connection = connection;
        _handler = [handler copy];
    }
    return self;
}

- (void)dealloc
{
    free(_found);
}

- (void)addToRunLoop:(NSRunLoop *)runLoop forModes:(NSArray *)modes
{
    for (NSString *mode in modes) {
        [runLoop addEvent:(__bridge void *)self type:ET_TRIGGER watcher:self forMode:mode];
    }
}

- (void)removeFromRunLoop:(NSRunLoop *)runLoop forModes:(NSArray *)modes
{
    for (NSString *mode in modes) {
        [runLoop removeEvent:(__bridge void *)self type:ET_TRIGGER forMode:mode all:YES];
    }
}

- (xcb_generic_event_t *)nextEvent
{
    if (_found != NULL) {
        xcb_generic_event_t *event = _found;
        _found = NULL;
        return event;
    }
    return xcb_poll_for_event(_connection);
}

#pragma mark - RunLoopEvents

// Asked by the run loop each time before it waits.
- (BOOL)runLoopShouldBlock:(BOOL *)trigger
{
    if (_found == NULL) {
        _found = xcb_poll_for_queued_event(_connection);
    }
    *trigger = _found != NULL;
    return _found == NULL;
}

- (void)receivedEvent:(void *)data
                 type:(RunLoopEventType)type
                extra:(void *)extra
              forMode:(NSString *)mode
{
    _handler();
}

@end
