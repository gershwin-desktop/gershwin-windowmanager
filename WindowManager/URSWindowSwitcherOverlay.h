//
//  URSWindowSwitcherOverlay.h
//  uroswm - Alt-Tab Window Switcher Overlay
//
//  Visual overlay showing application icons and names during Alt-Tab cycling
//  Displays a horizontal strip of icons with app names below
//

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

@interface URSWindowSwitcherOverlay : NSWindow

// Singleton access
+ (instancetype)sharedOverlay;

// Display management
// screenFrame: the usable part of the primary monitor, in the device pixels
// and y-up coordinates window frames use; the panel stays inside it.
- (void)showCenteredInScreenFrame:(NSRect)screenFrame;
- (void)hide;

// Update display with current titles, icons, and selection
// Pass nil for icons array to use fallback letter-based icons
- (void)updateWithTitles:(NSArray *)titles icons:(NSArray *)icons currentIndex:(NSInteger)index;
// minimized: NSNumber BOOLs in parallel with titles; a minimized window's
// icon is drawn faded, as a minimized window is out of the way.
- (void)updateWithTitles:(NSArray *)titles
                   icons:(NSArray *)icons
               minimized:(NSArray *)minimized
            currentIndex:(NSInteger)index;

@end
