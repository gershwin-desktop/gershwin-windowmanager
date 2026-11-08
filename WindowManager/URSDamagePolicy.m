/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSDamagePolicy.h"

BOOL URSWindowNeedsDamageObject(URSDamageCandidate candidate)
{
  if (candidate.viewable || candidate.overrideRedirect)
    {
      return YES;
    }
  // The window manager maps its own windows itself, and a child is mapped
  // by its client directly; neither passes a MapRequest to create it in.
  if (candidate.createdByWindowManager || !candidate.childOfRoot)
    {
      return YES;
    }
  return NO;
}
