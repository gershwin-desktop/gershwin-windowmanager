//
//  URSWindowSwitcherOverlay.m
//  uroswm - Alt-Tab Window Switcher Overlay
//
//  Visual overlay showing application icons and names during Alt-Tab cycling
//  Displays a horizontal strip with rounded rect background, icons, and app name
//
//  The rounded corners are only transparent while this window manager's own
//  compositor runs: the GNUstep backend already gives the window a 32-bit
//  ARGB visual and the compositor redirects all windows.  Without compositing
//  the corners are drawn square instead.
//

#import "URSWindowSwitcherOverlay.h"
#import "URSCompositingManager.h"
#import "URSSwitcherListLayout.h"
#import "URSOverviewTitleLabel.h"
#import <GNUstepGUI/GSDisplayServer.h>

// Constants for the switcher appearance.  The icon size, the highlight's
// padding and the panel's edge padding are the icon row's
// (URSSwitcherListLayout), so the highlight keeps the same distance to
// every edge of the panel.
static const CGFloat kCornerRadius = 22.0;
static const CGFloat kSelectionCornerRadius = 8.0;
static const CGFloat kPlaceholderCornerRadius = 12.0;
static const CGFloat kTitleHeight = 20.0;
// Between the highlight and the title under it, the 8 px the desktop
// leaves between a control and its label.
static const CGFloat kTitleGap = 8.0;
// The panel never grows wider than this, however wide the screen.
static const CGFloat kMaxPanelWidth = 800.0;

// The title's font: the 13 pt system font a label of the desktop uses.
static NSFont *URSSwitcherTitleFont(void) {
    return [NSFont systemFontOfSize:13.0];
}

#pragma mark - URSWindowSwitcherOverlayView

@interface URSWindowSwitcherOverlayView : NSView
@property (strong, nonatomic) NSArray *titles;
@property (strong, nonatomic) NSArray *icons;  // Array of NSImage objects (or NSNull for missing icons)
@property (strong, nonatomic) NSArray *minimized;  // NSNumber BOOLs, may be nil
@property (assign, nonatomic) NSInteger selectedIndex;
@property (strong, nonatomic) URSSwitcherListLayout *layout;
@property (assign, nonatomic) BOOL useRoundedCorners;  // Whether to use rounded corners
@end

@implementation URSWindowSwitcherOverlayView

- (BOOL)isOpaque {
    return NO;
}

