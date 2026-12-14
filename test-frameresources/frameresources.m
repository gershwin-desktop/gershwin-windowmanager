/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later OR BSD-2-Clause
 */

// Every window the window manager frames gets cursors, a graphics context
// and the cursor font from the X server.  They have to go back when the
// window closes: the server keeps them as long as the window manager runs,
// so a session that opens windows all day grows the X server without end.
// Counts the window manager's cursors, fonts, graphics contexts and pixmaps
// with the X-Resource extension before and after windows come and go or
// change size.
//
// Needs a live X server with the window manager running.
// Run with:  gnustep-tests test-frameresources

#import <Foundation/Foundation.h>
#import <X11/Xlib.h>
#import <X11/Xatom.h>
#import <unistd.h>

#import "Testing.h"

/* libXRes ships without its header in the build environment. */
typedef struct {
  XID resource_base;
  XID resource_mask;
} ClientInfo;

typedef struct {
  Atom resource_type;
  unsigned int count;
} ResourceTypeCount;

extern Status XResQueryClients(Display *dpy, int *num_clients, ClientInfo **clients);
extern Status XResQueryClientResources(Display *dpy, XID xid, int *num_types,
                                       ResourceTypeCount **types);

static const int kWindows = 4;

/* The window manager's resource base: the client that created the window
 * named by _NET_SUPPORTING_WM_CHECK on the root window. */
static XID windowManagerBase(Display *dpy)
{
  Atom check = XInternAtom(dpy, "_NET_SUPPORTING_WM_CHECK", False);
  Atom type;
  int format;
  unsigned long items, after;
  unsigned char *data = NULL;
  XID base = 0;

  if (XGetWindowProperty(dpy, DefaultRootWindow(dpy), check, 0, 1, False, XA_WINDOW, &type,
                         &format, &items, &after, &data) != Success ||
      items == 0) {
    return 0;
  }
  Window wmWindow = *(Window *)data;
  XFree(data);

  int count = 0;
  ClientInfo *clients = NULL;
  XResQueryClients(dpy, &count, &clients);
  for (int i = 0; i < count; i++) {
    if ((wmWindow & ~clients[i].resource_mask) == clients[i].resource_base) {
      base = clients[i].resource_base;
    }
  }
  XFree(clients);
  return base;
}

static unsigned int resourceCount(Display *dpy, XID base, const char *typeName)
{
  Atom wanted = XInternAtom(dpy, typeName, False);
  int count = 0;
  ResourceTypeCount *types = NULL;
  unsigned int total = 0;

  XResQueryClientResources(dpy, base, &count, &types);
  for (int i = 0; i < count; i++) {
    if (types[i].resource_type == wanted) {
      total = types[i].count;
    }
  }
  XFree(types);
  return total;
}

/* Whether the window manager has reparented w into a frame. */
static BOOL isFramed(Display *dpy, Window w)
{
  Window root, parent, *children = NULL;
  unsigned int n = 0;

  if (!XQueryTree(dpy, w, &root, &parent, &children, &n)) {
    return NO;
  }
  if (children != NULL) {
    XFree(children);
  }
  return parent != root;
}

/* Opens a window, waits for its frame, then destroys it and gives the
 * window manager time to run the close animation and drop the frame. */
static void openAndCloseWindow(Display *dpy)
{
  Window w = XCreateSimpleWindow(dpy, DefaultRootWindow(dpy), 100, 100, 240, 120, 0, 0,
                                 WhitePixel(dpy, DefaultScreen(dpy)));
  XStoreName(dpy, w, "Frame resources");
  XMapWindow(dpy, w);
  XSync(dpy, False);
  for (int i = 0; i < 40 && !isFramed(dpy, w); i++) {
    usleep(50000);
  }
  usleep(300000);
  XDestroyWindow(dpy, w);
  XSync(dpy, False);
  usleep(1500000);
}

/* Resizes a framed window a few times: the title bar gets new pixmaps for
 * each width, and the ones they replace have to go back. */
static int pixmapsLeftByResizing(Display *dpy, XID base)
{
  Window w = XCreateSimpleWindow(dpy, DefaultRootWindow(dpy), 100, 100, 240, 120, 0, 0,
                                 WhitePixel(dpy, DefaultScreen(dpy)));
  XStoreName(dpy, w, "Frame resources");
  XMapWindow(dpy, w);
  XSync(dpy, False);
  for (int i = 0; i < 40 && !isFramed(dpy, w); i++) {
    usleep(50000);
  }
  usleep(500000);
  XResizeWindow(dpy, w, 260, 120);
  XSync(dpy, False);
  usleep(500000);
  unsigned int pixmaps = resourceCount(dpy, base, "PIXMAP");
  for (int i = 0; i < kWindows; i++) {
    XResizeWindow(dpy, w, (unsigned int)(280 + 20 * i), 120);
    XSync(dpy, False);
    usleep(300000);
  }
  XResizeWindow(dpy, w, 260, 120);
  XSync(dpy, False);
  usleep(500000);
  int more = (int)resourceCount(dpy, base, "PIXMAP") - (int)pixmaps;
  XDestroyWindow(dpy, w);
  XSync(dpy, False);
  usleep(1500000);
  return more;
}

int main(void)
{
  NSAutoreleasePool *arp = [NSAutoreleasePool new];
  Display *dpy = XOpenDisplay(NULL);

  START_SET("frame resources")
  if (dpy == NULL) {
    SKIP("no X server")
  }
  XID base = windowManagerBase(dpy);
  if (base == 0) {
    SKIP("no window manager running")
  }

  /* The first window loads what is shared between frames. */
  openAndCloseWindow(dpy);
  unsigned int cursors = resourceCount(dpy, base, "CURSOR");
  unsigned int fonts = resourceCount(dpy, base, "FONT");
  unsigned int gcs = resourceCount(dpy, base, "GC");
  unsigned int framePixmaps = resourceCount(dpy, base, "PIXMAP");

  for (int i = 0; i < kWindows; i++) {
    openAndCloseWindow(dpy);
  }

  int moreCursors = (int)resourceCount(dpy, base, "CURSOR") - (int)cursors;
  int moreFonts = (int)resourceCount(dpy, base, "FONT") - (int)fonts;
  int moreGCs = (int)resourceCount(dpy, base, "GC") - (int)gcs;
  int moreFramePixmaps = (int)resourceCount(dpy, base, "PIXMAP") - (int)framePixmaps;
  PASS(moreCursors <= 0, "closed windows leave no cursors behind (%d more)", moreCursors);
  PASS(moreFonts <= 0, "closed windows leave no fonts behind (%d more)", moreFonts);
  PASS(moreGCs <= 0, "closed windows leave no graphics contexts behind (%d more)", moreGCs);
  PASS(moreFramePixmaps <= 0, "closed windows leave no pixmaps behind (%d more)",
       moreFramePixmaps);

  int morePixmaps = pixmapsLeftByResizing(dpy, base);
  PASS(morePixmaps <= 0, "resizing a window leaves no pixmaps behind (%d more)", morePixmaps);
  END_SET("frame resources")

  if (dpy != NULL) {
    XCloseDisplay(dpy);
  }
  [arp release];
  return 0;
}
