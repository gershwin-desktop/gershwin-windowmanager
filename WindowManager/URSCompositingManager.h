//
//  URSCompositingManager.h
//  uroswm - XRender Compositing Manager
//
//  Provides optional XRender-based compositing for window transparency and effects.
//  Uses defensive coding with fallback to non-compositing mode on any errors.
//  Enabled by default; can be disabled with --disable-compositing.
//

#import <Foundation/Foundation.h>
#import "XCBConnection.h"
#import "XCBTypes.h"
#import "URSWindowEffect.h"
#import "URSWindowPresentation.h"
#import "URSWindowDeformation.h"
#import <xcb/randr.h>

@class URSShapePath;

// Replaces <dispatch/dispatch.h> dispatch_block_t without linking libdispatch
typedef void (^dispatch_block_t)(void);

@interface URSCompositingManager : NSObject

// Singleton access
+ (instancetype)sharedManager;

// Compositing state
@property (readonly, nonatomic) BOOL compositingEnabled;
@property (readonly, nonatomic) BOOL compositingActive;

// Initialize compositing (must be called before activation)
- (BOOL)initializeWithConnection:(XCBConnection *)connection;

// Activate/deactivate compositing
// Returns YES on success, NO on failure (falls back to non-compositing)
- (BOOL)activateCompositing;
- (void)deactivateCompositing;

// Window management for compositing
- (void)registerWindow:(xcb_window_t)window;
- (void)prepareWindowForMapRequest:(xcb_window_t)window;
// destroyed: the server has already destroyed the window (DestroyNotify).
- (void)unregisterWindow:(xcb_window_t)window destroyed:(BOOL)destroyed;
- (void)updateWindow:(xcb_window_t)window;

// Window state changes
- (void)mapWindow:(xcb_window_t)window;
- (void)unmapWindow:(xcb_window_t)window;
- (void)moveWindow:(xcb_window_t)windowId x:(int16_t)x y:(int16_t)y;
- (void)resizeWindow:(xcb_window_t)windowId x:(int16_t)x y:(int16_t)y 
               width:(uint16_t)width height:(uint16_t)height;
// Drain a window's pending damage and schedule a repaint of its extents.
// The window picture is a live view of the drawable, so there is no cached
// pixmap to re-acquire; this only flushes stale damage state and makes sure
// the area is composited on the next paint pass.
- (void)invalidateWindowPixmap:(xcb_window_t)windowId;

// OPTIMIZATION: Notify compositor that stacking order changed (window raised/lowered)
- (void)markStackingOrderDirty;

// Per-window variant: a raise/lower in place only changes pixels inside the
// restacked window's own extents, so only those are damaged instead of the
// whole screen.  Falls back to the debounced full-screen pass when the
// window is unknown, unviewable or unredirected.
- (void)markStackingOrderDirtyForWindow:(xcb_window_t)windowId;

// A window's ConfigureNotify reported the sibling it is stacked above.  Every
// move and resize repeats it, so only a change is treated as a restack.
- (void)noteStackPosition:(xcb_window_t)sibling forWindow:(xcb_window_t)windowId;

// Window animations (compositing-only)
- (void)animateWindowMinimize:(xcb_window_t)windowId
                                         fromRect:(XCBRect)startRect
                                             toRect:(XCBRect)endRect;
- (void)animateWindowMinimize:(xcb_window_t)windowId
                                         fromRect:(XCBRect)startRect
                                             toRect:(XCBRect)endRect
                                         completion:(void (^)(void))completion;
- (void)animateWindowRestore:(xcb_window_t)windowId
                                        fromRect:(XCBRect)startRect
                                            toRect:(XCBRect)endRect;
// A minimize still flying gets a new destination (the Dock tile made for
// the window after the flight started); it no longer fades when it lands in
// a live miniature, since the miniature takes over from it.
- (void)retargetMinimizeOfWindow:(xcb_window_t)windowId
                          toTile:(XCBRect)tile
                          fading:(BOOL)fading;

