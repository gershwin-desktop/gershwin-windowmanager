/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSWindowRole.h"

NSString * const URSWindowRolePropertyName = @"WM_WINDOW_ROLE";
NSString * const URSWindowRoleSheet = @"sheet";
NSString * const URSWindowRoleDrawer = @"drawer";
NSString * const URSWindowRolePopover = @"popover";
NSString * const URSWindowRoleFlipSide = @"flipside";

@implementation URSWindowRole

+ (NSString *)roleFromPropertyBytes:(const void *)bytes length:(NSUInteger)length
{
    const char *chars = bytes;
    NSUInteger n = 0;
    while (chars != NULL && n < length && chars[n] != '\0') {
        n++;
    }
    if (n == 0) {
        return nil;
    }
    return [[NSString alloc] initWithBytes:chars length:n encoding:NSISOLatin1StringEncoding];
}

@end
