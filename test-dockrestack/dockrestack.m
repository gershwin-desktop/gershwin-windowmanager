/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later OR BSD-2-Clause
 */

// Raising a window put its frame on top of everything, after which the
// window manager raised every dock (the Dock, the menu bar) back over it,
// one after the other in no particular order.  Each click into a window
// thus restacked the frame and every dock, and woke the compositor and
// each client watching the stacking order for each of them.  A raised
// window has to go straight to where it ends up: right below the docks,
// with the docks left alone.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-dockrestack

#import <Foundation/Foundation.h>
#import <X11/Xlib.h>
#import <X11/Xatom.h>
#import <unistd.h>

#import "Testing.h"

static BOOL windowManagerRunning(Display *dpy)
{
  Atom check = XInternAtom(dpy, "_NET_SUPPORTING_WM_CHECK", False);
  Atom type;
  int format;
  unsigned long n, after;
  unsigned char *data = NULL;

  if (XGetWindowProperty(dpy, DefaultRootWindow(dpy), check, 0, 1, False, XA_WINDOW, &type,
                         &format, &n, &after, &data) != Success) {
    return NO;
  }
  BOOL running = (n == 1);
  if (data != NULL) {
    XFree(data);
  }
  return running;
}

static Window parentOf(Display *dpy, Window w)
{
  Window root, parent = 0, *children = NULL;
  unsigned int n = 0;

  if (XQueryTree(dpy, w, &root, &parent, &children, &n) && children != NULL) {
    XFree(children);
  }
  return parent;
}

/* Position of w among the root's children, bottom first; -1 if absent. */
static int stackingIndex(Display *dpy, Window w)
{
  Window root, parent, *children = NULL;
  unsigned int n = 0;
  int index = -1;

  if (!XQueryTree(dpy, DefaultRootWindow(dpy), &root, &parent, &children, &n)) {
    return -1;
  }
  for (unsigned int i = 0; i < n; i++) {
    if (children[i] == w) {
      index = (int)i;
    }
  }
  if (children != NULL) {
    XFree(children);
  }
  return index;
}

static Window mapWindow(Display *dpy, int x, int y, int w, int h, BOOL dock)
{
  Window win = XCreateSimpleWindow(dpy, DefaultRootWindow(dpy), x, y, w, h, 0, 0,
                                   WhitePixel(dpy, DefaultScreen(dpy)));
  XStoreName(dpy, win, dock ? "Dock restack dock" : "Dock restack window");
  if (dock) {
    Atom type = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE", False);
    Atom dockType = XInternAtom(dpy, "_NET_WM_WINDOW_TYPE_DOCK", False);
    XChangeProperty(dpy, win, type, XA_ATOM, 32, PropModeReplace, (unsigned char *)&dockType, 1);
  }
  XMapWindow(dpy, win);
  XSync(dpy, False);
  usleep(800000);
  return win;
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  Display *dpy = XOpenDisplay(NULL);
  Display *watcher = XOpenDisplay(NULL);

  START_SET("dock restack")
  if (dpy == NULL || watcher == NULL) {
    SKIP("no X server")
  }
  if (!windowManagerRunning(dpy)) {
    SKIP("no window manager running")
  }

  Window lower = mapWindow(dpy, 300, 200, 200, 30, YES);
  Window upper = mapWindow(dpy, 300, 260, 200, 30, YES);
  Window first = mapWindow(dpy, 120, 120, 240, 160, NO);
  Window second = mapWindow(dpy, 160, 160, 240, 160, NO);
  Window frame = parentOf(dpy, first);

  PASS(stackingIndex(dpy, frame) < stackingIndex(dpy, lower) &&
         stackingIndex(dpy, frame) < stackingIndex(dpy, upper),
       "a new window maps below the docks");
  BOOL docksInOrder = stackingIndex(dpy, lower) < stackingIndex(dpy, upper);

  XSelectInput(watcher, DefaultRootWindow(watcher), SubstructureNotifyMask);
  XSync(watcher, False);

  /* The first window lies under the second; raising it is a real move. */
  XRaiseWindow(dpy, first);
  XSync(dpy, False);
  usleep(800000);

  int frameMoves = 0, otherMoves = 0;
  while (XPending(watcher) > 0) {
    XEvent ev;
    XNextEvent(watcher, &ev);
    if (ev.type != ConfigureNotify) {
      continue;
    }
    if (ev.xconfigure.window == frame) {
      frameMoves++;
    } else {
      otherMoves++;
    }
  }

  PASS(frameMoves == 1, "the raised window is restacked once (%d)", frameMoves);
  PASS(otherMoves == 0, "no other window is restacked (%d)", otherMoves);
  PASS(stackingIndex(dpy, frame) > stackingIndex(dpy, parentOf(dpy, second)),
       "the raised window is above the other window");
  PASS(stackingIndex(dpy, frame) < stackingIndex(dpy, lower) &&
         stackingIndex(dpy, frame) < stackingIndex(dpy, upper),
       "the raised window stays below the docks");
  PASS((stackingIndex(dpy, lower) < stackingIndex(dpy, upper)) == docksInOrder,
       "the docks keep their order");

  XDestroyWindow(dpy, second);
  XDestroyWindow(dpy, first);
  XDestroyWindow(dpy, upper);
  XDestroyWindow(dpy, lower);
  XSync(dpy, False);
  usleep(500000);
  END_SET("dock restack")

  if (watcher != NULL) {
    XCloseDisplay(watcher);
  }
  if (dpy != NULL) {
    XCloseDisplay(dpy);
  }
  [arp release];
  return 0;
}
