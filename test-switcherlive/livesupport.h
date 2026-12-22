/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// Test windows and key presses for the live Alt-Tab and overview tests.
// The window manager must be running on DISPLAY (with compositing for the
// overview).  Each test window answers WM_DELETE_WINDOW the way its
// behavior says: go, stay, or ask with a dialog transient for it.

#import <Foundation/Foundation.h>
#import <xcb/xcb.h>
#import <X11/Xlib.h>
#import <X11/keysym.h>
#import <X11/extensions/XTest.h>
#import <string.h>
#import <unistd.h>

typedef enum {
  LiveClosesWhenAsked,
  LiveRefusesToClose,
  LiveAsksWithDialog
} LiveCloseBehavior;

#define LIVE_MAX_WINDOWS 32

static xcb_connection_t *conn;
static xcb_screen_t *screen;
static Display *dpy;
static xcb_window_t liveWindows[LIVE_MAX_WINDOWS];
static LiveCloseBehavior liveBehaviors[LIVE_MAX_WINDOWS];
static int liveDeleteRequests[LIVE_MAX_WINDOWS];
static int liveWindowCount;
// The dialog the last window asked with, XCB_WINDOW_NONE before.
static xcb_window_t liveDialog;

static xcb_atom_t liveAtom(const char *name)
{
  xcb_intern_atom_reply_t *r =
      xcb_intern_atom_reply(conn, xcb_intern_atom(conn, 0, strlen(name), name), NULL);
  xcb_atom_t a = r ? r->atom : XCB_ATOM_NONE;
  free(r);
  return a;
}

static BOOL liveConnect(void)
{
  int eventBase, errorBase, major, minor;

  conn = xcb_connect(NULL, NULL);
  dpy = XOpenDisplay(NULL);
  if (xcb_connection_has_error(conn) || dpy == NULL ||
      !XTestQueryExtension(dpy, &eventBase, &errorBase, &major, &minor)) {
    printf("No X server with XTest\n");
    return NO;
  }
  screen = xcb_setup_roots_iterator(xcb_get_setup(conn)).data;
  return YES;
}

static xcb_window_t liveCreate(const char *title, const char *wmClass, size_t classLength,
                               int16_t x, int16_t y, xcb_window_t transientFor)
{
  xcb_window_t w = xcb_generate_id(conn);
  uint32_t mask = XCB_CW_BACK_PIXEL | XCB_CW_EVENT_MASK;
  uint32_t values[] = { screen->white_pixel, XCB_EVENT_MASK_STRUCTURE_NOTIFY };
  xcb_atom_t protocols = liveAtom("WM_DELETE_WINDOW");

  xcb_create_window(conn, XCB_COPY_FROM_PARENT, w, screen->root, x, y, 320, 200, 0,
                    XCB_WINDOW_CLASS_INPUT_OUTPUT, screen->root_visual, mask, values);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_NAME, XCB_ATOM_STRING, 8,
                      strlen(title), title);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_CLASS, XCB_ATOM_STRING, 8,
                      classLength, wmClass);
  xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, liveAtom("WM_PROTOCOLS"),
                      XCB_ATOM_ATOM, 32, 1, &protocols);
  if (transientFor != XCB_WINDOW_NONE) {
    xcb_change_property(conn, XCB_PROP_MODE_REPLACE, w, XCB_ATOM_WM_TRANSIENT_FOR,
                        XCB_ATOM_WINDOW, 32, 1, &transientFor);
  }
  xcb_map_window(conn, w);
  xcb_flush(conn);
  return w;
}

static int liveIndexOf(xcb_window_t w)
{
  int i;

  for (i = 0; i < liveWindowCount; i++) {
    if (liveWindows[i] == w) {
      return i;
    }
  }
  return -1;
}

// Answers what the window manager sent meanwhile.
static void livePump(void)
{
  xcb_generic_event_t *event;
  xcb_atom_t deleteWindow = liveAtom("WM_DELETE_WINDOW");

  while ((event = xcb_poll_for_event(conn)) != NULL) {
    if ((event->response_type & 0x7f) == XCB_CLIENT_MESSAGE) {
      xcb_client_message_event_t *message = (xcb_client_message_event_t *)event;
      int i = liveIndexOf(message->window);
      if (i >= 0 && message->data.data32[0] == deleteWindow) {
        liveDeleteRequests[i]++;
        if (liveBehaviors[i] == LiveClosesWhenAsked) {
          xcb_destroy_window(conn, message->window);
        } else if (liveBehaviors[i] == LiveAsksWithDialog && liveDialog == XCB_WINDOW_NONE) {
          liveDialog = liveCreate("Save changes?", "dialog\0LiveTest", sizeof("dialog\0LiveTest"),
                                  200, 200, message->window);
        }
        xcb_flush(conn);
      }
    }
    free(event);
  }
}

