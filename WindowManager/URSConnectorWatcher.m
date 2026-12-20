/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSConnectorWatcher.h"

#if defined(__FreeBSD__)
#import <sys/types.h>
#import <sys/sysctl.h>
#import <stdlib.h>
#import <string.h>
#endif

// The kernel itself polls a connector without a hotplug interrupt every
// few seconds; reading its result more often would gain nothing.
static const NSTimeInterval URSConnectorPollInterval = 2.0;

#if defined(__FreeBSD__)
static NSString * const URSDRMNode = @"sys.class.drm";

// The name of the sysctl OID `mib`, or nil.
static NSString *URSOIDName(const int *mib, size_t len)
{
    int query[CTL_MAXNAME + 2] = { CTL_SYSCTL, CTL_SYSCTL_NAME };
    char name[512];
    size_t size = sizeof(name);

    memcpy(query + 2, mib, len * sizeof(int));
    if (sysctl(query, (u_int)(len + 2), name, &size, NULL, 0) != 0) {
        return nil;
    }
    return [NSString stringWithUTF8String:name];
}

// The OID after `mib` in a depth-first walk, in place; NO at the end.
static BOOL URSNextOID(int *mib, size_t *len)
{
    int query[CTL_MAXNAME + 2] = { CTL_SYSCTL, CTL_SYSCTL_NEXT };
    size_t size = CTL_MAXNAME * sizeof(int);

    memcpy(query + 2, mib, *len * sizeof(int));
    if (sysctl(query, (u_int)(*len + 2), mib, &size, NULL, 0) != 0) {
        return NO;
    }
    *len = size / sizeof(int);
    return YES;
}

static NSString *URSOIDString(const int *mib, size_t len)
{
    char value[64];
    size_t size = sizeof(value) - 1;

    if (sysctl(mib, (u_int)len, value, &size, NULL, 0) != 0) {
        return nil;
    }
    value[size] = '\0';
    return [NSString stringWithUTF8String:value];
}
#endif

@implementation URSConnectorWatcher
{
    void (^_changed)(void);
    NSString *_states;
    NSTimer *_timer;
}

+ (NSString *)connectorStates
{
    NSMutableArray *states = [NSMutableArray array];
#if defined(__FreeBSD__)
    int mib[CTL_MAXNAME];
    size_t len = CTL_MAXNAME;
    NSString *prefix = [URSDRMNode stringByAppendingString:@"."];

    if (sysctlnametomib([URSDRMNode UTF8String], mib, &len) != 0) {
        return @"";
    }
    while (URSNextOID(mib, &len)) {
        NSString *name = URSOIDName(mib, len);
        if (![name hasPrefix:prefix]) {
            break;
        }
        if (![name hasSuffix:@".status"]) {
            continue;
        }
        NSString *value = URSOIDString(mib, len);
        if (value) {
            [states addObject:[NSString stringWithFormat:@"%@=%@", name, value]];
        }
    }
#endif
    return [states componentsJoinedByString:@" "];
}

- (instancetype)initWithHandler:(void (^)(void))changed
{
    self = [super init];
    if (!self) {
        return nil;
    }
    _states = [[self class] connectorStates];
    if ([_states length] == 0) {
        return nil;
    }
    _changed = [changed copy];
    _timer = [NSTimer scheduledTimerWithTimeInterval:URSConnectorPollInterval
                                              target:self
                                            selector:@selector(poll:)
                                            userInfo:nil
                                             repeats:YES];
    return self;
}

- (void)poll:(NSTimer *)timer
{
    NSString *states = [[self class] connectorStates];
    if ([states isEqualToString:_states]) {
        return;
    }
    NSLog(@"[Display] Connectors changed (%@); asking the X server to probe", states);
    _states = states;
    _changed();
}

- (void)invalidate
{
    [_timer invalidate];
    _timer = nil;
}

@end
