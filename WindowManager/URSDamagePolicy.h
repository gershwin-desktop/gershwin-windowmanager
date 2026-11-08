/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import <Foundation/Foundation.h>

// What the compositor knows about a window when it decides whether to watch
// it with an X Damage object.
typedef struct {
  BOOL viewable;
  BOOL overrideRedirect;
  BOOL createdByWindowManager;
  BOOL childOfRoot;
} URSDamageCandidate;

// Whether the window needs its Damage object now.  An unmapped top-level
// window of a client that the client cannot map behind the window manager's
// back (it is not override-redirect) is answered only once its MapRequest
// arrives, and the object is created there, before the window manager maps
// it: until then it would only lengthen the X server's damage list of the
// screen pixmap, which the server walks once per window on every page flip.
BOOL URSWindowNeedsDamageObject(URSDamageCandidate candidate);
