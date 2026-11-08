/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Pressing a title bar widget: held inside it shows pressed, dragged out it
// shows up again, back in pressed again; releasing inside performs it,
// releasing outside does nothing.  Headless.
// Run with:  gnustep-tests test-titlebarpress

#import <Foundation/Foundation.h>
#import "Testing.h"
#import "URSTitlebarButtonPress.h"

static const uint32_t bar = 0x400010;
static const uint32_t otherBar = 0x400020;

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];

  START_SET("nothing is pressed until a widget is")
    URSTitlebarButtonPress *press = [URSTitlebarButtonPress new];

    PASS(![press tracking], "a new tracker tracks nothing");
    PASS([press pressedButtonForTitlebar: bar] == -1, "no widget is drawn pressed");
    PASS(![press beginOnTitlebar: bar button: -1 mouseButton: 1],
         "a press beside the widgets is not tracked");
    PASS(![press tracking], "and starts nothing");
  END_SET("nothing is pressed until a widget is")

  START_SET("press, drag out, drag back, release inside")
    URSTitlebarButtonPress *press = [URSTitlebarButtonPress new];

    PASS([press beginOnTitlebar: bar button: 0 mouseButton: 1],
         "a press on the close box is tracked");
    PASS([press pressedButtonForTitlebar: bar] == 0, "the close box shows pressed");
    PASS([press pressedButtonForTitlebar: otherBar] == -1,
         "no other title bar shows a pressed widget");
    PASS(![press pointerOverButton: 0], "moving within the widget changes nothing");
    PASS([press pointerOverButton: -1], "dragging out changes the look");
    PASS([press pressedButtonForTitlebar: bar] == -1, "outside it shows up");
    PASS([press tracking], "but the press is still tracked");
    PASS(![press pointerOverButton: 2],
         "over another widget it changes nothing: still outside the pressed one");
    PASS([press pressedButtonForTitlebar: bar] == -1,
         "and the other widget does not show pressed");
    PASS([press pointerOverButton: 0], "dragging back in changes the look");
    PASS([press pressedButtonForTitlebar: bar] == 0, "inside it shows pressed again");
    PASS([press releaseOverButton: 0 mouseButton: 1] == 0,
         "releasing inside performs the close box");
    PASS(![press tracking], "and ends the press");
    PASS([press pressedButtonForTitlebar: bar] == -1, "nothing shows pressed afterwards");
  END_SET("press, drag out, drag back, release inside")

  START_SET("release outside cancels")
    URSTitlebarButtonPress *press = [URSTitlebarButtonPress new];

    [press beginOnTitlebar: bar button: 2 mouseButton: 1];
    [press pointerOverButton: -1];
    PASS([press releaseOverButton: -1 mouseButton: 1] == -1,
         "releasing beside the widget performs nothing");
    PASS(![press tracking], "and ends the press");

    [press beginOnTitlebar: bar button: 2 mouseButton: 1];
    PASS([press releaseOverButton: 1 mouseButton: 1] == -1,
         "releasing over another widget performs neither");

    [press beginOnTitlebar: bar button: 1 mouseButton: 1];
    PASS([press releaseOverButton: 1 mouseButton: 1] == 1,
         "releasing on the collapse box performs it");
  END_SET("release outside cancels")

  START_SET("only the mouse button that pressed ends the press")
    URSTitlebarButtonPress *press = [URSTitlebarButtonPress new];

    [press beginOnTitlebar: bar button: 0 mouseButton: 1];
    PASS(![press beginOnTitlebar: otherBar button: 1 mouseButton: 2],
         "a second press while one is held starts nothing");
    PASS([press pressedButtonForTitlebar: bar] == 0, "the first one stays pressed");
    PASS([press releaseOverButton: 0 mouseButton: 2] == -1,
         "releasing another mouse button performs nothing");
    PASS([press tracking], "and the press goes on");
    PASS([press releaseOverButton: 0 mouseButton: 1] == 0,
         "the pressing button performs it");
  END_SET("only the mouse button that pressed ends the press")

  START_SET("cancel")
    URSTitlebarButtonPress *press = [URSTitlebarButtonPress new];

    [press beginOnTitlebar: bar button: 0 mouseButton: 1];
    [press cancel];
    PASS(![press tracking], "a cancelled press is no longer tracked");
    PASS([press pressedButtonForTitlebar: bar] == -1, "and shows nothing pressed");
    PASS([press releaseOverButton: 0 mouseButton: 1] == -1,
         "a release after it performs nothing");
    PASS([press titlebar] == 0, "it forgets the title bar");
  END_SET("cancel")

  [arp release];
  return 0;
}