// Live miniatures: a minimized window that stays mapped is no longer painted
// where it is, but scaled into its Dock tile (root pixels), right above the
// Dock window, and repainted there as its content changes.  Calling it again
// moves the miniature.
- (void)showLiveMiniatureOfWindow:(xcb_window_t)windowId
                           inTile:(XCBRect)tile
                      aboveWindow:(xcb_window_t)dockWindow;
- (void)hideLiveMiniatureOfWindow:(xcb_window_t)windowId;
// Bend the window's picture over the deformation's mesh until it reports
// being flat (nil ends it at once).  Ignored while the window animates.
- (void)setDeformation:(id<URSWindowDeformation>)deformation forWindow:(xcb_window_t)windowId;
- (id<URSWindowDeformation>)deformationForWindow:(xcb_window_t)windowId;

// While installed, the presentation decides where windows are painted
// (nil removes it).  Tell the compositor when its answers change.
- (void)setPresentation:(id<URSWindowPresentation>)presentation;
- (id<URSWindowPresentation>)presentation;
// Removes the presentation only if it is still the one installed: another
// may have replaced it while it was closing.
- (void)removePresentation:(id<URSWindowPresentation>)presentation;
// The window (a frame) a window without a frame of its own hangs from (a
// sheet, a drawer, a popover), XCB_NONE for others: such a window goes with
// it wherever a presentation shows it.
@property (copy, nonatomic) xcb_window_t (^attachedWindowParent)(xcb_window_t window);
- (void)presentationChanged;

// Play an effect on the window where it stands.  Ignored while the window
// already animates, unless the effect replaces a running one.
- (void)playEffect:(id<URSWindowEffect>)effect onWindow:(xcb_window_t)windowId;
// The same, NO when it was ignored.  completion runs when the effect ends
// (also when the window is unmapped first), but not if another effect or an
// animation takes its place.
- (BOOL)playEffect:(id<URSWindowEffect>)effect
          onWindow:(xcb_window_t)windowId
        completion:(dispatch_block_t)completion;
// Keeps the window's last picture when its client unmaps it, so that an
// effect started just before the unmap can play to its end on it (a sheet
// sliding back under its parent's titlebar).  Costs a named pixmap per
// window, so it is only for windows that need it.
- (void)setKeepsContentAfterUnmap:(BOOL)keep forWindow:(xcb_window_t)windowId;
// The effect running on the window, or the one whose last frame it keeps.
- (id<URSWindowEffect>)effectOnWindow:(xcb_window_t)windowId;
// Keeps windowId's own top-level picture on screen, unchanged, for
// duration even if the window unmaps meanwhile - so a parent that is
// closing while an attached window (a sheet, a drawer) is still playing
// its own dismiss effect does not disappear before that effect finishes.
// windowId may be the top-level frame or any of its child windows.
- (void)holdWindow:(xcb_window_t)windowId acrossUnmapForDuration:(NSTimeInterval)duration;
- (void)animateWindowTransition:(xcb_window_t)windowId
                                                fromRect:(XCBRect)startRect
                                                    toRect:(XCBRect)endRect
                                                duration:(NSTimeInterval)duration
                                                        fade:(BOOL)fade;
- (void)animateWindowTransition:(xcb_window_t)windowId
                                                fromRect:(XCBRect)startRect
                                                    toRect:(XCBRect)endRect
                                                duration:(NSTimeInterval)duration
                                                        fade:(BOOL)fade
                                                 completion:(void (^)(void))completion;
- (void)animateWindowShrink:(xcb_window_t)windowId
                   fromRect:(XCBRect)startRect
                     toRect:(XCBRect)endRect
                   duration:(NSTimeInterval)duration;
- (void)animateWindowShrink:(xcb_window_t)windowId
                   fromRect:(XCBRect)startRect
                     toRect:(XCBRect)endRect
                   duration:(NSTimeInterval)duration
                 completion:(void (^)(void))completion;

// Non-compositing zoom rect animation (outline-based, fast)
+ (void)animateZoomRectsFromRect:(XCBRect)startRect
                          toRect:(XCBRect)endRect
                      connection:(XCBConnection *)connection
                          screen:(xcb_screen_t *)screen
                        duration:(NSTimeInterval)duration;

