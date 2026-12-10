/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

// What the command line asks of the window manager.  Kept apart from main()
// so the rules can be tested without starting an application.
@interface URSCommandLine : NSObject

// argv[0] is skipped; unknown arguments are left to GNUstep's own options.
// A new WindowManager always takes over the display, so --replace needs no
// handling: like any other unknown argument it is ignored.
+ (instancetype)commandLineWithArguments:(const char * const *)argv count:(int)argc;

// YES unless -dc / --disable-compositing was given.
@property (nonatomic, readonly) BOOL compositingEnabled;
// YES with -h / --help.
@property (nonatomic, readonly) BOOL helpRequested;

@end
