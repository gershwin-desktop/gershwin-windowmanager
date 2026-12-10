/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// What the command line asks of the window manager.  Headless.
// Run with:  gnustep-tests test-commandline

#import <Foundation/Foundation.h>
#import "Testing.h"
#include "../WindowManager/URSCommandLine.m"

static URSCommandLine *parse(const char *a1, const char *a2)
{
  const char *argv[] = { "WindowManager", a1, a2, NULL };
  int argc = a2 ? 3 : (a1 ? 2 : 1);
  return [URSCommandLine commandLineWithArguments: argv count: argc];
}

int main(int argc, char **argv)
{
  START_SET("URSCommandLine")
    URSCommandLine *plain = parse(NULL, NULL);
    PASS(plain.compositingEnabled, "compositing is on by default");
    PASS(!plain.helpRequested, "no help by default");

    PASS(!parse("-dc", NULL).compositingEnabled, "-dc turns compositing off");
    PASS(!parse("--disable-compositing", NULL).compositingEnabled, "long form turns compositing off");
    PASS(parse("--help", NULL).helpRequested, "--help asks for help");

    /* A new WindowManager always takes over, so --replace, which scripts
       written for other window managers pass, changes nothing. */
    URSCommandLine *replacing = parse("--replace", NULL);
    PASS(replacing.compositingEnabled && !replacing.helpRequested,
         "--replace changes nothing");
    PASS(!parse("--replace", "-dc").compositingEnabled, "and options after it still count");
  END_SET("URSCommandLine")
  return 0;
}