// Force immediate repair without deferring to next runloop (use during interactive drag)
- (void)performRepairNow;

// True while a window (birth/close/minimize/restore/shrink) animation is in
// flight for the given frame.  Used by the spinner to ignore the WM's own
// repaints during an animation.
- (BOOL)windowIsAnimating:(xcb_window_t)windowId;

// Render the composite screen
- (void)compositeScreen;

// Schedule a throttled composite (preferred for event-driven updates)
- (void)scheduleComposite;

// Perform repair immediately without deferring (for critical updates like cursor blinking)
- (void)performRepairNow;

// Re-acquire and repaint one window's content right now.  Used by direct
// X-drawing animations (titlebar spinner) that bypass the damage pipeline.
- (void)repairRegionForWindow:(xcb_window_t)windowId;

// A flip side (URSFlipSideController): a window that is seen only on the
// back of a frame turned over, painted into the frame's client area there.
// From now until it is destroyed it is never painted as a window of its own
// (nor its shadow) and never bypasses the compositor, whatever it asks for:
// the frame's back is painted from its picture.
- (void)setFlipSideWindow:(xcb_window_t)windowId ofFrame:(xcb_window_t)frameId;
// The window no longer belongs to a frame's back; it is still never painted.
- (void)detachFlipSideWindow:(xcb_window_t)windowId;
// The window is no flip side any more (its frame went and it lives on as a
// window of its own): it is painted like any other window again.
- (void)releaseFlipSideWindow:(xcb_window_t)windowId;
// Runs block once, as soon as the window has drawn something (its first
// damage since it was mapped); at once if it has already.
- (void)performWhenWindowHasContent:(xcb_window_t)windowId block:(dispatch_block_t)block;

// Mark a window to skip shadow rendering (e.g. snap preview overlay)
- (void)setSkipShadowForWindow:(xcb_window_t)windowId;
- (void)clearSkipShadowForWindow:(xcb_window_t)windowId;

// Corner radius (in pixels) of a window drawn with rounded corners through its
// alpha channel, so its drop shadow follows the arcs; 0 restores the
// rectangular shadow.
- (void)setShadowCornerRadius:(CGFloat)radius forWindow:(xcb_window_t)windowId;

// The outline (_WM_SHAPE_PATH) of a frame's client, the client lying at
// (x, y) in the frame; nil when it has none.  The frame is then painted
// with smooth edges along the outline and its shadow follows it.
- (void)setShapePath:(URSShapePath *)path
       clientOriginX:(int16_t)x
                   y:(int16_t)y
           forWindow:(xcb_window_t)windowId;

// Fast check used by the event loop to avoid redundant performRepairNow calls
- (BOOL)hasPendingDamage;

// Damage the entire screen region (used after resize/expose to force full redraw)
- (void)damageScreen;

// Painting is held from activation so the windows already on screen can be
// adopted without showing each step; call once they are.  The hold ends when
// damage has been quiet for a moment, bounded by a short limit.
- (void)releasePaintingWhenSettled;

// Handle damage events
- (void)handleDamageNotify:(xcb_window_t)window
                                     area:(xcb_rectangle_t)area;

// Handle RANDR screen-change events
- (void)handleScreenChange:(xcb_randr_screen_change_notify_event_t *)event;
- (void)handleScreenSizeChange:(uint16_t)newW height:(uint16_t)newH;

// Handle expose events - forces pixmap recreation for exposed windows
- (void)handleExposeEvent:(xcb_window_t)window;

// Extension event base access (for event routing)
- (uint8_t)damageEventBase;
- (uint8_t)shapeEventBase;

// A window's bounding shape changed
- (void)handleShapeNotify:(xcb_window_t)window;
- (uint8_t)randrEventBase;

// X Present extension events: YES when the event was one (and is handled).
- (BOOL)handlePresentEvent:(xcb_generic_event_t *)event;

// Redirect a window individually — needed for windows created after the
// initial redirect_subwindows(root) call which only captures existing
// root children.  Must be called BEFORE the window is mapped so the
// backing pixmap captures all initial rendering.
- (void)redirectWindow:(xcb_window_t)windowId;

// Cleanup
- (void)cleanup;

@end