- (void)drawRect:(NSRect)dirtyRect {
    // Clear the background
    [[NSColor clearColor] set];
    NSRectFill(self.bounds);
    
    if (!self.titles || [self.titles count] == 0) {
        return;
    }
    
    NSInteger count = [self.titles count];
    
    // Draw the rounded or square rectangle background with translucency
    NSBezierPath *backgroundPath;
    if (self.useRoundedCorners) {
        backgroundPath = [NSBezierPath bezierPathWithRoundedRect:self.bounds
                                                         xRadius:kCornerRadius
                                                         yRadius:kCornerRadius];
    } else {
        // Square corners when compositing is disabled
        backgroundPath = [NSBezierPath bezierPathWithRect:self.bounds];
    }
    
    // Light grey background
    [[NSColor colorWithCalibratedWhite:0.75 alpha:0.95] set];
    [backgroundPath fill];
    
    // Medium grey border
    [[NSColor colorWithCalibratedWhite:0.55 alpha:0.8] set];
    [backgroundPath setLineWidth:1.0];
    [backgroundPath stroke];
    
    // Icons smaller than full size stay centered on the row of full ones.
    // The highlight around a full size icon stands kTitleGap above the
    // title and the panel's padding below its top, as far as it stands
    // from its sides.
    CGFloat iconSize = self.layout.iconSize;
    CGFloat iconY = URSSwitcherListPadding + kTitleHeight + kTitleGap +
        URSSwitcherListSelectionPadding + floor((URSSwitcherListIconSize - iconSize) / 2.0);
    NSRange shown = self.layout.shownRange;

    // Draw each icon slot
    for (NSInteger i = (NSInteger)shown.location; i < (NSInteger)NSMaxRange(shown) && i < count; i++) {
        CGFloat x = [self.layout iconXAtIndex:(NSUInteger)i];
        NSRect iconRect = NSMakeRect(x, iconY, iconSize, iconSize);
        
        // Draw selection highlight for the current item - always use rounded corners
        if (i == self.selectedIndex) {
            NSRect selectionRect = NSInsetRect(iconRect, -URSSwitcherListSelectionPadding,
                                               -URSSwitcherListSelectionPadding);
            NSBezierPath *selectionPath = [NSBezierPath bezierPathWithRoundedRect:selectionRect
                                                                          xRadius:kSelectionCornerRadius
                                                                          yRadius:kSelectionCornerRadius];
            [[NSColor colorWithCalibratedWhite:0.35 alpha:0.6] set];
            [selectionPath fill];
            
            // Dark grey border for selection
            [[NSColor colorWithCalibratedWhite:0.25 alpha:0.8] set];
            [selectionPath setLineWidth:2.0];
            [selectionPath stroke];
        }
        
        // Faded like a window put away, so the list shows what minimizing
        // from the switcher did without the window leaving it.
        BOOL minimized = i < (NSInteger)[self.minimized count] &&
            [[self.minimized objectAtIndex:i] boolValue];
        CGFloat fraction = minimized ? 0.4 : 1.0;

        // Try to get the actual app icon
        NSImage *appIcon = nil;
        if (self.icons && i < [self.icons count]) {
            id iconObject = [self.icons objectAtIndex:i];
            if ([iconObject isKindOfClass:[NSImage class]]) {
                appIcon = (NSImage *)iconObject;
            }
        }
        
        if (appIcon) {
            // Draw the actual application icon
            [appIcon drawInRect:iconRect
                       fromRect:NSZeroRect
                      operation:NSCompositeSourceOver
                       fraction:fraction];
        } else {
            // Fallback: Draw a placeholder icon with app initial (as before)
            NSBezierPath *iconPath = [NSBezierPath bezierPathWithRoundedRect:iconRect
                                                                     xRadius:kPlaceholderCornerRadius
                                                                     yRadius:kPlaceholderCornerRadius];
            
            // Generate a color based on the title
            NSString *title = [self.titles objectAtIndex:i];
            CGFloat hue = (CGFloat)(([title hash] % 100) / 100.0);
            NSColor *iconColor = [NSColor colorWithCalibratedHue:hue
                                                      saturation:0.6
                                                      brightness:0.7
                                                           alpha:fraction];
            [iconColor set];
            [iconPath fill];
            
            // Draw app initial in the icon
            NSString *initial = @"?";
            if (title && [title length] > 0) {
                initial = [[title substringToIndex:1] uppercaseString];
            }
            
            NSDictionary *initialAttrs = @{
                NSFontAttributeName: [NSFont boldSystemFontOfSize:32 * iconSize / URSSwitcherListIconSize],
                NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.15 alpha:1.0]
            };
            
            NSSize initialSize = [initial sizeWithAttributes:initialAttrs];
            NSPoint initialPoint = NSMakePoint(x + (iconSize - initialSize.width) / 2,
                                               iconY + (iconSize - initialSize.height) / 2);
            [initial drawAtPoint:initialPoint withAttributes:initialAttrs];
        }
    }
    
    // Draw the selected app name centered at the bottom
    if (self.selectedIndex >= 0 && self.selectedIndex < count) {
        NSString *selectedTitle = [self.titles objectAtIndex:self.selectedIndex];
        
        if (self.selectedIndex < (NSInteger)[self.minimized count] &&
            [[self.minimized objectAtIndex:self.selectedIndex] boolValue]) {
            selectedTitle = [selectedTitle stringByAppendingString:@" (minimized)"];
        }
        
        NSDictionary *titleAttrs = @{
            NSFontAttributeName: URSSwitcherTitleFont(),
            NSForegroundColorAttributeName: [NSColor colorWithCalibratedWhite:0.15 alpha:1.0]
        };
        // A title wider than the panel loses its middle to an ellipsis, so
        // its start and a "(minimized)" at its end both stay readable.
        NSString *shownTitle = URSStringTruncatedInMiddle(selectedTitle, titleAttrs,
                                                          NSWidth(self.bounds) - 2 * URSSwitcherListPadding);
        NSSize titleSize = [shownTitle sizeWithAttributes:titleAttrs];
        [shownTitle drawAtPoint:NSMakePoint(floor((NSWidth(self.bounds) - titleSize.width) / 2),
                                            URSSwitcherListPadding)
                 withAttributes:titleAttrs];
    }
}

