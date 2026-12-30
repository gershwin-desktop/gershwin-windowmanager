/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// An event that libxcb read into memory while a reply was awaited must be
// handled at once.  The run loop watches the socket, which is empty then,
// so a click that came at such a moment waited for the next event.
// Needs an X server: DISPLAY=:<n> gnustep-tests test-queuedevents

#import <Foundation/Foundation.h>
#import "Testing.h"
#import "URSQueuedEvents.h"

/* What the run loop asks before it waits. */
@interface URSQueuedEvents (RunLoopQuestion)
- (BOOL)runLoopShouldBlock:(BOOL *)trigger;
@end

/* Watches the socket alone, as the event handler does. */
@interface SocketWatcher : NSObject <RunLoopEvents>
@property (nonatomic, copy) void (^handler)(void);
@end

@implementation SocketWatcher
- (void)receivedEvent:(void *)data
                 type:(RunLoopEventType)type
                extra:(void *)extra
              forMode:(NSString *)mode
{
    self.handler();
}
@end

/* Has the server send events for w, and reads them from the socket into
 * memory by waiting for a reply. */
static void queueEvents(xcb_connection_t *c, xcb_window_t w, uint32_t first, int count)
{
    for (int i = 0; i < count; i++) {
        uint32_t x = first + i;
        xcb_configure_window(c, w, XCB_CONFIG_WINDOW_X, &x);
    }
    free(xcb_get_input_focus_reply(c, xcb_get_input_focus(c), NULL));
}

static void runFor(NSTimeInterval seconds)
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([end timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:end];
    }
}

int main(void)
{
    @autoreleasepool {
        xcb_connection_t *c = xcb_connect(NULL, NULL);
        if (xcb_connection_has_error(c)) {
            NSLog(@"No X server; set DISPLAY to a private Xvfb");
            PASS(0, "an X server is reachable");
            return 0;
        }
        xcb_screen_t *screen = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
        xcb_window_t w = xcb_generate_id(c);
        /* Override-redirect, so that a window manager leaves its moves alone. */
        uint32_t values[] = { 1, XCB_EVENT_MASK_STRUCTURE_NOTIFY };
        xcb_create_window(c, XCB_COPY_FROM_PARENT, w, screen->root, 0, 0, 10, 10, 0,
                          XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual,
                          XCB_CW_OVERRIDE_REDIRECT | XCB_CW_EVENT_MASK, values);

        NSMutableArray *seen = [NSMutableArray array];
        NSArray *modes = @[ NSDefaultRunLoopMode ];
        __block URSQueuedEvents *queued = nil;
        void (^drain)(void) = ^{
            xcb_generic_event_t *e;
            while ((e = [queued nextEvent])) {
                if ((e->response_type & ~0x80) == XCB_CONFIGURE_NOTIFY) {
                    [seen addObject:@(((xcb_configure_notify_event_t *)e)->x)];
                }
                free(e);
            }
        };
        queued = [[URSQueuedEvents alloc] initWithConnection:c handler:drain];
        SocketWatcher *socket = [SocketWatcher new];
        socket.handler = drain;
        void *fd = (void *)(intptr_t)xcb_get_file_descriptor(c);
        NSRunLoop *loop = [NSRunLoop currentRunLoop];
        [loop addEvent:fd type:ET_RDESC watcher:socket forMode:NSDefaultRunLoopMode];

        queueEvents(c, w, 1, 1);
        runFor(0.5);
        PASS([seen count] == 0, "the socket alone does not tell of an event read into memory");

        [queued addToRunLoop:loop forModes:modes];
        runFor(0.5);
        PASS_EQUAL(seen, (@[ @1 ]), "with the queue watched it is handled");

        [seen removeAllObjects];
        queueEvents(c, w, 10, 3);
        runFor(0.5);
        PASS_EQUAL(seen, (@[ @10, @11, @12 ]), "several are handled once each, in their order");

        /* Read by a timer, in the middle of the loop's wait. */
        [seen removeAllObjects];
        [NSTimer scheduledTimerWithTimeInterval:0.1
                                        repeats:NO
                                          block:^(NSTimer *timer) {
                                              queueEvents(c, w, 20, 1);
                                          }];
        runFor(0.5);
        PASS_EQUAL(seen, (@[ @20 ]), "one read by a timer is handled too");

        /* An event left in the kept place comes before those after it. */
        [seen removeAllObjects];
        queueEvents(c, w, 30, 2);
        BOOL trigger = NO;
        PASS([queued runLoopShouldBlock:&trigger] == NO && trigger,
             "the loop is told not to sleep");
        queueEvents(c, w, 32, 1);
        drain();
        PASS_EQUAL(seen, (@[ @30, @31, @32 ]), "nothing overtakes the event found first");
        PASS([queued runLoopShouldBlock:&trigger], "with nothing queued the loop may sleep");

        [queued removeFromRunLoop:loop forModes:modes];
        [seen removeAllObjects];
        queueEvents(c, w, 40, 1);
        runFor(0.2);
        PASS([seen count] == 0, "taken from the loop it handles nothing more");
        [loop removeEvent:fd type:ET_RDESC forMode:NSDefaultRunLoopMode all:YES];
        xcb_disconnect(c);
    }
    return 0;
}