static void liveWait(int milliseconds)
{
  int waited;

  for (waited = 0; waited < milliseconds; waited += 20) {
    livePump();
    usleep(20000);
  }
  livePump();
}

static BOOL liveIsClient(xcb_window_t w)
{
  xcb_get_property_reply_t *r = xcb_get_property_reply(
      conn, xcb_get_property(conn, 0, screen->root, liveAtom("_NET_CLIENT_LIST"),
                             XCB_ATOM_WINDOW, 0, 1024), NULL);
  BOOL found = NO;
  int i, n;

  if (r) {
    n = xcb_get_property_value_length(r) / (int)sizeof(xcb_window_t);
    xcb_window_t *ids = xcb_get_property_value(r);
    for (i = 0; i < n; i++) {
      if (ids[i] == w) {
        found = YES;
      }
    }
  }
  free(r);
  return found;
}

static xcb_window_t liveActiveWindow(void)
{
  xcb_get_property_reply_t *r = xcb_get_property_reply(
      conn, xcb_get_property(conn, 0, screen->root, liveAtom("_NET_ACTIVE_WINDOW"),
                             XCB_ATOM_WINDOW, 0, 1), NULL);
  xcb_window_t w = XCB_WINDOW_NONE;

  if (r && xcb_get_property_value_length(r) >= (int)sizeof(xcb_window_t)) {
    w = *(xcb_window_t *)xcb_get_property_value(r);
  }
  free(r);
  return w;
}

static BOOL liveWaitForActive(xcb_window_t w)
{
  int i;

  for (i = 0; i < 60; i++) {
    if (liveActiveWindow() == w) {
      return YES;
    }
    liveWait(50);
  }
  return NO;
}

// A document window of the given application, managed and active.
static xcb_window_t liveOpen(const char *title, const char *application,
                             LiveCloseBehavior behavior)
{
  char wmClass[128];
  size_t instanceLength = strlen(application) + 1;
  size_t classLength = instanceLength + strlen(application) + 1;
  int i;

  memcpy(wmClass, application, instanceLength);
  memcpy(wmClass + instanceLength, application, strlen(application) + 1);
  xcb_window_t w = liveCreate(title, wmClass, classLength,
                              (int16_t)(60 + 40 * liveWindowCount),
                              (int16_t)(60 + 30 * liveWindowCount), XCB_WINDOW_NONE);
  liveWindows[liveWindowCount] = w;
  liveBehaviors[liveWindowCount] = behavior;
  liveDeleteRequests[liveWindowCount] = 0;
  liveWindowCount++;
  for (i = 0; i < 100 && !liveIsClient(w); i++) {
    liveWait(30);
  }
  liveWaitForActive(w);
  return w;
}

static int liveDeleteRequestsOf(xcb_window_t w)
{
  int i = liveIndexOf(w);
  return i >= 0 ? liveDeleteRequests[i] : 0;
}

static void liveKey(KeySym keysym, BOOL down)
{
  XTestFakeKeyEvent(dpy, XKeysymToKeycode(dpy, keysym), down, CurrentTime);
  XSync(dpy, False);
  liveWait(60);
}

static void livePress(KeySym keysym)
{
  liveKey(keysym, YES);
  liveKey(keysym, NO);
}

// Whether some client holds the pointer grabbed (the overview does).
static BOOL livePointerGrabbed(void)
{
  xcb_grab_pointer_reply_t *r = xcb_grab_pointer_reply(conn,
      xcb_grab_pointer(conn, 0, screen->root, 0, XCB_GRAB_MODE_ASYNC, XCB_GRAB_MODE_ASYNC,
                       XCB_NONE, XCB_NONE, XCB_CURRENT_TIME), NULL);
  BOOL grabbed = !r || r->status == XCB_GRAB_STATUS_ALREADY_GRABBED;
  free(r);
  xcb_ungrab_pointer(conn, XCB_CURRENT_TIME);
  xcb_flush(conn);
  return grabbed;
}

static void liveCloseAll(void)
{
  int i;

  for (i = 0; i < liveWindowCount; i++) {
    xcb_destroy_window(conn, liveWindows[i]);
  }
  if (liveDialog != XCB_WINDOW_NONE) {
    xcb_destroy_window(conn, liveDialog);
  }
  xcb_flush(conn);
  liveWait(300);
  XCloseDisplay(dpy);
  xcb_disconnect(conn);
}
