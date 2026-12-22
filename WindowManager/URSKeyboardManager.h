//
//  URSKeyboardManager.h
//  uroswm - Keyboard Grab Management for Alt-Tab
//
//  Handles keyboard grabbing, key press/release events for Alt-Tab window
//  switching, alt-keycode caching, and robust alt-release polling.
//

#import <Foundation/Foundation.h>
#import "XCBConnection.h"
#import "URSWindowSwitcher.h"

@class URSFocusManager;

// Handles the X events waiting on the connection.
@protocol URSXCBEventProcessing <NSObject>
- (void)processAvailableXCBEvents;
@end

@interface URSKeyboardManager : NSObject

@property (weak, nonatomic) XCBConnection *connection;
@property (weak, nonatomic) URSWindowSwitcher *windowSwitcher;
@property (weak, nonatomic) URSFocusManager *focusManager;
// Gets the events the Alt release poll's round trips read off the
// connection while Alt-Tab is held.
@property (weak, nonatomic) id<URSXCBEventProcessing> eventProcessor;
@property (assign, nonatomic) BOOL altKeyPressed;
@property (assign, nonatomic) BOOL shiftKeyPressed;

- (instancetype)initWithConnection:(XCBConnection *)connection
                    windowSwitcher:(URSWindowSwitcher *)windowSwitcher;

- (void)setupKeyboardGrabbing;
- (void)cleanupKeyboardGrabbing;
// The keyboard mapping changed (MappingNotify): the keys are read again so
// a letter pressed while switching means what the new layout says.
- (void)keyboardMappingChanged;
// A window was mapped, unmapped or destroyed.
- (void)windowListChanged;
- (void)handleKeyPress:(xcb_key_press_event_t *)event;
- (void)handleKeyRelease:(xcb_key_release_event_t *)event;

@end