@end

#pragma mark - URSWindowSwitcherOverlay

@implementation URSWindowSwitcherOverlay
{
    // Where the panel belongs: the usable part of the primary monitor, in the
    // device pixels and y-up coordinates window frames use.
    NSRect _screenFrame;
}

+ (instancetype)sharedOverlay {
    static URSWindowSwitcherOverlay *sharedOverlay = nil;
    @synchronized(self) {
        if (!sharedOverlay) {
            sharedOverlay = [[URSWindowSwitcherOverlay alloc] init];
        }
    }
    return sharedOverlay;
}

- (instancetype)init {
    // Start with a reasonable default size
    NSRect contentRect = NSMakeRect(0, 0, URSSwitcherListMinPanelWidth, 140);
    
    self = [super initWithContentRect:contentRect
                            styleMask:NSBorderlessWindowMask
                              backing:NSBackingStoreBuffered
                                defer:NO];
    
    if (self) {
        // Configure window appearance
        // Use NSPopUpMenuWindowLevel + 1 to ensure it's above all windows including menus
        // NSStatusWindowLevel (25) or NSPopUpMenuWindowLevel (101) are good choices
        [self setLevel:NSPopUpMenuWindowLevel + 10];  // Above everything
        [self setHasShadow:YES];
        [self setOpaque:NO];
        [self setBackgroundColor:[NSColor clearColor]];
        [self setIgnoresMouseEvents:YES];
        [self setCollectionBehavior:NSWindowCollectionBehaviorCanJoinAllSpaces |
                                    NSWindowCollectionBehaviorStationary |
                                    NSWindowCollectionBehaviorFullScreenAuxiliary];
        [self setReleasedWhenClosed:NO];  // Keep window alive for reuse
        
        // Create the content view
        URSWindowSwitcherOverlayView *contentView = 
            [[URSWindowSwitcherOverlayView alloc] initWithFrame:contentRect];
        [self setContentView:contentView];
    }
    
    return self;
}

// Where the panel of the given size belongs, in the device pixels window
// frames use.  Derived from the screen every time and never from the panel's
// current frame: whenever something else moves the window - the window manager
// keeping it out of a strut, for instance - folding that position back into
// the next one would let the offset accumulate and walk the panel across the
// screen.
- (NSRect)frameForSize:(NSSize)size {
    NSRect screenFrame = _screenFrame;

    // Center horizontally
    CGFloat x = screenFrame.origin.x + (screenFrame.size.width - size.width) / 2;

    // Position at golden ratio (flipped) - more space at TOP than bottom
    // Golden ratio: 1 / phi ≈ 0.618, so place at 1 - 0.618 = 0.382 from top
    // This leaves ~38.2% space above, ~61.8% below
    CGFloat goldenRatioY = screenFrame.origin.y + (screenFrame.size.height * 0.382) - (size.height / 2);

    return NSMakeRect(x, goldenRatioY, size.width, size.height);
}

