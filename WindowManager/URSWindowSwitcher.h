//
//  URSWindowSwitcher.h
//  uroswm - Alt-Tab Window Switching
//
//  Created for implementing Alt-Tab and Shift-Alt-Tab functionality
//
//  Manages window cycling and focus switching for keyboard navigation
//  Includes support for minimized windows and visual overlay
//

#import <Foundation/Foundation.h>
#import "XCBConnection.h"
#import "XCBWindow.h"
#import "URSDocumentWindow.h"
#import "URSWindowSwitcherOverlay.h"
#import "URSSwitcherKeys.h"

// Window entry to track original minimized state
@interface URSWindowEntry : NSObject
@property (strong, nonatomic) XCBWindow *frame;
@property (assign, nonatomic) BOOL wasMinimized;        // Was minimized when Alt-Tab started
@property (assign, nonatomic) BOOL temporarilyShown;    // Currently shown during cycling
@property (strong, nonatomic) NSString *title;
@property (strong, nonatomic) NSImage *icon;
@end

// Defaults key (BOOL, default NO): the window switched to hops in place.
extern NSString * const URSHopOnWindowSwitchKey;
// Defaults key (string, default "flow"): how Alt-Tab shows the windows -
// "flow" flies the windows themselves into a row (it needs compositing and
// two windows on the screen; otherwise, and with "list", a strip of icons
// and names is shown).  "deck" is the same flight into a deck: the windows
// stand one behind the other, the chosen one in front, and the front window
// falls out at the bottom as the choice moves on.  It is off unless set.
extern NSString * const URSWindowSwitcherStyleKey;

@class URSFocusManager;
@class URSWindowFlowController;

@interface URSWindowSwitcher : NSObject

@property (strong, nonatomic) XCBConnection *connection;
@property (weak, nonatomic) URSFocusManager *focusManager;
// The controllers of sheets, drawers and popovers (URSAttachmentController),
// to find the sheet a window asked with when Q closed it.
@property (copy, nonatomic) NSArray *attachmentControllers;
@property (strong, nonatomic) NSMutableArray *windowEntries;   // Array of URSWindowEntry
@property (assign, nonatomic) NSInteger currentIndex;          // Current position during switching
@property (assign, nonatomic) BOOL isSwitching;               // Whether we're in the middle of switching
@property (strong, nonatomic) URSWindowSwitcherOverlay *overlay;  // Visual overlay
@property (strong, nonatomic) URSWindowFlowController *flowController;

// Singleton access
+ (instancetype)sharedSwitcherWithConnection:(XCBConnection *)connection;

// The style defaults (URSWindowSwitcherStyleKey) say that Alt-Tab shows the
// windows themselves in a deck, or in a deck or a flow.
+ (BOOL)deckStyleSelected;
+ (BOOL)windowsFlyStyleSelected;

// Window stack management
- (void)updateWindowStack;
- (void)addWindowToStack:(XCBWindow *)frame;
- (void)removeWindowFromStack:(XCBWindow *)frame;

// Window state checking and manipulation
- (BOOL)isWindowMinimized:(XCBWindow *)frame;
- (void)minimizeWindow:(XCBWindow *)frame;
- (void)unminimizeWindow:(XCBWindow *)frame;
- (NSString *)getTitleForFrame:(XCBWindow *)frame;
// The application the window belongs to (its WM_CLASS class), nil if it
// does not say.
- (NSString *)applicationForFrame:(XCBWindow *)frame;
- (NSImage *)getIconForFrame:(XCBWindow *)frame;
- (NSImage *)convertNetWmIconData:(uint32_t *)iconData width:(int)width height:(int)height;

// Switching operations
- (void)startSwitching;
- (void)cycleForward;
- (void)cycleBackward;
- (void)completeSwitching;
- (void)cancelSwitching;

// A key pressed while Alt-Tab is held acts on the chosen window without
// ending the switcher: close (as the title bar's close button), minimize
// (as its minimize button) or hide its application.  The window manager
// has no hidden state for an application, so hiding minimizes every
// window of the same WM_CLASS class.  A closed window leaves the list, a
// minimized one stays, shown as minimized, and the choice moves on to a
// neighbor (URSSwitcherActionPlan).  Answers NO when the switcher ended
// because no window is left.
- (BOOL)performAction:(URSKeyRole)action;

// Windows exited or opened while Alt-Tab is held: the list follows, the
// choice staying on its window where it can.  Answers NO when the
// switcher ended (or was not running) because no window is left.
- (BOOL)windowListChanged;

@end
