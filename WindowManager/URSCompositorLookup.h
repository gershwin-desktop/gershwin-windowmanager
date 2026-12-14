/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: GPL-2.0-or-later OR BSD-2-Clause
 */

#import <Foundation/Foundation.h>

/* The compositor, for code that is built without URSCompositingManager.h
   (the xcb layer) and so finds it by name.  Callers type the result with the
   protocol that says what they ask of it. */

/* The shared compositor, or nil when it is not linked in. */
id URSCompositor(void);

/* The shared compositor while it is compositing, nil otherwise. */
id URSActiveCompositor(void);