- (void)showCenteredInScreenFrame:(NSRect)screenFrame {
    _screenFrame = screenFrame;
    [self setFrame:[self frameForSize:[self frame].size] display:NO];
    
    // Force the window to the absolute front, above all other windows
    [self makeKeyAndOrderFront:nil];
    [self orderFrontRegardless];
    
    //NSLog(@"[WindowSwitcherOverlay] Showing at golden ratio (more top space) at %.0f, %.0f (level: %ld)", x, goldenRatioY, (long)[self level]);
}

- (void)hide {
    // Immediately remove from screen and ensure it's completely hidden
    [self orderOut:self];
    //NSLog(@"[WindowSwitcherOverlay] Hidden immediately");
}

- (void)updateWithTitles:(NSArray *)titles icons:(NSArray *)icons currentIndex:(NSInteger)index {
    [self updateWithTitles:titles icons:icons minimized:nil currentIndex:index];
}

- (void)updateWithTitles:(NSArray *)titles
                   icons:(NSArray *)icons
               minimized:(NSArray *)minimized
            currentIndex:(NSInteger)index {
    if (!titles || [titles count] == 0) {
        [self hide];
        return;
    }
    
    NSInteger count = [titles count];

    // Window frames are in device pixels while the view draws in points, so at
    // GSScaleFactor 2 this layout needs a window twice its size - otherwise the
    // panel is half as large as its contents and clips them.
    CGFloat scale = [self userSpaceScaleFactor];
    
    // Limit to reasonable max width.  The screen frame is in device pixels, so
    // it has to be brought back to points before it can bound this layout.
    CGFloat maxWidth = MIN(kMaxPanelWidth,
                           NSWidth(_screenFrame) / scale - 2 * URSSwitcherListPadding);
    URSSwitcherListLayout *layout = [URSSwitcherListLayout layoutForCount:(NSUInteger)count
                                                            selectedIndex:(NSUInteger)MAX(index, 0)
                                                            maxPanelWidth:maxWidth];
    CGFloat windowWidth = layout.panelWidth;
    CGFloat windowHeight = URSSwitcherListPadding * 2 + URSSwitcherListIconSize + kTitleHeight +
        URSSwitcherListSelectionPadding * 2 + kTitleGap;
    
    // Re-place the panel for its new size
    [self setFrame:[self frameForSize:NSMakeSize(windowWidth * scale,
                                                 windowHeight * scale)]
           display:NO];
    
    // Update content view frame
    URSWindowSwitcherOverlayView *view = (URSWindowSwitcherOverlayView *)[self contentView];
    [view setFrame:NSMakeRect(0, 0, windowWidth, windowHeight)];
    view.titles = titles;
    view.icons = icons;  // May be nil for fallback to letter icons
    view.minimized = minimized;
    view.selectedIndex = index;
    view.layout = layout;
    
    // Check if compositing is active to determine whether to use rounded corners
    // Import the compositing manager header at the top if needed
    URSCompositingManager *compositor = [URSCompositingManager sharedManager];
    view.useRoundedCorners = [compositor compositingActive];
    if (view.useRoundedCorners) {
        // A rectangular drop shadow leaves unshadowed square notches around
        // the arcs, so the compositor has to know the radius.  -windowNumber
        // is the backend's window tag, not the X window id.
        xcb_window_t xid = (xcb_window_t)(uintptr_t)
            [GSCurrentServer() windowDevice:[self windowNumber]];
        [compositor setShadowCornerRadius:kCornerRadius * scale
                                forWindow:xid];
    }

    [view setNeedsDisplay:YES];
    // Force synchronous redraw so the highlight updates immediately.
    // On GNUstep/X11 with the hybrid event loop, -setNeedsDisplay: is
    // asynchronous and can be delayed until the next NSRunLoop iteration,
    // which may not happen until after more XCB events are processed.
    // A fast typist pressing Tab repeatedly can thus see a stale highlight.
    [view displayIfNeeded];
    
    //NSLog(@"[WindowSwitcherOverlay] Updated with %lu titles, selected: %ld, rounded corners: %d",
//          (unsigned long)count, (long)index, view.useRoundedCorners);
}

@end
