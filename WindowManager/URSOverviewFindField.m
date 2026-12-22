/*
 * Copyright (c) 2026 Simon Peter
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#import "URSOverviewFindField.h"
#import "URSCompositingManager.h"
#import <GNUstepGUI/GSDisplayServer.h>

// The panel is the text field and its inset on both sides: the field is
// 22 px high, as every text field of the desktop.
static const CGFloat URSFindFieldTextHeight = 22.0;
static const CGFloat URSFindFieldMinWidth = 260.0;
static const CGFloat URSFindFieldMaxWidth = 520.0;
static const CGFloat URSFindFieldCornerRadius = 10.0;
static const CGFloat URSFindFieldInset = 6.0;
#define URSFindFieldHeight (URSFindFieldTextHeight + 2 * URSFindFieldInset)
static const CGFloat URSFindFieldTextPadding = 8.0;

@interface URSOverviewFindFieldView : NSView
@property (copy, nonatomic) NSString *text;
@property (assign, nonatomic) BOOL roundedCorners;
@end

@implementation URSOverviewFindFieldView

+ (NSDictionary *)textAttributes {
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    // The end is what was just typed, so that is the part kept in view.
    [style setLineBreakMode:NSLineBreakByTruncatingHead];
    // The 13 pt system font every text field of the desktop types in.
    return @{ NSFontAttributeName: [NSFont systemFontOfSize:13.0],
              NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.15 alpha:1.0],
              NSParagraphStyleAttributeName: style };
}

- (BOOL)isOpaque {
    return NO;
}

- (void)drawRect:(NSRect)dirtyRect {
    // Cleared, not filled with clear color, so no old pixels show through
    // the rounded corners under the compositor.
    NSRectFillUsingOperation([self bounds], NSCompositeClear);

    // The panel of the Alt-Tab list: light grey with a mid grey edge.
    NSBezierPath *panel = self.roundedCorners
        ? [NSBezierPath bezierPathWithRoundedRect:[self bounds]
                                          xRadius:URSFindFieldCornerRadius
                                          yRadius:URSFindFieldCornerRadius]
        : [NSBezierPath bezierPathWithRect:[self bounds]];
    [[NSColor colorWithCalibratedWhite:0.75 alpha:0.95] set];
    [panel fill];
    [[NSColor colorWithCalibratedWhite:0.55 alpha:0.8] set];
    [panel setLineWidth:1.0];
    [panel stroke];

    // A sunken white text field inside it.
    NSRect field = NSInsetRect([self bounds], URSFindFieldInset, URSFindFieldInset);
    [[NSColor whiteColor] set];
    NSRectFill(field);
    [[NSColor colorWithCalibratedWhite:0.4 alpha:1.0] set];
    NSFrameRect(field);

    NSDictionary *attributes = [[self class] textAttributes];
    NSFont *font = [attributes objectForKey:NSFontAttributeName];
    CGFloat textHeight = [font ascender] - [font descender];
    NSRect textRect = NSInsetRect(field, URSFindFieldTextPadding, 0);
    textRect.size.width -= 2.0;
    textRect.origin.y = floor(NSMinY(field) + (NSHeight(field) - textHeight) * 0.5);
    textRect.size.height = textHeight;
    [self.text drawInRect:textRect withAttributes:attributes];

    // The insertion point after the text says that typing goes on here.
    CGFloat textWidth = MIN([self.text sizeWithAttributes:attributes].width, NSWidth(textRect));
    CGFloat caretX = floor(NSMinX(textRect) + textWidth) + 1.0;
    [[NSColor blackColor] set];
    NSRectFill(NSMakeRect(caretX, NSMinY(textRect), 1.0, textHeight));
}

@end

@implementation URSOverviewFindField

- (instancetype)init {
    NSRect frame = NSMakeRect(0, 0, URSFindFieldMinWidth, URSFindFieldHeight);
    self = [super initWithContentRect:frame
                            styleMask:NSBorderlessWindowMask
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (self) {
        // Above the Dock and the menu bar, which the overview leaves in place.
        [self setLevel:NSPopUpMenuWindowLevel + 10];
        [self setOpaque:NO];
        [self setHasShadow:YES];
        [self setBackgroundColor:[NSColor clearColor]];
        [self setIgnoresMouseEvents:YES];
        [self setReleasedWhenClosed:NO];
        [self setContentView:[[URSOverviewFindFieldView alloc] initWithFrame:frame]];
    }
    return self;
}

- (CGFloat)heightInPixels {
    return URSFindFieldHeight * [self userSpaceScaleFactor];
}

- (void)showText:(NSString *)text atTopOfArea:(NSRect)area {
    URSOverviewFindFieldView *view = (URSOverviewFindFieldView *)[self contentView];
    view.text = text;
    URSCompositingManager *compositor = [URSCompositingManager sharedManager];
    view.roundedCorners = [compositor compositingActive];

    // Window frames are in device pixels, the view draws in points.
    CGFloat scale = [self userSpaceScaleFactor];
    NSSize textSize = [text sizeWithAttributes:[URSOverviewFindFieldView textAttributes]];
    CGFloat width = ceil(textSize.width) + 2 * (URSFindFieldInset + URSFindFieldTextPadding) + 4.0;
    width = MIN(MAX(width, URSFindFieldMinWidth), URSFindFieldMaxWidth);
    NSSize size = NSMakeSize(width * scale, URSFindFieldHeight * scale);

    // Root pixels count down from the top, window frames up from the bottom.
    NSScreen *screen = [NSScreen mainScreen] ?: [[NSScreen screens] firstObject];
    CGFloat screenHeight = NSHeight([screen frame]);
    NSRect frame = NSMakeRect(round(NSMidX(area) - size.width * 0.5),
                              round(screenHeight - NSMinY(area) - size.height),
                              size.width, size.height);
    [self setFrame:frame display:NO];
    if (view.roundedCorners) {
        // -windowNumber is the backend's tag, not the X window id.
        xcb_window_t xid = (xcb_window_t)(uintptr_t)[GSCurrentServer() windowDevice:[self windowNumber]];
        [compositor setShadowCornerRadius:URSFindFieldCornerRadius * scale forWindow:xid];
    }
    [view setFrame:NSMakeRect(0, 0, width, URSFindFieldHeight)];
    [view setNeedsDisplay:YES];
    // Drawn now: the overview's event loop may not let the run loop turn
    // before the next key, and a field lagging behind the typing misleads.
    [view displayIfNeeded];
    [self orderFrontRegardless];
}

- (void)hide {
    [self orderOut:nil];
}

@end
