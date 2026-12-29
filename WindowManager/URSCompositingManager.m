//
//  URSCompositingManager.m
//  uroswm - XRender Compositing Manager
//
//  - Proper damage tracking and subtraction
//  - Window pixmap recreation on resize
//  - Double-buffered rendering
//  - Region-based partial repaints
//  - Proper resource cleanup
//

#define _DEFAULT_SOURCE  // For usleep
#import "URSCompositingManager.h"
#import "URSTriangleSpans.h"
#import "URSAttachedWindowPresentation.h"
#import "URSShadowSize.h"
#import "URSImageUpload.h"
#import "URSShapePath.h"
#import "URSTransparencyProbe.h"
#import "URSCompositorSelection.h"
#import "URSShadowOverrides.h"
#import "URSProfiler.h"
#import "URSHoldLastFrameEffect.h"
#import "URSFlipSideGeometry.h"
#import "URSDamagePolicy.h"
#import "URSLiveMiniatureLayout.h"
#import "XCBScreen.h"
#import <xcb/xcb.h>
#import <xcb/composite.h>
#import <xcb/xfixes.h>
#import <xcb/render.h>
#import <xcb/damage.h>
#import <xcb/present.h>
#import "URSFramePacer.h"
#import "URSBackgroundRender.h"
#import <xcb/shm.h>
#import <xcb/randr.h>
#import <xcb/shape.h>
#import <AppKit/NSImage.h>
#import "XCBFrame.h"
#import "EWMHService.h"
#import <sys/shm.h>
#import <unistd.h>  // for usleep
#import <sys/ipc.h>
#import <math.h>

// Minimum interval between two paint passes (~60 Hz) on a server without
// the Present extension.  Damage arriving faster is coalesced into the next
// frame instead of triggering an uncapped series of paints.  With Present,
// the display's refresh paces painting instead (see URSFramePacer).
static const NSTimeInterval URSMinPaintInterval = 1.0 / 60.0;

// The two flip pixmaps of the Present chain are full-screen buffers (about 8 MB
// each at 1920x1080) that only a window manager that keeps painting needs. After
// this long without a frame they are freed, and made again by the next paint.
static const NSTimeInterval URSPresentIdleSeconds = 5.0;

// A presented frame is reported as shown by the display, sometimes about a
// second late (right after a context menu closed, for one). Painting waits for
// that report, so an animation, which runs by the clock, lost all its frames
// to the wait. After this long an animation paints on, into the frame that is
// still in flight (see -copyIntoPendingPresent:).
static const NSTimeInterval URSPresentStallSeconds = 0.05;
// The longest step an effect that plays every frame may take between two
// paints: two 60 Hz frames, so a stall slows it rather than skipping it.
static const NSTimeInterval URSEffectMaxFrameGap = 2.0 / 60.0;

// While the window manager starts, every window already on screen is put
// into a new frame and redraws; showing each step made the whole desktop
// flicker for about a second.  Painting is held until no damage arrived for
// URSStartupQuietInterval, but never longer than URSStartupHoldLimit after
// the windows were adopted.
static const NSTimeInterval URSStartupQuietInterval = 0.15;
static const NSTimeInterval URSStartupHoldLimit = 1.0;

// Shadow configuration
#define SHADOW_RADIUS 12
#define SHADOW_OFFSET_X -18
#define SHADOW_OFFSET_Y -10
#define SHADOW_OPACITY 0.40

// Per-window compositing data
@interface URSCompositeWindow : NSObject
@property (assign, nonatomic) xcb_window_t windowId;
@property (assign, nonatomic) xcb_window_t parentWindowId;
@property (assign, nonatomic) xcb_damage_damage_t damage;
// Separate Damage object on the managed CLIENT window (not the frame) used
// purely for content-activity detection.  Created only for framed clients.
// Unlike the frame Damage, this reports every client redraw even while the
// window is WindowShaded, because the client stays mapped and the frame's
// own (clipped) Damage would be silent.  See -noteClientContentDamage:.
@property (assign, nonatomic) xcb_damage_damage_t clientDamage;

@property (assign, nonatomic) xcb_render_picture_t picture;
/* The part of the window its bounding shape shows, relative to the
 * window's outer top left corner, and the size it was worked out for. */
@property (assign, nonatomic) xcb_xfixes_region_t borderSize;
@property (assign, nonatomic) uint16_t borderSizeWidth;
@property (assign, nonatomic) uint16_t borderSizeHeight;
@property (assign, nonatomic) xcb_xfixes_region_t extents;
@property (assign, nonatomic) BOOL damaged;
@property (assign, nonatomic) BOOL viewable;
@property (assign, nonatomic) BOOL redirected;
@property (assign, nonatomic) BOOL overrideRedirect;
// Transparent-background detection: windows whose edges are (almost fully)
// translucent must never get a rectangular drop shadow — it would outline
// empty space around their irregular content (e.g. GL effect overlays).
@property (assign, nonatomic) BOOL backgroundTransparentChecked;
@property (assign, nonatomic) BOOL backgroundTransparent;
@property (assign, nonatomic) int transparentProbeAttempts;
// Client draws repaired so far, and how many there were at the last probe: a
// "transparent" verdict taken before the client drew is checked again once it
// has drawn.
@property (assign, nonatomic) unsigned long repairCount;
@property (assign, nonatomic) unsigned long repairCountAtProbe;
// OPTIMIZATION: Lazy picture creation - defer until first paint
@property (assign, nonatomic) BOOL pictureValid;
@property (assign, nonatomic) BOOL needsPictureCreation;
// Frozen copy of the window's content taken at close-animation start.  The
// live drawable picture (IncludeInferiors on the frame) loses the client
// content the moment the app unmaps its window, so a close animation must
// paint from this snapshot instead.  Freed with the picture in freeWindowData:.
@property (assign, nonatomic) xcb_pixmap_t snapshotPixmap;
// Cached geometry
@property (assign, nonatomic) int16_t x;
@property (assign, nonatomic) int16_t y;
@property (assign, nonatomic) uint16_t width;
@property (assign, nonatomic) uint16_t height;
@property (assign, nonatomic) uint16_t borderWidth;
@property (assign, nonatomic) uint8_t depth;
@property (assign, nonatomic) xcb_visualid_t visual;
// Shadow properties
@property (assign, nonatomic) xcb_render_picture_t shadowPicture;
@property (assign, nonatomic) xcb_pixmap_t shadowPixmap;
@property (assign, nonatomic) int16_t shadowOffsetX;
@property (assign, nonatomic) int16_t shadowOffsetY;
@property (assign, nonatomic) uint16_t shadowWidth;
@property (assign, nonatomic) uint16_t shadowHeight;
// The window's own footprint is cut out of the shadow image (rounded corners)
@property (assign, nonatomic) BOOL shadowHasCutout;
// A window with a _WM_SHAPE_PATH outline is painted through this coverage
// mask, made for the size it was last painted at; its fully covered part is
// kept as a region (window-local) so that part is copied without the mask
@property (assign, nonatomic) xcb_render_picture_t outlineMask;
@property (assign, nonatomic) uint16_t outlineMaskWidth;
@property (assign, nonatomic) uint16_t outlineMaskHeight;
@property (assign, nonatomic) xcb_xfixes_region_t outlineInterior;
// Sibling this window was last seen stacked directly above; ConfigureNotify
// repeats it for every move and resize, so only a change is a restack.
@property (assign, nonatomic) xcb_window_t aboveSibling;
@property (assign, nonatomic) BOOL stackPositionKnown;
// Timestamp set when the window is mapped (NSDate timeIntervalSinceReferenceDate)
@property (assign, nonatomic) NSTimeInterval mappedAt;
// Animation state
@property (assign, nonatomic) BOOL animating;
@property (assign, nonatomic) BOOL animatingMinimize;
@property (assign, nonatomic) BOOL animatingShrink;
@property (assign, nonatomic) BOOL animatingFade;
// Effect played on the window where it stands (see playEffect:onWindow:);
// it follows the window's live rect, not the start/end rects.
@property (strong, nonatomic) id<URSWindowEffect> effect;
// See setKeepsContentAfterUnmap:forWindow:.  The picture is then made from
// namedPixmap, which the X server keeps, contents and all, after the
// window's own backing pixmap is released at unmap.
@property (assign, nonatomic) BOOL keepsContentAfterUnmap;
@property (assign, nonatomic) xcb_pixmap_t namedPixmap;
// An effect that has run but whose last frame stays on screen (a window
// left turned over); painted while the window does not animate otherwise.
@property (strong, nonatomic) id<URSWindowEffect> heldEffect;
// When the running effect was last painted (see -playsEveryFrame).
@property (assign, nonatomic) NSTimeInterval lastEffectPaint;
// Mesh the window's picture is bent over (see setDeformation:forWindow:),
// and the area it covered when last painted, which must be repainted too.
@property (strong, nonatomic) id<URSWindowDeformation> deformation;
@property (assign, nonatomic) NSRect deformedReach;
// Persistent window opacity (1.0 = opaque).  Used by the hover-peek feature
// to show a rolled-down shaded window at reduced opacity; applied as an
// alpha mask in paintWindow.
@property (assign, nonatomic) CGFloat opacity;
/* Set while a window is closing: the picture must survive unmap/re-map so the
 * shrink+fade animation renders from the captured frame. */
@property (assign, nonatomic) BOOL closeAnimating;
// The X window was destroyed while it animated from content of its own (a
// close snapshot or a named pixmap): the record lives on only until that
// animation ends, and then goes (see finishAnimationForWindow:).
@property (assign, nonatomic) BOOL windowGone;
@property (assign, nonatomic) NSTimeInterval animationStart;
@property (assign, nonatomic) NSTimeInterval animationDuration;
@property (assign, nonatomic) XCBRect animationStartRect;
@property (assign, nonatomic) XCBRect animationEndRect;
// Completion callback fired from finishAnimationForWindow:
@property (copy, nonatomic) dispatch_block_t animationCompletion;
// A minimized window shown live in its Dock tile (see
// showLiveMiniatureOfWindow:inTile:aboveWindow:): painted into the tile,
// right above the Dock window, instead of at its own place.
@property (assign, nonatomic) BOOL liveMiniature;
@property (assign, nonatomic) XCBRect miniatureTile;
@property (assign, nonatomic) xcb_window_t miniatureDock;
@property (assign, nonatomic) NSTimeInterval lastMiniaturePaint;
@property (assign, nonatomic) BOOL miniatureRepaintPending;
@end

@implementation URSCompositeWindow
- (instancetype)init {
    self = [super init];
    if (self) {
        _windowId = XCB_NONE;
        _parentWindowId = XCB_NONE;
        _damage = XCB_NONE;
        _clientDamage = XCB_NONE;
        _picture = XCB_NONE;
        _borderSize = XCB_NONE;
        _extents = XCB_NONE;
        _damaged = NO;
        _viewable = NO;
        _redirected = YES;
        _overrideRedirect = NO;
        _backgroundTransparentChecked = NO;
        _backgroundTransparent = NO;
        _transparentProbeAttempts = 0;
        // OPTIMIZATION: Lazy picture creation
        _pictureValid = NO;
        _needsPictureCreation = YES;
        _shadowPicture = XCB_NONE;
        _shadowPixmap = XCB_NONE;
        _shadowOffsetX = 0;
        _shadowOffsetY = 0;
        _shadowWidth = 0;
        _shadowHeight = 0;
        _mappedAt = 0;
        _animating = NO;
        _animatingMinimize = NO;
        _animatingShrink = NO;
        _animatingFade = NO;
        _opacity = 1.0;
        _animationStart = 0;
        _animationDuration = 0;
        _animationStartRect = XCBInvalidRect;
        _animationEndRect = XCBInvalidRect;
        _animationCompletion = nil;
    }
    return self;
}

@end

@interface URSCompositingManager ()

// Ends a window's animation and settles the geometry it is painted with
// from then on.
- (void)settleGeometryAfterAnimation:(URSCompositeWindow *)cw;

@property (strong, nonatomic) XCBConnection *connection;
@property (assign, nonatomic) xcb_window_t overlayWindow;
@property (strong, nonatomic) URSCompositorSelection *compositorSelection;
@property (assign, nonatomic) xcb_window_t outputWindow;         // Child of overlay for actual rendering
@property (assign, nonatomic) xcb_render_picture_t rootPicture;
// What lies under the window that is being dragged, kept while the drag lasts.
@property (assign, nonatomic) xcb_window_t draggedWindow;
@property (assign, nonatomic) xcb_window_t backdropWindow;
@property (assign, nonatomic) xcb_pixmap_t backdropPixmap;
@property (assign, nonatomic) xcb_render_picture_t backdropPicture;
@property (assign, nonatomic) xcb_rectangle_t backdropStale;
@property (assign, nonatomic) BOOL damageSparesBackdrop;
@property (assign, nonatomic) xcb_render_picture_t rootBuffer;   // Double buffer
@property (assign, nonatomic) xcb_render_picture_t blackPicture; // Solid black for shadows
@property (assign, nonatomic) xcb_pixmap_t rootPixmap;           // Backing pixmap for buffer
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, URSCompositeWindow *> *cwindows;

@property (assign, nonatomic) BOOL compositingEnabled;
@property (assign, nonatomic) BOOL compositingActive;
@property (assign, nonatomic) BOOL extensionsAvailable;

// Accumulated damage region
@property (assign, nonatomic) xcb_xfixes_region_t allDamage;
// A rect holding all of allDamage, kept as damage is added: a paint pass
// needs the bounds to skip windows, and asking the server for them made
// every pass wait for the server to catch up.
@property (assign, nonatomic) xcb_rectangle_t allDamageBounds;
@property (assign, nonatomic) xcb_xfixes_region_t screenRegion;

// Gaussian shadow data (pre-computed once)
@property (assign, nonatomic) int gaussianSize;
@property (assign, nonatomic) double *gaussianMap;  // Gaussian convolution kernel
@property (assign, nonatomic) uint8_t *shadowCorner; // Pre-computed shadow corners
@property (assign, nonatomic) uint8_t *shadowTop;    // Pre-computed shadow top/bottom

// Extension version tracking
@property (assign, nonatomic) uint8_t compositeOpcode;
@property (assign, nonatomic) uint8_t renderOpcode;
@property (assign, nonatomic) uint8_t damageEventBase;
@property (assign, nonatomic) uint8_t shapeEventBase;
@property (assign, nonatomic) uint8_t fixesOpcode;
@property (assign, nonatomic) uint8_t randrEventBase;

// Cached atoms for window type checks (used in shadow creation)
@property (assign, nonatomic) xcb_atom_t wmTypeAtom;
@property (assign, nonatomic) xcb_atom_t wmTypeDockAtom;
@property (assign, nonatomic) xcb_atom_t wmTypeNotificationAtom; // shadow-free overlays
@property (assign, nonatomic) xcb_atom_t wmNameAtom;    // _NET_WM_NAME
@property (assign, nonatomic) xcb_atom_t wmUtf8Atom;    // UTF8_STRING

// Throttling to prevent excessive recomposites
@property (assign, nonatomic) BOOL repairScheduled;
@property (strong, nonatomic) URSFramePacer *framePacer;
@property (assign, nonatomic) BOOL paintingHeld;
// 0 until -releasePaintingWhenSettled; the latest time the hold may end.
@property (assign, nonatomic) NSTimeInterval paintingHoldDeadline;
@property (assign, nonatomic) NSUInteger repairFrameCounter; // Frame counter for throttling during drag
@property (assign, nonatomic) BOOL stackingDamageScheduled; // Debounce markStackingOrderDirty

// Cached screen info
@property (assign, nonatomic) uint16_t screenWidth;
@property (assign, nonatomic) uint16_t screenHeight;
@property (assign, nonatomic) xcb_window_t rootWindow;
@property (assign, nonatomic) xcb_render_pictformat_t rootFormat;
@property (assign, nonatomic) xcb_render_pictformat_t argbFormat;
@property (assign, nonatomic) xcb_atom_t bypassCompositorAtom;

// Desktop background (loaded from Workspace's desktopinfo default)
@property (assign, nonatomic) xcb_pixmap_t desktopBgPixmap;
@property (assign, nonatomic) xcb_render_picture_t desktopBgPicture;
@property (assign, nonatomic) BOOL desktopBgLoaded;
@property (assign, nonatomic) double desktopBgRed;
@property (assign, nonatomic) double desktopBgGreen;
@property (assign, nonatomic) double desktopBgBlue;

// OPTIMIZATION: Cached visual-to-format mappings (avoids repeated xcb_render_query_pict_formats)
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, NSNumber *> *visualFormatCache;
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, NSNumber *> *depthFormatCache;

// OPTIMIZATION: Cached window stacking order (avoids xcb_query_tree on every paint)
@property (strong, nonatomic) NSMutableArray<NSNumber *> *windowStackingOrder;
@property (assign, nonatomic) BOOL stackingOrderDirty;

// Cache child window -> tracked parent frame resolution for damage routing.

// X Present extension for vblank-synced compositing (flip chain)
@property (assign, nonatomic) BOOL presentAvailable;
@property (assign, nonatomic) uint8_t presentOpcode;
@property (assign, nonatomic) xcb_pixmap_t presentPixmap0;
@property (assign, nonatomic) xcb_pixmap_t presentPixmap1;
@property (assign, nonatomic) xcb_render_picture_t presentPicture0;
@property (assign, nonatomic) xcb_render_picture_t presentPicture1;
@property (assign, nonatomic) int currentPresentIndex;
// Damage each flip pixmap is still missing (everything drawn since its last
// presentation).  Because the two flip pixmaps persist, the final composite
// into a buffer only needs to cover its own pending region, not the whole
// screen.
@property (assign, nonatomic) xcb_xfixes_region_t presentPendingDamage0;
@property (assign, nonatomic) xcb_xfixes_region_t presentPendingDamage1;
// When the last frame was presented, and whether the idle check is queued.
@property (assign, nonatomic) NSTimeInterval lastPresentAt;
@property (assign, nonatomic) BOOL presentIdleArmed;
// The next paint goes into the frame in flight instead of a new presentation.
@property (assign, nonatomic) BOOL paintIntoPendingPresent;
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, id> *parentFrameCache;

// OPTIMIZATION: MIT-SHM shared memory support for zero-copy transfers
@property (assign, nonatomic) BOOL shmAvailable;
@property (assign, nonatomic) xcb_shm_seg_t shmSeg;
@property (strong, nonatomic) URSTransparencyProbe *transparencyProbe;
@property (assign, nonatomic) int shmId;
@property (assign, nonatomic) void *shmAddr;
@property (assign, nonatomic) size_t shmSize;

// Windows without a drop shadow (e.g. snap preview overlay) and shadow
// corner radii
@property (strong, nonatomic) URSShadowOverrides *shadowOverrides;
// Root children that can never be tracked: every paint pass offers each
// untracked root child to addWindow:, and asking the server about the same
// InputOnly window again was a round trip per frame.
@property (strong, nonatomic) NSMutableSet<NSNumber *> *inputOnlyWindows;
// Frame window -> @[URSShapePath, client x, client y] of its client's outline
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, NSArray *> *shapePaths;
// Flip side window -> the frame whose back shows it (0 once detached), and
// the other way round; see setFlipSideWindow:ofFrame:.
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, NSNumber *> *flipSideFrames;
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, NSNumber *> *frameFlipSides;
// Window -> what to run on its first content (performWhenWindowHasContent:).
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, dispatch_block_t> *contentHandlers;
@property (assign, nonatomic) xcb_render_pictformat_t a8Format;
// While a window is painted: the clip it is painted with (window-local) and
// where that is on the screen, so an outlined window can split its paint
@property (assign, nonatomic) xcb_xfixes_region_t currentWindowClip;
@property (assign, nonatomic) int16_t currentWindowClipX;
@property (assign, nonatomic) int16_t currentWindowClipY;

// Animation timer
@property (strong, nonatomic) NSTimer *animationTimer;
@property (strong, nonatomic) id<URSWindowPresentation> presentation;
// What is painted: the presentation, with the windows hanging from
// others going with them (URSAttachedWindowPresentation).
@property (strong, nonatomic) id<URSWindowPresentation> paintedPresentation;
@property (assign, nonatomic) NSUInteger activeAnimations;

@end

// CPU-side rectangle intersection test (no X round-trip).  Used to skip
// windows whose extents cannot overlap the repaint region.
static inline BOOL URSRectIntersects(xcb_rectangle_t a, xcb_rectangle_t b) {
    if (a.width == 0 || a.height == 0 || b.width == 0 || b.height == 0) {
        return NO;
    }
    int32_t aR = (int32_t)a.x + (int32_t)a.width;
    int32_t aB = (int32_t)a.y + (int32_t)a.height;
    int32_t bR = (int32_t)b.x + (int32_t)b.width;
    int32_t bB = (int32_t)b.y + (int32_t)b.height;
    return ((int32_t)a.x < bR && (int32_t)b.x < aR &&
            (int32_t)a.y < bB && (int32_t)b.y < aB);
}

// Overlap of two rects, as {0,0,0,0} when they do not overlap.  Used to build
// a paint clip on the CPU side: both operands are already known here, so the
// intersection costs no X round trip, unlike intersecting two server regions.
static inline xcb_rectangle_t URSRectIntersection(xcb_rectangle_t a,
                                                  xcb_rectangle_t b) {
    if (a.width == 0 || a.height == 0 || b.width == 0 || b.height == 0) {
        return (xcb_rectangle_t){ 0, 0, 0, 0 };
    }
    int32_t x = (int32_t)a.x > (int32_t)b.x ? (int32_t)a.x : (int32_t)b.x;
    int32_t y = (int32_t)a.y > (int32_t)b.y ? (int32_t)a.y : (int32_t)b.y;
    int32_t aR = (int32_t)a.x + (int32_t)a.width;
    int32_t aB = (int32_t)a.y + (int32_t)a.height;
    int32_t bR = (int32_t)b.x + (int32_t)b.width;
    int32_t bB = (int32_t)b.y + (int32_t)b.height;
    int32_t R = aR < bR ? aR : bR;
    int32_t B = aB < bB ? aB : bB;
    if (R <= x || B <= y) {
        return (xcb_rectangle_t){ 0, 0, 0, 0 };
    }
    return (xcb_rectangle_t){ (int16_t)x, (int16_t)y,
                              (uint16_t)(R - x), (uint16_t)(B - y) };
}

// The smallest rect holding both, for a bound on a union of regions that is
// known without asking the server.  An empty rect adds nothing.
static inline xcb_rectangle_t URSRectUnion(xcb_rectangle_t a, xcb_rectangle_t b) {
    if (a.width == 0 || a.height == 0) {
        return b;
    }
    if (b.width == 0 || b.height == 0) {
        return a;
    }
    int32_t x = (int32_t)a.x < (int32_t)b.x ? (int32_t)a.x : (int32_t)b.x;
    int32_t y = (int32_t)a.y < (int32_t)b.y ? (int32_t)a.y : (int32_t)b.y;
    int32_t aR = (int32_t)a.x + (int32_t)a.width;
    int32_t aB = (int32_t)a.y + (int32_t)a.height;
    int32_t bR = (int32_t)b.x + (int32_t)b.width;
    int32_t bB = (int32_t)b.y + (int32_t)b.height;
    int32_t R = aR > bR ? aR : bR;
    int32_t B = aB > bB ? aB : bB;
    return (xcb_rectangle_t){ (int16_t)x, (int16_t)y,
                              (uint16_t)(R - x), (uint16_t)(B - y) };
}

@implementation URSCompositingManager

- (void)updateAbsolutePositionForWindow:(URSCompositeWindow *)cw {
    if (!cw || cw.windowId == XCB_NONE || self.rootWindow == XCB_NONE) {
        return;
    }

    xcb_connection_t *conn = [self.connection connection];
    xcb_translate_coordinates_cookie_t cookie = xcb_translate_coordinates(conn,
                                                                          cw.windowId,
                                                                          self.rootWindow,
                                                                          0, 0);
    xcb_generic_error_t *translateError = NULL;
    xcb_translate_coordinates_reply_t *reply = xcb_translate_coordinates_reply(conn, cookie, &translateError);
    if (translateError)
    {
        free(translateError);
        return;
    }
    if (!reply) {
        return;
    }

    cw.x = reply->dst_x;
    cw.y = reply->dst_y;
    free(reply);
}

+ (instancetype)sharedManager {
    static URSCompositingManager *sharedManager = nil;
    @synchronized(self) {
        if (!sharedManager) {
            sharedManager = [[URSCompositingManager alloc] init];
        }
    }
    return sharedManager;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _compositingEnabled = NO;
        _compositingActive = NO;
        _extensionsAvailable = NO;
        _overlayWindow = XCB_NONE;
        _outputWindow = XCB_NONE;
        _rootPicture = XCB_NONE;
        _rootBuffer = XCB_NONE;
        _rootPixmap = XCB_NONE;
        _allDamage = XCB_NONE;
        _screenRegion = XCB_NONE;
        _repairScheduled = NO;
        _framePacer = [[URSFramePacer alloc] initWithMinimumInterval:URSMinPaintInterval];
        _repairFrameCounter = 0;
        _stackingDamageScheduled = NO;
        _cwindows = [[NSMutableDictionary alloc] init];
        
        // OPTIMIZATION: Initialize format caches
        _visualFormatCache = [[NSMutableDictionary alloc] init];
        _depthFormatCache = [[NSMutableDictionary alloc] init];
        
        // OPTIMIZATION: Initialize stacking order cache
        _windowStackingOrder = [[NSMutableArray alloc] init];
        _stackingOrderDirty = YES;

        _parentFrameCache = [[NSMutableDictionary alloc] init];
        
        _shadowOverrides = [[URSShadowOverrides alloc] init];
        _inputOnlyWindows = [[NSMutableSet alloc] init];
        _shapePaths = [[NSMutableDictionary alloc] init];
        _flipSideFrames = [[NSMutableDictionary alloc] init];
        _frameFlipSides = [[NSMutableDictionary alloc] init];
        _contentHandlers = [[NSMutableDictionary alloc] init];

        // OPTIMIZATION: Initialize MIT-SHM (will be checked during extension query)
        _shmAvailable = NO;
        _presentAvailable = NO;
        _randrEventBase = 0;
        _desktopBgPixmap = XCB_NONE;
        _desktopBgPicture = XCB_NONE;
        _desktopBgLoaded = NO;
        _desktopBgRed = 0.372;
        _desktopBgGreen = 0.403;
        _desktopBgBlue = 0.439;

        _presentPixmap0 = XCB_NONE;
        _presentPixmap1 = XCB_NONE;
        _presentPicture0 = XCB_NONE;
        _presentPicture1 = XCB_NONE;
        _currentPresentIndex = 0;
        _presentPendingDamage0 = XCB_NONE;
        _presentPendingDamage1 = XCB_NONE;
        _shmSeg = XCB_NONE;
        _shmId = -1;
        _shmAddr = NULL;
        _shmSize = 0;

        _animationTimer = nil;
        _activeAnimations = 0;
        
        // Initialize Gaussian shadow data
        _gaussianMap = make_gaussian_map((double)SHADOW_RADIUS, &_gaussianSize);
        if (_gaussianMap) {
            [self presumGaussianMap];
            //NSLog(@"[CompositingManager] Initialized Gaussian shadow map (size=%d)", _gaussianSize);
        } else {
            NSLog(@"[CompositingManager] WARNING: Failed to create Gaussian map");
        }
    }
    return self;
}

#pragma mark - Initialization

- (BOOL)initializeWithConnection:(XCBConnection *)connection {
    if (!connection) {
        NSLog(@"[CompositingManager] ERROR: No connection provided");
        return NO;
    }
    
    self.connection = connection;
    //NSLog(@"[CompositingManager] Checking for required X extensions...");
    
    if (![self checkExtensions]) {
        NSLog(@"[CompositingManager] Required extensions not available");
        //NSLog(@"[CompositingManager] Falling back to non-compositing mode");
        return NO;
    }
    
    // Cache screen info
    XCBScreen *screen = [[self.connection screens] firstObject];
    if (!screen) {
        NSLog(@"[CompositingManager] No screen available");
        return NO;
    }
    
    self.screenWidth = [screen width];
    self.screenHeight = [screen height];
    self.rootWindow = [screen screen]->root;
    
    // Find render formats
    if (![self findRenderFormats]) {
        NSLog(@"[CompositingManager] Failed to find render formats");
        return NO;
    }
    
    // Intern the _NET_WM_BYPASS_COMPOSITOR atom for window redirection control
    {
      xcb_connection_t *conn = [self.connection connection];
      xcb_intern_atom_cookie_t atom_cookie =
          xcb_intern_atom(conn, 0, strlen("_NET_WM_BYPASS_COMPOSITOR"),
                          "_NET_WM_BYPASS_COMPOSITOR");
      xcb_intern_atom_reply_t *atom_reply =
          xcb_intern_atom_reply(conn, atom_cookie, NULL);
      if (atom_reply) {
        self.bypassCompositorAtom = atom_reply->atom;
        free(atom_reply);
      } else {
        self.bypassCompositorAtom = XCB_NONE;
      }
    }

    // Intern atoms for _NET_WM_WINDOW_TYPE and _NET_WM_WINDOW_TYPE_DOCK
    // (used in createShadowForWindow: to skip shadows for dock windows).
    {
      xcb_connection_t *conn = [self.connection connection];
      xcb_intern_atom_cookie_t t_c = xcb_intern_atom(conn, 0,
          strlen("_NET_WM_WINDOW_TYPE"), "_NET_WM_WINDOW_TYPE");
      xcb_intern_atom_reply_t *t_r = xcb_intern_atom_reply(conn, t_c, NULL);
      self.wmTypeAtom = t_r ? t_r->atom : XCB_NONE;
      free(t_r);
    }
    {
      xcb_connection_t *conn = [self.connection connection];
      xcb_intern_atom_cookie_t d_c = xcb_intern_atom(conn, 0,
          strlen("_NET_WM_WINDOW_TYPE_DOCK"), "_NET_WM_WINDOW_TYPE_DOCK");
      xcb_intern_atom_reply_t *d_r = xcb_intern_atom_reply(conn, d_c, NULL);
      self.wmTypeDockAtom = d_r ? d_r->atom : XCB_NONE;
      free(d_r);
    }
    {
      xcb_connection_t *conn = [self.connection connection];
      xcb_intern_atom_cookie_t n_c = xcb_intern_atom(conn, 0,
          strlen("_NET_WM_WINDOW_TYPE_NOTIFICATION"),
          "_NET_WM_WINDOW_TYPE_NOTIFICATION");
      xcb_intern_atom_reply_t *n_r = xcb_intern_atom_reply(conn, n_c, NULL);
      self.wmTypeNotificationAtom = n_r ? n_r->atom : XCB_NONE;
      free(n_r);
    }
    {
      xcb_connection_t *conn = [self.connection connection];
      xcb_intern_atom_cookie_t n_c = xcb_intern_atom(conn, 0,
          strlen("_NET_WM_NAME"), "_NET_WM_NAME");
      xcb_intern_atom_reply_t *n_r = xcb_intern_atom_reply(conn, n_c, NULL);
      self.wmNameAtom = n_r ? n_r->atom : XCB_NONE;
      free(n_r);
    }
    {
      xcb_connection_t *conn = [self.connection connection];
      xcb_intern_atom_cookie_t u_c = xcb_intern_atom(conn, 0,
          strlen("UTF8_STRING"), "UTF8_STRING");
      xcb_intern_atom_reply_t *u_r = xcb_intern_atom_reply(conn, u_c, NULL);
      self.wmUtf8Atom = u_r ? u_r->atom : XCB_NONE;
      free(u_r);
    }

    self.extensionsAvailable = YES;
    self.compositingEnabled = YES;
    //NSLog(@"[CompositingManager] Initialization successful - compositing available");
    return YES;
}

- (BOOL)checkExtensions {
    @try {
        xcb_connection_t *conn = [self.connection connection];
        BOOL allExtensionsOK = YES;
        
        // Check COMPOSITE extension
        const xcb_query_extension_reply_t *composite_ext = 
            xcb_get_extension_data(conn, &xcb_composite_id);
        
        if (!composite_ext || !composite_ext->present) {
            NSLog(@"[CompositingManager] COMPOSITE extension not available");
            allExtensionsOK = NO;
        } else {
            self.compositeOpcode = composite_ext->major_opcode;
            
            xcb_composite_query_version_cookie_t version_cookie = 
                xcb_composite_query_version(conn, 
                                           XCB_COMPOSITE_MAJOR_VERSION, 
                                           XCB_COMPOSITE_MINOR_VERSION);
            xcb_composite_query_version_reply_t *version_reply = 
                xcb_composite_query_version_reply(conn, version_cookie, NULL);
            
            if (version_reply) {
                //NSLog(@"[CompositingManager] COMPOSITE v%d.%d available", 
                      //version_reply->major_version, version_reply->minor_version);
                // Need at least 0.2 for NameWindowPixmap
                if (version_reply->major_version == 0 && version_reply->minor_version < 2) {
                    NSLog(@"[CompositingManager] COMPOSITE version too old (need >= 0.2)");
                    allExtensionsOK = NO;
                }
                free(version_reply);
            }
        }
        
        // Check RENDER extension
        const xcb_query_extension_reply_t *render_ext = 
            xcb_get_extension_data(conn, &xcb_render_id);
        
        if (!render_ext || !render_ext->present) {
            NSLog(@"[CompositingManager] RENDER extension not available");
            allExtensionsOK = NO;
        } else {
            self.renderOpcode = render_ext->major_opcode;
            //NSLog(@"[CompositingManager] RENDER extension available");
        }
        
        // Check DAMAGE extension
        const xcb_query_extension_reply_t *damage_ext = 
            xcb_get_extension_data(conn, &xcb_damage_id);
        
        if (!damage_ext || !damage_ext->present) {
            NSLog(@"[CompositingManager] DAMAGE extension not available");
            allExtensionsOK = NO;
        } else {
            self.damageEventBase = damage_ext->first_event;
            
            // Query DAMAGE version
            xcb_damage_query_version_cookie_t damage_version_cookie = 
                xcb_damage_query_version(conn, 
                                        XCB_DAMAGE_MAJOR_VERSION,
                                        XCB_DAMAGE_MINOR_VERSION);
            xcb_damage_query_version_reply_t *damage_version_reply =
                xcb_damage_query_version_reply(conn, damage_version_cookie, NULL);
            if (damage_version_reply) {
                //NSLog(@"[CompositingManager] DAMAGE v%d.%d available (event base: %u)", 
                      //damage_version_reply->major_version,
                      //damage_version_reply->minor_version,
                      //self.damageEventBase);
                free(damage_version_reply);
            }
        }
        
        // Check XFIXES extension
        const xcb_query_extension_reply_t *fixes_ext = 
            xcb_get_extension_data(conn, &xcb_xfixes_id);
        
        if (!fixes_ext || !fixes_ext->present) {
            NSLog(@"[CompositingManager] XFIXES extension not available");
            allExtensionsOK = NO;
        } else {
            self.fixesOpcode = fixes_ext->major_opcode;
            
            xcb_xfixes_query_version_cookie_t xfixes_cookie =
                xcb_xfixes_query_version(conn, 
                                        XCB_XFIXES_MAJOR_VERSION,
                                        XCB_XFIXES_MINOR_VERSION);
            xcb_xfixes_query_version_reply_t *xfixes_reply =
                xcb_xfixes_query_version_reply(conn, xfixes_cookie, NULL);
            if (xfixes_reply) {
                //NSLog(@"[CompositingManager] XFIXES v%d.%d available", 
                      //xfixes_reply->major_version, xfixes_reply->minor_version);
                free(xfixes_reply);
            }
        }
        
        // OPTIMIZATION: Check MIT-SHM extension (optional, for zero-copy transfers)
        const xcb_query_extension_reply_t *shm_ext = 
            xcb_get_extension_data(conn, &xcb_shm_id);
        
        if (shm_ext && shm_ext->present) {
            xcb_shm_query_version_cookie_t shm_cookie = xcb_shm_query_version(conn);
            xcb_shm_query_version_reply_t *shm_reply = 
                xcb_shm_query_version_reply(conn, shm_cookie, NULL);
            if (shm_reply) {
                self.shmAvailable = YES;
                //NSLog(@"[CompositingManager] MIT-SHM v%d.%d available (shared pixmaps: %s)", 
                      //shm_reply->major_version, shm_reply->minor_version,
                      //shm_reply->shared_pixmaps ? "yes" : "no");
                free(shm_reply);
            }
        } else {
            //NSLog(@"[CompositingManager] MIT-SHM not available (using standard transfers)");
        }

        // SHAPE: a window may show only part of its rectangle - a drag
        // image, rounded frame corners.  Its pixmap holds no picture outside
        // that part, so the compositor must know the shape to leave it out.
        const xcb_query_extension_reply_t *shape_ext =
            xcb_get_extension_data(conn, &xcb_shape_id);
        if (shape_ext && shape_ext->present) {
            self.shapeEventBase = shape_ext->first_event;
        }

        // Check X Present extension (vblank-synced compositing)
        const xcb_query_extension_reply_t *present_ext =
            xcb_get_extension_data(conn, &xcb_present_id);
        if (present_ext && present_ext->present) {
            self.presentOpcode = present_ext->major_opcode;
            self.presentAvailable = YES;
        } else {
            //NSLog(@"[CompositingManager] X Present not available — using direct composite");
        }

        // RANDR event subscription is now managed by URSHybridEventHandler (setupRANDR)
        // so it works regardless of compositing state.

        return allExtensionsOK;
        
    } @catch (NSException *exception) {
        NSLog(@"[CompositingManager] EXCEPTION checking extensions: %@", exception.reason);
        return NO;
    }
}

- (BOOL)findRenderFormats {
    xcb_connection_t *conn = [self.connection connection];
    
    xcb_render_query_pict_formats_cookie_t formats_cookie = 
        xcb_render_query_pict_formats(conn);
    xcb_render_query_pict_formats_reply_t *formats_reply = 
        xcb_render_query_pict_formats_reply(conn, formats_cookie, NULL);
    
    if (!formats_reply) {
        NSLog(@"[CompositingManager] Failed to query render formats");
        return NO;
    }
    
    // Find format for root window (typically 24-bit RGB)
    self.rootFormat = XCB_NONE;
    self.argbFormat = XCB_NONE;
    
    // OPTIMIZATION: Build depth-to-format cache while iterating
    xcb_render_pictforminfo_iterator_t iter = 
        xcb_render_query_pict_formats_formats_iterator(formats_reply);
    
    for (; iter.rem; xcb_render_pictforminfo_next(&iter)) {
        xcb_render_pictforminfo_t *fmt = iter.data;
        
        // Cache first format found for each depth
        NSNumber *depthKey = @(fmt->depth);
        if (!self.depthFormatCache[depthKey]) {
            self.depthFormatCache[depthKey] = @(fmt->id);
        }
        
        // Look for 24-bit format (RGB without alpha)
        if (fmt->depth == 24 && fmt->type == XCB_RENDER_PICT_TYPE_DIRECT) {
            if (self.rootFormat == XCB_NONE) {
                self.rootFormat = fmt->id;
            }
        }
        
        // Look for 32-bit ARGB format with 8-bit channels
        if (fmt->depth == 32 && fmt->type == XCB_RENDER_PICT_TYPE_DIRECT) {
            // Check if it has alpha AND 8-bit channels (mask = 0xFF)
            if (fmt->direct.alpha_mask == 0xFF &&
                fmt->direct.red_mask == 0xFF &&
                fmt->direct.green_mask == 0xFF &&
                fmt->direct.blue_mask == 0xFF) {
                // Prefer BGRA layout (alpha_shift=24, red_shift=16) which is standard X11 format
                // But accept any 8-bit ARGB format if we don't have one yet
                if (self.argbFormat == XCB_NONE || fmt->direct.alpha_shift == 24) {
                    self.argbFormat = fmt->id;
                    //NSLog(@"[Render] Selected ARGB32 format: id=%u, shifts: R=%d G=%d B=%d A=%d, masks: R=0x%x G=0x%x B=0x%x A=0x%x",
                          //fmt->id, fmt->direct.red_shift, fmt->direct.green_shift, 
                          //fmt->direct.blue_shift, fmt->direct.alpha_shift,
                          //fmt->direct.red_mask, fmt->direct.green_mask,
                          //fmt->direct.blue_mask, fmt->direct.alpha_mask);
                }
            } else {
                //NSLog(@"[Render] Skipping non-8bit ARGB32 format: id=%u, alpha_mask=0x%x",
                      //fmt->id, fmt->direct.alpha_mask);
            }
        }
    }
    
    // OPTIMIZATION: Build visual-to-format cache from screens data
    xcb_render_pictscreen_iterator_t screen_iter = 
        xcb_render_query_pict_formats_screens_iterator(formats_reply);
    
    for (; screen_iter.rem; xcb_render_pictscreen_next(&screen_iter)) {
        xcb_render_pictdepth_iterator_t depth_iter = 
            xcb_render_pictscreen_depths_iterator(screen_iter.data);
        
        for (; depth_iter.rem; xcb_render_pictdepth_next(&depth_iter)) {
            xcb_render_pictvisual_iterator_t visual_iter = 
                xcb_render_pictdepth_visuals_iterator(depth_iter.data);
            
            for (; visual_iter.rem; xcb_render_pictvisual_next(&visual_iter)) {
                NSNumber *visualKey = @(visual_iter.data->visual);
                self.visualFormatCache[visualKey] = @(visual_iter.data->format);
            }
        }
    }
    
    //NSLog(@"[CompositingManager] Cached %lu visual formats, %lu depth formats", 
          //(unsigned long)[self.visualFormatCache count],
          //(unsigned long)[self.depthFormatCache count]);
    
    free(formats_reply);
    
    if (self.rootFormat == XCB_NONE) {
        NSLog(@"[CompositingManager] Could not find 24-bit render format");
        return NO;
    }
    
    //NSLog(@"[CompositingManager] Found render formats - root: %u, argb: %u", 
          //self.rootFormat, self.argbFormat);
    return YES;
}

// Create a solid color picture (for shadow rendering)
- (xcb_render_picture_t)createSolidPicture:(double)r g:(double)g b:(double)b a:(double)a {
    xcb_connection_t *conn = [self.connection connection];
    
    // Create a 1x1 pixmap
    xcb_pixmap_t pixmap = xcb_generate_id(conn);
    xcb_create_pixmap(conn, 32, pixmap, self.rootWindow, 1, 1);
    
    // Create Picture with repeat
    xcb_render_picture_t picture = xcb_generate_id(conn);
    uint32_t values[] = { 1 };  // CPRepeat = 1
    xcb_render_create_picture(conn, picture, pixmap, self.argbFormat, 
                             XCB_RENDER_CP_REPEAT, values);
    
    // Fill with solid color
    xcb_render_color_t color;
    color.red = (uint16_t)(r * 0xFFFF);
    color.green = (uint16_t)(g * 0xFFFF);
    color.blue = (uint16_t)(b * 0xFFFF);
    color.alpha = (uint16_t)(a * 0xFFFF);
    
    xcb_rectangle_t rect = {0, 0, 1, 1};
    xcb_render_fill_rectangles(conn, XCB_RENDER_PICT_OP_SRC, picture, color, 1, &rect);
    
    // Free pixmap (Picture holds reference)
    xcb_free_pixmap(conn, pixmap);
    
    return picture;
}

// Helper to find picture format by depth
// Helper to find picture format by depth and type
- (xcb_render_pictformat_t)findPictFormat:(uint8_t)depth {
    xcb_connection_t *conn = [self.connection connection];
    
    xcb_render_query_pict_formats_cookie_t formats_cookie = 
        xcb_render_query_pict_formats(conn);
    xcb_render_query_pict_formats_reply_t *formats_reply = 
        xcb_render_query_pict_formats_reply(conn, formats_cookie, NULL);
    
    if (!formats_reply) {
        NSLog(@"[Shadow] Failed to query formats");
        return XCB_NONE;
    }
    
    xcb_render_pictformat_t result = XCB_NONE;
    xcb_render_pictforminfo_iterator_t iter = 
        xcb_render_query_pict_formats_formats_iterator(formats_reply);
    
    // For depth 8, we need A8 format (Direct with only alpha channel)
    for (; iter.rem; xcb_render_pictforminfo_next(&iter)) {
        xcb_render_pictforminfo_t *fmt = iter.data;
        if (fmt->depth == depth && fmt->type == XCB_RENDER_PICT_TYPE_DIRECT) {
            // For A8, check that it has alpha channel
            if (depth == 8) {
                xcb_render_directformat_t *direct = &fmt->direct;
                // A8 should have alpha_shift=0, alpha_mask=0xFF, and no RGB
                if (direct->alpha_mask == 0xFF && direct->red_mask == 0 && 
                    direct->green_mask == 0 && direct->blue_mask == 0) {
                    result = fmt->id;
                    //NSLog(@"[Shadow] Found A8 format: id=%u alpha_shift=%d alpha_mask=0x%x", 
                          //fmt->id, direct->alpha_shift, direct->alpha_mask);
                    break;
                }
            } else {
                result = fmt->id;
                //NSLog(@"[Shadow] Found format for depth %d: id=%u type=%d", depth, fmt->id, fmt->type);
                break;
            }
        }
    }
    
    //if (result == XCB_NONE) {
        //NSLog(@"[Shadow] WARNING: No suitable format found for depth %d", depth);
    //}
    
    free(formats_reply);
    return result;
}

#pragma mark - Activation

// Load the desktop background image/color from Workspace's desktopinfo default
- (void)loadDesktopBackground
{
    xcb_connection_t *conn = [self.connection connection];

    if (self.desktopBgPicture != XCB_NONE) {
        xcb_render_free_picture(conn, self.desktopBgPicture);
        self.desktopBgPicture = XCB_NONE;
    }
    if (self.desktopBgPixmap != XCB_NONE) {
        xcb_free_pixmap(conn, self.desktopBgPixmap);
        self.desktopBgPixmap = XCB_NONE;
    }

    // Default color from GNUstep workspace
    self.desktopBgRed = 0.372;
    self.desktopBgGreen = 0.403;
    self.desktopBgBlue = 0.439;

    NSString *imagePath = nil;
    /* Workspace keeps every window geometry it ever saved in this file, so
       parsing it makes about a hundred thousand objects.  They are let go
       before the image is decoded, so the two peaks do not add up in a heap
       that keeps its high-water mark. */
    @autoreleasepool {
        // What the user chose lives in Workspace's own domain.  A private
        // defaults object reads it and lets go of it when the pool drains;
        // the shared one would keep it for the life of the window manager.
        NSUserDefaults *workspace = [[NSUserDefaults alloc] init];
        NSDictionary *dskinfo = [[workspace persistentDomainForName:@"org.gnustep.Workspace"]
                                    objectForKey:@"desktopinfo"];
        if (!dskinfo) {
            // A fresh user has no such file: the default picture is only in
            // the system GlobalDefaults, which the defaults system merges
            // into every process's search list.
            dskinfo = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"desktopinfo"];
        }

        if (!dskinfo) {
            NSLog(@"[Compositor] Desktop background: no desktopinfo in preferences, using default color");
            self.desktopBgLoaded = YES;
            return;
        }

        NSDictionary *backcolor = [dskinfo objectForKey:@"backcolor"];
        if (backcolor) {
            self.desktopBgRed = [[backcolor objectForKey:@"red"] doubleValue];
            self.desktopBgGreen = [[backcolor objectForKey:@"green"] doubleValue];
            self.desktopBgBlue = [[backcolor objectForKey:@"blue"] doubleValue];
        }

        if (![[dskinfo objectForKey:@"usebackimage"] boolValue]) {
            NSLog(@"[Compositor] Desktop background: using solid color");
            self.desktopBgLoaded = YES;
            return;
        }

        imagePath = [[dskinfo objectForKey:@"imagepath"] copy];
        if (!imagePath) {
            NSLog(@"[Compositor] Desktop background: no image path configured, using solid color");
            self.desktopBgLoaded = YES;
            return;
        }
    }

    @autoreleasepool {
        uint16_t outW = self.screenWidth;
        uint16_t outH = self.screenHeight;

        NSData *pixels = URSRenderBackgroundInHelper(imagePath, outW, outH);
        if (!pixels) {
            NSLog(@"[Compositor] Desktop background: failed to render %@", imagePath);
            self.desktopBgLoaded = YES;
            return;
        }
        const uint8_t *argb = [pixels bytes];

        xcb_pixmap_t pm = xcb_generate_id(conn);
        xcb_create_pixmap(conn, 32, pm, self.rootWindow, outW, outH);

        xcb_gcontext_t gc = xcb_generate_id(conn);
        xcb_create_gc(conn, gc, pm, 0, NULL);
        // Banded upload: at 3840x2160 this buffer is 33MB, well over the
        // ~16MB maximum request length, and libxcb would tear down the
        // connection rather than send it.
        URSPutImageBanded(conn, XCB_IMAGE_FORMAT_Z_PIXMAP, pm, gc,
                          outW, outH, 0, 0, 0, 32,
                          (uint32_t)outW * 4, argb);
        xcb_free_gc(conn, gc);

        xcb_render_picture_t pic = xcb_generate_id(conn);
        uint32_t repeat = 1;
        xcb_render_create_picture(conn, pic, pm, self.argbFormat,
                                  XCB_RENDER_CP_REPEAT, &repeat);

        self.desktopBgPixmap = pm;
        self.desktopBgPicture = pic;

        NSLog(@"[Compositor] Desktop background: loaded %@ (-> %dx%d)",
              imagePath, outW, outH);
    }

    self.desktopBgLoaded = YES;
}

- (BOOL)activateCompositing {
    if (!self.compositingEnabled) {
        //NSLog(@"[CompositingManager] Cannot activate - not initialized properly");
        return NO;
    }
    
    if (self.compositingActive) {
        //NSLog(@"[CompositingManager] Compositing already active");
        return YES;
    }
    
    @try {
        //NSLog(@"[CompositingManager] Activating compositing...");
        
        // The overlay goes up before the windows are redirected: it has no
        // background, so it keeps showing the last picture on screen while
        // painting is held, instead of the root window's background that
        // redirecting would expose.
        if (![self createOverlayWindow]) {
            NSLog(@"[CompositingManager] Failed to create overlay window");
            [self cleanup];
            return NO;
        }

        if (![self redirectWindows]) {
            NSLog(@"[CompositingManager] Failed to redirect windows");
            [self cleanup];
            return NO;
        }
        
        // Create root picture and buffer
        if (![self createRootBuffer]) {
            NSLog(@"[CompositingManager] Failed to create root buffer");
            [self cleanup];
            return NO;
        }

        // Load desktop background (image or solid color from preferences)
        [self loadDesktopBackground];
        
        // Active before the windows are added: -addWindow: ignores windows
        // while compositing is inactive, which left every window already on
        // screen untracked until the first paint.  Held from the start so
        // adding them cannot paint the screen half done.
        self.compositingActive = YES;
        self.paintingHeld = YES;

        // Tells applications that windows with an alpha channel get blended
        // now, so they may create them (GNUstep, GTK and Qt all ask).
        self.compositorSelection = [[URSCompositorSelection alloc]
            initWithConnection:[self.connection connection] root:self.rootWindow screen:0];
        if (![self.compositorSelection claim]) {
            NSLog(@"[CompositingManager] Another compositing manager owns _NET_WM_CM_S0");
        }

        [self addAllWindows];
        //NSLog(@"[CompositingManager] Compositing activated successfully");
        
        // Damage entire screen to trigger initial paint
        [self damageScreen];
        
        return YES;
        
    } @catch (NSException *exception) {
        NSLog(@"[CompositingManager] EXCEPTION activating compositing: %@", exception.reason);
        [self cleanup];
        return NO;
    }
}

- (BOOL)redirectWindows {
    @try {
        xcb_connection_t *conn = [self.connection connection];
        
        xcb_generic_error_t *error = NULL;
        xcb_void_cookie_t cookie = xcb_composite_redirect_subwindows_checked(
            conn, self.rootWindow, XCB_COMPOSITE_REDIRECT_MANUAL);
        error = xcb_request_check(conn, cookie);
        
        if (error) {
            //NSLog(@"[CompositingManager] Error redirecting windows: %d", error->error_code);
            free(error);
            return NO;
        }
        
        [self.connection flush];
        //NSLog(@"[CompositingManager] Windows redirected to offscreen buffers");
        return YES;
        
    } @catch (NSException *exception) {
        NSLog(@"[CompositingManager] EXCEPTION redirecting windows: %@", exception.reason);
        return NO;
    }
}

- (BOOL)createOverlayWindow {
    @try {
        xcb_connection_t *conn = [self.connection connection];
        XCBScreen *screen = [[self.connection screens] firstObject];
        
        xcb_composite_get_overlay_window_cookie_t overlay_cookie = 
            xcb_composite_get_overlay_window(conn, self.rootWindow);
        xcb_composite_get_overlay_window_reply_t *overlay_reply = 
            xcb_composite_get_overlay_window_reply(conn, overlay_cookie, NULL);
        
        if (!overlay_reply) {
            NSLog(@"[CompositingManager] Failed to get overlay window");
            return NO;
        }
        
        self.overlayWindow = overlay_reply->overlay_win;
        free(overlay_reply);
        
        //NSLog(@"[CompositingManager] Got overlay window: %u", self.overlayWindow);
        
        // Map the overlay window first
        xcb_map_window(conn, self.overlayWindow);
        
        // Make overlay window transparent to input using XFixes
        // ShapeBounding = 0 means use default (full window visible)
        // ShapeInput = empty region means no input captured
        xcb_xfixes_region_t region = xcb_generate_id(conn);
        xcb_xfixes_create_region(conn, region, 0, NULL);
        
        // Setting to 0 resets to default bounding shape (full rectangle)
        xcb_xfixes_set_window_shape_region(conn, self.overlayWindow,
                                           XCB_SHAPE_SK_BOUNDING, 0, 0, XCB_NONE);

        // Empty region = no input captured, all input passes through
        xcb_xfixes_set_window_shape_region(conn, self.overlayWindow,
                                           XCB_SHAPE_SK_INPUT, 0, 0, region);
        xcb_xfixes_destroy_region(conn, region);
        
        // Create a child window inside overlay for actual rendering
        self.outputWindow = xcb_generate_id(conn);
        xcb_create_window(conn,
                         [screen screen]->root_depth,
                         self.outputWindow,
                         self.overlayWindow,  // Parent is the overlay
                         0, 0,
                         self.screenWidth, self.screenHeight,
                         0,  // border_width
                         XCB_WINDOW_CLASS_INPUT_OUTPUT,
                         [screen screen]->root_visual,
                         0, NULL);
        
        xcb_map_window(conn, self.outputWindow);

        // Being told when each presented frame has reached the screen is
        // what lets the refresh pace painting; see performRepair.
        if (self.presentAvailable) {
            xcb_present_select_input(conn, xcb_generate_id(conn), self.outputWindow,
                                     XCB_PRESENT_EVENT_MASK_COMPLETE_NOTIFY);
            self.framePacer.pacedByPresentation = YES;
        }
        [self.connection flush];
        
        //NSLog(@"[CompositingManager] Overlay window created with output child: overlay=%u, output=%u", 
              //self.overlayWindow, self.outputWindow);
        return YES;
        
    } @catch (NSException *exception) {
        NSLog(@"[CompositingManager] EXCEPTION creating overlay: %@", exception.reason);
        return NO;
    }
}

/* The vblank-synced flip chain: two screen-sized pixmaps that are presented in
 * turn. Fresh pixmaps have undefined content, so each one is marked as missing
 * the whole screen and is fully refreshed from rootBuffer on its first
 * presentation. */
- (void)createPresentChain {
    xcb_connection_t *conn = [self.connection connection];
    XCBScreen *screen = [[self.connection screens] firstObject];

    self.presentPixmap0 = xcb_generate_id(conn);
    xcb_create_pixmap(conn, [screen screen]->root_depth, self.presentPixmap0,
                      self.rootWindow, self.screenWidth, self.screenHeight);
    self.presentPicture0 = xcb_generate_id(conn);
    xcb_render_create_picture(conn, self.presentPicture0, self.presentPixmap0,
                              self.rootFormat, 0, NULL);
    self.presentPixmap1 = xcb_generate_id(conn);
    xcb_create_pixmap(conn, [screen screen]->root_depth, self.presentPixmap1,
                      self.rootWindow, self.screenWidth, self.screenHeight);
    self.presentPicture1 = xcb_generate_id(conn);
    xcb_render_create_picture(conn, self.presentPicture1, self.presentPixmap1,
                              self.rootFormat, 0, NULL);
    self.currentPresentIndex = 0;
    if (self.presentPendingDamage0 != XCB_NONE)
        xcb_xfixes_destroy_region(conn, self.presentPendingDamage0);
    if (self.presentPendingDamage1 != XCB_NONE)
        xcb_xfixes_destroy_region(conn, self.presentPendingDamage1);
    self.presentPendingDamage0 = [self getScreenRegion];
    self.presentPendingDamage1 = [self getScreenRegion];
}

- (void)destroyPresentChain {
    xcb_connection_t *conn = [self.connection connection];

    if (self.presentPendingDamage0 != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, self.presentPendingDamage0);
        self.presentPendingDamage0 = XCB_NONE;
    }
    if (self.presentPendingDamage1 != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, self.presentPendingDamage1);
        self.presentPendingDamage1 = XCB_NONE;
    }
    if (self.presentPicture0 != XCB_NONE) {
        xcb_render_free_picture(conn, self.presentPicture0);
        self.presentPicture0 = XCB_NONE;
    }
    if (self.presentPixmap0 != XCB_NONE) {
        xcb_free_pixmap(conn, self.presentPixmap0);
        self.presentPixmap0 = XCB_NONE;
    }
    if (self.presentPicture1 != XCB_NONE) {
        xcb_render_free_picture(conn, self.presentPicture1);
        self.presentPicture1 = XCB_NONE;
    }
    if (self.presentPixmap1 != XCB_NONE) {
        xcb_free_pixmap(conn, self.presentPixmap1);
        self.presentPixmap1 = XCB_NONE;
    }
}

/* The frame in flight is the buffer that was presented last. Until the display
 * reports it, it is what the screen will show: updating it in place puts the
 * newest frame there, with no stale frame to appear when the report comes, and
 * no second presentation on top of one that has not been shown yet. The other
 * buffer misses these pixels and takes them with its next presentation. */
- (void)copyIntoPendingPresent:(xcb_xfixes_region_t)region {
    xcb_connection_t *conn = [self.connection connection];
    int last = 1 - self.currentPresentIndex;
    xcb_render_picture_t picture = (last == 0) ? self.presentPicture0 : self.presentPicture1;
    xcb_xfixes_region_t otherPending = (last == 0) ? self.presentPendingDamage1
                                                   : self.presentPendingDamage0;
    if (region != XCB_NONE) {
        xcb_xfixes_set_picture_clip_region(conn, picture, region, 0, 0);
    }
    xcb_render_composite(conn, XCB_RENDER_PICT_OP_SRC, self.rootBuffer, XCB_NONE,
                         picture, 0, 0, 0, 0, 0, 0,
                         self.screenWidth, self.screenHeight);
    xcb_xfixes_set_picture_clip_region(conn, picture, XCB_NONE, 0, 0);
    if (otherPending != XCB_NONE && region != XCB_NONE) {
        xcb_xfixes_union_region(conn, otherPending, region, otherPending);
    }
    [self.connection flush];
}

/* One check queued at a time, not one per frame: it looks at how long ago the
 * last frame was presented and either queues itself again for the rest of the
 * time or, when the desktop really is idle, releases the flip chain. */
- (void)armPresentIdleCheckAfter:(NSTimeInterval)delay {
    if (self.presentIdleArmed) return;
    self.presentIdleArmed = YES;
    [self performSelector:@selector(presentIdleCheck) withObject:nil afterDelay:delay];
}

- (void)presentIdleCheck {
    self.presentIdleArmed = NO;
    if (self.presentPixmap0 == XCB_NONE) return;

    NSTimeInterval idle = [NSDate timeIntervalSinceReferenceDate] - self.lastPresentAt;
    if (idle < URSPresentIdleSeconds) {
        [self armPresentIdleCheckAfter:URSPresentIdleSeconds - idle];
        return;
    }
    // A frame that has not reached the screen yet still reads its pixmap.
    if (self.framePacer.presentationPending) {
        [self armPresentIdleCheckAfter:URSPresentIdleSeconds];
        return;
    }
    [self destroyPresentChain];
    [self.connection flush];
}


- (BOOL)createRootBuffer {
    @try {
        xcb_connection_t *conn = [self.connection connection];
        XCBScreen *screen = [[self.connection screens] firstObject];
        
        // Create picture for output window
        // Use IncludeInferiors
        self.rootPicture = xcb_generate_id(conn);
        uint32_t pa_mask = XCB_RENDER_CP_SUBWINDOW_MODE;
        uint32_t pa_values[] = { XCB_SUBWINDOW_MODE_INCLUDE_INFERIORS };
        xcb_render_create_picture(conn, self.rootPicture, 
                                 self.outputWindow, self.rootFormat, pa_mask, pa_values);
        
        // Create backing pixmap for double buffering
        self.rootPixmap = xcb_generate_id(conn);
        xcb_create_pixmap(conn, [screen screen]->root_depth, self.rootPixmap,
                         self.rootWindow, self.screenWidth, self.screenHeight);
        
        // Create picture for the buffer
        self.rootBuffer = xcb_generate_id(conn);
        xcb_render_create_picture(conn, self.rootBuffer,
                                 self.rootPixmap, self.rootFormat, 0, NULL);
        
        // Create solid black picture for shadow rendering
        self.blackPicture = [self createSolidPicture:0.0 g:0.0 b:0.0 a:1.0];
        if (self.blackPicture == XCB_NONE) {
            NSLog(@"[CompositingManager] WARNING: Failed to create black picture for shadows");
        } else {
            //NSLog(@"[CompositingManager] Created black picture 0x%x for shadows", self.blackPicture);
        }
        
        [self.connection flush];
        //NSLog(@"[CompositingManager] Root buffer created (%dx%d)",
              //self.screenWidth, self.screenHeight);

        // The Present flip chain is made by the first paint (createPresentChain),
        // and made again after it has been released while idle.

        return YES;
        
    } @catch (NSException *exception) {
        NSLog(@"[CompositingManager] EXCEPTION creating root buffer: %@", exception.reason);
        return NO;
    }
}

- (void)addAllWindows {
    xcb_connection_t *conn = [self.connection connection];
    
    xcb_query_tree_cookie_t tree_cookie = xcb_query_tree(conn, self.rootWindow);
    xcb_query_tree_reply_t *tree_reply = xcb_query_tree_reply(conn, tree_cookie, NULL);
    
    if (!tree_reply) {
        NSLog(@"[CompositingManager] Failed to query window tree");
        return;
    }
    
    xcb_window_t *children = xcb_query_tree_children(tree_reply);
    int num_children = xcb_query_tree_children_length(tree_reply);
    
    for (int i = 0; i < num_children; i++) {
        [self addShownWindow:children[i]];
    }
    
    free(tree_reply);
    // NSLog(@"[CompositingManager] Added %d existing windows", num_children);
}

#pragma mark - Window Management

// Track a window that may already be on screen.  A viewable window's pixmap
// holds what it showed (the X server copies it in when the window is
// redirected, or the client drew it), so it counts as drawn: otherwise the
// first-content gate and the shadow probe wait for a redraw that a window
// with static content never sends, and it stays without a shadow.
- (void)addShownWindow:(xcb_window_t)windowId {
    [self addWindow:windowId];
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw.viewable) {
        cw.damaged = YES;
        // Composited for the first time: what sits under it on screen is not
        // its content, and no client draw ever describes that.  Before the
        // damage delta this rode along with every other window's extents;
        // now the region is only as large as whatever else changed, which
        // would leave a window adopted mid-run showing what was behind it.
        [self damageWindowArea:cw];
    }
}

- (URSCompositeWindow *)findCWindow:(xcb_window_t)windowId {
    return self.cwindows[@(windowId)];
}

- (xcb_window_t)topLevelFrameForWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        return windowId;
    }

    if (cw.parentWindowId != self.rootWindow && cw.parentWindowId != XCB_NONE) {
        xcb_window_t parentFrame = [self findParentFrameWindow:windowId];
        if (parentFrame != XCB_NONE) {
            return parentFrame;
        }
    }

    return windowId;
}

// Determine the full set of compositor-tracked windows that belong to the same
// logical top-level window as the provided window id.
//
// This covers the frame, titlebar, client window, and any auxiliary child windows.
// Using a single group allows unmap/destroy cleanup to remove all parts together
// and repaint the whole window area atomically.
- (NSArray<NSNumber *> *)trackedWindowGroupForWindow:(xcb_window_t)windowId
                                          destroyed:(BOOL)destroyed {
    // findParentFrameWindow: only ever answers a tracked window, so nothing
    // can be grouped under one that is not tracked.  Apps destroy many such
    // windows (never-mapped helpers, InputOnly windows).
    if (![self findCWindow:windowId]) {
        return @[];
    }
    xcb_window_t topLevel = [self topLevelFrameForWindow:windowId];
    NSMutableArray<NSNumber *> *group = [[NSMutableArray alloc] init];

    for (NSNumber *key in [self.cwindows allKeys]) {
        URSCompositeWindow *cw = self.cwindows[key];
        if (!cw) continue;

        if (cw.windowId == topLevel) {
            [group addObject:key];
            continue;
        }
        // A destroyed window has left the server's tree together with all of
        // its children, so a walk up from any live window can no longer reach
        // it; only what the cache remembers from before can.
        if (destroyed && topLevel == windowId) {
            NSNumber *cachedFrame = self.parentFrameCache[key];
            if (cachedFrame && [cachedFrame unsignedIntValue] == topLevel) {
                [group addObject:key];
            }
            continue;
        }
        // Nothing frames a child of the root, and the root's
        // SubstructureNotify re-registers every window that leaves it, so
        // parentWindowId answers here what a QueryTree per tracked window
        // did - on every unmap, destroy and reparent.
        if (cw.parentWindowId == XCB_NONE || cw.parentWindowId == self.rootWindow) {
            continue;
        }

        xcb_window_t parentFrame = [self findParentFrameWindow:cw.windowId];
        if (parentFrame == topLevel) {
            [group addObject:key];
        }
    }

    if ([group count] == 0 && [self findCWindow:windowId]) {
        [group addObject:@(windowId)];
    }

    return group;
}

// Whether any of them covered something on screen.
- (BOOL)damageExtentsOfCompositeWindows:(NSArray<NSNumber *> *)windowKeys {
    NSUInteger count = 0;
    xcb_rectangle_t *rects = malloc(sizeof(xcb_rectangle_t) * MAX([windowKeys count], 1u));
    for (NSNumber *key in windowKeys) {
        URSCompositeWindow *cw = self.cwindows[key];
        if (!cw) {
            continue;
        }
        // A window that is not on screen covers nothing.  Apps create and
        // destroy many never-mapped helper windows while they start (GNUstep
        // probes its frame offsets with one per window style); counting them
        // repainted their whole area and every shadow over it each time.
        if (!cw.viewable && !cw.animating) {
            continue;
        }
        rects[count++] = [self windowExtentsRect:cw];
    }
    [self addDamageRects:rects count:(uint32_t)count];
    free(rects);
    return count > 0;
}

- (void)cleanupCompositeWindowGroup:(NSArray<NSNumber *> *)windowKeys
                      deleteDamage:(BOOL)deleteDamage
                      removeRecords:(BOOL)removeRecords {
    // Atomically tear down the full logical window group, including the frame,
    // client content, and any generated shadow resources. This avoids cases where
    // decorations disappear before the client or shadow artifacts linger after
    // the logical window has gone.
    for (NSNumber *key in windowKeys) {
        URSCompositeWindow *cw = self.cwindows[key];
        if (!cw) continue;

        // Never tear down an animating window.  A transient child window being
        // destroyed (e.g. xterm's helper windows) otherwise kills the parent
        // frame's map animation and leaks activeAnimations, which keeps the
        // animation timer running forever.  The animation finishes on its own
        // and finishAnimationForWindow: then releases the resources.
        if (cw.animating) {
            continue;
        }

        if (cw.viewable) {
            cw.viewable = NO;
        }

        cw.damaged = NO;
        cw.pictureValid = NO;
        cw.needsPictureCreation = YES;

        [self freeWindowData:cw delete:deleteDamage];

        if (removeRecords) {
            [self.cwindows removeObjectForKey:key];
        }

        [self.parentFrameCache removeObjectForKey:@(cw.windowId)];
    }

    self.stackingOrderDirty = YES;
}

- (void)addWindow:(xcb_window_t)windowId {
    if (!self.compositingActive) {
        return;
    }
    
    // Skip our own compositor windows
    if (windowId == self.overlayWindow || windowId == self.rootWindow || 
        windowId == self.outputWindow) {
        return;
    }
    
    URSCompositeWindow *existing = [self findCWindow:windowId];
    if (existing.windowGone) {
        // X gave the id of a window still closing to a new one; the close
        // animation of the old window ends here, the new one starts afresh.
        [self finishAnimationForWindow:existing];
        existing = [self findCWindow:windowId];
    }
    if (existing) {
        return; // Already added
    }
    if ([self.inputOnlyWindows containsObject:@(windowId)]) {
        return;
    }
    
    xcb_connection_t *conn = [self.connection connection];
    
    // Get window attributes
    xcb_get_window_attributes_cookie_t attr_cookie = xcb_get_window_attributes(conn, windowId);
    xcb_generic_error_t *attrError = NULL;
    xcb_get_window_attributes_reply_t *attr = xcb_get_window_attributes_reply(conn, attr_cookie, &attrError);
    if (attrError)
    {
        free(attrError);
        return;
    }
    if (!attr) {
        return;
    }
    if (attr->_class == XCB_WINDOW_CLASS_INPUT_ONLY) {
        [self.inputOnlyWindows addObject:@(windowId)];
        free(attr);
        return;
    }
    
    // Get geometry
    xcb_get_geometry_cookie_t geom_cookie = xcb_get_geometry(conn, windowId);
    xcb_generic_error_t *geomError = NULL;
    xcb_get_geometry_reply_t *geom = xcb_get_geometry_reply(conn, geom_cookie, &geomError);
    if (geomError)
    {
        free(geomError);
        free(attr);
        return;
    }
    if (!geom) {
        free(attr);
        return;
    }

    URSCompositeWindow *cw = [[URSCompositeWindow alloc] init];
    cw.windowId = windowId;
    cw.x = geom->x;
    cw.y = geom->y;
    cw.width = geom->width;
    cw.height = geom->height;
    cw.borderWidth = geom->border_width;
    cw.depth = geom->depth;
    cw.visual = attr->visual;
    cw.viewable = (attr->map_state == XCB_MAP_STATE_VIEWABLE);
    cw.redirected = YES;
    cw.overrideRedirect = attr->override_redirect;

    // The parent is read before the bypass state is applied: whether the
    // window gets its Damage object now depends on it being a top-level.
    xcb_query_tree_cookie_t tree_cookie = xcb_query_tree(conn, windowId);
    xcb_generic_error_t *treeError = NULL;
    xcb_query_tree_reply_t *tree_reply = xcb_query_tree_reply(conn, tree_cookie, &treeError);
    if (treeError) {
        free(treeError);
    }
    if (tree_reply) {
        cw.parentWindowId = tree_reply->parent;
        free(tree_reply);
    } else {
        cw.parentWindowId = XCB_NONE;
    }

    // Register early so updateBypassCompositorForWindow: can resolve this
    // window (it is also re-applied later when the property changes).
    self.cwindows[@(windowId)] = cw;

    // Honor _NET_WM_BYPASS_COMPOSITOR.  This may arrive only AFTER addWindow
    // (e.g. Terminal.app sets it in -showWindow: once the X window exists), so
    // it is also re-applied from the PropertyNotify handler — see
    // handlePropertyNotify: in XCBConnection.  If the window ends up unredirected
    // it draws directly to the screen, so resize/redraw never depends on the
    // compositor's per-damage repaint path.
    [self updateBypassCompositorForWindow:windowId];

    [self updateAbsolutePositionForWindow:cw];

    // Content-activity detection: a dedicated Damage object on the managed
    // CLIENT window (not the frame).  The frame Damage only reports VISIBLE
    // changes, so while WindowShaded (client clipped out) it goes silent even
    // though the app keeps drawing.  The client-level object keeps reporting,
    // which is what makes the titlebar spinner work for shaded, active windows
    // (e.g. a Terminal.app still receiving output).  Resolved here because the
    // frame and its client are both known once the window is tracked.
    {
      XCBWindow *trackedWin = [self.connection windowForXCBId:windowId];
      if ([trackedWin isKindOfClass:[XCBFrame class]]) {
        XCBFrame *frame = (XCBFrame *)trackedWin;
        XCBWindow *client = [frame childWindowForKey:ClientWindow];
        if (client && [client window] != XCB_NONE) {
          cw.clientDamage = xcb_generate_id(conn);
          xcb_damage_create(conn, cw.clientDamage, [client window],
                            XCB_DAMAGE_REPORT_LEVEL_DELTA_RECTANGLES);
        }
      }
    }

    self.cwindows[@(windowId)] = cw;

    /* Told when the window's shape changes, so the part of it that is
     * painted changes along. */
    if (self.shapeEventBase > 0) {
        xcb_shape_select_input(conn, windowId, 1);
    }
    
    // OPTIMIZATION: Mark stacking order dirty (will be rebuilt on next paint)
    self.stackingOrderDirty = YES;

    free(attr);
    free(geom);

    [self.connection flush];
}

// (Re-)evaluate _NET_WM_BYPASS_COMPOSITOR for a managed window and apply or
// remove the per-window redirect accordingly.  Called from addWindow: (where
// the property may already be set) and from the PropertyNotify handler (where
// the client sets it only after the window is mapped).  Idempotent: does
// nothing if the desired state already matches.  Keeps cw.damage in sync with
// cw.redirected so a window that becomes unredirected is no longer tracked by
// the compositor's damage loop, and one that becomes redirected starts getting
// damage notifications again.
- (void)updateBypassCompositorForWindow:(xcb_window_t)windowId
{
    xcb_connection_t *conn = [self.connection connection];

    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw)
        return;

    BOOL wantBypass = NO;
    // A flip side is seen only through its picture on a frame's back; drawn
    // straight to the screen it would have none and stand there as itself.
    if (self.bypassCompositorAtom != XCB_NONE && self.flipSideFrames[@(windowId)] == nil) {
        xcb_get_property_cookie_t prop_cookie =
            xcb_get_property(conn, 0, windowId,
                             self.bypassCompositorAtom, XCB_ATOM_CARDINAL, 0, 1);
        xcb_get_property_reply_t *prop_reply =
            xcb_get_property_reply(conn, prop_cookie, NULL);
        if (prop_reply && prop_reply->type == XCB_ATOM_CARDINAL
            && prop_reply->format == 32 && prop_reply->value_len > 0) {
            uint32_t bypass = *(uint32_t *)xcb_get_property_value(prop_reply);
            wantBypass = (bypass == 1);
        }
        free(prop_reply);
    }

    BOOL currentlyBypassed = !cw.redirected;

    if (wantBypass && !currentlyBypassed) {
        // Transition to unredirected: drop the damage object and let the
        // window draw directly to the screen.
        cw.redirected = NO;
        if (cw.damage != XCB_NONE) {
            xcb_damage_destroy(conn, cw.damage);
            cw.damage = XCB_NONE;
        }
        xcb_composite_unredirect_window(conn, windowId,
                                        XCB_COMPOSITE_REDIRECT_MANUAL);
        [self damageScreen];
    } else if (!wantBypass && currentlyBypassed) {
        // Transition back to redirected (was bypassed): re-establish the
        // damage object and re-redirect.  Freshly added windows are already
        // redirected by the root's REDIRECT_MANUAL, so this path is only for
        // a runtime property change away from bypass.
        cw.redirected = YES;
        if ([self needsDamageObject:cw]) {
            [self createDamageForWindow:cw];
        }
        xcb_composite_redirect_window(conn, windowId,
                                      XCB_COMPOSITE_REDIRECT_MANUAL);
        [self damageScreen];
    } else {
        // No bypass-state change: make sure a redirected window still has its
        // damage object (this is the common addWindow case where the property
        // is absent).  Without it the compositor would never repaint content.
        if (cw.redirected && [self needsDamageObject:cw]) {
            [self createDamageForWindow:cw];
        }
    }
}

- (BOOL)needsDamageObject:(URSCompositeWindow *)cw
{
    const xcb_setup_t *setup = xcb_get_setup([self.connection connection]);
    URSDamageCandidate candidate;
    candidate.viewable = cw.viewable;
    candidate.overrideRedirect = cw.overrideRedirect;
    candidate.createdByWindowManager =
        (cw.windowId & ~setup->resource_id_mask) == setup->resource_id_base;
    candidate.childOfRoot = (cw.parentWindowId == self.rootWindow);
    return URSWindowNeedsDamageObject(candidate);
}

- (void)createDamageForWindow:(URSCompositeWindow *)cw
{
    if (cw.damage != XCB_NONE) {
        return;
    }
    xcb_connection_t *conn = [self.connection connection];
    cw.damage = xcb_generate_id(conn);
    // NON_EMPTY sends one DamageNotify on empty->non-empty transition.
    // repairWindow: drains (re-arms) after each repaint, so we get
    // exactly one event per content change cycle instead of one per
    // pixel update -- critical for CPU at idle with busy terminals.
    xcb_damage_create(conn, cw.damage, cw.windowId,
                      XCB_DAMAGE_REPORT_LEVEL_NON_EMPTY);
}

// Sent before the window manager maps the window, so the server registers
// the Damage object ahead of the map and of every draw that follows it; made
// after the MapNotify it would miss the client's first frame, and the
// first-content gate would hold the window back until its timeout.
- (void)prepareWindowForMapRequest:(xcb_window_t)windowId
{
    if (!self.compositingActive) {
        return;
    }
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        [self addWindow:windowId];
        cw = [self findCWindow:windowId];
    }
    if (cw && cw.redirected) {
        [self createDamageForWindow:cw];
    }
}

#pragma mark - Transparent Background Detection

// Probe the alpha channel along the window's edge strips.  Returns
//   1  background is (almost fully) transparent
//   0  background is opaque
//  -1  undetermined yet (client has not painted / probe failed) - caller
//      must retry on a later paint pass instead of guessing.
- (int)detectTransparentBackground:(URSCompositeWindow *)cw {
    xcb_connection_t *conn = [self.connection connection];

    // Only ARGB windows can have a translucent background.
    if (cw.depth != 32)
        return 0;
    // Without at least one damage notification the backing store contents are
    // undefined; deciding from them would misclassify freshly mapped windows.
    if (!cw.damaged)
        return -1;
    uint16_t w = cw.width, h = cw.height;
    if (w < 8 || h < 8)
        return 0;
    // Fail-safe: after repeated failed probes treat as opaque so windows
    // never end up permanently without a shadow due to probing trouble.
    if (cw.transparentProbeAttempts > 5)
        return 0;
    cw.transparentProbeAttempts++;

    if (!self.transparencyProbe) {
        self.transparencyProbe = [[URSTransparencyProbe alloc] initWithConnection:conn];
    }
    return [self.transparencyProbe classifyWindow:cw.windowId width:w height:h];
}

#pragma mark - No-Shadow Window Registration

// Whether a window has a shadow decides the pixels over its whole ring, which
// no client draw ever covers.  Damaging the extents here is what makes the
// override take effect now: before it only appeared on the window's next
// unrelated redraw, and with a damage delta that redraw no longer reaches the
// ring at all, so the old shadow would stay on screen indefinitely.
- (void)damageShadowOverrideForWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw && cw.viewable) {
        [self damageWindowArea:cw];
    }
}

- (void)setSkipShadowForWindow:(xcb_window_t)windowId {
    if (windowId != XCB_NONE) {
        [self.shadowOverrides setSkipsShadow:YES forWindow:windowId];
        [self damageShadowOverrideForWindow:windowId];
    }
}

- (void)clearSkipShadowForWindow:(xcb_window_t)windowId {
    if (windowId != XCB_NONE) {
        [self.shadowOverrides setSkipsShadow:NO forWindow:windowId];
        [self damageShadowOverrideForWindow:windowId];
    }
}

- (void)setShadowCornerRadius:(CGFloat)radius forWindow:(xcb_window_t)windowId {
    if (windowId == XCB_NONE) {
        return;
    }
    if (![self.shadowOverrides setCornerRadius:radius forWindow:windowId]) {
        return;
    }

    // A shadow built for the previous radius no longer matches the corners.
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw && cw.shadowPicture != XCB_NONE) {
        [self damageWindowArea:cw];
        [self discardShadowForWindow:cw];
    }
}

- (void)setShapePath:(URSShapePath *)path
       clientOriginX:(int16_t)x
                   y:(int16_t)y
           forWindow:(xcb_window_t)windowId {
    if (windowId == XCB_NONE) {
        return;
    }
    NSNumber *key = @(windowId);
    NSArray *old = self.shapePaths[key];
    if (path == nil && old == nil) {
        return;
    }
    if (path && old && [path isEqualToShapePath:old[0]]
        && [old[1] intValue] == x && [old[2] intValue] == y) {
        return;
    }
    if (path) {
        self.shapePaths[key] = @[path, @(x), @(y)];
    } else {
        [self.shapePaths removeObjectForKey:key];
    }

    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw) {
        [self discardOutlineMaskForWindow:cw];
        [self discardShadowForWindow:cw];
        [self damageWindowArea:cw];
    }
}

// How much of each pixel of the frame is shown: all of it around the
// client, the client's part as its outline says.  nil without an outline.
- (NSData *)outlineCoverageForWindow:(xcb_window_t)windowId width:(int)width height:(int)height {
    NSArray *entry = self.shapePaths[@(windowId)];
    if (!entry || width <= 0 || height <= 0) {
        return nil;
    }
    int ox = [entry[1] intValue];
    int oy = [entry[2] intValue];
    int clientWidth = width - 2 * ox;
    int clientHeight = height - oy - ox;
    NSMutableData *frame = [NSMutableData dataWithLength:(NSUInteger)width * height];
    uint8_t *f = [frame mutableBytes];
    memset(f, 255, (size_t)width * height);
    if (clientWidth > 0 && clientHeight > 0) {
        NSData *client = [(URSShapePath *)entry[0] coverageForWidth:clientWidth height:clientHeight];
        const uint8_t *c = [client bytes];
        for (int y = 0; y < clientHeight; y++) {
            memcpy(f + (size_t)(y + oy) * width + ox, c + (size_t)y * clientWidth, clientWidth);
        }
    }
    return frame;
}

- (void)discardOutlineMaskForWindow:(URSCompositeWindow *)cw {
    xcb_connection_t *conn = [self.connection connection];
    if (cw.outlineMask != XCB_NONE) {
        xcb_render_free_picture(conn, cw.outlineMask);
        cw.outlineMask = XCB_NONE;
    }
    if (cw.outlineInterior != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, cw.outlineInterior);
        cw.outlineInterior = XCB_NONE;
    }
    cw.outlineMaskWidth = 0;
    cw.outlineMaskHeight = 0;
}

// The coverage mask for the window at this size, made when first needed
- (xcb_render_picture_t)outlineMaskForWindow:(URSCompositeWindow *)cw
                                       width:(uint16_t)width
                                      height:(uint16_t)height {
    if (!self.shapePaths[@(cw.windowId)]) {
        return XCB_NONE;
    }
    if (cw.outlineMask != XCB_NONE && cw.outlineMaskWidth == width
        && cw.outlineMaskHeight == height) {
        return cw.outlineMask;
    }
    [self discardOutlineMaskForWindow:cw];

    if (self.a8Format == XCB_NONE) {
        self.a8Format = [self findPictFormat:8];
        if (self.a8Format == XCB_NONE) {
            NSLog(@"[Outline] No A8 picture format: outlines are painted without smooth edges");
            return XCB_NONE;
        }
    }
    NSData *coverage = [self outlineCoverageForWindow:cw.windowId width:width height:height];
    if (!coverage) {
        return XCB_NONE;
    }

    xcb_connection_t *conn = [self.connection connection];
    // Rows of an 8-bit image are padded to 4 bytes
    uint32_t stride = ((uint32_t)width + 3) & ~3u;
    uint8_t *padded = calloc((size_t)stride * height, 1);
    if (!padded) {
        return XCB_NONE;
    }
    const uint8_t *c = [coverage bytes];
    for (int y = 0; y < height; y++) {
        memcpy(padded + (size_t)y * stride, c + (size_t)y * width, width);
    }

    xcb_pixmap_t pixmap = xcb_generate_id(conn);
    xcb_create_pixmap(conn, 8, pixmap, self.rootWindow, width, height);
    xcb_gcontext_t gc = xcb_generate_id(conn);
    xcb_create_gc(conn, gc, pixmap, 0, NULL);
    URSPutImageBanded(conn, XCB_IMAGE_FORMAT_Z_PIXMAP, pixmap, gc,
                      width, height, 0, 0, 0, 8, stride, padded);
    xcb_free_gc(conn, gc);
    free(padded);

    xcb_render_picture_t mask = xcb_generate_id(conn);
    xcb_render_create_picture(conn, mask, pixmap, self.a8Format, 0, NULL);
    xcb_free_pixmap(conn, pixmap);
    // Scaled (overview, animations) the same way as the window's picture,
    // or the two edges part
    const char *filter = "good";
    xcb_render_set_picture_filter(conn, mask, strlen(filter), filter, 0, NULL);

    NSData *interior = URSShapeRects(coverage, width, height, 255);
    xcb_xfixes_region_t region = xcb_generate_id(conn);
    xcb_xfixes_create_region(conn, region,
                             (uint32_t)([interior length] / sizeof(URSShapeRect)),
                             (const xcb_rectangle_t *)[interior bytes]);

    cw.outlineMask = mask;
    cw.outlineMaskWidth = width;
    cw.outlineMaskHeight = height;
    cw.outlineInterior = region;
    return mask;
}

// Free the drop shadow so paintWindow: rebuilds it for the current geometry.
// The dimensions are reset too, so windowExtentsRect: falls through to the
// geometric estimation block.  Otherwise the expansion loop in paintAll: reads
// stale nonzero shadowWidth/Height and computes a bounding box that doesn't
// match the new shadow size; the background fill then misses part of the
// shadow area and leftover pixels darken the shadow.
- (void)discardShadowForWindow:(URSCompositeWindow *)cw {
    xcb_connection_t *conn = [self.connection connection];
    if (cw.shadowPicture != XCB_NONE) {
        xcb_render_free_picture(conn, cw.shadowPicture);
        cw.shadowPicture = XCB_NONE;
    }
    if (cw.shadowPixmap != XCB_NONE) {
        xcb_free_pixmap(conn, cw.shadowPixmap);
        cw.shadowPixmap = XCB_NONE;
    }
    cw.shadowWidth = 0;
    cw.shadowHeight = 0;
}

- (void)registerWindow:(xcb_window_t)window {
    [self addWindow:window];
    [self.parentFrameCache removeAllObjects];
}

// Destroy a logical window group when the client is gone.
// This ensures the compositor removes the whole frame+content bundle in one pass,
// instead of allowing decorations or client content to linger separately.
- (void)unregisterWindow:(xcb_window_t)window destroyed:(BOOL)destroyed {
    if (!self.compositingActive) {
        return;
    }
    // The id is free for reuse by a window of any class.
    [self.inputOnlyWindows removeObject:@(window)];
    // ...and by a later window that happens to get the same id: a shadow
    // setting left keyed by this id would give that unrelated window a
    // corner radius it never asked for, or no shadow at all.  The next
    // client to connect gets a gone client's id base, so its first window
    // usually reuses the id of the Dock panel or notification overlay that
    // was shadowless before it.
    [self.shadowOverrides forgetWindow:window];
    if (destroyed) {
        [self forgetFlipSideOfDestroyedWindow:window];
    }

    NSArray<NSNumber *> *group = [self trackedWindowGroupForWindow:window destroyed:destroyed];
    if ([group count] == 0) {
        // Not tracked: never painted, or already removed with its area
        // damaged (a menu unmapped then destroyed) - nothing left to clear.
        [self.parentFrameCache removeAllObjects];
        return;
    }
    if (destroyed) {
        [self endAnimationsOfDestroyedWindow:window inGroup:group];
    }
    BOOL damaged = [self damageExtentsOfCompositeWindows:group];
    [self cleanupCompositeWindowGroup:group deleteDamage:YES removeRecords:YES];
    [self.parentFrameCache removeAllObjects];
    if (!damaged) {
        return;
    }

    // Paint immediately so the shadow disappears in this frame, not the
    // next run loop iteration.  addDamage: above defers via scheduleRepair;
    // performRepairNow runs the paint cycle right here, clearing the old
    // shadow pixels from the root buffer via the full-screen background fill.
    xcb_flush([self.connection connection]);
    [self performRepairNow];
}

// cleanupCompositeWindowGroup: leaves animating windows alone, for the sake
// of a window whose child is destroyed while it opens.  A window destroyed
// itself, or inside a destroyed window, has nothing left to paint from but
// what the compositor kept of it: a close snapshot or a named pixmap lets
// its animation play to the end, after which finishAnimationForWindow:
// forgets it; any other animation ends now, so that what was to follow it
// runs and the cleanup removes the window.  Kept, such a record never went
// away when it was not painted any more, kept the animation timer running,
// and handed its animation to the next window that got its id.
- (void)endAnimationsOfDestroyedWindow:(xcb_window_t)window
                               inGroup:(NSArray<NSNumber *> *)group {
    BOOL topLevelGone = [self topLevelFrameForWindow:window] == window;
    for (NSNumber *key in group) {
        URSCompositeWindow *cw = self.cwindows[key];
        if (!cw || !cw.animating) {
            continue;
        }
        if (cw.windowId != window && !topLevelGone) {
            continue;
        }
        cw.viewable = NO;
        BOOL ownContent = cw.picture != XCB_NONE &&
            (cw.snapshotPixmap != XCB_NONE ||
             (cw.keepsContentAfterUnmap && cw.namedPixmap != XCB_NONE));
        if (ownContent) {
            cw.windowGone = YES;
        } else {
            [self finishAnimationForWindow:cw];
        }
    }
}

- (void)removeWindow:(xcb_window_t)windowId {
    if (!self.compositingActive) {
        return;
    }
    
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        return;
    }

    // Damage the area where the window was (composited windows only).
    // Unredirected windows draw directly to the screen so the X server
    // handles their removal; the compositor doesn't need to repaint.
    if (cw.viewable && cw.redirected) {
        [self damageWindowArea:cw];
    }

    // If the window was animating, finish the animation first so
    // activeAnimations is properly decremented and the animation
    // timer can stop when idle (preventing a timer leak).
    if (cw.animating) {
        [self finishAnimationForWindow:cw];
    }

    [self freeWindowData:cw delete:YES];
    [self.cwindows removeObjectForKey:@(windowId)];
    [self.shapePaths removeObjectForKey:@(windowId)];

    [self.parentFrameCache removeObjectForKey:@(windowId)];
    
    // OPTIMIZATION: Mark stacking order dirty
    self.stackingOrderDirty = YES;

    xcb_flush([self.connection connection]);
    [self performRepairNow];
}

- (void)freeWindowData:(URSCompositeWindow *)cw delete:(BOOL)shouldDelete {
    xcb_connection_t *conn = [self.connection connection];
    
    if (cw.picture != XCB_NONE) {
        xcb_render_free_picture(conn, cw.picture);
        cw.picture = XCB_NONE;
    }
    
    if (cw.borderSize != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, cw.borderSize);
        cw.borderSize = XCB_NONE;
    }
    
    if (cw.extents != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, cw.extents);
        cw.extents = XCB_NONE;
    }
    
    // Free any shadow resources associated with this composite window.
    // Shadow state is part of the logical window group, so it should disappear
    // at the same time as the frame and client window content.
    if (cw.shadowPicture != XCB_NONE) {
        xcb_render_free_picture(conn, cw.shadowPicture);
        cw.shadowPicture = XCB_NONE;
    }
    
    if (cw.shadowPixmap != XCB_NONE) {
        xcb_free_pixmap(conn, cw.shadowPixmap);
        cw.shadowPixmap = XCB_NONE;
    }

    [self discardOutlineMaskForWindow:cw];

    // Free the frozen close-animation snapshot (its picture is cw.picture,
    // freed above).
    if (cw.snapshotPixmap != XCB_NONE) {
        xcb_free_pixmap(conn, cw.snapshotPixmap);
        cw.snapshotPixmap = XCB_NONE;
    }
    if (cw.namedPixmap != XCB_NONE) {
        xcb_free_pixmap(conn, cw.namedPixmap);
        cw.namedPixmap = XCB_NONE;
    }

    // Reset dimensions so windowExtentsRect: falls through to the geometric
    // estimation block.  Without this, unionExtentsForCompositeWindows:
    // computes a bounding box from stale shadowWidth/Height even after
    // the shadow has been freed, producing a wrong damage region.
    cw.shadowWidth = 0;
    cw.shadowHeight = 0;
    cw.shadowOffsetX = 0;
    cw.shadowOffsetY = 0;
    
    if (shouldDelete && cw.damage != XCB_NONE) {
        xcb_damage_destroy(conn, cw.damage);
        cw.damage = XCB_NONE;
    }

    // Destroy the client-level activity Damage object alongside the frame one.
    if (shouldDelete && cw.clientDamage != XCB_NONE) {
        xcb_damage_destroy(conn, cw.clientDamage);
        cw.clientDamage = XCB_NONE;
    }
    
    // Flush immediately so the X server frees the resources before the
    // next paint cycle reads the root buffer.  Without this, the shadow
    // picture persists on the server despite our client-side tracking
    // indicating XCB_NONE, and a stale XFixes clip region or a delayed
    // damage notification can cause the shadow to linger for one frame.
    xcb_flush(conn);

    cw.damaged = NO;
    // OPTIMIZATION: Reset lazy picture flags
    cw.pictureValid = NO;
    cw.needsPictureCreation = YES;
    // Re-probe background transparency on the next map/paint cycle
    cw.backgroundTransparentChecked = NO;
    cw.transparentProbeAttempts = 0;
}

- (void)updateWindow:(xcb_window_t)window {
    if (!self.compositingActive) {
        return;
    }
    
    URSCompositeWindow *cw = [self findCWindow:window];
        
    // If the window isn't directly tracked, it might be a child window (like a titlebar).
    // Find its parent frame window.
    if (!cw) {
        xcb_window_t parentFrame = [self findParentFrameWindow:window];
        if (parentFrame != XCB_NONE) {
            cw = [self findCWindow:parentFrame];
        }
    }
    
    if (!cw) {
        return;
    }
    
    // Damage the window's area
    [self damageWindowArea:cw];
}

- (void)moveWindow:(xcb_window_t)windowId x:(int16_t)x y:(int16_t)y {
    if (!self.compositingActive) {
        return;
    }
    
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        return;
    }
    
    xcb_connection_t *conn = [self.connection connection];

    // Translate to root coordinates for child windows
    int16_t newX = x;
    int16_t newY = y;
    if (cw.parentWindowId != XCB_NONE && cw.parentWindowId != self.rootWindow) {
        xcb_translate_coordinates_cookie_t cookie = xcb_translate_coordinates(conn,
                                                                              cw.windowId,
                                                                              self.rootWindow,
                                                                              0, 0);
        xcb_generic_error_t *moveTranslateError = NULL;
        xcb_translate_coordinates_reply_t *reply = xcb_translate_coordinates_reply(conn, cookie, &moveTranslateError);
        if (moveTranslateError)
            free(moveTranslateError);
        if (reply) {
            newX = reply->dst_x;
            newY = reply->dst_y;
            free(reply);
        }
    }
    
    // PERFORMANCE FIX: During drag, only damage once with combined old+new area
    // Instead of damaging old area, updating position, then damaging new area
    if (cw.viewable) {
        // Create a region that covers both old and new positions
        xcb_rectangle_t rects[2];
        
        // Old position (including shadow if present)
        rects[0].x = cw.x;
        rects[0].y = cw.y;
        rects[0].width = cw.width + 2 * cw.borderWidth;
        rects[0].height = cw.height + 2 * cw.borderWidth;
        
        // Expand to include shadow if present
        {
            uint16_t sWidth = cw.shadowWidth;
            uint16_t sHeight = cw.shadowHeight;
            int16_t sOffX = cw.shadowOffsetX;
            int16_t sOffY = cw.shadowOffsetY;

            if (sWidth == 0 && sHeight == 0 && !cw.overrideRedirect
                && self.argbFormat != XCB_NONE && self.gaussianSize > 0)
            {
                sWidth = cw.width + 2 * cw.borderWidth + self.gaussianSize;
                sHeight = cw.height + 2 * cw.borderWidth + self.gaussianSize;
                sOffX = SHADOW_OFFSET_X;
                sOffY = SHADOW_OFFSET_Y;
            }

            if (cw.shadowPicture != XCB_NONE || (sWidth > 0 && sHeight > 0)) {
                int16_t shadow_x = cw.x + sOffX;
                int16_t shadow_y = cw.y + sOffY;
                int16_t window_right = cw.x + cw.width + 2 * cw.borderWidth;
                int16_t window_bottom = cw.y + cw.height + 2 * cw.borderWidth;
                int16_t shadow_right = shadow_x + (int16_t)sWidth;
                int16_t shadow_bottom = shadow_y + (int16_t)sHeight;
                
                // Calculate bounding box that includes both window and shadow
                rects[0].x = (shadow_x < cw.x) ? shadow_x : cw.x;
                rects[0].y = (shadow_y < cw.y) ? shadow_y : cw.y;
                int16_t right = (shadow_right > window_right) ? shadow_right : window_right;
                int16_t bottom = (shadow_bottom > window_bottom) ? shadow_bottom : window_bottom;
                rects[0].width = right - rects[0].x;
                rects[0].height = bottom - rects[0].y;
            }
        }
        
        // New position (including shadow if present)
        rects[1].x = newX;
        rects[1].y = newY;
        rects[1].width = cw.width + 2 * cw.borderWidth;
        rects[1].height = cw.height + 2 * cw.borderWidth;
        
        // Expand to include shadow if present
        {
            uint16_t sWidth = cw.shadowWidth;
            uint16_t sHeight = cw.shadowHeight;
            int16_t sOffX = cw.shadowOffsetX;
            int16_t sOffY = cw.shadowOffsetY;

            if (sWidth == 0 && sHeight == 0 && !cw.overrideRedirect
                && self.argbFormat != XCB_NONE && self.gaussianSize > 0)
            {
                sWidth = cw.width + 2 * cw.borderWidth + self.gaussianSize;
                sHeight = cw.height + 2 * cw.borderWidth + self.gaussianSize;
                sOffX = SHADOW_OFFSET_X;
                sOffY = SHADOW_OFFSET_Y;
            }

            if (cw.shadowPicture != XCB_NONE || (sWidth > 0 && sHeight > 0)) {
                int16_t shadow_x = newX + sOffX;
                int16_t shadow_y = newY + sOffY;
                int16_t window_right = newX + cw.width + 2 * cw.borderWidth;
                int16_t window_bottom = newY + cw.height + 2 * cw.borderWidth;
                int16_t shadow_right = shadow_x + (int16_t)sWidth;
                int16_t shadow_bottom = shadow_y + (int16_t)sHeight;
                
                // Calculate bounding box that includes both window and shadow
                rects[1].x = (shadow_x < newX) ? shadow_x : newX;
                rects[1].y = (shadow_y < newY) ? shadow_y : newY;
                int16_t right = (shadow_right > window_right) ? shadow_right : window_right;
                int16_t bottom = (shadow_bottom > window_bottom) ? shadow_bottom : window_bottom;
                rects[1].width = right - rects[1].x;
                rects[1].height = bottom - rects[1].y;
            }
        }
        
        if ([self.connection dragState] && cw.windowId == [[self.connection draggedFrame] window]) {
            self.draggedWindow = cw.windowId;
        }

        // Create a single region covering both areas
        self.damageSparesBackdrop = (cw.windowId == self.backdropWindow);
        [self addDamageRects:rects count:2];
        self.damageSparesBackdrop = NO;
    }
    
    // Update position
    cw.x = newX;
    cw.y = newY;
    
    // Invalidate regions since position changed
    if (cw.borderSize != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, cw.borderSize);
        cw.borderSize = XCB_NONE;
    }
    if (cw.extents != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, cw.extents);
        cw.extents = XCB_NONE;
    }
    /* The stacking order stays: a restack arrives with its own above-sibling
     * (noteStackPosition:forWindow:), and rebuilding the cache asks the X
     * server for the whole window tree, on every frame of a drag. */
}

- (void)invalidateWindowPixmap:(xcb_window_t)windowId {
    if (!self.compositingActive) {
        return;
    }

    URSCompositeWindow *cw = [self findCWindow:windowId];

    // If the window isn't directly tracked, it might be a child window.
    if (!cw) {
        xcb_window_t parentFrame = [self findParentFrameWindow:windowId];
        if (parentFrame != XCB_NONE) {
            cw = [self findCWindow:parentFrame];
        }
    }

    if (!cw) {
        return;
    }

    xcb_connection_t *conn = [self.connection connection];

    // Never disturb the frozen snapshot of a close-animating window: the
    // client is already unmapped and the animation paints from it.
    if (cw.closeAnimating) {
        return;
    }

    // The picture is a live view of the window drawable (see
    // getWindowPicture:), so there is no cached snapshot to drop — callers
    // only need the pending damage drained and the window's area scheduled
    // for repaint.
    //
    // Drain any accumulated X damage so the damage object is empty.
    // With REPORT_LEVEL_NON_EMPTY the X server only sends DamageNotify on the
    // empty→non-empty transition; if prior damage was never subtracted (e.g. a
    // DamageNotify event was lost during fast motion compression), the object
    // stays permanently non-empty and no further notifications arrive.
    if (cw.damage != XCB_NONE) {
        xcb_damage_subtract(conn, cw.damage, XCB_NONE, XCB_NONE);
    }

    // Ensure updated content is repainted
    [self damageWindowArea:cw];
    [self scheduleRepair];
 }

 - (void)setWindowOpacity:(CGFloat)opacity forWindow:(xcb_window_t)windowId
 {
     if (!self.compositingActive)
         return;

     URSCompositeWindow *cw = [self findCWindow:windowId];
     if (!cw)
         return;

     cw.opacity = opacity;
     [self damageWindowArea:cw];
     [self scheduleRepair];
 }

 - (void)resizeWindow:(xcb_window_t)windowId x:(int16_t)x y:(int16_t)y 
               width:(uint16_t)width height:(uint16_t)height {
    if (!self.compositingActive) {
        return;
    }
    
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        return;
    }
    
    // Callers also pass the frame's cached rect, not only what X reported;
    // a size that is not a real one (0, or 0xffff - XCBInvalidRect, -1 as
    // 16 bits) must not replace the geometry X last reported.
    if (!URSShadowSizeIsKnown(width, height)) {
        return;
    }

    xcb_connection_t *conn = [self.connection connection];

    // Translate to root coordinates for child windows
    int16_t newX = x;
    int16_t newY = y;
    if (cw.parentWindowId != XCB_NONE && cw.parentWindowId != self.rootWindow) {
        xcb_translate_coordinates_cookie_t cookie = xcb_translate_coordinates(conn,
                                                                              cw.windowId,
                                                                              self.rootWindow,
                                                                              0, 0);
        xcb_generic_error_t *resizeTranslateError = NULL;
        xcb_translate_coordinates_reply_t *reply = xcb_translate_coordinates_reply(conn, cookie, &resizeTranslateError);
        if (resizeTranslateError)
            free(resizeTranslateError);
        if (reply) {
            newX = reply->dst_x;
            newY = reply->dst_y;
            free(reply);
        }
    }
    
    BOOL geometryChanged = (cw.width != width || cw.height != height || cw.x != newX || cw.y != newY);

    // Capture old extents before mutating geometry so we can invalidate both
    // old and new areas during resize (critical when shrinking quickly).
    int16_t oldX = cw.x;
    int16_t oldY = cw.y;
    uint16_t oldW = cw.width;
    uint16_t oldH = cw.height;
    uint16_t borderW = cw.borderWidth;
    
    // If size changed, we need to recreate the pixmap and picture
    if (cw.width != width || cw.height != height) {
        if ([self.connection resizeState]) {
            // During live resize: keep the picture.  It is a view of the window
            // drawable (getWindowPicture:), so it already shows the window at its
            // new size, the content the client has drawn so far at its place.
            // Freeing it here left the window grey until a new one was made.
            // It must be painted as it is: stretching it to the frame moved
            // everything in the window by a pixel or two on every step and made
            // the content jitter during the whole resize.
            // Keep the existing shadow during resize so it remains visible.
            // A correctly sized shadow is recreated lazily on the first paint
            // after resizeState becomes NO.
        } else {
            // Outside resize (e.g., programmatic resize): free and recreate normally.
            if (cw.picture != XCB_NONE) {
                xcb_render_free_picture(conn, cw.picture);
                cw.picture = XCB_NONE;
            }
            [self discardShadowForWindow:cw];
            // Reset lazy picture flags so picture is recreated
            cw.pictureValid = NO;
            cw.needsPictureCreation = YES;
            // Re-probe background transparency (geometry/content changed)
            cw.backgroundTransparentChecked = NO;
            cw.transparentProbeAttempts = 0;
        }
    }
    
    // If position or size changed, invalidate regions
    if (geometryChanged) {
        if (cw.borderSize != XCB_NONE) {
            xcb_xfixes_destroy_region(conn, cw.borderSize);
            cw.borderSize = XCB_NONE;
        }
        if (cw.extents != XCB_NONE) {
            xcb_xfixes_destroy_region(conn, cw.extents);
            cw.extents = XCB_NONE;
        }
    }
    
    // Update cached geometry
    cw.x = newX;
    cw.y = newY;
    cw.width = width;
    cw.height = height;
    
    // Damage both old and new extents with conservative shadow padding.
    // This avoids stale decorations/dirty strips when shrinking windows quickly.
    if (cw.viewable && geometryChanged) {
        int16_t padX = self.gaussianSize + abs(SHADOW_OFFSET_X);
        int16_t padY = self.gaussianSize + abs(SHADOW_OFFSET_Y);

        int32_t oldWidthPadded = (int32_t)oldW + (2 * (int32_t)borderW) + (2 * (int32_t)padX);
        int32_t oldHeightPadded = (int32_t)oldH + (2 * (int32_t)borderW) + (2 * (int32_t)padY);
        int32_t newWidthPadded = (int32_t)cw.width + (2 * (int32_t)cw.borderWidth) + (2 * (int32_t)padX);
        int32_t newHeightPadded = (int32_t)cw.height + (2 * (int32_t)cw.borderWidth) + (2 * (int32_t)padY);

        if (oldWidthPadded < 1) oldWidthPadded = 1;
        if (oldHeightPadded < 1) oldHeightPadded = 1;
        if (newWidthPadded < 1) newWidthPadded = 1;
        if (newHeightPadded < 1) newHeightPadded = 1;
        if (oldWidthPadded > 65535) oldWidthPadded = 65535;
        if (oldHeightPadded > 65535) oldHeightPadded = 65535;
        if (newWidthPadded > 65535) newWidthPadded = 65535;
        if (newHeightPadded > 65535) newHeightPadded = 65535;

        xcb_rectangle_t rects[2];
        rects[0].x = oldX - padX;
        rects[0].y = oldY - padY;
        rects[0].width = (uint16_t)oldWidthPadded;
        rects[0].height = (uint16_t)oldHeightPadded;

        rects[1].x = cw.x - padX;
        rects[1].y = cw.y - padY;
        rects[1].width = (uint16_t)newWidthPadded;
        rects[1].height = (uint16_t)newHeightPadded;

        [self addDamageRects:rects count:2];
    }
}

// The rect an animation aims at is read when it starts, but the window can
// change while it runs: a GNUstep application started before the window
// manager learns the title bar's height only once its window is framed, and
// then moves and grows the frame during the open animation.  Keeping the end
// rect painted the title bar where the client belongs and cut off the
// client's bottom until the next move.  X has the geometry that is true now,
// including whatever the completion (a zoom shrinking back) just applied.
- (void)settleGeometryAfterAnimation:(URSCompositeWindow *)cw {
    [self finishAnimationForWindow:cw];
    [self refreshGeometryForWindow:cw];
}

- (void)refreshGeometryForWindow:(URSCompositeWindow *)cw {
    xcb_connection_t *conn = [self.connection connection];
    xcb_get_geometry_reply_t *geom =
        xcb_get_geometry_reply(conn, xcb_get_geometry(conn, cw.windowId), NULL);
    if (!geom) {
        return;
    }
    cw.x = geom->x;
    cw.y = geom->y;
    cw.width = geom->width;
    cw.height = geom->height;
    cw.borderWidth = geom->border_width;
    free(geom);
    [self updateAbsolutePositionForWindow:cw];
}

// A window can be made override-redirect any time before it is shown, and
// GNUstep's X11 backend creates every window managed, so an application
// that wants an override-redirect window (the picture of dragged icons, an
// icon flying to the Trash) changes the attribute only afterwards.  Read
// once when the window was created, the attribute had it taken for a managed
// window, and a shadow went around its whole rectangle while only the
// picture in it showed.
- (void)refreshOverrideRedirectForWindow:(URSCompositeWindow *)cw {
    xcb_connection_t *conn = [self.connection connection];
    xcb_get_window_attributes_reply_t *attr = xcb_get_window_attributes_reply(
        conn, xcb_get_window_attributes(conn, cw.windowId), NULL);
    if (!attr) {
        return;
    }
    BOOL overrideRedirect = attr->override_redirect != 0;
    free(attr);
    if (overrideRedirect && !cw.overrideRedirect) {
        [self discardShadowForWindow:cw];
    }
    cw.overrideRedirect = overrideRedirect;
}

- (void)mapWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw.windowGone) {
        // Same as in addWindow: - a new window under a reused id.
        [self finishAnimationForWindow:cw];
        cw = [self findCWindow:windowId];
    }
    if (!cw) {
        [self addWindow:windowId];
        cw = [self findCWindow:windowId];
    }
    
    if (cw) {
        [self.parentFrameCache removeAllObjects];
        cw.viewable = YES;
        cw.mappedAt = [NSDate timeIntervalSinceReferenceDate];
        [self refreshOverrideRedirectForWindow:cw];

        // Unredirected windows draw directly to the screen — skip
        // picture/shadow/damage since the compositor doesn't paint them.
        if (!cw.redirected) {
          self.stackingOrderDirty = YES;
          return;
        }
        // Only reached without a Damage object by a window that turned
        // override-redirect after it was tracked; late is better than never.
        [self createDamageForWindow:cw];

        cw.damaged = NO;
        if (!cw.closeAnimating) {
            // OPTIMIZATION: Force picture recreation on remap (window may have new content)
            cw.pictureValid = NO;
            cw.needsPictureCreation = YES;
            // Re-probe background transparency on remap
            cw.backgroundTransparentChecked = NO;
            cw.transparentProbeAttempts = 0;
        }
        // Only top-level windows are painted, their children through the
        // top-level picture; a child that appears arrives as damage to it.
        // A shadow or a repaint for the child would only be wasted work,
        // which added up to dozens of full repaints while windows are adopted.
        if (cw.parentWindowId != self.rootWindow) {
            return;
        }
        // Create shadow for newly mapped window; a flip side is never painted
        // as a window, so it never shows one.
        if (cw.shadowPicture == XCB_NONE && self.argbFormat != XCB_NONE &&
            self.flipSideFrames[@(windowId)] == nil) {
            [self createShadowForWindow:cw];
        }
        // A window appearing changes only the pixels under its own extents.
        // An unframed window (menu, popup) may have been configured in ways
        // this record missed, so its geometry is read back first - painting
        // stale extents would leave part of it out.
        [self refreshGeometryForWindow:cw];
        [self damageWindowArea:cw];
        // OPTIMIZATION: Window mapping can change stacking order
        self.stackingOrderDirty = YES;
    }
}

// Handle an unmap by clearing the entire logical window group.
// This makes the window disappear atomically, with decorations and content
// invalidated together rather than in separate repaint steps.
- (void)unmapWindow:(xcb_window_t)windowId {
    NSArray<NSNumber *> *group = [self trackedWindowGroupForWindow:windowId destroyed:NO];
    if ([group count] == 0) {
        // Not tracked: either never painted, or already removed - and every
        // removal of a painted window damages its area - so nothing of it is
        // left on screen to clear.
        [self.parentFrameCache removeAllObjects];
        return;
    }

    [self damageExtentsOfCompositeWindows:group];

    for (NSNumber *key in group) {
        URSCompositeWindow *cw = self.cwindows[key];
        if (!cw) continue;

        if (cw.liveMiniature) {
            [self damageLiveMiniature:cw];
            cw.liveMiniature = NO;
        }
        cw.viewable = NO;
        cw.damaged = NO;

        if (cw.effect && cw.keepsContentAfterUnmap && cw.picture != XCB_NONE) {
            // The effect was started for this very unmap (a window leaving
            // with an animation); its picture lives on in the named pixmap.
            cw.closeAnimating = YES;
        } else if (cw.effect || cw.deformation) {
            // An effect has nothing to show once the window is gone; playing
            // it on would paint the last picture of a window no longer there.
            [self finishAnimationForWindow:cw];
        }
        cw.heldEffect = nil;

        if (cw.animating) {
            /* Keep resources AND the cached picture alive so a close/shrink
             * animation can still render the last captured frame even though
             * the client already unmapped the window. */
            cw.pictureValid = YES;
            continue;
        }

        cw.pictureValid = NO;
        cw.needsPictureCreation = YES;
        [self freeWindowData:cw delete:NO];
        if (!cw.closeAnimating && cw.damage != XCB_NONE && ![self needsDamageObject:cw]) {
            // A withdrawn client window comes back through a MapRequest,
            // which creates the object again.
            xcb_damage_destroy([self.connection connection], cw.damage);
            cw.damage = XCB_NONE;
        }
    }

    // Unmapping leaves the stacking order as it was; paintAll: skips windows
    // that are not viewable.
    [self.parentFrameCache removeAllObjects];

    xcb_flush([self.connection connection]);
    [self performRepairNow];
}

#pragma mark - Damage Handling

- (void)redirectWindow:(xcb_window_t)windowId {
    xcb_connection_t *conn = [self.connection connection];
    xcb_composite_redirect_window(conn, windowId, XCB_COMPOSITE_REDIRECT_MANUAL);
}

- (void)handleDamageNotify:(xcb_window_t)windowId
                     area:(xcb_rectangle_t)area {
    URS_PROFILE_BEGIN(damageNotify);
    if (!self.compositingActive) {
        URS_PROFILE_END(damageNotify);
        return;
    }

    // Content-activity tap: drives the titlebar spinner.  A dedicated Damage
    // object on the client window (see -addWindow:) makes this fire for every
    // client redraw.  Works while the window is shaded/hidden too - the client
    // stays mapped, so its Damage keeps flowing even though the frame's own
    // (clipped) Damage would be silent.  Cheap no-op for frames, titlebars,
    // buttons and unknown windows.
    [self.connection noteClientContentDamage:windowId area:area];

    URSCompositeWindow *cw = [self findCWindow:windowId];

    NSNumber *flipSideFrame = self.flipSideFrames[@(windowId)];
    if (flipSideFrame != nil && cw != nil && cw.damage != XCB_NONE) {
        [self repairFlipSide:cw ofFrame:[flipSideFrame unsignedIntValue]];
        URS_PROFILE_END(damageNotify);
        return;
    }

    if (cw) {
        if (cw.parentWindowId != XCB_NONE && cw.parentWindowId != self.rootWindow) {
            xcb_window_t parentFrame = [self findParentFrameWindow:windowId];
            if (parentFrame != XCB_NONE) {
                URSCompositeWindow *parentCW = [self findCWindow:parentFrame];
                if (parentCW) {
                    cw = parentCW;
                }
            }
        }
    } else {
        xcb_window_t parentFrame = [self findParentFrameWindow:windowId];
        if (parentFrame != XCB_NONE) {
            cw = [self findCWindow:parentFrame];
        }
    }

    URSCompositeWindow *originalCW = [self findCWindow:windowId];
    if (originalCW && originalCW != cw && originalCW.damage != XCB_NONE) {
        xcb_damage_subtract([[self connection] connection],
                            originalCW.damage, XCB_NONE, XCB_NONE);
    }

    // The client-level activity Damage object exists only for activity
    // detection, never for compositing.  Subtract it on EVERY notify so the X
    // server does not accumulate an ever-growing damage region (it would
    // otherwise keep reporting the window's entire draw history).
    if (cw && cw.clientDamage != XCB_NONE) {
        xcb_damage_subtract([[self connection] connection],
                            cw.clientDamage, XCB_NONE, XCB_NONE);
    }

    if (!cw) {
        // Damage objects exist only for tracked windows, so this notify was
        // still queued when its window was removed - and removal already
        // repainted the area the window covered.  A full-screen repaint here
        // redrew every window and shadow for nothing, several times over
        // while windows are adopted at startup.
        URS_PROFILE_END(damageNotify);
        return;
    }
    if (!cw.damage) {
        // Window is unredirected (e.g. a _NET_WM_BYPASS_COMPOSITOR terminal):
        // it paints directly to the screen, so the compositor must neither
        // repair it nor force a full-screen repaint.  The activity tap above
        // already ran, so the titlebar spinner still tracks its content.  This
        // is what makes the spinner work for gershwin-terminal, which bypasses
        // the compositor for performance but still keeps drawing to its window.
        URS_PROFILE_END(damageNotify);
        return;
    }

    // cw.x/y are kept current by moveWindow:/resizeWindow: (fed by
    // ConfigureNotify and the drag path), so no per-event server round trip
    // is needed here — a blocking xcb_translate_coordinates on every
    // DamageNotify stalls the event loop under busy clients.
    [self repairWindow:cw];
    URS_PROFILE_END(damageNotify);
}

// Re-acquire and repaint one window's content right now.  Used by direct
// X-drawing animations (titlebar spinner) that bypass the damage pipeline:
// their drawing never produces Damage events, so without this nudge the
// compositor would keep showing its stale cached picture.
- (void)repairRegionForWindow:(xcb_window_t)windowId {
    if (!self.compositingActive) {
        return;
    }

    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        [self addWindow:windowId];
        cw = [self findCWindow:windowId];
    }
    if (!cw) {
        return;
    }

    // Full extents, not the damage delta: by definition there is no X Damage
    // behind this call to read a delta from.
    [self repairWindowFully:cw];

    // repairWindow only accumulates damage - without scheduling a composite
    // pass the new content would sit unscreened until some other damage
    // happens to trigger one.
    [self scheduleComposite];
}

- (void)handleExposeEvent:(xcb_window_t)windowId {
    if (!self.compositingActive) {
        return;
    }

    URSCompositeWindow *cw = [self findCWindow:windowId];

    // Always resolve to the top-level frame window for expose handling,
    // for the same reasons as handleDamageNotify — partial child extents
    // can produce half-rendered content if the child's position is off.
    if (cw) {
        if (cw.parentWindowId != XCB_NONE && cw.parentWindowId != self.rootWindow) {
            xcb_window_t parentFrame = [self findParentFrameWindow:windowId];
            if (parentFrame != XCB_NONE) {
                URSCompositeWindow *parentCW = [self findCWindow:parentFrame];
                if (parentCW) {
                    cw = parentCW;
                }
            }
        }
    } else {
        xcb_window_t parentFrame = [self findParentFrameWindow:windowId];
        if (parentFrame != XCB_NONE) {
            cw = [self findCWindow:parentFrame];
        }
    }

    if (!cw) {
        return;
    }

    // Never disturb a close-animating window: the client is already
    // unmapped and the animation paints from the frozen snapshot.
    if (cw.closeAnimating) {
        return;
    }

    // The picture is a live view of the window drawable, so exposure does
    // not invalidate it and no recreation is needed.  Marking the window
    // damaged also lifts the first-paint gate in paintWindow: for remapped
    // windows whose content comes from server-side backing store — such
    // windows redraw on Expose without generating X Damage and would
    // otherwise stay blank until the 3 s timeout.
    cw.damaged = YES;

    // Damage the exposed area to trigger repaint
    [self damageWindowArea:cw];
    [self scheduleRepair];
}

// Find the parent window that we're tracking (frame window)
- (xcb_window_t)findParentFrameWindow:(xcb_window_t)childWindow {
    id cached = self.parentFrameCache[@(childWindow)];
    if (cached) {
        xcb_window_t cachedFrame = (xcb_window_t)[(NSNumber *)cached unsignedIntValue];
        if ([self findCWindow:cachedFrame]) {
            return cachedFrame;
        }
        [self.parentFrameCache removeObjectForKey:@(childWindow)];
    }

    xcb_connection_t *conn = [self.connection connection];
    xcb_window_t current = childWindow;
    NSMutableArray<NSNumber *> *visited = [[NSMutableArray alloc] initWithCapacity:10];
    
    // Walk up the window tree to find a tracked parent
    for (int depth = 0; depth < 10; depth++) { // Limit depth to prevent infinite loops
        xcb_query_tree_cookie_t tree_cookie = xcb_query_tree(conn, current);
        xcb_generic_error_t *treeError = NULL;
        xcb_query_tree_reply_t *tree_reply = xcb_query_tree_reply(conn, tree_cookie, &treeError);
        if (treeError)
        {
            free(treeError);
            return XCB_NONE;
        }
        
        if (!tree_reply) {
            return XCB_NONE;
        }
        
        [visited addObject:@(current)];
        xcb_window_t parent = tree_reply->parent;
        free(tree_reply);
        
        if (parent == self.rootWindow || parent == XCB_NONE) {
            return XCB_NONE; // Reached root without finding tracked window
        }
        
        // Check if this parent is tracked
        if ([self findCWindow:parent]) {
            for (NSNumber *node in visited) {
                self.parentFrameCache[node] = @(parent);
            }
            self.parentFrameCache[@(childWindow)] = @(parent);
            return parent;
        }
        
        current = parent;
    }
    return XCB_NONE;
}

- (BOOL)hasPendingDamage {
    if (!self.compositingActive || self.paintingHeld) {
        return NO;
    }
    return (self.allDamage != XCB_NONE) || self.repairScheduled;
}

- (void)repairWindow:(URSCompositeWindow *)cw {
    [self repairWindow:cw useFullExtents:NO];
}

// Entry point for a caller whose drawing never produces Damage events (the
// titlebar spinner): there is no X Damage to read a delta from, so the whole
// extents have to be repainted or the nudged window keeps its stale picture.
- (void)repairWindowFully:(URSCompositeWindow *)cw {
    [self repairWindow:cw useFullExtents:YES];
}

- (void)repairWindow:(URSCompositeWindow *)cw useFullExtents:(BOOL)fullExtents {
    xcb_connection_t *conn = [self.connection connection];

    // Never invalidate the frozen snapshot of a close-animating window (see
    // invalidateWindowPixmap:).  The client is already unmapped, so a fresh
    // picture from the live drawable would be empty and the animation would
    // paint nothing.
    if (cw.closeAnimating) {
        return;
    }

    if (cw.liveMiniature) {
        // The window is not on screen at its own place, so its damage says
        // nothing about which screen pixels changed: the whole tile does.
        if (cw.damage != XCB_NONE) {
            xcb_damage_subtract(conn, cw.damage, XCB_NONE, XCB_NONE);
        }
        cw.damaged = YES;
        [self scheduleLiveMiniatureRepaint:cw];
        return;
    }

    // The delta out of xcb_damage_subtract says which pixels actually
    // changed, and that is exactly the set paintAll: may repaint: it clips
    // the background fill, the window composite, the shadow strips and the
    // final present to this region, so a region wider than the change is
    // painted for nothing and a region narrower than it leaves stale pixels.
    // Two cases still have to fall back to the whole extents:
    //
    //  - no damage has ever been repaired for this window, so its content is
    //    described by no delta.  This is also what lifts the first-content
    //    gate in paintWindow: and lets detectTransparentBackground: read a
    //    defined backing store, so it has to stay set on the first repair.
    //    Every other path that invalidates content (mapWindow:, unmapWindow:,
    //    addWindow:) clears this flag for the same reason.
    //  - the caller said so (repairWindowFully:), for drawing that bypasses
    //    the damage pipeline entirely.
    //
    // A missing shadow deliberately does NOT force full extents: the ring
    // lies outside every client draw and no delta will ever describe it, but
    // the place that creates the shadow - paintWindow: - damages the extents
    // itself, right there, so the ring is staged for that pass's present.
    // Making every shadowless window repaint in full would cost far more than
    // it saves (menus, popups and the skip-shadow Dock never grow one).
    BOOL establish = fullExtents || !cw.damaged;

    // The delta lies inside the window, so its extents bound it.
    xcb_rectangle_t bounds = [self windowExtentsRect:cw];
    xcb_xfixes_region_t parts = XCB_NONE;
    if (establish) {
        parts = xcb_generate_id(conn);
        xcb_xfixes_create_region(conn, parts, 1, &bounds);
        // Drain all accumulated damage so the X damage object starts fresh.
        if (cw.damage != XCB_NONE) {
            xcb_damage_subtract(conn, cw.damage, XCB_NONE, XCB_NONE);
        }
    } else if (cw.damage != XCB_NONE) {
        // The drained damage comes back in the space of the window the
        // Damage object was created on - cw.windowId, the space cw.x/cw.y
        // already locate, since updateAbsolutePositionForWindow: derives them
        // from translate_coordinates(windowId -> root, 0, 0).  windowExtentsRect:
        // has trusted those two the same way, so this adds no new assumption
        // about their freshness - but the result is in window space while
        // addDamage: intersects against the root-space screen region, so it
        // has to be translated here.  One extra request, and the object
        // re-arms on this subtract, which is what keeps it from accumulating
        // the window's whole draw history.
        parts = xcb_generate_id(conn);
        xcb_xfixes_create_region(conn, parts, 0, NULL);
        xcb_damage_subtract(conn, cw.damage, XCB_NONE, parts);
        xcb_xfixes_translate_region(conn, parts, cw.x, cw.y);
    }

    // The window picture is a live view of the window drawable (see
    // getWindowPicture:), so it always reads current content at composite
    // time and must NOT be recreated per damage event.

    if (parts != XCB_NONE) {
        self.damageSparesBackdrop = (cw.windowId == self.backdropWindow);
        [self addDamage:parts within:bounds];
        self.damageSparesBackdrop = NO;
    }

    // Unconditional, as it always was: the extents produced a region on
    // every call, so before the delta path every repair marked the window
    // drawn - including when the client's redraw turned out to describe
    // nothing new.  The gates that read it (the first-content gate in
    // paintWindow:, the transparency probe, paintMenuShadow:) must keep
    // seeing that, and an empty delta must not be mistaken for "the client
    // has never painted".
    cw.damaged = YES;
    cw.repairCount++;

    // No flush here on purpose.  repairWindow: runs once per DamageNotify,
    // and on a busy client (a scrolling terminal) that is many times a
    // second; addDamage: above always schedules a repair pass, and the
    // caller's event loop (URSHybridEventHandler processAvailableXCBEvents)
    // already flushes once for the whole batch of events it just processed
    // and then runs performRepairNow synchronously whenever damage is
    // pending, which flushes again after painting.  A synchronous flush
    // here defeated that batching and cost one extra xcb_flush() per
    // damage event instead of one per event burst.
}

#pragma mark - Backdrop of a dragged window

- (void)noteBackdropStaleWithin:(xcb_rectangle_t)bounds {
    self.backdropStale = URSRectUnion(self.backdropStale, bounds);
}

- (void)releaseBackdrop {
    xcb_connection_t *conn = [self.connection connection];
    if (self.backdropPicture != XCB_NONE) {
        xcb_render_free_picture(conn, self.backdropPicture);
        self.backdropPicture = XCB_NONE;
    }
    if (self.backdropPixmap != XCB_NONE) {
        xcb_free_pixmap(conn, self.backdropPixmap);
        self.backdropPixmap = XCB_NONE;
    }
    self.backdropWindow = XCB_NONE;
}

- (void)createBackdropForWindow:(xcb_window_t)windowId {
    xcb_connection_t *conn = [self.connection connection];
    [self releaseBackdrop];
    self.backdropPixmap = xcb_generate_id(conn);
    xcb_create_pixmap(conn, [[[self.connection screens] firstObject] screen]->root_depth,
                      self.backdropPixmap, self.rootWindow,
                      self.screenWidth, self.screenHeight);
    self.backdropPicture = xcb_generate_id(conn);
    xcb_render_create_picture(conn, self.backdropPicture, self.backdropPixmap,
                              self.rootFormat, 0, NULL);
    self.backdropWindow = windowId;
    self.backdropStale = (xcb_rectangle_t){ 0, 0, self.screenWidth, self.screenHeight };
}

// Whether everything under the dragged window can be painted once and kept.
// Not with something under it that is painted anew on every pass.
- (BOOL)canKeepBackdropIn:(NSArray<URSCompositeWindow *> *)paintList
               miniatures:(NSDictionary *)miniaturesByDock {
    if (self.draggedWindow == XCB_NONE || self.paintedPresentation != nil) {
        return NO;
    }
    BOOL somethingBelow = NO;
    for (URSCompositeWindow *cw in paintList) {
        if (cw.animating) {
            return NO;
        }
        if (cw.windowId == self.draggedWindow) {
            return somethingBelow;
        }
        if (miniaturesByDock[@(cw.windowId)] != nil) {
            return NO;
        }
        somethingBelow = YES;
    }
    return NO;
}

// The background and all lower windows are drawn: keep that for the next frames.
- (void)saveBackdropWithin:(xcb_xfixes_region_t)region {
    xcb_connection_t *conn = [self.connection connection];
    xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, XCB_NONE, 0, 0);
    xcb_xfixes_set_picture_clip_region(conn, self.backdropPicture, region, 0, 0);
    xcb_render_composite(conn, XCB_RENDER_PICT_OP_SRC, self.rootBuffer, XCB_NONE,
                         self.backdropPicture, 0, 0, 0, 0, 0, 0,
                         self.screenWidth, self.screenHeight);
}

- (void)damageScreen {
    xcb_rectangle_t screen = { 0, 0, self.screenWidth, self.screenHeight };
    [self addDamageRects:&screen count:1];
}

- (void)damageWindowArea:(URSCompositeWindow *)cw {
    xcb_rectangle_t extents = [self windowExtentsRect:cw];
    [self addDamageRects:&extents count:1];
}

- (void)addDamageRects:(const xcb_rectangle_t *)rects count:(uint32_t)count {
    if (count == 0) {
        return;
    }
    xcb_connection_t *conn = [self.connection connection];
    xcb_rectangle_t bounds = rects[0];
    for (uint32_t i = 1; i < count; i++) {
        bounds = URSRectUnion(bounds, rects[i]);
    }
    xcb_xfixes_region_t region = xcb_generate_id(conn);
    xcb_xfixes_create_region(conn, region, count, rects);
    [self addDamage:region within:bounds];
}

// Takes ownership of damage, which must lie within bounds.
- (void)addDamage:(xcb_xfixes_region_t)damage within:(xcb_rectangle_t)bounds {
    if (damage == XCB_NONE) {
        return;
    }
    
    xcb_connection_t *conn = [self.connection connection];
    
    // Clip to screen region.  xcb_xfixes_intersect_region takes (c, source1,
    // source2, destination) - sources first, destination last.
    if (self.screenRegion == XCB_NONE) {
        self.screenRegion = [self getScreenRegion];
    }
    xcb_xfixes_intersect_region(conn, damage, self.screenRegion, damage);
    xcb_rectangle_t screen = { 0, 0, self.screenWidth, self.screenHeight };
    bounds = URSRectIntersection(bounds, screen);

    // Any damage may come from under the dragged window, unless the caller
    // knows better: a wrong guess here must cost time and not show old pixels.
    if (self.backdropWindow != XCB_NONE && !self.damageSparesBackdrop &&
        bounds.width > 0 && bounds.height > 0) {
        [self noteBackdropStaleWithin:bounds];
    }

    if (self.allDamage != XCB_NONE) {
        self.allDamageBounds = URSRectUnion(self.allDamageBounds, bounds);
        // Union with existing damage.  Same (source1, source2, destination)
        // argument order as above.
        xcb_xfixes_union_region(conn, self.allDamage, damage, self.allDamage);
        xcb_xfixes_destroy_region(conn, damage);
    } else {
        self.allDamage = damage;
        self.allDamageBounds = bounds;
    }

    if (self.paintingHeld) {
        if (self.paintingHoldDeadline > 0) {
            [self scheduleEndOfPaintingHold];
        }
        return;
    }

    [self scheduleRepair];
}

- (void)releasePaintingWhenSettled {
    if (!self.paintingHeld) {
        return;
    }
    self.paintingHoldDeadline = [NSDate timeIntervalSinceReferenceDate] + URSStartupHoldLimit;
    [self scheduleEndOfPaintingHold];
}

- (void)scheduleEndOfPaintingHold {
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(endPaintingHold)
                                               object:nil];
    NSTimeInterval left = self.paintingHoldDeadline - [NSDate timeIntervalSinceReferenceDate];
    [self performSelector:@selector(endPaintingHold)
               withObject:nil
               afterDelay:MAX(0.0, MIN(URSStartupQuietInterval, left))];
}

- (void)endPaintingHold {
    self.paintingHeld = NO;
    self.paintingHoldDeadline = 0;
    // What the windows on screen hold now is their real content: either what
    // they showed before this compositor started or what they drew while the
    // hold lasted.  Their damage may never have reached their own record
    // (a client redraws into the frame it was just reparented into), so the
    // first-content gate and the shadow probe would keep refusing them and
    // shadows appeared only on the next redraw, or never for static windows.
    for (URSCompositeWindow *cw in [self.cwindows allValues]) {
        if (cw.viewable) {
            cw.damaged = YES;
        }
    }
    [self damageScreen];
}

// Bounding box of a composite window (window + shadow), known without
// asking the server.  Used for damage and by paintAll: to decide which
// windows must be repainted and to expand the repaint set.
- (xcb_rectangle_t)windowExtentsRect:(URSCompositeWindow *)cw {
    int16_t wx = cw.x;
    int16_t wy = cw.y;
    int16_t ww = cw.width + 2 * cw.borderWidth;
    int16_t wh = cw.height + 2 * cw.borderWidth;

    // Compute bounding union of window + shadow extents so no pixel is
    // missed during invalidation.  Shadow may not yet be created (e.g.
    // a window that is unmapped before createShadowForWindow: runs), so
    // estimate dimensions from the shadow configuration constants.
    uint16_t sWidth = cw.shadowWidth;
    uint16_t sHeight = cw.shadowHeight;
    int16_t sOffX = cw.shadowOffsetX;
    int16_t sOffY = cw.shadowOffsetY;

    if (sWidth == 0 && sHeight == 0 && !cw.overrideRedirect
        && self.argbFormat != XCB_NONE && self.gaussianSize > 0)
    {
        sWidth = cw.width + 2 * cw.borderWidth + self.gaussianSize;
        sHeight = cw.height + 2 * cw.borderWidth + self.gaussianSize;
        sOffX = SHADOW_OFFSET_X;
        sOffY = SHADOW_OFFSET_Y;
    }

    if (cw.shadowPicture != XCB_NONE || (sWidth > 0 && sHeight > 0)) {
        int16_t sx = wx + sOffX;
        int16_t sy = wy + sOffY;
        int16_t sx2 = sx + (int16_t)sWidth;
        int16_t sy2 = sy + (int16_t)sHeight;
        int16_t wx2 = wx + ww;
        int16_t wy2 = wy + wh;

        int16_t bx = (sx < wx) ? sx : wx;
        int16_t by = (sy < wy) ? sy : wy;
        int16_t bx2 = (sx2 > wx2) ? sx2 : wx2;
        int16_t by2 = (sy2 > wy2) ? sy2 : wy2;

        xcb_rectangle_t r = { bx, by, (uint16_t)(bx2 - bx), (uint16_t)(by2 - by) };
        return r;
    }

    xcb_rectangle_t r = { wx, (uint16_t)wy, (uint16_t)ww, (uint16_t)wh };
    return r;
}

// CPU-side bounding box of an animation's full travel range (start rect,
// end rect, borders and shadow padding), mirroring the damage the animation
// timer registers each frame.  A superset of every interpolated frame rect.
// Used by paintAll: to decide whether an animating window must be repainted
// and to expand the repaint set so higher windows stay on top.
- (xcb_rectangle_t)animationUnionRect:(URSCompositeWindow *)cw {
    XCBRect s = cw.animationStartRect;
    XCBRect e = cw.animationEndRect;
    if (cw.effect) {
        s = [self effectReachOfWindow:cw];
        e = s;
    } else if (cw.deformation) {
        s = [self deformationReachOfWindow:cw];
        e = s;
    }
    if (!FnCheckXCBRectIsValid(s) || !FnCheckXCBRectIsValid(e)) {
        xcb_rectangle_t r = { cw.x, cw.y,
            (uint16_t)(cw.width + 2 * cw.borderWidth),
            (uint16_t)(cw.height + 2 * cw.borderWidth) };
        return r;
    }
    int16_t x1 = MIN(s.position.x, e.position.x);
    int16_t y1 = MIN(s.position.y, e.position.y);
    int16_t x2 = MAX(s.position.x + (int16_t)s.size.width,
                     e.position.x + (int16_t)e.size.width) + 2 * cw.borderWidth;
    int16_t y2 = MAX(s.position.y + (int16_t)s.size.height,
                     e.position.y + (int16_t)e.size.height) + 2 * cw.borderWidth;
    uint16_t shadowPad = self.gaussianSize + abs(SHADOW_OFFSET_X);
    x1 -= shadowPad;
    y1 -= shadowPad;
    x2 += shadowPad;
    y2 += shadowPad;
    xcb_rectangle_t r = { x1, y1, (uint16_t)(x2 - x1), (uint16_t)(y2 - y1) };
    return r;
}

/* Is this root child the Menu.app menu bar?  The bar spans the whole screen
 * at y==0 and is only tens of pixels high, but its width must NOT be
 * compared for exact equality: Menu.app divides the screen width by
 * GSScaleFactor and NSWindow multiplies the frame back by the same float32
 * factor, so at e.g. GSScaleFactor 1.2 the round trip comes out as
 * 1919.9999999999998 and the X server stores a window 1 pixel narrower than
 * the screen (Workspace's Desktop window has the same off-by-one).  An
 * exact match then never finds the bar, so paintWindow: drew the bar's
 * shadow at the bar's own z-order near the top of the stack and it overlapped
 * other windows' decorations.  The y and height tests make the window
 * unambiguous, so allow a few pixels of slack on the width. */
static inline BOOL URSWindowLooksLikeMenuBar(int16_t y, uint16_t width,
                                             uint16_t height,
                                             uint16_t screenWidth) {
    if (y != 0 || height >= 50) {
        return NO;
    }
    int32_t diff = (int32_t)width - (int32_t)screenWidth;
    return (diff >= -4 && diff <= 4);
}

- (xcb_xfixes_region_t)getScreenRegion {
    xcb_connection_t *conn = [self.connection connection];
    
    xcb_rectangle_t r;
    r.x = 0;
    r.y = 0;
    r.width = self.screenWidth;
    r.height = self.screenHeight;
    
    xcb_xfixes_region_t region = xcb_generate_id(conn);
    xcb_xfixes_create_region(conn, region, 1, &r);
    return region;
}

#pragma mark - Compositing

- (void)scheduleRepair {
    if (self.repairScheduled) {
        return;
    }
    self.repairScheduled = YES;
    [self performSelector:@selector(performRepair)
               withObject:nil
               afterDelay:0.0];
}

- (void)performRepair {
    URS_PROFILE_BEGIN(performRepair);
    if (!self.compositingActive) {
        self.repairScheduled = NO;
        URS_PROFILE_END(performRepair);
        return;
    }

    // Check if there's damage to paint; while painting is held it stays in
    // allDamage for the first pass after the hold.
    if (self.allDamage == XCB_NONE || self.paintingHeld) {
        self.repairScheduled = NO;
        URS_PROFILE_END(performRepair);
        return;
    }

    // Frame cap.  The damage stays in allDamage so nothing is lost; more
    // damage may accumulate meanwhile and is painted in the same pass.
    // While a frame waits for the screen, its completion event runs the
    // next pass (handlePresentEvent:), so nothing is scheduled here.
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSTimeInterval delay = [self.framePacer delayBeforePaintAt:now];
    if (delay == URSFramePacerWaitForPresentation) {
        if ([self needsAnimationFrames] && self.presentPixmap0 != XCB_NONE &&
            [self.framePacer presentationStalledAt:now after:URSPresentStallSeconds]) {
            self.paintIntoPendingPresent = YES;
        } else {
            self.repairScheduled = NO;
            URS_PROFILE_END(performRepair);
            return;
        }
    }
    if (delay > 0) {
        self.repairScheduled = YES;
        [self performSelector:@selector(performRepair)
                   withObject:nil
                   afterDelay:delay];
        URS_PROFILE_END(performRepair);
        return;
    }

    [self.framePacer notePaintAt:now];

    // Stepped before the damage is taken, so the area of the new mesh is
    // part of what this pass repaints.
    [self stepDeformations];

    xcb_xfixes_region_t damage = self.allDamage;
    xcb_rectangle_t bounds = self.allDamageBounds;
    self.allDamage = XCB_NONE;
    self.repairScheduled = NO;

    // Damage arrives where windows are, but a presentation shows them
    // elsewhere; repainting everything is the only way to be right.
    if (self.paintedPresentation) {
        xcb_xfixes_destroy_region([self.connection connection], damage);
        damage = [self getScreenRegion];
        bounds = (xcb_rectangle_t){ 0, 0, self.screenWidth, self.screenHeight };
    }

    [self paintAll:damage within:bounds];

    xcb_xfixes_destroy_region([self.connection connection], damage);
    URS_PROFILE_END(performRepair);
}

 - (BOOL)windowIsAnimating:(xcb_window_t)windowId {
     URSCompositeWindow *cw = [self findCWindow:windowId];
     return cw != nil && cw.animating;
 }

 - (void)performRepairNow {
     if (!self.compositingActive) {
         return;
     }

    // Drop any deferred pass queued by scheduleRepair first — its delay-0
    // fire would bypass the frame cap — then run one pass right now.
    // performRepair itself defers when the previous paint is younger than
    // one frame interval, so this paints immediately only when allowed.
    if (self.repairScheduled) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self
                                                 selector:@selector(performRepair)
                                                   object:nil];
        self.repairScheduled = NO;
    }

    [self performRepair];
}

- (void)scheduleComposite {
    // If no damage is pending, damage the entire screen to ensure redraw
    // This handles cases where external drawing (like GSTheme) needs compositing
    if (self.allDamage == XCB_NONE) {
        [self damageScreen];
    } else {
        [self scheduleRepair];
    }
}

static inline double URSClampDouble(double value, double min, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
}

static inline double URSEaseSmooth(double t) {
    return t * t * (3.0 - (2.0 * t));
}

// Cubic ease-out: f(t) = 1 - (1 - t)^3
// Per PRD Section 9 Phase 4 — fast start, gradual finish.
// Used for window birth animations; produces a natural feel of
// the window expanding from the icon with no overshoot or bounce.
static inline double URSEaseOutCubic(double t) {
    double oneMinusT = 1.0 - t;
    return 1.0 - (oneMinusT * oneMinusT * oneMinusT);
}

// Returned by fadeMaskForWindow: for a window faded out completely.  No
// picture id the server hands out has all bits set.
static const xcb_render_picture_t URSFadedAway = UINT32_MAX;

static inline xcb_render_transform_t URSIdentityTransform(void) {
    xcb_render_transform_t transform;
    transform.matrix11 = 1 << 16;
    transform.matrix12 = 0;
    transform.matrix13 = 0;
    transform.matrix21 = 0;
    transform.matrix22 = 1 << 16;
    transform.matrix23 = 0;
    transform.matrix31 = 0;
    transform.matrix32 = 0;
    transform.matrix33 = 1 << 16;
    return transform;
}

// A presentation in motion needs frames like an animation does.
- (BOOL)needsAnimationFrames {
    return self.activeAnimations != 0 || [self.paintedPresentation isAnimating];
}

- (void)startAnimationTimerIfNeeded {
    if (self.animationTimer || ![self needsAnimationFrames]) {
        return;
    }
    self.animationTimer = [NSTimer scheduledTimerWithTimeInterval:0.016
                                                           target:self
                                                         selector:@selector(animationTimerFired:)
                                                         userInfo:nil
                                                          repeats:YES];
}

- (void)stopAnimationTimerIfIdle {
    if ([self needsAnimationFrames]) {
        return;
    }
    if (self.animationTimer) {
        [self.animationTimer invalidate];
        self.animationTimer = nil;
    }
}

- (void)animationTimerFired:(NSTimer *)timer {
    if (!self.compositingActive || ![self needsAnimationFrames]) {
        [self stopAnimationTimerIfIdle];
        return;
    }
    if ([self.paintedPresentation isAnimating]) {
        [self damageScreen];
    }
    for (URSCompositeWindow *cw in [self.cwindows allValues]) {
        if (!cw.animating) continue;
        if (!cw.effect && !cw.deformation &&
            (!FnCheckXCBRectIsValid(cw.animationStartRect) ||
             !FnCheckXCBRectIsValid(cw.animationEndRect))) continue;
        xcb_rectangle_t r = [self animationUnionRect:cw];
        [self addDamageRects:&r count:1];
    }
    [self performRepairNow];
}

- (void)animateWindowMinimize:(xcb_window_t)windowId
                     fromRect:(XCBRect)startRect
                       toRect:(XCBRect)endRect {
    [self animateWindowTransition:windowId
                         fromRect:startRect
                           toRect:endRect
                         duration:0.4
                             fade:YES
                    minimizing:YES];
}

/* Mark a window as close-animating so its compositor picture survives the
 * unmap/re-map churn during the shrink+fade close animation. */
- (void)setCloseAnimating:(BOOL)closeAnimating forWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw) {
        cw.closeAnimating = closeAnimating;
    }
}

/* Capture the close-animation snapshot NOW, while the client is still mapped.
 * Called from the Workspace close message (prepare phase); the animation itself
 * is triggered later by the client's UnmapNotify.  Must be called before the
 * unmap, or the frame's IncludeInferiors picture has already lost the client. */
- (void)captureCloseSnapshotNowForWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw) {
        cw.closeAnimating = YES;
        [self captureCloseSnapshotForWindow:cw];
    }
}

- (void)animateWindowMinimize:(xcb_window_t)windowId
                     fromRect:(XCBRect)startRect
                       toRect:(XCBRect)endRect
                   completion:(dispatch_block_t)completion {
    // Call the standard minimize animation
    [self animateWindowMinimize:windowId fromRect:startRect toRect:endRect];

    // Store the completion block on the composite window so it fires
    // when the animation finishes (in finishAnimationForWindow:).
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw) {
        cw.animationCompletion = completion;
    } else if (completion) {
        // Window wasn't found — fire immediately
        completion();
    }
}

- (void)animateWindowRestore:(xcb_window_t)windowId
                    fromRect:(XCBRect)startRect
                      toRect:(XCBRect)endRect {
    [self animateWindowTransition:windowId
                         fromRect:startRect
                           toRect:endRect
                         duration:0.4
                             fade:YES
                    minimizing:NO];
}

#pragma mark - Live miniatures

// The Dock writes the rect the content goes into, inside its tile's frame.
static const CGFloat URSLiveMiniatureInset = 0.0;
// 30 frames per second: a video in a tile keeps moving, at a cost bounded
// by the number of tiles rather than by how fast clients redraw.
static const NSTimeInterval URSLiveMiniatureMinInterval = 1.0 / 30.0;

- (NSRect)liveMiniaturePaintRect:(URSCompositeWindow *)cw tile:(XCBRect)tile {
    NSRect tileRect = NSMakeRect(tile.position.x, tile.position.y,
                                 tile.size.width, tile.size.height);
    NSSize size = NSMakeSize((double)cw.width + 2.0 * cw.borderWidth,
                             (double)cw.height + 2.0 * cw.borderWidth);
    return [URSLiveMiniatureLayout paintRectForTile:tileRect
                                         windowSize:size
                                              inset:URSLiveMiniatureInset];
}

- (void)damageNSRect:(NSRect)r {
    if (NSIsEmptyRect(r)) {
        return;
    }
    xcb_rectangle_t rect = { (int16_t)NSMinX(r), (int16_t)NSMinY(r),
                             (uint16_t)NSWidth(r), (uint16_t)NSHeight(r) };
    [self addDamageRects:&rect count:1];
}

- (void)damageLiveMiniature:(URSCompositeWindow *)cw {
    [self damageNSRect:[self liveMiniaturePaintRect:cw tile:cw.miniatureTile]];
}

- (void)scheduleLiveMiniatureRepaint:(URSCompositeWindow *)cw {
    if (cw.miniatureRepaintPending) {
        return;
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSTimeInterval delay = [URSLiveMiniatureLayout repaintDelaySinceLastPaint:cw.lastMiniaturePaint
                                                                           now:now
                                                                   minInterval:URSLiveMiniatureMinInterval];
    if (delay <= 0) {
        cw.lastMiniaturePaint = now;
        [self damageLiveMiniature:cw];
        return;
    }
    cw.miniatureRepaintPending = YES;
    [self performSelector:@selector(liveMiniatureRepaintDue:)
               withObject:@(cw.windowId)
               afterDelay:delay];
}

- (void)liveMiniatureRepaintDue:(NSNumber *)windowId {
    URSCompositeWindow *cw = [self findCWindow:[windowId unsignedIntValue]];
    if (!cw) {
        return;
    }
    cw.miniatureRepaintPending = NO;
    if (!cw.liveMiniature) {
        return;
    }
    cw.lastMiniaturePaint = [NSDate timeIntervalSinceReferenceDate];
    [self damageLiveMiniature:cw];
    [self scheduleRepair];
}

- (void)showLiveMiniatureOfWindow:(xcb_window_t)windowId
                           inTile:(XCBRect)tile
                      aboveWindow:(xcb_window_t)dockWindow {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        return;
    }
    if (cw.liveMiniature) {
        [self damageLiveMiniature:cw];
    } else {
        // It leaves its own place.
        [self damageWindowArea:cw];
    }
    cw.liveMiniature = YES;
    cw.miniatureTile = tile;
    cw.miniatureDock = dockWindow;
    [self damageLiveMiniature:cw];
    [self scheduleRepair];
}

- (void)hideLiveMiniatureOfWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw || !cw.liveMiniature) {
        return;
    }
    [self damageLiveMiniature:cw];
    cw.liveMiniature = NO;
    [self damageWindowArea:cw];
    [self scheduleRepair];
}

- (void)retargetMinimizeOfWindow:(xcb_window_t)windowId
                          toTile:(XCBRect)tile
                          fading:(BOOL)fading {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw || !cw.animating || !cw.animatingMinimize) {
        return;
    }
    NSRect target = [self liveMiniaturePaintRect:cw tile:tile];
    if (NSIsEmptyRect(target)) {
        return;
    }
    cw.animationEndRect = XCBMakeRect(XCBMakePoint(NSMinX(target), NSMinY(target)),
                                      XCBMakeSize((uint16_t)NSWidth(target),
                                                  (uint16_t)NSHeight(target)));
    cw.animatingFade = fading;
    // The frames already painted lie along the old path, which the
    // animation's own damage (start to end) no longer covers.
    [self damageScreen];
    [self scheduleRepair];
}

- (void)paintLiveMiniatures:(NSArray<URSCompositeWindow *> *)miniatures
                       clip:(xcb_xfixes_region_t)clip
                paintedBBox:(xcb_rectangle_t)paintedBBox {
    xcb_connection_t *conn = [self.connection connection];
    for (URSCompositeWindow *cw in miniatures) {
        NSRect r = [self liveMiniaturePaintRect:cw tile:cw.miniatureTile];
        if (NSIsEmptyRect(r)) {
            continue;
        }
        xcb_rectangle_t box = { (int16_t)NSMinX(r), (int16_t)NSMinY(r),
                                (uint16_t)NSWidth(r), (uint16_t)NSHeight(r) };
        if (!URSRectIntersects(box, paintedBBox)) {
            continue;
        }
        xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, clip, 0, 0);
        [self paintWindow:cw atX:cw.x atY:cw.y withClipRegion:clip presentedRect:&r];
        cw.lastMiniaturePaint = [NSDate timeIntervalSinceReferenceDate];
    }
}

// Shrink (e.g. unmaximize) animation: the window's own (start) rect is the
// natural size and it scales down to the end rect, without being hidden at
// the end.  Completion fires from finishAnimationForWindow:.
- (void)animateWindowShrink:(xcb_window_t)windowId
                   fromRect:(XCBRect)startRect
                     toRect:(XCBRect)endRect
                   duration:(NSTimeInterval)duration {
    [self animateWindowShrink:windowId fromRect:startRect toRect:endRect
                     duration:duration completion:nil];
}

- (void)animateWindowShrink:(xcb_window_t)windowId
                   fromRect:(XCBRect)startRect
                     toRect:(XCBRect)endRect
                   duration:(NSTimeInterval)duration
                 completion:(dispatch_block_t)completion {
    [self animateWindow:windowId
               fromRect:startRect
                 toRect:endRect
            minimizing:NO
                duration:duration
                    fade:NO
                  shrink:YES
              completion:completion];
}

- (void)animateWindowTransition:(xcb_window_t)windowId
                                                fromRect:(XCBRect)startRect
                                                    toRect:(XCBRect)endRect
                                                duration:(NSTimeInterval)duration
                                                        fade:(BOOL)fade {
                [self animateWindowTransition:windowId
                                                         fromRect:startRect
                                                             toRect:endRect
                                                         duration:duration
                                                                 fade:fade
                                                        minimizing:NO];
}

- (void)animateWindowTransition:(xcb_window_t)windowId
                                                fromRect:(XCBRect)startRect
                                                    toRect:(XCBRect)endRect
                                                duration:(NSTimeInterval)duration
                                                        fade:(BOOL)fade
                                                completion:(dispatch_block_t)completion {
        [self animateWindow:windowId fromRect:startRect toRect:endRect
                 minimizing:NO duration:duration fade:fade
                     shrink:NO completion:completion];
}

- (void)animateWindowTransition:(xcb_window_t)windowId
                                                fromRect:(XCBRect)startRect
                                                    toRect:(XCBRect)endRect
                                                duration:(NSTimeInterval)duration
                                                        fade:(BOOL)fade
                                             minimizing:(BOOL)minimizing {
        [self animateWindow:windowId fromRect:startRect toRect:endRect
                 minimizing:minimizing duration:duration fade:fade
                     shrink:NO completion:nil];
}

- (void)animateWindow:(xcb_window_t)windowId
                         fromRect:(XCBRect)startRect
                             toRect:(XCBRect)endRect
                     minimizing:(BOOL)minimizing
                         duration:(NSTimeInterval)duration
                                 fade:(BOOL)fade
                             shrink:(BOOL)shrink
                         completion:(dispatch_block_t)completion {
    //NSLog(@"[Compositor] animateWindow called for window %u startRect={%d,%d,%hu,%hu} endRect={%d,%d,%hu,%hu} duration=%.2f fade=%d minimizing=%d compositingActive=%d",
          //windowId,
          //(int)startRect.position.x, (int)startRect.position.y, startRect.size.width, startRect.size.height,
          //(int)endRect.position.x, (int)endRect.position.y, endRect.size.width, endRect.size.height,
          //duration, (int)fade, (int)minimizing, (int)self.compositingActive);

    if (!self.compositingActive || windowId == XCB_NONE) {
        NSLog(@"[Compositor] animateWindow aborted: compositingActive=%d, windowId=%u",
              (int)self.compositingActive, windowId);
        if (completion) completion();
        return;
    }

    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        [self addWindow:windowId];
        cw = [self findCWindow:windowId];
    }

    if (!cw) {
        NSLog(@"[Compositor] animateWindow aborted: could not create composite window for %u", windowId);
        if (completion) completion();
        return;
    }

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL wasAnimating = cw.animating;

    /* The close snapshot was captured during the prepare phase (Workspace
     * close message), while the client was still mapped.  It must NOT be
     * re-captured here: by the time the UnmapNotify triggers the animation the
     * client is already unmapped, so a fresh capture would lose the content. */
    cw.animationStartRect = startRect;
    cw.animationEndRect = endRect;
    cw.animationStart = now;
    cw.animationDuration = duration;
    cw.animating = YES;
    cw.animatingMinimize = minimizing;
    cw.animatingShrink = shrink;
    cw.animatingFade = fade;
    cw.effect = nil;
    cw.deformation = nil;
    cw.animationCompletion = completion;

    if (!wasAnimating) {
        self.activeAnimations += 1;
    }

    if (cw.closeAnimating) {
        /* The close snapshot (captured above) already replaced cw.picture with
         * a frozen copy; do not invalidate it, or paintWindow: would recreate
         * the live drawable picture and lose the client content again. */
        cw.pictureValid = YES;
        cw.needsPictureCreation = NO;
    } else {
        cw.pictureValid = NO;
        cw.needsPictureCreation = YES;
    }

    [self startAnimationTimerIfNeeded];
    [self scheduleComposite];
}

- (void)playEffect:(id<URSWindowEffect>)effect onWindow:(xcb_window_t)windowId {
    [self playEffect:effect onWindow:windowId completion:nil];
}

- (BOOL)playEffect:(id<URSWindowEffect>)effect
          onWindow:(xcb_window_t)windowId
        completion:(dispatch_block_t)completion {
    if (!self.compositingActive || windowId == XCB_NONE) {
        return NO;
    }
    URSCompositeWindow *cw = [self findCWindow:windowId];
    // A window that is already animating (restored from the Dock, just born)
    // draws the eye by itself, and the effect must not cut that short.
    // Only an effect that says so replaces a running effect (see
    // -replacesRunningEffect); a repeated hop must not restart itself.
    // A held effect counts as running: a hop would show the front for a
    // moment and then snap back to what is held.
    BOOL mayReplace = [effect respondsToSelector:@selector(replacesRunningEffect)]
        && [effect replacesRunningEffect];
    BOOL replaces = cw.effect != nil && mayReplace;
    if (!cw || !cw.viewable || (cw.animating && !replaces) ||
        (cw.heldEffect && !mayReplace)) {
        return NO;
    }
    if (!cw.animating) {
        self.activeAnimations += 1;
    }

    cw.animationStartRect = XCBInvalidRect;
    cw.animationEndRect = XCBInvalidRect;
    cw.animationStart = [NSDate timeIntervalSinceReferenceDate];
    cw.animationDuration = [effect duration];
    cw.animating = YES;
    cw.effect = effect;
    cw.lastEffectPaint = 0;
    cw.heldEffect = nil;
    // Also when replacing: the replaced effect never ends, so what was to
    // follow it must not run when this one does.
    cw.animationCompletion = completion;

    [self startAnimationTimerIfNeeded];
    [self scheduleComposite];
    return YES;
}

- (void)setKeepsContentAfterUnmap:(BOOL)keep forWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw || cw.keepsContentAfterUnmap == keep) {
        return;
    }
    cw.keepsContentAfterUnmap = keep;
    // The picture has to be remade from (or no longer from) a named pixmap.
    cw.pictureValid = NO;
    cw.needsPictureCreation = YES;
}

- (id<URSWindowEffect>)effectOnWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    return cw.effect ?: cw.heldEffect;
}

// windowId's frame's own unmap (its client closing) is a separate XCB event
// from the one that unmaps an attached sheet or drawer, so nothing ties
// their timing together on its own: without this, the frame's picture is
// freed the instant its own unmap is processed while the attached window's
// dismiss effect (already playing, held alive by its own
// keepsContentAfterUnmap) keeps painting for the rest of its duration - the
// parent then appears to close before the sheet has finished sliding away.
// Playing a no-op effect here reuses the exact same "keep the picture,
// finish naturally" path an effect already gets on its own unmap.
- (void)holdWindow:(xcb_window_t)windowId acrossUnmapForDuration:(NSTimeInterval)duration {
    if (!self.compositingActive || windowId == XCB_NONE) {
        return;
    }
    xcb_window_t topLevel = [self topLevelFrameForWindow:windowId];
    [self setKeepsContentAfterUnmap:YES forWindow:topLevel];
    [self playEffect:[[URSHoldLastFrameEffect alloc] initWithDuration:duration]
             onWindow:topLevel];

    // Freeze the content while the window is still mapped.  The picture a
    // window paints from is a live IncludeInferiors view of its frame, so the
    // instant the client unmaps it has no content left to show - while the
    // shadow, a separate pixmap, carries on painting for the whole hold.  The
    // parent would then sit there as a bare shadow with a hole in it.  This is
    // the same snapshot a close animation takes, and unmapWindow: keeps it
    // alive across the unmap for it; if the window is still on screen when the
    // hold ends, finishAnimationForWindow: drops the snapshot again.
    // Only when the hold actually started: a refused effect (the window is
    // already animating) would otherwise leave a snapshot behind unused.
    URSCompositeWindow *cw = [self findCWindow:topLevel];
    if (cw && cw.animating && cw.viewable) {
        [self captureCloseSnapshotForWindow:cw];
    }
}

#pragma mark - Flip side

- (void)setFlipSideWindow:(xcb_window_t)windowId ofFrame:(xcb_window_t)frameId {
    if (!self.compositingActive || windowId == XCB_NONE || frameId == XCB_NONE) {
        return;
    }
    self.flipSideFrames[@(windowId)] = @(frameId);
    self.frameFlipSides[@(frameId)] = @(windowId);
    URSCompositeWindow *side = [self findCWindow:windowId];
    if (side) {
        // It may have asked to bypass the compositor before it was known as
        // a flip side.
        [self updateBypassCompositorForWindow:windowId];
        if (side.shadowPicture != XCB_NONE) {
            [self damageWindowArea:side];
            [self discardShadowForWindow:side];
        }
    }
    URSCompositeWindow *frame = [self findCWindow:frameId];
    if (frame) {
        [self damageWindowArea:frame];
    }
}

- (void)detachFlipSideWindow:(xcb_window_t)windowId {
    NSNumber *frameId = self.flipSideFrames[@(windowId)];
    if (frameId == nil || [frameId unsignedIntValue] == XCB_NONE) {
        return;
    }
    if ([self.frameFlipSides[frameId] unsignedIntValue] == windowId) {
        [self.frameFlipSides removeObjectForKey:frameId];
    }
    self.flipSideFrames[@(windowId)] = @(XCB_NONE);
    URSCompositeWindow *frame = [self findCWindow:[frameId unsignedIntValue]];
    if (frame) {
        [self damageWindowArea:frame];
    }
}

- (void)forgetFlipSideWindow:(xcb_window_t)windowId {
    [self detachFlipSideWindow:windowId];
    [self.flipSideFrames removeObjectForKey:@(windowId)];
    [self.contentHandlers removeObjectForKey:@(windowId)];
}

- (void)releaseFlipSideWindow:(xcb_window_t)windowId {
    [self forgetFlipSideWindow:windowId];
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw) {
        // A bypass it asked for was ignored while it was a flip side.
        [self updateBypassCompositorForWindow:windowId];
        [self damageWindowArea:cw];
    }
}

// Both ids are free for reuse by unrelated windows once the window is gone.
- (void)forgetFlipSideOfDestroyedWindow:(xcb_window_t)windowId {
    [self forgetFlipSideWindow:windowId];
    NSNumber *side = self.frameFlipSides[@(windowId)];
    if (side != nil) {
        [self.frameFlipSides removeObjectForKey:@(windowId)];
        self.flipSideFrames[side] = @(XCB_NONE);
    }
}

- (void)performWhenWindowHasContent:(xcb_window_t)windowId block:(dispatch_block_t)block {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (cw && cw.viewable && cw.damaged) {
        block();
        return;
    }
    self.contentHandlers[@(windowId)] = [block copy];
}

- (void)windowHasContent:(xcb_window_t)windowId {
    dispatch_block_t handler = self.contentHandlers[@(windowId)];
    if (handler) {
        [self.contentHandlers removeObjectForKey:@(windowId)];
        handler();
    }
}

// The flip side's own picture is never painted, so its damage only matters
// where its frame shows its back at rest; during a turn the turn repaints
// its whole reach every frame anyway.  The damage is drained either way: a
// NON_EMPTY damage object reports nothing more until it is.
- (void)repairFlipSide:(URSCompositeWindow *)side ofFrame:(xcb_window_t)frameId {
    URSCompositeWindow *frame = frameId != XCB_NONE ? [self findCWindow:frameId] : nil;
    if (frame.heldEffect != nil) {
        [self repairWindow:side];
    } else {
        if (side.damage != XCB_NONE) {
            xcb_damage_subtract([self.connection connection], side.damage, XCB_NONE, XCB_NONE);
        }
        side.damaged = YES;
    }
    [self windowHasContent:side.windowId];
}

static inline NSRect URSWindowRectOf(URSCompositeWindow *cw) {
    return NSMakeRect(cw.x, cw.y,
                      (double)cw.width + 2.0 * cw.borderWidth,
                      (double)cw.height + 2.0 * cw.borderWidth);
}

// animationUnionRect: adds the borders back, so they are left out here.
- (XCBRect)effectReachOfWindow:(URSCompositeWindow *)cw {
    NSRect reach = [cw.effect reachOfWindowRect:URSWindowRectOf(cw)];
    double x = floor(NSMinX(reach));
    double y = floor(NSMinY(reach));
    double w = ceil(NSMaxX(reach)) - x - 2.0 * cw.borderWidth;
    double h = ceil(NSMaxY(reach)) - y - 2.0 * cw.borderWidth;
    return XCBMakeRect(XCBMakePoint(x, y),
                       XCBMakeSize((uint16_t)URSClampDouble(w, 1.0, 65535.0),
                                   (uint16_t)URSClampDouble(h, 1.0, 65535.0)));
}

// The paint clip of a window whose effect limits where it may be seen, or
// XCB_NONE when it does not; the caller destroys it.
- (xcb_xfixes_region_t)newEffectClipForWindow:(URSCompositeWindow *)cw
                                       within:(xcb_xfixes_region_t)region {
    if (!cw.effect || ![cw.effect respondsToSelector:@selector(clipRectForWindowRect:)]) {
        return XCB_NONE;
    }
    NSRect limit = NSIntersectionRect([cw.effect clipRectForWindowRect:URSWindowRectOf(cw)],
                                      NSMakeRect(0, 0, self.screenWidth, self.screenHeight));
    xcb_rectangle_t r = { (int16_t)floor(NSMinX(limit)), (int16_t)floor(NSMinY(limit)),
                          (uint16_t)ceil(NSWidth(limit)), (uint16_t)ceil(NSHeight(limit)) };
    xcb_connection_t *conn = [self.connection connection];
    xcb_xfixes_region_t clip = xcb_generate_id(conn);
    xcb_xfixes_create_region(conn, clip, NSIsEmptyRect(limit) ? 0 : 1, &r);
    if (region != XCB_NONE) {
        xcb_xfixes_intersect_region(conn, clip, region, clip);
    }
    return clip;
}

#pragma mark - Deformation

- (void)setDeformation:(id<URSWindowDeformation>)deformation forWindow:(xcb_window_t)windowId {
    if (!self.compositingActive || windowId == XCB_NONE) {
        return;
    }
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw || !cw.viewable) {
        return;
    }
    if (!deformation) {
        if (cw.deformation) {
            [self finishAnimationForWindow:cw];
        }
        return;
    }
    // A hop gives way to the hand; real animations (birth, restore) are
    // never cut short.
    if (cw.effect) {
        [self finishAnimationForWindow:cw];
    }
    if (cw.animating && !cw.deformation) {
        return;
    }
    if (!cw.animating) {
        cw.animating = YES;
        self.activeAnimations += 1;
    }
    cw.animationStartRect = XCBInvalidRect;
    cw.animationEndRect = XCBInvalidRect;
    cw.deformation = deformation;
    cw.deformedReach = URSWindowRectOf(cw);
    [self startAnimationTimerIfNeeded];
    [self scheduleComposite];
}

- (id<URSWindowDeformation>)deformationForWindow:(xcb_window_t)windowId {
    return [self findCWindow:windowId].deformation;
}

// What the mesh covers now and covered when last painted (to erase that).
- (XCBRect)deformationReachOfWindow:(URSCompositeWindow *)cw {
    NSRect reach = NSUnionRect(NSUnionRect(cw.deformedReach, [cw.deformation reach]),
                               URSWindowRectOf(cw));
    double x = floor(NSMinX(reach));
    double y = floor(NSMinY(reach));
    double w = ceil(NSMaxX(reach)) - x - 2.0 * cw.borderWidth;
    double h = ceil(NSMaxY(reach)) - y - 2.0 * cw.borderWidth;
    return XCBMakeRect(XCBMakePoint(x, y),
                       XCBMakeSize((uint16_t)URSClampDouble(w, 1.0, 65535.0),
                                   (uint16_t)URSClampDouble(h, 1.0, 65535.0)));
}

- (void)stepDeformations {
    // A deformation always counts as an animation, and this runs on every
    // repair: copying every tracked window into an array only to find no
    // mesh was a tenth of an idle compositor's time.
    if (self.activeAnimations == 0) {
        return;
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    // A mesh that follows another one is stepped after it, so both are
    // painted as of the same moment.
    NSArray<URSCompositeWindow *> *windows = [self.cwindows allValues];
    NSMutableArray<URSCompositeWindow *> *followers = [NSMutableArray array];
    for (URSCompositeWindow *cw in windows) {
        if ([cw.deformation respondsToSelector:@selector(followsOtherDeformation)] &&
            [cw.deformation followsOtherDeformation]) {
            [followers addObject:cw];
        }
    }
    NSMutableArray<URSCompositeWindow *> *ordered = [windows mutableCopy];
    [ordered removeObjectsInArray:followers];
    [ordered addObjectsFromArray:followers];
    for (URSCompositeWindow *cw in ordered) {
        if (!cw.deformation) {
            continue;
        }
        if (![cw.deformation stepToTime:now windowRect:URSWindowRectOf(cw)]) {
            // Finishing damages the whole screen.
            [self finishAnimationForWindow:cw];
            continue;
        }
        xcb_rectangle_t r = [self animationUnionRect:cw];
        [self addDamageRects:&r count:1];
    }
}

// Maps a picture onto a mesh one triangle at a time: each triangle is an
// exact affine map from the picture, so a picture transform per triangle
// bends the whole picture.  Each is a plain composite clipped to the
// triangle's spans: glamor does those on the GPU, while RenderTriangles
// falls back to the CPU and copies the whole screen buffer to and fro for
// every triangle (about one frame per second).  dest and source hold
// (columns + 1) * (rows + 1) points, row by row.  A mask the size of the
// picture (a window's outline) is bent the same way.
- (void)compositePicture:(xcb_render_picture_t)picture
                    mask:(xcb_render_picture_t)mask
                  source:(const NSPoint *)source
                    dest:(const NSPoint *)dest
                 columns:(NSUInteger)columns
                    rows:(NSUInteger)rows {
    xcb_connection_t *conn = [self.connection connection];
    NSUInteger stride = columns + 1;
    NSUInteger spanCapacity = 0;
    xcb_rectangle_t *spans = NULL;
    for (NSUInteger r = 0; r < rows; r++) {
        for (NSUInteger c = 0; c < columns; c++) {
            NSUInteger corners[4] = { r * stride + c, r * stride + c + 1,
                                      (r + 1) * stride + c + 1, (r + 1) * stride + c };
            static const int triangles[2][3] = { {0, 1, 2}, {0, 2, 3} };
            for (int t = 0; t < 2; t++) {
                NSPoint d0 = dest[corners[triangles[t][0]]];
                NSPoint d1 = dest[corners[triangles[t][1]]];
                NSPoint d2 = dest[corners[triangles[t][2]]];
                NSPoint s0 = source[corners[triangles[t][0]]];
                NSPoint s1 = source[corners[triangles[t][1]]];
                NSPoint s2 = source[corners[triangles[t][2]]];
                double det = (d1.x - d0.x) * (d2.y - d0.y) - (d2.x - d0.x) * (d1.y - d0.y);
                if (fabs(det) < 1e-6) {
                    continue;
                }
                // Destination to picture: s = A * (d - d0) + s0.
                double a = ((s1.x - s0.x) * (d2.y - d0.y) - (s2.x - s0.x) * (d1.y - d0.y)) / det;
                double b = ((s2.x - s0.x) * (d1.x - d0.x) - (s1.x - s0.x) * (d2.x - d0.x)) / det;
                double e = ((s1.y - s0.y) * (d2.y - d0.y) - (s2.y - s0.y) * (d1.y - d0.y)) / det;
                double f = ((s2.y - s0.y) * (d1.x - d0.x) - (s1.y - s0.y) * (d2.x - d0.x)) / det;
                xcb_render_transform_t transform = URSIdentityTransform();
                transform.matrix11 = (xcb_render_fixed_t)(a * 65536.0);
                transform.matrix12 = (xcb_render_fixed_t)(b * 65536.0);
                transform.matrix13 = (xcb_render_fixed_t)((s0.x - a * d0.x - b * d0.y) * 65536.0);
                transform.matrix21 = (xcb_render_fixed_t)(e * 65536.0);
                transform.matrix22 = (xcb_render_fixed_t)(f * 65536.0);
                transform.matrix23 = (xcb_render_fixed_t)((s0.y - e * d0.x - f * d0.y) * 65536.0);

                double top = MIN(d0.y, MIN(d1.y, d2.y));
                double bottom = MAX(d0.y, MAX(d1.y, d2.y));
                NSUInteger capacity = (NSUInteger)((bottom - top) / URSTriangleSpanHeight) + 2;
                if (capacity > spanCapacity) {
                    spanCapacity = capacity;
                    spans = realloc(spans, sizeof(xcb_rectangle_t) * spanCapacity);
                }
                NSUInteger count = URSTriangleSpans(d0, d1, d2, spans, capacity);
                if (count == 0) {
                    continue;
                }
                int32_t x1 = INT32_MAX, x2 = INT32_MIN;
                for (NSUInteger i = 0; i < count; i++) {
                    x1 = MIN(x1, spans[i].x);
                    x2 = MAX(x2, spans[i].x + spans[i].width);
                }
                int16_t y1 = spans[0].y;
                int16_t y2 = spans[count - 1].y + spans[count - 1].height;

                xcb_render_set_picture_transform(conn, picture, transform);
                if (mask != XCB_NONE) {
                    xcb_render_set_picture_transform(conn, mask, transform);
                }
                xcb_xfixes_region_t clip = xcb_generate_id(conn);
                xcb_xfixes_create_region(conn, clip, (uint32_t)count, spans);
                xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, clip, 0, 0);
                xcb_xfixes_destroy_region(conn, clip);
                // Source and destination origins match, so the transform
                // above works in screen coordinates.
                xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER, picture, mask,
                                     self.rootBuffer, (int16_t)x1, y1, (int16_t)x1, y1,
                                     (int16_t)x1, y1,
                                     (uint16_t)(x2 - x1), (uint16_t)(y2 - y1));
            }
        }
    }
    free(spans);
    xcb_render_set_picture_transform(conn, picture, URSIdentityTransform());
    if (mask != XCB_NONE) {
        xcb_render_set_picture_transform(conn, mask, URSIdentityTransform());
    }
}

// The window bent over its mesh, shadow first.  The shadow is bent the same
// way, each of its points kept at the same distance from the window point it
// belongs to, so it stays attached to the bent edges.
- (void)compositeDeformedWindow:(URSCompositeWindow *)cw withShadow:(BOOL)withShadow {
    id<URSWindowDeformation> mesh = cw.deformation;
    NSUInteger columns = [mesh columns];
    NSUInteger rows = [mesh rows];
    NSUInteger count = (columns + 1) * (rows + 1);
    NSPoint *dest = malloc(sizeof(NSPoint) * count);
    NSPoint *source = malloc(sizeof(NSPoint) * count);
    NSPoint *shadowDest = malloc(sizeof(NSPoint) * count);
    NSPoint *shadowSource = malloc(sizeof(NSPoint) * count);
    double srcW = (double)cw.width + 2.0 * cw.borderWidth;
    double srcH = (double)cw.height + 2.0 * cw.borderWidth;

    for (NSUInteger r = 0; r <= rows; r++) {
        for (NSUInteger c = 0; c <= columns; c++) {
            NSUInteger i = r * (columns + 1) + c;
            double fu = (double)c / columns;
            double fv = (double)r / rows;
            dest[i] = [mesh pointAtColumn:c row:r];
            source[i] = NSMakePoint(srcW * fu, srcH * fv);
            shadowSource[i] = NSMakePoint(cw.shadowWidth * fu, cw.shadowHeight * fv);
            shadowDest[i] = NSMakePoint(dest[i].x + cw.shadowOffsetX + shadowSource[i].x - source[i].x,
                                        dest[i].y + cw.shadowOffsetY + shadowSource[i].y - source[i].y);
        }
    }

    if (withShadow) {
        [self compositePicture:cw.shadowPicture mask:XCB_NONE source:shadowSource dest:shadowDest
                       columns:columns rows:rows];
    }
    // A window with an outline wobbles with its outline
    xcb_render_picture_t outline = [self outlineMaskForWindow:cw
                                                        width:(uint16_t)srcW
                                                       height:(uint16_t)srcH];
    [self compositePicture:cw.picture mask:outline source:source dest:dest
                   columns:columns rows:rows];
    cw.deformedReach = [mesh reach];

    free(dest);
    free(source);
    free(shadowDest);
    free(shadowSource);
}

#pragma mark - Projection

// The back of a turned window: a neutral panel in the window's light grey.
static const double URSWindowBackFaceGrey = 0.9;

// area: the window-local points the transform will be applied to.
static xcb_render_transform_t URSRenderTransformFromMatrix(URSProjectiveMatrix m, NSRect area) {
    URSProjectiveMatrix f = URSProjectiveMatrixForFixedPoint(m, area);
    xcb_render_transform_t t = {
        (xcb_render_fixed_t)lround(f.m[0][0] * 65536.0),
        (xcb_render_fixed_t)lround(f.m[0][1] * 65536.0),
        (xcb_render_fixed_t)lround(f.m[0][2] * 65536.0),
        (xcb_render_fixed_t)lround(f.m[1][0] * 65536.0),
        (xcb_render_fixed_t)lround(f.m[1][1] * 65536.0),
        (xcb_render_fixed_t)lround(f.m[1][2] * 65536.0),
        (xcb_render_fixed_t)lround(f.m[2][0] * 65536.0),
        (xcb_render_fixed_t)lround(f.m[2][1] * 65536.0),
        (xcb_render_fixed_t)lround(f.m[2][2] * 65536.0),
    };
    return t;
}

// How far inside the picture a pixel's centre must land to be painted
// through a perspective map: more than the 16.16 rounding of the map.
static const double URSProjectiveEdgeMargin = 0.25;

// Composites source through mask over area (window-local), one of the two
// (transformed, pictureSize big) sampled through toPicture.  Source and mask
// origins are the area's window-local origin, so the map receives
// window-local screen points and its entries stay small enough for 16.16
// fixed point; origin is where window-local (0, 0) lies on the screen: the
// window itself, or the rect a presentation shows it in, so a presented
// window's map only scales and never carries the distance it was moved.
// fade (a solid alpha picture, or XCB_NONE) stands in for a missing mask so
// a faded window fades all its layers.  clip is the rootBuffer clip in
// force, restored afterwards.
- (void)compositeProjectedSource:(xcb_render_picture_t)source
                            mask:(xcb_render_picture_t)mask
                     transformed:(xcb_render_picture_t)transformed
                     pictureSize:(NSSize)pictureSize
                       toPicture:(URSProjectiveMatrix)toPicture
                            area:(NSRect)area
                          origin:(NSPoint)origin
                            fade:(xcb_render_picture_t)fade
                            clip:(xcb_xfixes_region_t)clip {
    // One more pixel for the filtered edge.
    NSRect r = NSIntegralRect(NSInsetRect(area, -1.0, -1.0));
    if (NSIsEmptyRect(r)) {
        return;
    }
    xcb_connection_t *conn = [self.connection connection];
    int16_t x = (int16_t)NSMinX(r);
    int16_t y = (int16_t)NSMinY(r);
    int16_t originX = (int16_t)lround(origin.x);
    int16_t originY = (int16_t)lround(origin.y);
    if (mask == XCB_NONE) {
        mask = fade;
    }
    xcb_xfixes_region_t inside = XCB_NONE;
    if (toPicture.m[2][0] != 0.0 || toPicture.m[2][1] != 0.0) {
        // pixman (0.44) samples garbage for a pixel whose perspective source
        // point is negative instead of leaving it transparent, which showed
        // as stray one-pixel columns beside the turning window; so only the
        // pixels that land inside the picture are painted.
        NSUInteger capacity = (NSUInteger)NSHeight(r);
        NSRect *spans = malloc(sizeof(NSRect) * capacity);
        xcb_rectangle_t *rects = malloc(sizeof(xcb_rectangle_t) * capacity);
        NSUInteger count = URSProjectiveInsideSpans(toPicture, pictureSize, URSProjectiveEdgeMargin,
                                                    r, spans, capacity);
        for (NSUInteger i = 0; i < count; i++) {
            rects[i] = (xcb_rectangle_t){ (int16_t)(originX + NSMinX(spans[i])),
                                          (int16_t)(originY + NSMinY(spans[i])),
                                          (uint16_t)NSWidth(spans[i]), 1 };
        }
        free(spans);
        if (count == 0) {
            free(rects);
            return;
        }
        inside = xcb_generate_id(conn);
        xcb_xfixes_create_region(conn, inside, (uint32_t)count, rects);
        free(rects);
        if (clip != XCB_NONE) {
            xcb_xfixes_intersect_region(conn, inside, clip, inside);
        }
        xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, inside, 0, 0);
    }
    xcb_render_set_picture_transform(conn, transformed, URSRenderTransformFromMatrix(toPicture, r));
    xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER, source, mask, self.rootBuffer,
                         x, y, x, y, (int16_t)(originX + x), (int16_t)(originY + y),
                         (uint16_t)NSWidth(r), (uint16_t)NSHeight(r));
    xcb_render_set_picture_transform(conn, transformed, URSIdentityTransform());
    if (inside != XCB_NONE) {
        xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, clip, 0, 0);
        xcb_xfixes_destroy_region(conn, inside);
    }
}

// The window turned in depth: shadow first, in the same plane, then the
// front (shaded as it turns away) or the back, both cut to the window's
// outline by its own picture.  XRender divides by w itself, so the
// perspective is exact, not approximated by triangles.  origin is where the
// projection's window-local (0, 0) is on the screen (see
// compositeProjectedSource:); opacity fades it like any other window (hover
// peek).  clip is the rootBuffer clip in force (screen coordinates).
- (void)paintProjectedWindow:(URSCompositeWindow *)cw
                  projection:(const URSWindowProjection *)projection
                      origin:(NSPoint)origin
                     opacity:(double)opacity
                  withShadow:(BOOL)withShadow
                        clip:(xcb_xfixes_region_t)clip {
    xcb_connection_t *conn = [self.connection connection];
    xcb_render_picture_t fade = opacity < 0.999
        ? [self createSolidPicture:0.0 g:0.0 b:0.0 a:opacity] : XCB_NONE;
    if (withShadow) {
        // Filtered only while it is turned: at rest the shadow is copied
        // pixel for pixel, as everywhere else.
        const char *bilinear = "bilinear";
        const char *nearest = "nearest";
        xcb_render_set_picture_filter(conn, cw.shadowPicture, strlen(bilinear), bilinear, 0, NULL);
        NSRect shadowFace = NSMakeRect(cw.shadowOffsetX, cw.shadowOffsetY,
                                       cw.shadowWidth, cw.shadowHeight);
        URSProjectiveMatrix toShadow = URSProjectiveMatrixMultiply(
            URSProjectiveMatrixTranslation(-cw.shadowOffsetX, -cw.shadowOffsetY), projection->toFace);
        [self compositeProjectedSource:cw.shadowPicture
                                  mask:XCB_NONE
                           transformed:cw.shadowPicture
                           pictureSize:NSMakeSize(cw.shadowWidth, cw.shadowHeight)
                             toPicture:toShadow
                                  area:URSProjectiveMatrixMapRectBounds(projection->toScreen, shadowFace)
                                origin:origin
                                  fade:fade
                                  clip:clip];
        xcb_render_set_picture_filter(conn, cw.shadowPicture, strlen(nearest), nearest, 0, NULL);
    }

    // The window picture already filters ("good", bilinear) for the scaled
    // animations, so it needs no filter change here.
    NSRect window = NSMakeRect(0.0, 0.0, (double)cw.width + 2.0 * cw.borderWidth,
                               (double)cw.height + 2.0 * cw.borderWidth);
    NSRect face = URSProjectiveMatrixMapRectBounds(projection->toScreen, window);
    URSCompositeWindow *side = projection->backFace ? [self flipSideOnBackOfWindow:cw] : nil;
    if (side) {
        [self paintFlipSide:side onBackOfWindow:cw projection:projection origin:origin
                    opacity:opacity fade:fade clip:clip];
    } else {
        xcb_render_picture_t source = cw.picture;
        xcb_render_picture_t mask = XCB_NONE;
        if (projection->backFace) {
            // The window's picture is the mask here, so the fade goes into
            // the (premultiplied) colour.
            double grey = URSWindowBackFaceGrey * (1.0 - projection->shading) * opacity;
            source = [self createSolidPicture:grey g:grey b:grey a:opacity];
            mask = cw.picture;
        }
        [self compositeProjectedSource:source mask:mask transformed:cw.picture pictureSize:window.size
                             toPicture:projection->toFace area:face origin:origin fade:fade clip:clip];
        if (projection->backFace) {
            xcb_render_free_picture(conn, source);
        } else if (projection->shading > 0.001) {
            xcb_render_picture_t veil = [self createSolidPicture:0.0 g:0.0 b:0.0
                                                               a:projection->shading * opacity];
            [self compositeProjectedSource:veil mask:cw.picture transformed:cw.picture
                               pictureSize:window.size toPicture:projection->toFace area:face
                                    origin:origin fade:fade clip:clip];
            xcb_render_free_picture(conn, veil);
        }
    }
    if (fade != XCB_NONE) {
        xcb_render_free_picture(conn, fade);
    }
}

// The flip side shown on the window's back, with a picture to paint, or nil
// when the back is the plain panel.
- (URSCompositeWindow *)flipSideOnBackOfWindow:(URSCompositeWindow *)cw {
    NSNumber *sideId = self.frameFlipSides[@(cw.windowId)];
    URSCompositeWindow *side = sideId != nil ? [self findCWindow:[sideId unsignedIntValue]] : nil;
    if (!side || !side.viewable || !side.redirected) {
        return nil;
    }
    [self ensurePictureOfWindow:side];
    return side.picture != XCB_NONE ? side : nil;
}

// The back with the flip side on it: the panel, the front's titlebar strip
// on top so the window still reads as itself and its buttons are drawn
// where the real ones are, the flip side in the client area, all in the
// window's plane, then shaded as the face turns away.
- (void)paintFlipSide:(URSCompositeWindow *)side
       onBackOfWindow:(URSCompositeWindow *)cw
           projection:(const URSWindowProjection *)projection
               origin:(NSPoint)origin
              opacity:(double)opacity
                 fade:(xcb_render_picture_t)fade
                 clip:(xcb_xfixes_region_t)clip {
    xcb_connection_t *conn = [self.connection connection];
    NSSize frameSize = NSMakeSize((double)cw.width + 2.0 * cw.borderWidth,
                                  (double)cw.height + 2.0 * cw.borderWidth);
    NSRect window = NSMakeRect(0.0, 0.0, frameSize.width, frameSize.height);
    NSRect face = URSProjectiveMatrixMapRectBounds(projection->toScreen, window);
    // Both pictures start inside their windows' borders.
    NSPoint offset = NSMakePoint((double)(side.x + side.borderWidth) - (double)(cw.x + cw.borderWidth),
                                 (double)(side.y + side.borderWidth) - (double)(cw.y + cw.borderWidth));
    URSFlipSideGeometry *geometry =
        [[URSFlipSideGeometry alloc] initWithFrameSize:frameSize
                                          clientOffset:offset
                                          flipSideSize:NSMakeSize(side.width, side.height)];

    // The panel is still the back under the frame's edges and corners.
    double grey = URSWindowBackFaceGrey * opacity;
    xcb_render_picture_t panel = [self createSolidPicture:grey g:grey b:grey a:opacity];
    [self compositeProjectedSource:panel mask:cw.picture transformed:cw.picture pictureSize:frameSize
                         toPicture:projection->toFace area:face origin:origin fade:fade clip:clip];
    xcb_render_free_picture(conn, panel);

    // Restricted to the strip by its size: a perspective composite is cut
    // to the pixels that land inside the picture size it is given.  At rest
    // (affine) the edge pixel row below the strip is covered by the flip
    // side painted next.
    NSRect strip = [geometry titlebarStrip];
    if (!NSIsEmptyRect(strip)) {
        [self compositeProjectedSource:cw.picture mask:XCB_NONE transformed:cw.picture
                           pictureSize:strip.size toPicture:projection->toFace
                                  area:URSProjectiveMatrixMapRectBounds(projection->toScreen, strip)
                                origin:origin fade:fade clip:clip];
    }

    [self compositeProjectedSource:side.picture mask:XCB_NONE transformed:side.picture
                       pictureSize:[geometry flipSideSize]
                         toPicture:[geometry flipSideMatrixForFaceMatrix:projection->toFace]
                              area:URSProjectiveMatrixMapRectBounds(projection->toScreen,
                                                                    [geometry flipSideRect])
                            origin:origin fade:fade clip:clip];

    if (projection->shading > 0.001) {
        xcb_render_picture_t veil = [self createSolidPicture:0.0 g:0.0 b:0.0
                                                           a:projection->shading * opacity];
        [self compositeProjectedSource:veil mask:cw.picture transformed:cw.picture
                           pictureSize:frameSize toPicture:projection->toFace area:face
                                origin:origin fade:fade clip:clip];
        xcb_render_free_picture(conn, veil);
    }
}

#pragma mark - Presentation

- (void)setPresentation:(id<URSWindowPresentation>)presentation {
    id<URSWindowPresentation> replaced = _presentation;
    _presentation = presentation;
    if (presentation && self.attachedWindowParent) {
        __weak URSCompositingManager *weakSelf = self;
        self.paintedPresentation = [[URSAttachedWindowPresentation alloc]
            initWithPresentation:presentation
                  parentOfWindow:self.attachedWindowParent
                    rectOfWindow:^NSRect(xcb_window_t window) {
                        URSCompositeWindow *cw = [weakSelf findCWindow:window];
                        if (!cw) {
                            return NSZeroRect;
                        }
                        return NSMakeRect(cw.x, cw.y,
                                          (double)cw.width + 2.0 * cw.borderWidth,
                                          (double)cw.height + 2.0 * cw.borderWidth);
                    }];
    } else {
        self.paintedPresentation = presentation;
    }
    if (replaced && replaced != presentation &&
        [replaced respondsToSelector:@selector(presentationWasReplaced)]) {
        [replaced presentationWasReplaced];
    }
    [self presentationChanged];
}

- (void)removePresentation:(id<URSWindowPresentation>)presentation {
    if (_presentation == presentation) {
        [self setPresentation:nil];
    }
}

- (NSMutableArray *)paintListInPresentationOrder:(NSArray *)paintList {
    NSMutableArray *ids = [NSMutableArray arrayWithCapacity:[paintList count]];
    NSMutableDictionary *byId = [NSMutableDictionary dictionaryWithCapacity:[paintList count]];
    for (URSCompositeWindow *cw in paintList) {
        [ids addObject:@(cw.windowId)];
        byId[@(cw.windowId)] = cw;
    }
    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:[paintList count]];
    for (NSNumber *windowId in [self.paintedPresentation paintOrderForWindows:ids]) {
        [ordered addObject:byId[windowId]];
    }
    return ordered;
}

- (void)presentationChanged {
    if (!self.compositingActive) {
        return;
    }
    [self damageScreen];
    [self startAnimationTimerIfNeeded];
}

// A new region: the part of `region` inside the presentation's area, or the
// part outside it; XCB_NONE when the presentation has the whole screen.
- (xcb_xfixes_region_t)newRegion:(xcb_xfixes_region_t)region
          inPresentationArea:(BOOL)inside {
    if (region == XCB_NONE ||
        ![self.paintedPresentation respondsToSelector:@selector(presentationArea)]) {
        return XCB_NONE;
    }
    NSRect area = NSIntersectionRect([self.paintedPresentation presentationArea],
                                     NSMakeRect(0, 0, self.screenWidth, self.screenHeight));
    xcb_connection_t *conn = [self.connection connection];
    xcb_rectangle_t areaRect = { (int16_t)NSMinX(area), (int16_t)NSMinY(area),
                                 (uint16_t)NSWidth(area), (uint16_t)NSHeight(area) };
    xcb_xfixes_region_t areaRegion = xcb_generate_id(conn);
    xcb_xfixes_create_region(conn, areaRegion, NSIsEmptyRect(area) ? 0 : 1, &areaRect);
    xcb_xfixes_region_t result = xcb_generate_id(conn);
    xcb_xfixes_create_region(conn, result, 0, NULL);
    if (inside) {
        xcb_xfixes_intersect_region(conn, region, areaRegion, result);
    } else {
        xcb_xfixes_subtract_region(conn, region, areaRegion, result);
    }
    xcb_xfixes_destroy_region(conn, areaRegion);
    return result;
}

- (void)paintPresentationVeilInRegion:(xcb_xfixes_region_t)region {
    double dimming = [self.paintedPresentation backdropDimming];
    if (dimming <= 0.0) {
        return;
    }
    xcb_connection_t *conn = [self.connection connection];
    xcb_xfixes_region_t inArea = [self newRegion:region inPresentationArea:YES];
    xcb_render_picture_t veil = [self createSolidPicture:0.0 g:0.0 b:0.0 a:dimming];
    xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer,
                                       inArea != XCB_NONE ? inArea : region, 0, 0);
    xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER, veil, XCB_NONE,
                         self.rootBuffer, 0, 0, 0, 0, 0, 0,
                         self.screenWidth, self.screenHeight);
    xcb_render_free_picture(conn, veil);
    if (inArea != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, inArea);
    }
}

// Where a presentation keeps to its area, the window still shows at its own
// place outside it, in its own place of the stack.
- (void)paintPresentedWindowInPlace:(URSCompositeWindow *)cw
                          freshRegion:(xcb_xfixes_region_t)freshRegion {
    NSRect presentedRect;
    if (self.paintedPresentation == nil || !cw.viewable ||
        ![self.paintedPresentation getPaintRect:&presentedRect
                               forWindow:cw.windowId
                              windowRect:NSMakeRect(cw.x, cw.y,
                                                    (double)cw.width + 2.0 * cw.borderWidth,
                                                    (double)cw.height + 2.0 * cw.borderWidth)]) {
        return;
    }
    xcb_xfixes_region_t outside = [self newRegion:freshRegion inPresentationArea:NO];
    if (outside == XCB_NONE) {
        return;
    }
    xcb_connection_t *conn = [self.connection connection];
    xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, outside, 0, 0);
    [self paintWindow:cw atX:cw.x atY:cw.y withClipRegion:outside presentedRect:NULL];
    xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, freshRegion, 0, 0);
    xcb_xfixes_destroy_region(conn, outside);
}

- (void)finishAnimationForWindow:(URSCompositeWindow *)cw {
    if (!cw || !cw.animating) {
        return;
    }

    BOOL wasMinimized = cw.animatingMinimize;

    cw.animating = NO;
    cw.animatingMinimize = NO;
    cw.animatingShrink = NO;
    cw.animatingFade = NO;
    cw.effect = nil;
    cw.deformation = nil;
    cw.closeAnimating = NO;
    cw.animationStart = 0;
    cw.animationDuration = 0;
    cw.animationStartRect = XCBInvalidRect;
    cw.animationEndRect = XCBInvalidRect;

    if (self.activeAnimations > 0) {
        self.activeAnimations -= 1;
    }

    if (wasMinimized) {
        // The completion decides what becomes of the window: unmapped as
        // always, or kept mapped as a live miniature, whose picture has to
        // survive.
        if (cw.animationCompletion) {
            cw.animationCompletion();
            cw.animationCompletion = nil;
        }
        if (!cw.liveMiniature) {
            cw.viewable = NO;
            cw.damaged = NO;
            [self freeWindowData:cw delete:NO];
        }
    } else if (!cw.viewable) {
        [self freeWindowData:cw delete:NO];
    } else if (cw.snapshotPixmap != XCB_NONE) {
        // The window outlived the effect (a parent held across its sheet's
        // dismiss, which then did not close the parent).  It is still on
        // screen, so it has to go back to painting from the live drawable -
        // the snapshot is a frozen copy taken when the hold began, and
        // keeping it would freeze the window for good.
        xcb_connection_t *conn = [self.connection connection];
        if (cw.picture != XCB_NONE) {
            xcb_render_free_picture(conn, cw.picture);
            cw.picture = XCB_NONE;
        }
        xcb_free_pixmap(conn, cw.snapshotPixmap);
        cw.snapshotPixmap = XCB_NONE;
        cw.pictureValid = NO;
        cw.needsPictureCreation = YES;
    }

    // Fire the completion callback if set (used e.g. to unmap the window
    // after a minimize animation finishes).
    if (cw.animationCompletion) {
        cw.animationCompletion();
        cw.animationCompletion = nil;
    }

    if (cw.windowGone) {
        // Its X window was destroyed while this animation played; it only
        // stayed for the animation (see endAnimationsOfDestroyedWindow:).
        [self freeWindowData:cw delete:YES];
        NSNumber *key = @(cw.windowId);
        if (self.cwindows[key] == cw) {
            [self.cwindows removeObjectForKey:key];
            [self.shapePaths removeObjectForKey:key];
        }
        [self.parentFrameCache removeObjectForKey:key];
        self.stackingOrderDirty = YES;
    }

    [self damageScreen];
    [self scheduleRepair];
    [self stopAnimationTimerIfIdle];
}

- (void)compositeScreen {
    [self damageScreen];
}

// OPTIMIZATION: Rebuild stacking order cache from X server
- (void)rebuildStackingOrderCache {
    xcb_connection_t *conn = [self.connection connection];
    
    xcb_query_tree_cookie_t tree_cookie = xcb_query_tree(conn, self.rootWindow);
    xcb_query_tree_reply_t *tree_reply = xcb_query_tree_reply(conn, tree_cookie, NULL);
    
    if (!tree_reply) {
        return;
    }
    
    [self.windowStackingOrder removeAllObjects];
    
    xcb_window_t *children = xcb_query_tree_children(tree_reply);
    int num_children = xcb_query_tree_children_length(tree_reply);
    
    for (int i = 0; i < num_children; i++) {
        [self.windowStackingOrder addObject:@(children[i])];
    }
    
    /* Keep close-animating windows in the paint list even if they are
     * momentarily unmapped (the client's orderOut raced the re-map): the
     * animation must still render to completion. */
    for (NSNumber *key in self.cwindows) {
        URSCompositeWindow *cw = self.cwindows[key];
        if (cw && cw.animating && cw.closeAnimating
            && ![self.windowStackingOrder containsObject:key]) {
            [self.windowStackingOrder addObject:key];
        }
    }
    
    free(tree_reply);
    self.stackingOrderDirty = NO;
}

// Debounce stacking order damage: multiple rapid changes coalesce into one pass
- (void)scheduleStackingDamage {
    if (self.stackingDamageScheduled) {
        return; // Already scheduled, coalesce
    }
    self.stackingDamageScheduled = YES;
    [self performSelector:@selector(performStackingDamage)
               withObject:nil
               afterDelay:0.016]; // 16ms debounce (matches animation timer)
}

- (void)performStackingDamage {
    if (!self.stackingDamageScheduled) {
        return;
    }
    self.stackingDamageScheduled = NO;
    if (self.compositingActive) {
        // Damage full screen to ensure stacking change is visible.
        // Multiple rapid stacking changes are coalesced into this one pass.
        [self damageScreen];
    }
}

// OPTIMIZATION: Notify that stacking order changed (e.g., window raised/lowered)
- (void)markStackingOrderDirty {
    self.stackingOrderDirty = YES;
    if (self.compositingActive) {
        // Debounce: coalesce multiple rapid stacking changes into one damage pass.
        // This avoids creating redundant full-screen XFixes regions for each event.
        [self scheduleStackingDamage];
    }
}

// Per-window stacking notification: a raise/lower in place only changes
// pixels inside the restacked window's own extents — whatever it newly
// covers or reveals lies within them — so damaging just those extents is
// sufficient.  paintAll repaints everything overlapping them in correct
// z-order via its paintedBBox expansion.  Falls back to the debounced
// full-screen pass when the window is unknown, not viewable or unredirected.
- (void)markStackingOrderDirtyForWindow:(xcb_window_t)windowId {
    self.stackingOrderDirty = YES;
    if (!self.compositingActive) {
        return;
    }

    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        xcb_window_t parentFrame = [self findParentFrameWindow:windowId];
        if (parentFrame != XCB_NONE) {
            cw = [self findCWindow:parentFrame];
        }
    }

    if (cw && cw.viewable && cw.redirected) {
        [self damageWindowArea:cw];
        return;
    }

    // An unknown or unmapped window covers nothing, so its move in the stack
    // changes no pixels; the order is re-read when it maps.  Only a mapped
    // unredirected window, drawn by the X server itself, needs the full pass.
    if (cw && cw.viewable) {
        [self scheduleStackingDamage];
    }
}

- (void)noteStackPosition:(xcb_window_t)sibling forWindow:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    // Only top-level windows are painted; the order of windows inside a frame
    // is part of the frame's own picture.
    if (!cw || cw.parentWindowId != self.rootWindow) {
        return;
    }
    if (cw.stackPositionKnown && cw.aboveSibling == sibling) {
        return;
    }
    cw.stackPositionKnown = YES;
    cw.aboveSibling = sibling;
    [self markStackingOrderDirtyForWindow:windowId];
}

// Composite shadow in 4 non-overlapping strips (top, bottom, left, right)
// around the window rectangle. This never paints behind the window.
- (void)compositeShadowStrips:(URSCompositeWindow *)cw
                   connection:(xcb_connection_t *)conn
                      shadowX:(int16_t)shadowX shadowY:(int16_t)shadowY
                 shadowWidth:(uint16_t)shadowWidth shadowHeight:(uint16_t)shadowHeight
                       winX:(int16_t)winX winY:(int16_t)winY
                       winW:(uint16_t)winW winH:(uint16_t)winH
                       mask:(xcb_render_picture_t)mask
{
    int16_t topH = winY - shadowY;
    int16_t botH = (shadowY + shadowHeight) - (winY + winH);
    int16_t leftW = winX - shadowX;
    int16_t rightW = (shadowX + shadowWidth) - (winX + winW);

    if (topH > 0) {
        xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER,
                             cw.shadowPicture, mask, self.rootBuffer,
                             0, 0, 0, 0,
                             shadowX, shadowY,
                             shadowWidth, (uint16_t)topH);
    }

    if (botH > 0) {
        uint16_t botSrcY = shadowHeight - (uint16_t)botH;
        xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER,
                             cw.shadowPicture, mask, self.rootBuffer,
                             0, botSrcY, 0, 0,
                             shadowX, winY + winH,
                             shadowWidth, (uint16_t)botH);
    }

    if (leftW > 0 && winH > 0) {
        xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER,
                             cw.shadowPicture, mask, self.rootBuffer,
                             0, (uint16_t)topH, 0, 0,
                             shadowX, winY,
                             (uint16_t)leftW, winH);
    }

    if (rightW > 0 && winH > 0) {
        uint16_t rightSrcX = shadowWidth - (uint16_t)rightW;
        xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER,
                             cw.shadowPicture, mask, self.rootBuffer,
                             rightSrcX, (uint16_t)topH, 0, 0,
                             winX + winW, winY,
                             (uint16_t)rightW, winH);
    }
}

// Paint the Menu.app shadow in strips around the window rectangle so it
// never overlays the menu bar itself.
- (void)paintMenuShadow:(URSCompositeWindow *)cw {
    xcb_connection_t *conn = [self.connection connection];

    if (cw.shadowPicture == XCB_NONE && ![self.connection resizeState]) {
        [self createShadowForWindow:cw];
        // Same reason as in paintWindow: - the ring is outside every client
        // draw, so nothing else will stage it for the present.  And only when
        // there is a shadow, as there.
        if (cw.shadowPicture != XCB_NONE) {
            [self damageWindowArea:cw];
        }
    }
    if (cw.shadowPicture == XCB_NONE) return;
    if (!cw.damaged) return;

    xcb_render_picture_t mask = [self fadeMaskForWindow:cw];
    if (mask == URSFadedAway) return;
    [self compositeShadowStrips:cw connection:conn
                        shadowX:cw.x + cw.shadowOffsetX
                        shadowY:cw.y + cw.shadowOffsetY
                   shadowWidth:cw.shadowWidth shadowHeight:cw.shadowHeight
                         winX:cw.x winY:cw.y
                         winW:cw.width + 2 * cw.borderWidth
                         winH:cw.height + 2 * cw.borderWidth
                         mask:mask];
    if (mask != XCB_NONE) {
        xcb_render_free_picture(conn, mask);
    }
}

// How opaque the installed presentation wants a window it does not move.
- (double)presentationOpacityForWindow:(URSCompositeWindow *)cw {
    if (!self.paintedPresentation) {
        return 1.0;
    }
    // Outside its area a presentation leaves the windows as they are.
    if ([self.paintedPresentation respondsToSelector:@selector(presentationArea)] &&
        !NSIntersectsRect([self.paintedPresentation presentationArea],
                          NSMakeRect(cw.x, cw.y,
                                     (double)cw.width + 2.0 * cw.borderWidth,
                                     (double)cw.height + 2.0 * cw.borderWidth))) {
        return 1.0;
    }
    // A live miniature is part of its Dock on the screen, so it fades with
    // the Dock (Alt-Tab, the overview), not as the minimized window it is.
    xcb_window_t shownAs = cw.liveMiniature ? cw.miniatureDock : cw.windowId;
    return URSClampDouble([self.paintedPresentation opacityForWindow:shownAs], 0.0, 1.0);
}

// Mask that fades a window's shadow with it: XCB_NONE when it is not faded,
// URSFadedAway when there is nothing left to paint.  The caller frees it.
- (xcb_render_picture_t)fadeMaskForWindow:(URSCompositeWindow *)cw {
    double opacity = [self presentationOpacityForWindow:cw];
    if (opacity <= 0.001) {
        return URSFadedAway;
    }
    if (opacity >= 0.999 || self.argbFormat == XCB_NONE) {
        return XCB_NONE;
    }
    return [self createSolidPicture:0.0 g:0.0 b:0.0 a:opacity];
}

// Paints region, which lies within bounds.
- (void)paintAll:(xcb_xfixes_region_t)region within:(xcb_rectangle_t)bounds {
    URS_PROFILE_BEGIN(paintAll);
    xcb_connection_t *conn = [self.connection connection];
    
    // Paint all damaged windows/shadows into the offscreen rootBuffer first.
    // Then copy the completed buffer to rootPicture in one composite operation.
    // This double-buffering makes the visible update of content, frame and
    // shadow happen together rather than in separate partial steps.
    if (self.rootBuffer == XCB_NONE) {
        return;
    }
    
    // OPTIMIZATION: Use cached stacking order, only query tree when dirty
    if (self.stackingOrderDirty || [self.windowStackingOrder count] == 0) {
        [self rebuildStackingOrderCache];
        [self releaseBackdrop];
    }
    if (![self.connection dragState]) {
        self.draggedWindow = XCB_NONE;
    }
    
    NSUInteger num_windows = [self.windowStackingOrder count];

    // Each root child is looked up once per pass.  Every application keeps
    // unmapped windows at the root, so there are hundreds of them for a
    // handful on screen, and looking all of them up twice (for Menu.app,
    // then for painting) cost more than painting what is visible.
    xcb_window_t overlayWindow = self.overlayWindow;
    xcb_window_t outputWindow = self.outputWindow;
    xcb_window_t rootWindow = self.rootWindow;
    uint16_t screenWidth = self.screenWidth;
    NSMutableArray<URSCompositeWindow *> *paintList = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSMutableArray<URSCompositeWindow *> *> *miniaturesByDock =
        [NSMutableDictionary dictionary];
    // Find Menu.app and ensure its shadow is created early so we can
    // paint it at the desktop z-order (below all other windows).
    URSCompositeWindow *menuCW = nil;
    for (NSUInteger i = 0; i < num_windows; i++) {
        NSNumber *key = self.windowStackingOrder[i];
        xcb_window_t win = [key unsignedIntValue];

        // Skip overlay and output windows (our own compositor windows)
        if (win == overlayWindow || win == outputWindow) {
            continue;
        }

        URSCompositeWindow *cw = self.cwindows[key];
        if (!cw) {
            // Window not tracked yet, try to add it
            [self addShownWindow:win];
            cw = self.cwindows[key];
        }
        if (!cw) {
            continue;
        }
        if (!menuCW && URSWindowLooksLikeMenuBar(cw.y, cw.width, cw.height,
                                                 screenWidth)) {
            menuCW = cw;
        }
        if (!cw.viewable && !cw.animating) {
            continue;
        }

        // Skip windows that requested compositor bypass — the client draws
        // them directly to the screen, so the compositor must not paint them.
        if (!cw.redirected) {
            continue;
        }

        // Only paint top-level windows (root children). Child windows are
        // composited via IncludeInferiors on their parent.
        if (cw.parentWindowId != XCB_NONE && cw.parentWindowId != rootWindow) {
            continue;
        }
        // Seen only on its frame's back (paintProjectedWindow:).
        if (self.flipSideFrames[key] != nil) {
            continue;
        }
        if (cw.liveMiniature && !cw.animating) {
            NSNumber *dock = @(cw.miniatureDock);
            if (!miniaturesByDock[dock]) {
                miniaturesByDock[dock] = [NSMutableArray array];
            }
            [miniaturesByDock[dock] addObject:cw];
            continue;
        }
        [paintList addObject:cw];
    }
    // The windows' own stacking, for those a presentation also shows in place.
    NSArray<URSCompositeWindow *> *stackedList = [paintList copy];
    if ([self.paintedPresentation respondsToSelector:@selector(paintOrderForWindows:)]) {
        paintList = [self paintListInPresentationOrder:paintList];
    }

    // While a window is dragged only that window changes: painting all that
    // lies under it again for every frame is what a slow GPU has no time for.
    BOOL keepsBackdrop = region != XCB_NONE &&
        [self canKeepBackdropIn:paintList miniatures:miniaturesByDock];
    BOOL backdropIsCurrent = NO;
    if (!keepsBackdrop) {
        [self releaseBackdrop];
    } else {
        if (self.backdropWindow != self.draggedWindow) {
            [self createBackdropForWindow:self.draggedWindow];
        }
        backdropIsCurrent = self.backdropStale.width == 0;
        bounds = URSRectUnion(bounds, self.backdropStale);
        // Cleared here and not once the backdrop is saved: painting a window
        // can add damage (a new shadow), which the next pass has to repair.
        self.backdropStale = (xcb_rectangle_t){ 0, 0, 0, 0 };
    }

    // The pass repaints the bounding box of the damage, not just the damage
    // region: each window below is composited across the box (paintRect), so
    // the desktop and the windows under it have to be refreshed across the
    // same box.  A translucent window (an application's menu bar) was
    // otherwise blended once more over its own pixels of the last pass where
    // the box reaches past the region, and came out lighter there: closing a
    // menu (its item plus its menu, an L-shaped damage) left a band of
    // another shade across the bar.
    xcb_xfixes_region_t boxRegion = XCB_NONE;
    if (region != XCB_NONE) {
        boxRegion = xcb_generate_id(conn);
        xcb_xfixes_create_region(conn, boxRegion, 1, &bounds);
        region = boxRegion;
    }

    // OPTIMIZATION: Clip ALL rendering into rootBuffer to the damage box.
    // The X server clips every subsequent fill/composite that targets
    // rootBuffer, so the background fill, window composites and shadow strips
    // only touch pixels that actually changed.  Undamaged areas of the
    // persistent rootBuffer keep their previously-painted content, which is
    // still correct.  The clip is reset to XCB_NONE below, before the buffer
    // is presented.  Without this, every DAMAGE_NOTIFY caused a full-screen
    // background refill plus a full repaint of every window.
    if (region != XCB_NONE) {
        xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, region, 0, 0);
    }

    // Bounding box of the damage region, used to skip windows that cannot
    // possibly overlap the damage.
    xcb_rectangle_t damageBBox = {0, 0, self.screenWidth, self.screenHeight};
    if (region != XCB_NONE) {
        damageBBox = bounds;
    }

    // Region of rootBuffer whose pixels are FRESH this cycle: the background
    // fill erased the damage area, and every window composite below is opaque
    // and re-covers its window rect.  Semi-transparent shadow strips must only
    // be composited over fresh pixels - painting them over their own stale
    // pixels from the previous frame darkens the shadow every cycle ("shadow
    // drawn multiple times").  As windows are repainted we union their window
    // rect into this region, so the shadow of a window that overlaps a
    // repainted lower window is repainted over that window's fresh content.
    // It starts as the damage box, which the background fill below erases
    // whole, so shadows in the box corners are painted over fresh pixels.
    xcb_xfixes_region_t freshRegion = XCB_NONE;
    if (region != XCB_NONE) {
        freshRegion = xcb_generate_id(conn);
        xcb_xfixes_create_region(conn, freshRegion, 0, NULL);
        // xcb_xfixes_union_region takes (c, source1, source2, destination) -
        // sources first, destination last.  Copy the damage region into the
        // freshly-created empty freshRegion.
        xcb_xfixes_union_region(conn, freshRegion, region, freshRegion);
    }

    // Fill rootBuffer with the desktop background (image or solid colour)
    // from Workspace's desktopinfo default.
    // This ensures areas not covered by any window show the user's chosen
    // wallpaper instead of undefined/black pixels.
    if (backdropIsCurrent) {
        xcb_render_composite(conn, XCB_RENDER_PICT_OP_SRC,
                             self.backdropPicture, XCB_NONE, self.rootBuffer,
                             0, 0, 0, 0,
                             0, 0,
                             self.screenWidth, self.screenHeight);
    } else if (self.desktopBgPicture != XCB_NONE) {
        xcb_render_composite(conn, XCB_RENDER_PICT_OP_SRC,
                             self.desktopBgPicture, XCB_NONE, self.rootBuffer,
                             0, 0, 0, 0,
                             0, 0,
                             self.screenWidth, self.screenHeight);
    } else {
        uint16_t r16 = (uint16_t)(self.desktopBgRed * 0xFFFF);
        uint16_t g16 = (uint16_t)(self.desktopBgGreen * 0xFFFF);
        uint16_t b16 = (uint16_t)(self.desktopBgBlue * 0xFFFF);
        xcb_render_color_t bg_color = {r16, g16, b16, 0xFFFF};
        xcb_rectangle_t bg_rect = {0, 0, self.screenWidth, self.screenHeight};
        xcb_render_fill_rectangles(conn, XCB_RENDER_PICT_OP_SRC,
                                   self.rootBuffer, bg_color, 1, &bg_rect);
    }

    // Ensure shadow exists before the main loop (paintWindow: skips
    // shadow creation for the Menu.app due to the skip condition).
    if (menuCW && menuCW.shadowPicture == XCB_NONE && ![self.connection resizeState]) {
        [self createShadowForWindow:menuCW];
    }
    // The kept backdrop has the shadow of the menu bar in it.
    BOOL menuShadowPainted = backdropIsCurrent;
    BOOL underBackdrop = keepsBackdrop;
    BOOL veilPainted = NO;

    // Cumulative area whose pixels were refreshed this cycle (damage plus the
    // full extents of every repainted window).  A window must be repainted if
    // it overlaps the damage region OR if it overlaps a lower window that was
    // repainted this cycle - that window's opaque composite would otherwise
    // cover the upper window's pixels, breaking z-order.  Starting from the
    // damage bounding box captures both the background-fill area and the
    // animation-union damage.
    xcb_rectangle_t paintedBBox = damageBBox;

    // Paint windows from bottom to top (so higher z-order windows are on top)
    // Miniatures go right above their Dock: over its tiles, under everything
    // stacked above the Dock (its menus, tooltips).  They are painted at the
    // top of the next pass through the loop, since the Dock's own pass may
    // end early with nothing to repaint.
    NSArray<URSCompositeWindow *> *miniaturesDue = nil;
    NSUInteger stackIndex = 0;
    for (URSCompositeWindow *cw in paintList) {
        if (underBackdrop) {
            if (cw.windowId == self.backdropWindow) {
                underBackdrop = NO;
                if (!backdropIsCurrent) {
                    [self saveBackdropWithin:region];
                }
            } else if (backdropIsCurrent) {
                continue;
            }
        }
        // The presentation order only swaps the presented windows among their
        // places, so at each place the stacking's own window is the one to
        // show in place, under whatever is painted there now.
        if (self.paintedPresentation != nil && stackIndex < [stackedList count]) {
            [self paintPresentedWindowInPlace:[stackedList objectAtIndex:stackIndex]
                                  freshRegion:freshRegion];
        }
        stackIndex++;
        if (miniaturesDue) {
            [self paintLiveMiniatures:miniaturesDue clip:freshRegion paintedBBox:paintedBBox];
            miniaturesDue = nil;
        }
        miniaturesDue = miniaturesByDock[@(cw.windowId)];

        NSRect presentedRect;
        BOOL presented = self.paintedPresentation != nil && cw.viewable &&
            [self.paintedPresentation getPaintRect:&presentedRect
                                  forWindow:cw.windowId
                                 windowRect:NSMakeRect(cw.x, cw.y,
                                                       (double)cw.width + 2.0 * cw.borderWidth,
                                                       (double)cw.height + 2.0 * cw.borderWidth)];
        if (presented && !veilPainted) {
            [self paintPresentationVeilInRegion:freshRegion];
            veilPainted = YES;
        }

        if (!cw.animating && !presented) {
            // OPTIMIZATION: Skip windows whose full extents (window + shadow)
            // cannot overlap the refreshed area.  Their pixels in rootBuffer
            // were painted on an earlier pass and nothing changed underneath
            // them, so repainting them (composite + up to 4 shadow strips) is
            // wasted X traffic.  Animating windows are always repainted:
            // their geometry moves every frame, and the animation timer
            // damages the union of the start and end rects so the tracked
            // position may trail the current frame.
            xcb_rectangle_t windowBBox = [self windowExtentsRect:cw];
            if (!URSRectIntersects(windowBBox, paintedBBox)) {
                continue;
            }

            // Clip the window's OPAQUE composite to the part of its rect that
            // this cycle's damage refreshed, rather than to the whole window
            // rect.  Two invariants make that safe, and the first is the one
            // an earlier "restrict it to the damage sub-rectangle" attempt got
            // wrong:
            //
            //  1. The clip is never SMALLER than what the background fill
            //     erased.  damageBBox is the bounding box of the damage
            //     region, so paintRect = damageBBox intersect winRect always
            //     contains region intersect winRect: the composite covers at
            //     least the erased pixels, so nothing erased can be left
            //     stale.  That is what let the frame's grey back_pixel bleed
            //     through as a dark border when the clip was the raw damage
            //     sub-rectangle.  For the window that generated the damage,
            //     damageBBox contains its extents and therefore its whole
            //     rect, so its clip is exactly what it was when this was the
            //     full window rect - only windows that merely overlap it
            //     shrink.
            //  2. It is a region clip, not a rectangle clip layered on the
            //     damage-region clip set above.  set_picture_clip_rectangles
            //     does not reliably replace a region clip, which is how the
            //     two used to combine into something smaller than either; a
            //     region clip made here always replaces it.
            //
            // The frame's grey under its children is covered in the same pass:
            // each child clips to paintRect intersect its own rect, and the
            // walk is bottom-up, so the union of the chain repaints all of
            // paintRect.  The semi-transparent shadow strips must NOT use this
            // clip - paintWindow: switches them to the fresh region (see
            // below) so they are never composited over stale pixels.
            xcb_rectangle_t winRect = { cw.x, cw.y,
                (uint16_t)(cw.width + 2 * cw.borderWidth),
                (uint16_t)(cw.height + 2 * cw.borderWidth) };
            xcb_rectangle_t paintRect = URSRectIntersection(paintedBBox, winRect);
            /* Only the part of the window its shape shows: outside it the
             * window's pixmap holds whatever was left there, and a shaped
             * window - a drag image - was painted as a rectangle of it.  The
             * clip is made relative to the window and put in place through
             * its origin: the window can have moved by any of several paths
             * since its shape was fetched. */
            xcb_rectangle_t winLocal = { (int16_t)(paintRect.x - winRect.x),
                                          (int16_t)(paintRect.y - winRect.y),
                                          paintRect.width, paintRect.height };
            xcb_xfixes_region_t winClip = xcb_generate_id(conn);
            if (paintRect.width == 0 || paintRect.height == 0) {
                // Damage only reached this window's shadow.  paintWindow: must
                // still run - it is also what creates and repaints the shadow -
                // but the opaque composite has nothing to refresh, so an empty
                // region turns it into a no-op instead of a full-window paint.
                xcb_xfixes_create_region(conn, winClip, 0, NULL);
            } else {
                xcb_xfixes_create_region(conn, winClip, 1, &winLocal);
            }
            xcb_xfixes_region_t shown = [self shapeRegionForWindow:cw];
            if (shown != XCB_NONE) {
                xcb_xfixes_intersect_region(conn, winClip, shown, winClip);
            }
            xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, winClip,
                                               winRect.x, winRect.y);
            self.currentWindowClip = winClip;
            self.currentWindowClipX = winRect.x;
            self.currentWindowClipY = winRect.y;

            // A window still waiting for its first content left the pixels
            // under it stale: counting its rect as fresh made the shadows of
            // the windows above it darken with every repaint, which flickered
            // while an application mapped many windows (Workspace starting).
            BOOL windowPainted = [self paintWindow:cw atX:cw.x atY:cw.y withClipRegion:freshRegion
                    presentedRect:NULL];
            self.currentWindowClip = XCB_NONE;
            xcb_xfixes_destroy_region(conn, winClip);
            if (windowPainted) {
                // The opaque composite refreshed exactly paintRect, so shadows
                // overlapping that area may be repainted over it this cycle.
                // It has to be paintRect and not the whole window rect: a
                // shadow composited over pixels this pass did NOT refresh
                // lands on its own previous-frame pixels and darkens a little
                // more every cycle ("shadow drawn multiple times").
                if (freshRegion != XCB_NONE
                    && paintRect.width > 0 && paintRect.height > 0) {
                    xcb_xfixes_region_t painted = xcb_generate_id(conn);
                    xcb_xfixes_create_region(conn, painted, 1, &paintRect);
                    xcb_xfixes_union_region(conn, freshRegion, painted, freshRegion);
                    xcb_xfixes_destroy_region(conn, painted);
                }

                // paintedBBox deliberately does NOT grow to the window's
                // extents here.  It only ever grew because the composite
                // covered the whole window rect and so overwrote pixels of
                // higher windows, which then had to be repainted too.  Every
                // window in this branch now clips to paintedBBox intersect its
                // own rect, which is always inside paintedBBox, so nothing is
                // repainted outside it and no higher window can be left
                // showing stale pixels.  The animating branch below still
                // expands it, since those windows paint their whole animation
                // union.
            }
        } else {
            // Animating windows move every frame; the animation timer damages
            // the full start..end union, so a skip based on the static window
            // rect would miss frames.  Clip them to the fresh region (damage
            // plus the full rects of every window repainted below them), NOT
            // to the raw damage region: when a lower window repaints over the
            // animation, its opaque composite erases the animation window's
            // pixels across the lower window's WHOLE rect, and clipping the
            // animation window to just the damage sub-rect would leave the
            // rest of it cut away until the next timer tick - visible
            // flicker.  The fresh region covers the full erased area, so the
            // animation window repaints completely.  Their shadow strips are
            // skipped during animation.
            // A presentation repaints the whole screen every pass, so its
            // windows can be anywhere on it.
            xcb_rectangle_t animBBox = presented
                ? (xcb_rectangle_t){ 0, 0, self.screenWidth, self.screenHeight }
                : [self animationUnionRect:cw];
            if (!URSRectIntersects(animBBox, paintedBBox)) {
                continue;
            }
            xcb_xfixes_region_t effectClip = presented
                ? [self newRegion:freshRegion inPresentationArea:YES]
                : [self newEffectClipForWindow:cw within:freshRegion];
            xcb_xfixes_region_t clip = effectClip != XCB_NONE ? effectClip : freshRegion;
            xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, clip, 0, 0);
            [self paintWindow:cw atX:cw.x atY:cw.y withClipRegion:clip
                presentedRect:presented ? &presentedRect : NULL];
            if (effectClip != XCB_NONE) {
                xcb_xfixes_destroy_region(conn, effectClip);
            }

            // This window now owns its animation range in the root buffer, so
            // any higher window overlapping it must also be repainted this
            // cycle to stay on top.
            int32_t bx = MIN(paintedBBox.x, animBBox.x);
            int32_t by = MIN(paintedBBox.y, animBBox.y);
            int32_t bx2 = MAX((int32_t)paintedBBox.x + (int32_t)paintedBBox.width,
                              (int32_t)animBBox.x + (int32_t)animBBox.width);
            int32_t by2 = MAX((int32_t)paintedBBox.y + (int32_t)paintedBBox.height,
                              (int32_t)animBBox.y + (int32_t)animBBox.height);
            paintedBBox.x = bx;
            paintedBBox.y = by;
            paintedBBox.width = (uint16_t)(bx2 - bx);
            paintedBBox.height = (uint16_t)(by2 - by);
        }

        // Paint Menu.app shadow right after the first (bottommost) window,
        // typically the desktop, so the shadow sits below all other windows
        // but above the desktop/background.  Only when the refreshed area
        // overlaps the menu shadow extents - otherwise the shadow pixels in
        // rootBuffer are still valid and repainting them is wasted work.
        if (!menuShadowPainted && menuCW
            && menuCW.shadowPicture != XCB_NONE
            && ![self.shadowOverrides skipsShadowForWindow:menuCW.windowId]) {
            xcb_rectangle_t menuBBox = [self windowExtentsRect:menuCW];
            if (URSRectIntersects(menuBBox, paintedBBox)) {
                xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, freshRegion, 0, 0);
                [self paintMenuShadow:menuCW];
            }
            menuShadowPainted = YES;
        }
    }

    if (miniaturesDue) {
        [self paintLiveMiniatures:miniaturesDue clip:freshRegion paintedBBox:paintedBBox];
    }

    // Reset the clip region on rootBuffer so no stale clip affects
    // subsequent XRender operations (e.g., createSolidPicture or shadow
    // uploads) between paint cycles.
    xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, XCB_NONE, 0, 0);

    if (freshRegion != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, freshRegion);
    }

    if (self.paintIntoPendingPresent) {
        self.paintIntoPendingPresent = NO;
        if (self.presentAvailable && self.presentPixmap0 != XCB_NONE) {
            [self copyIntoPendingPresent:region];
            if (boxRegion != XCB_NONE) {
                xcb_xfixes_destroy_region(conn, boxRegion);
            }
            URS_PROFILE_END(paintAll);
            return;
        }
    }

    if (self.presentAvailable) {
        if (self.presentPixmap0 == XCB_NONE) {
            [self createPresentChain];
        }
        // Vblank-synced presentation via X Present extension, using a flip
        // chain of 2 persistent pixmaps.  Every paint pass presents exactly
        // once, and the next pass waits for this frame's CompleteNotify
        // (URSFramePacer), so a buffer is only rewritten after the frame
        // presented from the other one has reached the screen.
        int idx = self.currentPresentIndex;
        xcb_pixmap_t pixmap = (idx == 0) ? self.presentPixmap0 : self.presentPixmap1;
        xcb_render_picture_t picture = (idx == 0) ? self.presentPicture0 : self.presentPicture1;
        xcb_xfixes_region_t pending = (idx == 0) ? self.presentPendingDamage0
                                                 : self.presentPendingDamage1;
        xcb_xfixes_region_t otherPending = (idx == 0) ? self.presentPendingDamage1
                                                      : self.presentPendingDamage0;
        self.currentPresentIndex = 1 - idx;

        // Copy only what the target buffer is missing: the damage
        // accumulated since its last presentation plus this frame's
        // damage.  Pixels outside that region keep their content from
        // the buffer's previous presentation, which is still correct —
        // every content change damages the affected window's full
        // extents, so undamaged pixels never change.
        xcb_xfixes_region_t copyRegion;
        if (pending != XCB_NONE) {
            copyRegion = xcb_generate_id(conn);
            xcb_xfixes_create_region(conn, copyRegion, 0, NULL);
            xcb_xfixes_union_region(conn, copyRegion, pending, copyRegion);
            if (region != XCB_NONE) {
                xcb_xfixes_union_region(conn, copyRegion, region, copyRegion);
            }
            // This buffer is up to date once the copy is done.  It has to
            // start over with an empty region: without one its next turn
            // counts as unknown content and copies the whole screen, which
            // costs a weak GPU most of a refresh period on every frame.
            xcb_xfixes_set_region(conn, pending, 0, NULL);
        } else {
            // Defensive: without a pending accumulator this buffer's
            // content state is unknown — refresh it fully.
            copyRegion = [self getScreenRegion];
        }
        if (otherPending != XCB_NONE && region != XCB_NONE) {
            xcb_xfixes_union_region(conn, otherPending, region, otherPending);
        }

        xcb_xfixes_set_picture_clip_region(conn, picture, copyRegion, 0, 0);
        xcb_flush(conn);
        xcb_render_composite(conn,
                            XCB_RENDER_PICT_OP_SRC,
                            self.rootBuffer,
                            XCB_NONE,
                            picture,
                            0, 0, 0, 0, 0, 0,
                            self.screenWidth, self.screenHeight);
        xcb_xfixes_set_picture_clip_region(conn, picture, XCB_NONE, 0, 0);
        xcb_xfixes_destroy_region(conn, copyRegion);

        xcb_present_pixmap(conn,
                          self.outputWindow,
                          pixmap,
                          0,
                          0,
                          0,
                          0, 0,
                          XCB_NONE,
                          XCB_NONE,
                          XCB_NONE,
                          XCB_PRESENT_OPTION_NONE,
                          0,
                          0, 0,
                          0,
                          NULL);
        [self.framePacer notePresentationQueued];
        self.lastPresentAt = [NSDate timeIntervalSinceReferenceDate];
        [self armPresentIdleCheckAfter:URSPresentIdleSeconds];
        [self.connection flush];
    } else {
        // Non-vblank-synced path: direct copy to screen (fallback).
        // Copy only the damaged area: rootBuffer is persistent and its
        // content outside the damage is unchanged since the last copy
        // (every content change damages the affected window's full
        // extents), so the screen stays in sync without a full-screen
        // blit on every paint.
        if (region != XCB_NONE) {
            xcb_xfixes_set_picture_clip_region(conn, self.rootPicture, region, 0, 0);
        }
        xcb_flush(conn);
        xcb_render_composite(conn,
                            XCB_RENDER_PICT_OP_SRC,
                            self.rootBuffer,
                            XCB_NONE,
                            self.rootPicture,
                            0, 0, 0, 0, 0, 0,
                            self.screenWidth, self.screenHeight);
        // Clear any clip that may have been set on rootPicture so it doesn't
        // persist to future XRender operations.
        xcb_xfixes_set_picture_clip_region(conn, self.rootPicture, XCB_NONE, 0, 0);
        [self.connection flush];
    }

    if (boxRegion != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, boxRegion);
    }
    // NSLog(@"[CompositingManager] paintAll: painted %lu windows", (unsigned long)num_windows);
    URS_PROFILE_END(paintAll);
}

// Gaussian function for shadow blur
static double gaussian(double r, double x, double y) {
    return ((1.0 / (sqrt(2.0 * 3.14159265358979323846 * r))) * exp(-(x * x + y * y) / (2.0 * r * r)));
}

// Create Gaussian convolution map
static double* make_gaussian_map(double r, int *size_out) {
    int size = ((int)ceil(r * 3.0) + 1) & ~1;  // Make it even
    int center = size / 2;
    double *map = calloc(size * size, sizeof(double));
    if (!map) return NULL;
    
    double t = 0.0;
    for (int y = 0; y < size; y++) {
        for (int x = 0; x < size; x++) {
            double g = gaussian(r, (double)(x - center), (double)(y - center));
            t += g;
            map[y * size + x] = g;
        }
    }
    
    // Normalize
    for (int i = 0; i < size * size; i++) {
        map[i] /= t;
    }
    
    *size_out = size;
    return map;
}

// Sum Gaussian values over a region (for shadow intensity)
// cx, cy = center position of Gaussian relative to the window
// width, height = dimensions of the solid window being shadowed
static uint8_t sum_gaussian(double *map, int map_size, double opacity, 
                           int cx, int cy, int width, int height) {
    int center = map_size / 2;
    
    // Calculate the range of the Gaussian map to sum
    // These represent which part of the Gaussian kernel overlaps with the window
    int fx_start = center - cx;
    if (fx_start < 0) fx_start = 0;
    int fx_end = width + center - cx;
    if (fx_end > map_size) fx_end = map_size;
    
    int fy_start = center - cy;
    if (fy_start < 0) fy_start = 0;
    int fy_end = height + center - cy;
    if (fy_end > map_size) fy_end = map_size;
    
    double v = 0.0;
    for (int fy = fy_start; fy < fy_end; fy++) {
        for (int fx = fx_start; fx < fx_end; fx++) {
            v += map[fy * map_size + fx];
        }
    }
    
    // Clamp to 1.0 (as per xfwm4)
    if (v > 1.0) v = 1.0;
    
    return (uint8_t)(v * opacity * 255.0);
}

// Anti-aliased coverage of pixel (px, py) by a rounded rectangle, from the
// signed distance between the pixel centre and the outline.
static double URSRoundedRectCoverage(int px, int py, double rx, double ry,
                                     double rw, double rh, double radius) {
    double r = fmin(radius, fmin(rw, rh) * 0.5);
    double dx = fabs(px + 0.5 - (rx + rw * 0.5)) - (rw * 0.5 - r);
    double dy = fabs(py + 0.5 - (ry + rh * 0.5)) - (rh * 0.5 - r);
    double outside = hypot(fmax(dx, 0.0), fmax(dy, 0.0));
    double inside = fmin(fmax(dx, dy), 0.0);
    return URSClampDouble(0.5 - (outside + inside - r), 0.0, 1.0);
}

// How much of a window pixel its shape covers (0-255 per pixel in `shape`);
// a window without a shape of its own (shape NULL) covers its rectangle.
static double URSShapeCoverage(const uint8_t *shape, int width, int height,
                               int x, int y) {
    if (!shape) return 1.0;
    if (x < 0 || y < 0 || x >= width || y >= height) return 0.0;
    return shape[y * width + x] / 255.0;
}

// Pre-compute shadow corners and edges for fast lookup
- (void)presumGaussianMap {
    if (!self.gaussianMap || self.gaussianSize <= 0) return;
    
    int center = self.gaussianSize / 2;
    
    // Allocate corner and top arrays (26 opacity levels for fine control)
    if (self.shadowCorner) free(self.shadowCorner);
    if (self.shadowTop) free(self.shadowTop);
    
    self.shadowCorner = calloc((self.gaussianSize + 1) * (self.gaussianSize + 1) * 26, sizeof(uint8_t));
    self.shadowTop = calloc((self.gaussianSize + 1) * 26, sizeof(uint8_t));
    
    // Pre-compute for full opacity
    for (int x = 0; x <= self.gaussianSize; x++) {
        self.shadowTop[25 * (self.gaussianSize + 1) + x] = 
            sum_gaussian(self.gaussianMap, self.gaussianSize, 1.0, center, x - center,
                        self.gaussianSize * 2, self.gaussianSize * 2);
        
        if (x == 0 || x == center || x == self.gaussianSize) {
            // (debug logging removed - was spammy)
        }
        
        // Scale for other opacity levels
        for (int opacity = 0; opacity < 25; opacity++) {
            self.shadowTop[opacity * (self.gaussianSize + 1) + x] = 
                (self.shadowTop[25 * (self.gaussianSize + 1) + x] * opacity) / 25;
        }
        
        for (int y = 0; y <= x; y++) {
            int idx_full = 25 * (self.gaussianSize + 1) * (self.gaussianSize + 1) + 
                          y * (self.gaussianSize + 1) + x;
            self.shadowCorner[idx_full] = 
                sum_gaussian(self.gaussianMap, self.gaussianSize, 1.0, 
                           x - center, y - center,
                           self.gaussianSize * 2, self.gaussianSize * 2);
            
            // Symmetric
            self.shadowCorner[25 * (self.gaussianSize + 1) * (self.gaussianSize + 1) + 
                            x * (self.gaussianSize + 1) + y] = 
                self.shadowCorner[idx_full];
            
            // Scale for other opacity levels
            for (int opacity = 0; opacity < 25; opacity++) {
                int idx = opacity * (self.gaussianSize + 1) * (self.gaussianSize + 1) + 
                         y * (self.gaussianSize + 1) + x;
                self.shadowCorner[idx] = (self.shadowCorner[idx_full] * opacity) / 25;
                
                // Symmetric
                self.shadowCorner[opacity * (self.gaussianSize + 1) * (self.gaussianSize + 1) + 
                                x * (self.gaussianSize + 1) + y] = self.shadowCorner[idx];
            }
        }
    }
}

// Create shadow image in memory (XImage equivalent)
- (uint8_t*)makeShadowImage:(int)width height:(int)height 
                 shadowWidth:(int*)swidth shadowHeight:(int*)sheight {
    int center = self.gaussianSize / 2;
    int opacity_int = (int)(SHADOW_OPACITY * 25.0);
    
    *swidth = width + self.gaussianSize;
    *sheight = height + self.gaussianSize;

    // A size that is not a real one made the int below overflow: a 65535 x
    // 65535 window got a small buffer that was then written far past its end.
    size_t bytes = URSShadowImageBytes(width, height, self.gaussianSize);
    if (bytes == 0) return NULL;

    uint8_t *data = calloc(bytes, sizeof(uint8_t));
    if (!data) return NULL;
    
    // Fill with base shadow value
    uint8_t base_val = (self.gaussianSize > 0 && self.shadowTop != NULL) ? 
        self.shadowTop[opacity_int * (self.gaussianSize + 1) + self.gaussianSize] : 
        sum_gaussian(self.gaussianMap, self.gaussianSize, SHADOW_OPACITY, center, center, width, height);
    
    memset(data, base_val, bytes);
    
    // Compute corners
    int ylimit = (self.gaussianSize < *sheight / 2) ? self.gaussianSize : (*sheight + 1) / 2;
    int xlimit = (self.gaussianSize < *swidth / 2) ? self.gaussianSize : (*swidth + 1) / 2;
    
    for (int y = 0; y < ylimit; y++) {
        for (int x = 0; x < xlimit; x++) {
            uint8_t d;
            if (xlimit == self.gaussianSize && ylimit == self.gaussianSize) {
                d = self.shadowCorner[opacity_int * (self.gaussianSize + 1) * (self.gaussianSize + 1) + 
                                     y * (self.gaussianSize + 1) + x];
            } else {
                d = sum_gaussian(self.gaussianMap, self.gaussianSize, SHADOW_OPACITY,
                               x - center, y - center, width, height);
            }
            data[y * *swidth + x] = d;
            data[(*sheight - y - 1) * *swidth + x] = d;
            data[(*sheight - y - 1) * *swidth + (*swidth - x - 1)] = d;
            data[y * *swidth + (*swidth - x - 1)] = d;
        }
    }
    
    // Top and bottom edges
    int x_diff = *swidth - (self.gaussianSize * 2);
    if (x_diff > 0 && ylimit > 0) {
        for (int y = 0; y < ylimit; y++) {
            uint8_t d = (ylimit == self.gaussianSize) ?
                self.shadowTop[opacity_int * (self.gaussianSize + 1) + y] :
                sum_gaussian(self.gaussianMap, self.gaussianSize, SHADOW_OPACITY, center, y - center, width, height);
            memset(&data[y * *swidth + self.gaussianSize], d, x_diff);
            memset(&data[(*sheight - y - 1) * *swidth + self.gaussianSize], d, x_diff);
        }
    }
    
    // Left and right edges
    for (int x = 0; x < xlimit; x++) {
        uint8_t d = (xlimit == self.gaussianSize) ?
            self.shadowTop[opacity_int * (self.gaussianSize + 1) + x] :
            sum_gaussian(self.gaussianMap, self.gaussianSize, SHADOW_OPACITY, x - center, center, width, height);
        
        for (int y = self.gaussianSize; y < *sheight - self.gaussianSize; y++) {
            data[y * *swidth + x] = d;
            data[y * *swidth + (*swidth - x - 1)] = d;
        }
    }
    
    return data;
}

// Shadow for a window whose alpha channel rounds its corners: the Gaussian
// blur of the rounded footprint instead of the rectangle.  Shadows are
// composited on top of the window, so a rectangular one can only be painted in
// strips outside the window rect, which leaves the transparent corners outside
// the arcs unshadowed.  With the window's own footprint (at the offset the
// shadow is painted with) cut out, this image can be painted whole instead.
- (uint8_t *)makeRoundedShadowImage:(int)width height:(int)height
                             radius:(double)radius
                              shape:(const uint8_t *)shape
                            offsetX:(int)offsetX offsetY:(int)offsetY
                        shadowWidth:(int *)swidth shadowHeight:(int *)sheight {
    int size = self.gaussianSize;
    int center = size / 2;

    *swidth = width + size;
    *sheight = height + size;

    // See -makeShadowImage:...: never allocate from a size that is not real.
    if (URSShadowImageBytes(width, height, size) == 0 || !self.gaussianMap) return NULL;

    int sw = *swidth;
    int sh = *sheight;
    double *kernel = calloc(size, sizeof(double));
    double *footprint = calloc((size_t)sw * sh, sizeof(double));
    double *rowBlur = calloc((size_t)sw * sh, sizeof(double));
    uint8_t *data = calloc((size_t)sw * sh, sizeof(uint8_t));
    if (!kernel || !footprint || !rowBlur || !data) {
        free(kernel);
        free(footprint);
        free(rowBlur);
        free(data);
        return NULL;
    }

    // The map is a normalized separable 2D Gaussian: its row sums form the
    // matching 1D kernel, and two 1D passes equal the 2D convolution at a
    // fraction of the cost.
    for (int i = 0; i < size; i++) {
        for (int j = 0; j < size; j++) {
            kernel[i] += self.gaussianMap[i * size + j];
        }
    }

    // Same placement as makeShadowImage: the footprint starts at center.
    for (int y = 0; y < sh; y++) {
        for (int x = 0; x < sw; x++) {
            footprint[y * sw + x] = URSRoundedRectCoverage(x, y, center, center,
                                                           width, height, radius)
                                    * URSShapeCoverage(shape, width, height,
                                                       x - center, y - center);
        }
    }

    for (int y = 0; y < sh; y++) {
        for (int x = 0; x < sw; x++) {
            double v = 0.0;
            for (int k = 0; k < size; k++) {
                int sx = x + k - center;
                if (sx >= 0 && sx < sw) {
                    v += footprint[y * sw + sx] * kernel[k];
                }
            }
            rowBlur[y * sw + x] = v;
        }
    }

    for (int y = 0; y < sh; y++) {
        for (int x = 0; x < sw; x++) {
            double v = 0.0;
            for (int k = 0; k < size; k++) {
                int sy = y + k - center;
                if (sy >= 0 && sy < sh) {
                    v += rowBlur[sy * sw + x] * kernel[k];
                }
            }
            double covered = URSRoundedRectCoverage(x, y, -offsetX, -offsetY,
                                                    width, height, radius)
                             * URSShapeCoverage(shape, width, height,
                                                x + offsetX, y + offsetY);
            data[y * sw + x] = (uint8_t)(fmin(v, 1.0) * (1.0 - covered)
                                         * SHADOW_OPACITY * 255.0);
        }
    }

    free(kernel);
    free(footprint);
    free(rowBlur);
    return data;
}

- (void)createShadowForWindow:(URSCompositeWindow *)cw {
    URS_PROFILE_BEGIN(shadowCreate);
    xcb_connection_t *conn = [self.connection connection];
    
    if (self.argbFormat == XCB_NONE || !self.gaussianMap || cw.overrideRedirect) {
        return; // Can't create shadow without alpha support, Gaussian map, or if it's override-redirect
    }
    
    // Skip shadow for explicitly excluded windows (e.g. snap preview overlay)
    if ([self.shadowOverrides skipsShadowForWindow:cw.windowId]) {
        return;
    }

    // Until the window's real size is known there is nothing to cast a
    // shadow from; a later paint makes it.
    if (!URSShadowSizeIsKnown(cw.width + 2 * cw.borderWidth,
                              cw.height + 2 * cw.borderWidth)) {
        return;
    }

    // General rule: never paint a drop shadow around a window with a
    // transparent background - the shadow rectangle would outline empty
    // space around the irregular content (like a GL effect overlay).
    if (!cw.overrideRedirect && cw.depth == 32) {
        // A "transparent" verdict is checked again after the client's next
        // draws: the first damage of a fresh ARGB window can come before it
        // has drawn anything, all its pixels still clear.  On a slow machine
        // (a Pi 4) the menu bar was probed in that state and kept no shadow
        // for good.  detectTransparentBackground: caps the attempts.
        if (cw.backgroundTransparentChecked && cw.backgroundTransparent &&
            cw.repairCount != cw.repairCountAtProbe &&
            cw.transparentProbeAttempts <= 5) {
            cw.backgroundTransparentChecked = NO;
        }
        if (cw.backgroundTransparentChecked) {
            if (cw.backgroundTransparent)
                return;
        } else {
            cw.repairCountAtProbe = cw.repairCount;
            int probe = [self detectTransparentBackground:cw];
            if (probe < 0) {
                // Undetermined (not painted yet): defer.  The shadow is
                // created on a later pass once real content is available.
                return;
            }
            cw.backgroundTransparentChecked = YES;
            cw.backgroundTransparent = (probe == 1);
            if (probe == 1)
                return;
        }
    }

    // Skip shadow for the Dock panel (a DOCK-type window with _NET_WM_NAME "Dock").
    // The MenuBar is also DOCK type but keeps its shadow.  Relying solely on
    // setSkipShadowForWindow: from the connection layer can fail if the compositor
    // singleton is not yet reachable during early MapRequest handling, so we
    // double-check here using the cached atom.
    if (self.wmTypeAtom != XCB_NONE && self.wmTypeDockAtom != XCB_NONE
        && self.wmNameAtom != XCB_NONE) {
        xcb_get_property_cookie_t typeCookie =
            xcb_get_property(conn, 0, cw.windowId,
                             self.wmTypeAtom, XCB_ATOM_ATOM, 0, 1024);
        xcb_get_property_reply_t *typeReply =
            xcb_get_property_reply(conn, typeCookie, NULL);
        if (typeReply && typeReply->type == XCB_ATOM_ATOM
            && typeReply->format == 32 && typeReply->length > 0) {
            xcb_atom_t *atoms = (xcb_atom_t *)xcb_get_property_value(typeReply);
            for (uint32_t i = 0; i < typeReply->length; i++) {
                // NOTIFICATION-type windows are pure visual overlays (e.g. a
                // smoke effect rising above an app window); a drop shadow
                // would outline their full transparent rectangle.
                if (self.wmTypeNotificationAtom != XCB_NONE
                    && atoms[i] == self.wmTypeNotificationAtom) {
                    [self.shadowOverrides setSkipsShadow:YES forWindow:cw.windowId];
                    free(typeReply);
                    return;
                }
                if (atoms[i] == self.wmTypeDockAtom) {
                    // It is a DOCK-type window — verify _NET_WM_NAME is "Dock".
                    xcb_get_property_cookie_t nameCookie =
                        xcb_get_property(conn, 0, cw.windowId,
                                         self.wmNameAtom, self.wmUtf8Atom,
                                         0, 256);
                    xcb_get_property_reply_t *nameReply =
                        xcb_get_property_reply(conn, nameCookie, NULL);
                    BOOL isDockPanel = NO;
                    if (nameReply && nameReply->type != XCB_ATOM_NONE
                        && nameReply->format == 8 && nameReply->length > 0) {
                        char *name = (char *)xcb_get_property_value(nameReply);
                        isDockPanel = (name && strncmp(name, "Dock", 4) == 0);
                    }
                    free(nameReply);
                    if (isDockPanel) {
                        [self.shadowOverrides setSkipsShadow:YES forWindow:cw.windowId];
                        free(typeReply);
                        return;
                    }
                    break;
                }
            }
        }
        free(typeReply);
    }
    
    // Generate shadow image in memory
    int swidth, sheight;
    uint8_t *shadow_data;
    double cornerRadius = [self.shadowOverrides cornerRadiusForWindow:cw.windowId];
    // A window with an outline (a curved edge) casts the shadow of the
    // outline, smooth edges included, not of its rectangle
    NSData *outlineCoverage = [self outlineCoverageForWindow:cw.windowId
                                                       width:cw.width + 2 * cw.borderWidth
                                                      height:cw.height + 2 * cw.borderWidth];
    BOOL shaped = (outlineCoverage != nil);
    if (cornerRadius > 0 || shaped) {
        shadow_data = [self makeRoundedShadowImage:cw.width + 2 * cw.borderWidth
                                            height:cw.height + 2 * cw.borderWidth
                                            radius:cornerRadius
                                             shape:[outlineCoverage bytes]
                                           offsetX:SHADOW_OFFSET_X
                                           offsetY:SHADOW_OFFSET_Y
                                       shadowWidth:&swidth
                                      shadowHeight:&sheight];
    } else {
        shadow_data = [self makeShadowImage:cw.width + 2 * cw.borderWidth
                                     height:cw.height + 2 * cw.borderWidth
                                shadowWidth:&swidth
                               shadowHeight:&sheight];
    }
    if (!shadow_data) {
        NSLog(@"[Shadow] Failed to create shadow image");
        return;
    }
    
    // Validate shadow data - sample from different regions
    int corner_val = shadow_data[0];
    int center_val = shadow_data[(sheight/2) * swidth + (swidth/2)];
    int edge_val = shadow_data[10 * swidth + swidth/2];
    (void)corner_val; (void)center_val; (void)edge_val;
    
    cw.shadowWidth = swidth;
    cw.shadowHeight = sheight;
    cw.shadowOffsetX = SHADOW_OFFSET_X;
    cw.shadowOffsetY = SHADOW_OFFSET_Y;
    cw.shadowHasCutout = (cornerRadius > 0 || shaped);

    // The shadow is kept as an 8-bit alpha picture: used as a source, a
    // picture without color channels reads as black with that alpha, which is
    // the shadow, at a quarter of the X server memory of an ARGB32 pixmap.
    if (self.a8Format == XCB_NONE) {
        self.a8Format = [self findPictFormat:8];
    }
    if (self.a8Format == XCB_NONE) {
        NSLog(@"[Shadow] No A8 picture format: windows get no shadow");
        free(shadow_data);
        return;
    }

    // Rows of an 8-bit image are padded to 4 bytes
    uint32_t stride = ((uint32_t)swidth + 3) & ~3u;
    uint8_t *padded = calloc((size_t)stride * sheight, 1);
    if (!padded) {
        NSLog(@"[Shadow] Failed to allocate shadow rows");
        free(shadow_data);
        return;
    }
    for (int y = 0; y < sheight; y++) {
        memcpy(padded + (size_t)y * stride, shadow_data + (size_t)y * swidth, swidth);
    }
    free(shadow_data);

    cw.shadowPixmap = xcb_generate_id(conn);
    xcb_create_pixmap(conn, 8, cw.shadowPixmap, self.rootWindow, swidth, sheight);

    xcb_gcontext_t gc = xcb_generate_id(conn);
    xcb_create_gc(conn, gc, cw.shadowPixmap, 0, NULL);

    // Banded upload: the shadow is sized from the window, so a full-screen
    // window on a 4K display would exceed the maximum request length.
    URSPutImageBanded(conn, XCB_IMAGE_FORMAT_Z_PIXMAP, cw.shadowPixmap, gc,
                      swidth, sheight, 0, 0, 0, 8, stride, padded);
    // No blocking flush here - the batch flush in the event loop sends it.
    // The next xcb_render_create_picture is queued after put_image in order,
    // so the server will process them in sequence without an explicit sync.

    xcb_free_gc(conn, gc);
    free(padded);

    cw.shadowPicture = xcb_generate_id(conn);
    xcb_render_create_picture(conn, cw.shadowPicture, cw.shadowPixmap, self.a8Format, 0, NULL);

    // DO NOT free the pixmap - the Picture needs it to stay alive
    // It will be freed when the window is destroyed
    URS_PROFILE_END(shadowCreate);
}

// The shadow made for another size, painted for a window of winW x winH in
// nine slices: the corners as they are, the edges stretched only along their
// length, the middle left out.  Only the rim of the blur varies, and it does
// not depend on the window's size, so this is exact where scaling the whole
// shadow squeezed or stretched the blur (a live resize to a larger window
// left a shadow far too faint until the button was released), and it costs
// a few composites instead of a new shadow per motion.  Returns NO when the
// shadow already has the size, or has no constant middle to stretch (a
// window smaller than the blur).
- (BOOL)compositeShadowSlices:(URSCompositeWindow *)cw
                      shadowX:(int16_t)shadowX shadowY:(int16_t)shadowY
                         winX:(int16_t)winX winY:(int16_t)winY
                         winW:(uint16_t)winW winH:(uint16_t)winH
                         mask:(xcb_render_picture_t)mask
                   clipRegion:(xcb_xfixes_region_t)clipRegion {
    int32_t rim = self.gaussianSize;
    int32_t srcW = cw.shadowWidth, srcH = cw.shadowHeight;
    int32_t dstW = (int32_t)winW + rim, dstH = (int32_t)winH + rim;
    if ((srcW == dstW && srcH == dstH) ||
        srcW - 2 * rim < 1 || srcH - 2 * rim < 1 ||
        dstW - 2 * rim < 1 || dstH - 2 * rim < 1) {
        return NO;
    }
    xcb_connection_t *conn = [self.connection connection];

    // A shadow without the window's footprint cut out must not be painted
    // under the window, which would darken a translucent one.
    xcb_xfixes_region_t sliceClip = XCB_NONE;
    if (!cw.shadowHasCutout) {
        sliceClip = xcb_generate_id(conn);
        if (clipRegion != XCB_NONE) {
            xcb_xfixes_create_region(conn, sliceClip, 0, NULL);
            xcb_xfixes_copy_region(conn, clipRegion, sliceClip);
        } else {
            xcb_rectangle_t screen = { 0, 0, self.screenWidth, self.screenHeight };
            xcb_xfixes_create_region(conn, sliceClip, 1, &screen);
        }
        xcb_rectangle_t windowRect = { winX, winY, winW, winH };
        xcb_xfixes_region_t windowRegion = xcb_generate_id(conn);
        xcb_xfixes_create_region(conn, windowRegion, 1, &windowRect);
        xcb_xfixes_subtract_region(conn, sliceClip, windowRegion, sliceClip);
        xcb_xfixes_destroy_region(conn, windowRegion);
        xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, sliceClip, 0, 0);
    }

    int32_t srcX[4] = { 0, rim, srcW - rim, srcW };
    int32_t srcY[4] = { 0, rim, srcH - rim, srcH };
    int32_t dstX[4] = { 0, rim, dstW - rim, dstW };
    int32_t dstY[4] = { 0, rim, dstH - rim, dstH };
    for (int row = 0; row < 3; row++) {
        for (int column = 0; column < 3; column++) {
            if (row == 1 && column == 1) {
                continue;
            }
            int32_t sw = srcX[column + 1] - srcX[column];
            int32_t sh = srcY[row + 1] - srcY[row];
            int32_t dw = dstX[column + 1] - dstX[column];
            int32_t dh = dstY[row + 1] - dstY[row];
            // The slice's source origin goes into the transform; the
            // composite's own source offset would be stretched with it.
            xcb_render_transform_t transform = URSIdentityTransform();
            transform.matrix11 = (xcb_render_fixed_t)((double)sw / dw * 65536.0);
            transform.matrix22 = (xcb_render_fixed_t)((double)sh / dh * 65536.0);
            transform.matrix13 = (xcb_render_fixed_t)(srcX[column] * 65536);
            transform.matrix23 = (xcb_render_fixed_t)(srcY[row] * 65536);
            xcb_render_set_picture_transform(conn, cw.shadowPicture, transform);
            xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER,
                                 cw.shadowPicture, mask, self.rootBuffer,
                                 0, 0, 0, 0,
                                 (int16_t)(shadowX + dstX[column]), (int16_t)(shadowY + dstY[row]),
                                 (uint16_t)dw, (uint16_t)dh);
        }
    }
    xcb_render_set_picture_transform(conn, cw.shadowPicture, URSIdentityTransform());

    if (sliceClip != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, sliceClip);
        xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, clipRegion, 0, 0);
    }
    return YES;
}

// Returns whether the window's content was composited into rootBuffer.
// The drop shadow around a window painted at rect; scaled when rect is not
// the size the shadow was made for.  Only over pixels fresh this pass
// (clipRegion): painted over its own stale pixels it darkens every pass.
- (void)paintShadowForWindow:(URSCompositeWindow *)cw
                      inRect:(NSRect)rect
                      scaled:(BOOL)scaled
                  clipRegion:(xcb_xfixes_region_t)clipRegion {
    xcb_connection_t *conn = [self.connection connection];
    xcb_render_picture_t mask = [self fadeMaskForWindow:cw];
    if (mask == URSFadedAway) {
        return;
    }
    xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, clipRegion, 0, 0);
    int16_t winX = (int16_t)llround(NSMinX(rect));
    int16_t winY = (int16_t)llround(NSMinY(rect));
    uint16_t winW = (uint16_t)URSClampDouble(NSWidth(rect), 1.0, 65535.0);
    uint16_t winH = (uint16_t)URSClampDouble(NSHeight(rect), 1.0, 65535.0);
    int16_t shadowX = winX + cw.shadowOffsetX;
    int16_t shadowY = winY + cw.shadowOffsetY;
    uint16_t drawShadowWidth = cw.shadowWidth;
    uint16_t drawShadowHeight = cw.shadowHeight;
    BOOL appliedShadowScale = NO;

    if (scaled && [self compositeShadowSlices:cw
                                         shadowX:shadowX shadowY:shadowY
                                            winX:winX winY:winY winW:winW winH:winH
                                            mask:mask
                                      clipRegion:clipRegion]) {
        if (mask != XCB_NONE) {
            xcb_render_free_picture(conn, mask);
        }
        return;
    }

    if (scaled) {
        int32_t expectedShadowWidth = (int32_t)winW + self.gaussianSize;
        int32_t expectedShadowHeight = (int32_t)winH + self.gaussianSize;
        if (expectedShadowWidth < 1) expectedShadowWidth = 1;
        if (expectedShadowHeight < 1) expectedShadowHeight = 1;
        if (expectedShadowWidth > 65535) expectedShadowWidth = 65535;
        if (expectedShadowHeight > 65535) expectedShadowHeight = 65535;

        if (cw.shadowWidth > 0 && cw.shadowHeight > 0 &&
            (cw.shadowWidth != expectedShadowWidth || cw.shadowHeight != expectedShadowHeight)) {
            double sx = (double)cw.shadowWidth / (double)expectedShadowWidth;
            double sy = (double)cw.shadowHeight / (double)expectedShadowHeight;
            xcb_render_transform_t shadowTransform = URSIdentityTransform();
            shadowTransform.matrix11 = (xcb_render_fixed_t)(sx * 65536.0);
            shadowTransform.matrix22 = (xcb_render_fixed_t)(sy * 65536.0);
            xcb_render_set_picture_transform(conn, cw.shadowPicture, shadowTransform);
            drawShadowWidth = (uint16_t)expectedShadowWidth;
            drawShadowHeight = (uint16_t)expectedShadowHeight;
            appliedShadowScale = YES;
        }
    }

    if (cw.shadowHasCutout) {
        // The window's footprint is already cut out of this shadow, so
        // painting it whole reaches the transparent corners outside the
        // arcs without covering the window.
        xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER,
                             cw.shadowPicture, mask, self.rootBuffer,
                             0, 0, 0, 0,
                             shadowX, shadowY,
                             drawShadowWidth, drawShadowHeight);
    } else {
        [self compositeShadowStrips:cw connection:conn
                            shadowX:shadowX shadowY:shadowY
                       shadowWidth:drawShadowWidth shadowHeight:drawShadowHeight
                             winX:winX winY:winY
                             winW:winW winH:winH
                             mask:mask];
    }

    if (appliedShadowScale) {
        xcb_render_transform_t resetShadow = URSIdentityTransform();
        xcb_render_set_picture_transform(conn, cw.shadowPicture, resetShadow);
    }
    if (mask != XCB_NONE) {
        xcb_render_free_picture(conn, mask);
    }
}

// presentedRect, when not NULL, is where the installed presentation shows
// the window; it overrides any animation of the window while it lasts.
- (BOOL)paintWindow:(URSCompositeWindow *)cw
                atX:(int16_t)screenX
                atY:(int16_t)screenY
     withClipRegion:(xcb_xfixes_region_t)clipRegion
      presentedRect:(const NSRect *)presentedRect {
    URS_PROFILE_BEGIN(paintWindow);
    xcb_connection_t *conn = [self.connection connection];
    BOOL presented = presentedRect != NULL;
    BOOL animating = cw.animating && !presented;
    // Hover-peek translucency and a presentation fading the window out.
    double opacity = cw.opacity * [self presentationOpacityForWindow:cw];
    if (opacity <= 0.001) {
        URS_PROFILE_END(paintWindow);
        return NO;
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    double destX = screenX;
    double destY = screenY;
    double destW = (double)cw.width + (2.0 * (double)cw.borderWidth);
    double destH = (double)cw.height + (2.0 * (double)cw.borderWidth);

    // Delay window painting for up to 3s after mapping until the
    // window receives its first damage event (content has been drawn).
    // This avoids showing unrendered background colour through the
    // window.  After 3s the window paints regardless.
    if (!animating && !cw.damaged && cw.mappedAt > 0 && (now - cw.mappedAt) < 3.0) {
        URS_PROFILE_END(paintWindow);
        return NO;
    }

    if (presented) {
        destX = NSMinX(*presentedRect);
        destY = NSMinY(*presentedRect);
        destW = NSWidth(*presentedRect);
        destH = NSHeight(*presentedRect);
    } else if (animating && cw.effect) {
        if (cw.viewable && !cw.damaged && cw.mappedAt > 0 && (now - cw.mappedAt) < 3.0) {
            // An effect started at map time would move a still empty picture;
            // it starts over once the client has drawn.
            cw.animationStart = now;
            URS_PROFILE_END(paintWindow);
            return NO;
        }
        if ([cw.effect respondsToSelector:@selector(playsEveryFrame)] && [cw.effect playsEveryFrame]) {
            // A stall (the client flooding requests as it shows a window)
            // postpones the rest of the effect instead of skipping frames.
            if (cw.lastEffectPaint == 0) {
                // The clock starts with the first frame that is painted, which
                // can be later than the effect was asked for.
                cw.animationStart = now;
            } else if (now - cw.lastEffectPaint > URSEffectMaxFrameGap) {
                cw.animationStart += now - cw.lastEffectPaint - URSEffectMaxFrameGap;
            }
            cw.lastEffectPaint = now;
        }
        double t = (now - cw.animationStart) / cw.animationDuration;
        if (t >= 1.0) {
            id<URSWindowEffect> ended = cw.effect;
            [self finishAnimationForWindow:cw];
            animating = NO;
            if ([ended respondsToSelector:@selector(holdsFinalFrame)] && [ended holdsFinalFrame]) {
                cw.heldEffect = ended;
            }
        } else if (![cw.effect respondsToSelector:@selector(getProjection:atProgress:windowSize:)]) {
            NSRect paint = [cw.effect paintRectAtProgress:t
                                            forWindowRect:NSMakeRect(screenX, screenY, destW, destH)];
            destX = NSMinX(paint);
            destY = NSMinY(paint);
            destW = NSWidth(paint);
            destH = NSHeight(paint);
        }
    } else if (animating && FnCheckXCBRectIsValid(cw.animationStartRect) &&
        FnCheckXCBRectIsValid(cw.animationEndRect) && cw.animationDuration > 0.0) {
        double t = (now - cw.animationStart) / cw.animationDuration;
        t = URSClampDouble(t, 0.0, 1.0);
        BOOL wasMinimize = cw.animatingMinimize;
        BOOL isShrink = cw.animatingShrink;

        // Determine ease curve per PRD:
        // - Minimize: smoothstep f(t)=t²(3-2t)               — symmetric ease-in-out
        // - Everything else (birth, restore, maximize, shrink/unmaximize):
        //   cubic ease-out f(t)=1-(1-t)^3.  Shrink is the exact reverse of
        //   maximize, so it shares maximize's curve.
        double ease;
        if (wasMinimize) {
            ease = URSEaseSmooth(t);
        } else {
            ease = URSEaseOutCubic(t);
        }

        // Log the first frame of animation to help debugging (not spammy)
        //if (t < 0.02) {
            //NSLog(@"[Compositor] Animation started for window %u startRect={%d,%d,%hu,%hu} endRect={%d,%d,%hu,%hu} duration=%.2f isBirth=%d",
                  //cw.windowId,
                  //(int)cw.animationStartRect.position.x, (int)cw.animationStartRect.position.y, cw.animationStartRect.size.width, cw.animationStartRect.size.height,
                  //(int)cw.animationEndRect.position.x, (int)cw.animationEndRect.position.y, cw.animationEndRect.size.width, cw.animationEndRect.size.height,
                  //cw.animationDuration, (int)isBirthAnimation);
        //}

        double startW = fmax(1.0, (double)cw.animationStartRect.size.width);
        double startH = fmax(1.0, (double)cw.animationStartRect.size.height);
        double endW = fmax(1.0, (double)cw.animationEndRect.size.width);
        double endH = fmax(1.0, (double)cw.animationEndRect.size.height);

        double startCenterX = cw.animationStartRect.position.x + (startW * 0.5);
        double endCenterX = cw.animationEndRect.position.x + (endW * 0.5);
        double currentCenterX = startCenterX + (endCenterX - startCenterX) * ease;

        double startBottom = cw.animationStartRect.position.y + startH;
        double endBottom = cw.animationEndRect.position.y + endH;
        double currentBottom = startBottom + (endBottom - startBottom) * ease;

        double currentW, currentH;

        if (isShrink) {
            // Shrink (unmaximize) is the exact reverse of maximize: move the
            // rect linearly from start (maximized) to end (restored) so it
            // lands precisely on the target.  Using the aspect-preserving
            // scale below would stop at the wrong size whenever the maximized
            // and restored rects have different aspects, then snap/jump to the
            // final rect when the animation ends.
            currentW = startW + (endW - startW) * ease;
            currentH = startH + (endH - startH) * ease;
        } else {
            // Always preserve the aspect ratio of the actual WINDOW throughout
            // the animation, regardless of the source rect (icon, or the
            // _WINDOW_BIRTH_ANIMATION atom rect, which may have any aspect).
            // For opens (birth/restore) the window is the end rect; for minimize
            // the window is the start rect.  Using max(start,end) per axis
            // would distort the shape whenever the source rect is larger than
            // the window in one dimension.
            double naturalW, naturalH;
            if (wasMinimize || cw.closeAnimating) {
                // Minimize AND close shrink FROM the window's natural size
                // (the start rect) down to the icon.  Close is the exact
                // reverse of birth: using end as natural would render the
                // window at icon size from the very first frame, which reads
                // as an instant vanish.
                naturalW = startW;
                naturalH = startH;
            } else {
                naturalW = endW;
                naturalH = endH;
            }
            double rawW = startW + (endW - startW) * ease;
            double rawH = startH + (endH - startH) * ease;
            double scaleFromNaturalW = rawW / naturalW;
            double scaleFromNaturalH = rawH / naturalH;
            // Always scale the picture uniformly, preserving the window's
            // natural aspect, and never exceed the window's own size.  For
            // opens (birth, maximize) this makes the window grow to fill; for
            // minimize it makes the window close in on the icon.
            double uniformScale = fmin(scaleFromNaturalW, scaleFromNaturalH);
            uniformScale = fmax(0.01, uniformScale);   // never smaller than 1%
            uniformScale = fmin(1.0, uniformScale);    // never larger than the window

            currentW = naturalW * uniformScale;
            currentH = naturalH * uniformScale;
        }

        destW = fmax(1.0, currentW);
        destH = fmax(1.0, currentH);
        destX = currentCenterX - (destW * 0.5);
        destY = currentBottom - destH;

        if (t >= 1.0 && wasMinimize) {
            [self finishAnimationForWindow:cw];
            return NO;
        }

        if (t >= 1.0) {
            [self settleGeometryAfterAnimation:cw];
            animating = NO;
            destX = cw.x;
            destY = cw.y;
            destW = fmax(1.0, (double)cw.width);
            destH = fmax(1.0, (double)cw.height);
        }
    }
    
#if 1
    // Keep shadows visible during live resize by reusing the existing shadow.
    // Recreate (or create) only when resize is not active to avoid heavy uploads per motion step.
    if (self.argbFormat != XCB_NONE && !cw.overrideRedirect) {
        uint16_t expectedShadowWidth = cw.width + 2 * cw.borderWidth + self.gaussianSize;
        uint16_t expectedShadowHeight = cw.height + 2 * cw.borderWidth + self.gaussianSize;
        BOOL shadowSizeStale = (cw.shadowPicture != XCB_NONE) &&
                               (cw.shadowWidth != expectedShadowWidth ||
                                cw.shadowHeight != expectedShadowHeight);

        if (![self.connection resizeState] && shadowSizeStale) {
            // Damaged while the old shadow is still the current one: its ring
            // can be larger than the replacement, and the leftover fringe is
            // outside the extents windowExtentsRect: reports after the swap.
            [self damageWindowArea:cw];
            [self discardShadowForWindow:cw];
        }

        if (cw.shadowPicture == XCB_NONE && ![self.connection resizeState]) {
            [self createShadowForWindow:cw];
            // The ring lies outside every client draw, so no damage delta
            // will ever describe it.  paintAll: paints the strips only where
            // freshRegion reaches and the present only stages what was
            // damaged, so without this the new shadow shows up partially -
            // or never reaches the screen at all.
            // Only when there is a shadow to show.  A window that has none,
            // like the Dock, was damaged here on every paint, and each paint's
            // completion started the next one: the compositor repainted and
            // presented continuously for nothing.  A window whose background
            // is still undecided (it is probed once it has been painted, see
            // createShadowForWindow:) gets its shadow on the paint that its
            // first damage event starts anyway.
            if (cw.shadowPicture != XCB_NONE) {
                [self damageWindowArea:cw];
            }
        }
    }
#endif

    [self ensurePictureOfWindow:cw];

    BOOL isMenuApp = URSWindowLooksLikeMenuBar(cw.y, cw.width, cw.height,
                                               self.screenWidth);
    BOOL skipShadow = [self.shadowOverrides skipsShadowForWindow:cw.windowId] || isMenuApp;

    if (animating && cw.deformation && cw.picture != XCB_NONE) {
        xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, clipRegion, 0, 0);
        [self compositeDeformedWindow:cw
                           withShadow:cw.shadowPicture != XCB_NONE && !skipShadow && cw.pictureValid];
        URS_PROFILE_END(paintWindow);
        return YES;
    }

    // A window turned in depth, while turning or left turned over.  While it
    // turns its shadow turns with it; once held (at rest, e.g. on its back)
    // it lies where the window is, so the ordinary shadow below fits.
    // A presentation (Alt-Tab, the overview, Show Desktop) shows the side the
    // user was looking at, scaled into its rect like every other window: a
    // window flying as its front would show a picture that was not on the
    // screen.  A turn still running when the presentation takes the window
    // shows where it will come to rest (its clock runs on and ends after the
    // presentation); a turn back to the front holds nothing and shows the
    // front.
    id<URSWindowEffect> turning = animating ? cw.effect : cw.heldEffect;
    if (presented) {
        turning = !cw.animating ? cw.heldEffect
            : ([cw.effect respondsToSelector:@selector(holdsFinalFrame)] && [cw.effect holdsFinalFrame]
                   ? cw.effect : nil);
    }
    BOOL turned = cw.picture != XCB_NONE &&
        [turning respondsToSelector:@selector(getProjection:atProgress:windowSize:)];
    if (turned) {
        double t = animating ? URSClampDouble((now - cw.animationStart) / cw.animationDuration, 0.0, 1.0)
                             : 1.0;
        NSSize windowSize = NSMakeSize((double)cw.width + 2.0 * cw.borderWidth,
                                       (double)cw.height + 2.0 * cw.borderWidth);
        URSWindowProjection projection;
        if ([turning getProjection:&projection atProgress:t windowSize:windowSize] &&
            (!presented || URSWindowProjectionScaledToSize(&projection, windowSize,
                                                          NSMakeSize(floor(URSClampDouble(destW, 1.0, 65535.0)),
                                                                     floor(URSClampDouble(destH, 1.0, 65535.0)))))) {
            [self paintProjectedWindow:cw
                            projection:&projection
                                origin:NSMakePoint(llround(destX), llround(destY))
                               opacity:opacity
                            withShadow:animating && cw.shadowPicture != XCB_NONE && !skipShadow &&
                                       cw.pictureValid
                                  clip:clipRegion];
        }
        if (animating) {
            URS_PROFILE_END(paintWindow);
            return YES;
        }
    }

    BOOL composited = turned;
    if (cw.picture != XCB_NONE && !turned) {
        composited = YES;
        int16_t destXInt = (int16_t)llround(destX);
        int16_t destYInt = (int16_t)llround(destY);
        uint16_t destWInt = (uint16_t)URSClampDouble(destW, 1.0, 65535.0);
        uint16_t destHInt = (uint16_t)URSClampDouble(destH, 1.0, 65535.0);

        xcb_render_picture_t alphaMask = XCB_NONE;

        if (animating || presented) {
            double t = URSClampDouble((now - cw.animationStart) / cw.animationDuration, 0.0, 1.0);
            double srcW = fmax(1.0, (double)cw.width + (2.0 * (double)cw.borderWidth));
            double srcH = fmax(1.0, (double)cw.height + (2.0 * (double)cw.borderWidth));
            double sx = srcW / (double)destWInt;
            double sy = srcH / (double)destHInt;

            double alpha = 1.0;
            if (animating && cw.animatingFade) {
                if (cw.animatingMinimize || cw.closeAnimating) {
                    // Minimize/close: fade OUT (start opaque, end transparent).
                    // Close must fade out, not in like birth, or the window
                    // begins fully transparent and reads as an instant vanish.
                    alpha = 1.0 - (t * t);
                } else {
                    // Window-open animation (map/birth): fade IN from fully
                    // transparent.  A cubic ease-out makes the window opaque
                    // much sooner than the quadratic curve, so it reads as a
                    // quick materialization rather than a lingering ghost.
                    double oneMinusT = 1.0 - t;
                    alpha = 1.0 - (oneMinusT * oneMinusT * oneMinusT);
                }
                alpha = URSClampDouble(alpha, 0.0, 1.0);
            }

            xcb_render_transform_t transform = URSIdentityTransform();
            transform.matrix11 = (xcb_render_fixed_t)(sx * 65536.0);
            transform.matrix22 = (xcb_render_fixed_t)(sy * 65536.0);
            xcb_render_set_picture_transform(conn, cw.picture, transform);

            if (animating && cw.animatingFade && alpha < 0.999 && self.argbFormat != XCB_NONE) {
                alphaMask = [self createSolidPicture:0.0 g:0.0 b:0.0 a:alpha * opacity];
            }
        }

        // Persistent opacity (hover-peek): keep the window translucent even
        // when no animation is running.  Skipped for close-animation snapshots
        // (they are frozen and never peeked).
        if (alphaMask == XCB_NONE && opacity < 0.999 && !cw.closeAnimating &&
            self.argbFormat != XCB_NONE)
        {
            alphaMask = [self createSolidPicture:0.0 g:0.0 b:0.0 a:opacity];
        }

        // A window with an outline of its own shows only what the outline
        // encloses, with smooth edges.  The mask is made for the window's
        // size; scaled along when the picture is (animations).
        uint16_t naturalW = cw.width + 2 * cw.borderWidth;
        uint16_t naturalH = cw.height + 2 * cw.borderWidth;
        xcb_render_picture_t outline = [self outlineMaskForWindow:cw
                                                            width:naturalW
                                                           height:naturalH];
        xcb_render_picture_t paintMask = alphaMask;
        xcb_render_picture_t combinedMask = XCB_NONE;
        if (outline != XCB_NONE && alphaMask != XCB_NONE) {
            // Faded and outlined: the outline times the fade
            xcb_pixmap_t combinedPixmap = xcb_generate_id(conn);
            xcb_create_pixmap(conn, 8, combinedPixmap, self.rootWindow, naturalW, naturalH);
            combinedMask = xcb_generate_id(conn);
            xcb_render_create_picture(conn, combinedMask, combinedPixmap, self.a8Format, 0, NULL);
            xcb_free_pixmap(conn, combinedPixmap);
            xcb_render_composite(conn, XCB_RENDER_PICT_OP_SRC, outline, alphaMask,
                                 combinedMask, 0, 0, 0, 0, 0, 0, naturalW, naturalH);
            paintMask = combinedMask;
        } else if (outline != XCB_NONE) {
            paintMask = outline;
        }
        BOOL maskTransformed = NO;
        if (outline != XCB_NONE && (animating || presented)) {
            xcb_render_transform_t maskTransform = URSIdentityTransform();
            maskTransform.matrix11 = (xcb_render_fixed_t)((double)naturalW / destWInt * 65536.0);
            maskTransform.matrix22 = (xcb_render_fixed_t)((double)naturalH / destHInt * 65536.0);
            xcb_render_set_picture_transform(conn, paintMask, maskTransform);
            maskTransformed = YES;
        }

        // Paint the window - IncludeInferiors captures all child content
        // (titlebar, buttons, client content, etc.)
        if (paintMask == outline && outline != XCB_NONE && !maskTransformed
            && self.currentWindowClip != XCB_NONE) {
            // Only the edge needs the mask: the fully covered inside is
            // copied as for any other window
            xcb_xfixes_region_t inside = xcb_generate_id(conn);
            xcb_xfixes_create_region(conn, inside, 0, NULL);
            xcb_xfixes_intersect_region(conn, cw.outlineInterior, self.currentWindowClip, inside);
            xcb_xfixes_region_t edge = xcb_generate_id(conn);
            xcb_xfixes_create_region(conn, edge, 0, NULL);
            xcb_xfixes_subtract_region(conn, self.currentWindowClip, inside, edge);

            xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, inside,
                                               self.currentWindowClipX, self.currentWindowClipY);
            xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER, cw.picture, XCB_NONE,
                                 self.rootBuffer, 0, 0, 0, 0,
                                 destXInt, destYInt, destWInt, destHInt);
            xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, edge,
                                               self.currentWindowClipX, self.currentWindowClipY);
            xcb_render_composite(conn, XCB_RENDER_PICT_OP_OVER, cw.picture, outline,
                                 self.rootBuffer, 0, 0, 0, 0,
                                 destXInt, destYInt, destWInt, destHInt);
            xcb_xfixes_set_picture_clip_region(conn, self.rootBuffer, self.currentWindowClip,
                                               self.currentWindowClipX, self.currentWindowClipY);
            xcb_xfixes_destroy_region(conn, inside);
            xcb_xfixes_destroy_region(conn, edge);
        } else {
            xcb_render_composite(conn,
                                XCB_RENDER_PICT_OP_OVER,
                                cw.picture,
                                paintMask,
                                self.rootBuffer,
                                0, 0,
                                0, 0,
                                destXInt, destYInt,
                                destWInt,
                                destHInt);
        }

        if (maskTransformed) {
            xcb_render_set_picture_transform(conn, paintMask, URSIdentityTransform());
        }
        if (combinedMask != XCB_NONE) {
            xcb_render_free_picture(conn, combinedMask);
        }

        if (animating || presented) {
            xcb_render_transform_t reset = URSIdentityTransform();
            xcb_render_set_picture_transform(conn, cw.picture, reset);
        }

        if (alphaMask != XCB_NONE) {
            xcb_render_free_picture(conn, alphaMask);
        }
    }

#if 1
    // Render shadow AFTER window content in 4 strips (top, bottom, left, right)
    // that surround the window rectangle. This never paints shadow pixels behind
    // the window and avoids any temporary picture allocation.
    // A window playing an effect or shown elsewhere keeps its shadow: it
    // vanishing would read as a blink.
    BOOL playingEffect = animating && cw.effect != nil;
    BOOL repositioned = playingEffect || presented;
    if (cw.shadowPicture != XCB_NONE && (!animating || playingEffect) && !skipShadow && !cw.liveMiniature && cw.picture != XCB_NONE && cw.pictureValid) {
        // The composite above ran under a clip to the window's full rect.
        // The shadow strips are semi-transparent and must ONLY be composited
        // over pixels that are fresh this cycle (background fill or a lower
        // window's opaque composite).  Restrict them to the fresh region
        // passed in - painting them over their own stale pixels from the
        // previous frame darkens the shadow every cycle.  The picture must be
        // valid (created from the window drawable) rather than merely damaged:
        // windows adopted at startup or with static content never receive a
        // DamageNotify, so cw.damaged stays NO and their shadow would never be
        // painted.
        [self paintShadowForWindow:cw
                            inRect:NSMakeRect(destX, destY, destW, destH)
                            scaled:[self.connection resizeState] || repositioned
                        clipRegion:clipRegion];
    }
#endif

    // No need to recursively paint children - IncludeInferiors handles that
    URS_PROFILE_END(paintWindow);
    return composited;
}

// Note: Child window painting is handled automatically by IncludeInferiors
// No need for explicit recursive painting

// OPTIMIZATION: Lazy picture creation - only create when first painting
// NOTE: The underlying NameWindowPixmap is automatically updated by X server on damage
// so we only need to recreate when pictureValid is false (size change, etc.)
- (void)ensurePictureOfWindow:(URSCompositeWindow *)cw {
    if ((!cw.pictureValid || cw.needsPictureCreation) && !cw.closeAnimating) {
        if (cw.picture != XCB_NONE) {
            xcb_render_free_picture([self.connection connection], cw.picture);
            cw.picture = XCB_NONE;
        }
        cw.picture = [self getWindowPicture:cw];
        if (cw.picture != XCB_NONE) {
            cw.pictureValid = YES;
            cw.needsPictureCreation = NO;
        }
    }
}

/* Freeze the window's current content (frame + client, via IncludeInferiors)
 * into a fresh pixmap so a close animation can keep painting it after the app
 * unmaps the client.  The picture created by getWindowPicture: is a live view
 * of the frame drawable - once the client child unmaps, that picture loses the
 * client content and the animation would render an empty frame.  Sets
 * snapshotPixmap (freed in freeWindowData:) and replaces cw.picture with a
 * picture on the snapshot. */
- (void)captureCloseSnapshotForWindow:(URSCompositeWindow *)cw {
    xcb_connection_t *conn = [self.connection connection];
    if (!cw || cw.windowId == XCB_NONE || cw.depth == 0) {
        return;
    }

    uint16_t snapW = cw.width + 2 * cw.borderWidth;
    uint16_t snapH = cw.height + 2 * cw.borderWidth;
    if (snapW == 0 || snapH == 0) {
        return;
    }

    xcb_render_pictformat_t format = [self findVisualFormat:cw.visual];
    if (format == XCB_NONE) {
        format = [self findFormatForDepth:cw.depth];
    }
    if (format == XCB_NONE) {
        return;
    }

    // Free any previous snapshot (a recycled frame must not leak the old pixmap).
    if (cw.snapshotPixmap != XCB_NONE) {
        xcb_free_pixmap(conn, cw.snapshotPixmap);
        cw.snapshotPixmap = XCB_NONE;
    }

    cw.snapshotPixmap = xcb_generate_id(conn);
    xcb_create_pixmap(conn, cw.depth, cw.snapshotPixmap, self.rootWindow, snapW, snapH);

    // Composite the live window content (children included via IncludeInferiors)
    // into the snapshot pixmap, then draw that onto the snapshot picture.  A
    // plain copy_area from the frame drawable would only copy the frame's own
    // pixels, omitting the client and titlebar children.
    xcb_render_picture_t snapshotPicture = xcb_generate_id(conn);
    xcb_render_create_picture(conn, snapshotPicture, cw.snapshotPixmap, format, 0, NULL);

    xcb_render_picture_t livePicture = [self getWindowPicture:cw];
    if (livePicture == XCB_NONE) {
        xcb_render_free_picture(conn, snapshotPicture);
        xcb_free_pixmap(conn, cw.snapshotPixmap);
        cw.snapshotPixmap = XCB_NONE;
        return;
    }

    xcb_render_composite(conn, XCB_RENDER_PICT_OP_SRC,
                         livePicture, XCB_NONE, snapshotPicture,
                         0, 0, 0, 0, 0, 0,
                         snapW, snapH);
    xcb_render_free_picture(conn, livePicture);
    xcb_render_free_picture(conn, snapshotPicture);

    // Replace the live picture with one on the frozen snapshot.
    if (cw.picture != XCB_NONE) {
        xcb_render_free_picture(conn, cw.picture);
        cw.picture = XCB_NONE;
    }
    cw.picture = xcb_generate_id(conn);
    uint32_t pa_mask = XCB_RENDER_CP_SUBWINDOW_MODE;
    uint32_t pa_values[] = { XCB_SUBWINDOW_MODE_INCLUDE_INFERIORS };
    xcb_render_create_picture(conn, cw.picture, cw.snapshotPixmap, format, pa_mask, pa_values);
    const char *filter = "good";
    xcb_render_set_picture_filter(conn, cw.picture, strlen(filter), filter, 0, NULL);
    cw.pictureValid = YES;
    cw.needsPictureCreation = NO;
}

- (xcb_render_picture_t)getWindowPicture:(URSCompositeWindow *)cw {
    xcb_connection_t *conn = [self.connection connection];

    // Use the window drawable directly instead of the NameWindowPixmap.
    // For manually-redirected windows the window drawable IS the live backing
    // pixmap — reading from it at composite time always yields the latest
    // content.  The NameWindowPixmap may be a static snapshot that goes stale
    // and produces half-height artifacts when sub-regions are redrawn.
    xcb_drawable_t draw = cw.windowId;
    if (cw.keepsContentAfterUnmap) {
        // Named while mapped, the pixmap is the live backing pixmap, so the
        // picture shows every redraw; renamed whenever the picture is remade
        // (map, resize), which is when the server swaps the backing pixmap.
        if (cw.namedPixmap != XCB_NONE) {
            xcb_free_pixmap(conn, cw.namedPixmap);
        }
        cw.namedPixmap = xcb_generate_id(conn);
        xcb_composite_name_window_pixmap(conn, cw.windowId, cw.namedPixmap);
        draw = cw.namedPixmap;
    }

    // Find appropriate format for this window's visual
    xcb_render_pictformat_t format = [self findVisualFormat:cw.visual];
    if (format == XCB_NONE) {
        // Fall back to depth-based format
        format = [self findFormatForDepth:cw.depth];
    }
    if (format == XCB_NONE) {
        NSLog(@"[CompositingManager] No format for visual %d depth %d", cw.visual, cw.depth);
        return XCB_NONE;
    }
    
    // Create picture with IncludeInferiors
    // This ensures child window content (like titlebar decorations) is captured
    xcb_render_picture_t picture = xcb_generate_id(conn);
    uint32_t pa_mask = XCB_RENDER_CP_SUBWINDOW_MODE;
    uint32_t pa_values[] = { XCB_SUBWINDOW_MODE_INCLUDE_INFERIORS };
    xcb_render_create_picture(conn, picture, draw, format, pa_mask, pa_values);

    // BEST PRACTICE: Set picture filter to 'good' or 'bilinear' for smooth scaling
    // especially during minimize/restore animations
    const char *filter = "good";
    xcb_render_set_picture_filter(conn, picture, strlen(filter), filter, 0, NULL);

    return picture;
}

- (xcb_render_pictformat_t)findVisualFormat:(xcb_visualid_t)visual {
    // OPTIMIZATION: Use cached visual-to-format mapping (built during init)
    NSNumber *cachedFormat = self.visualFormatCache[@(visual)];
    if (cachedFormat) {
        return [cachedFormat unsignedIntValue];
    }
    
    // Fallback: query server if not in cache (should rarely happen)
    xcb_connection_t *conn = [self.connection connection];
    
    xcb_render_query_pict_formats_cookie_t formats_cookie = 
        xcb_render_query_pict_formats(conn);
    xcb_render_query_pict_formats_reply_t *formats_reply = 
        xcb_render_query_pict_formats_reply(conn, formats_cookie, NULL);
    
    if (!formats_reply) {
        return XCB_NONE;
    }
    
    xcb_render_pictformat_t format = XCB_NONE;
    
    // Iterate through screens to find the matching visual
    xcb_render_pictscreen_iterator_t screen_iter = 
        xcb_render_query_pict_formats_screens_iterator(formats_reply);
    
    for (; screen_iter.rem; xcb_render_pictscreen_next(&screen_iter)) {
        xcb_render_pictdepth_iterator_t depth_iter = 
            xcb_render_pictscreen_depths_iterator(screen_iter.data);
        
        for (; depth_iter.rem; xcb_render_pictdepth_next(&depth_iter)) {
            xcb_render_pictvisual_iterator_t visual_iter = 
                xcb_render_pictdepth_visuals_iterator(depth_iter.data);
            
            for (; visual_iter.rem; xcb_render_pictvisual_next(&visual_iter)) {
                if (visual_iter.data->visual == visual) {
                    format = visual_iter.data->format;
                    // Cache it for future lookups
                    self.visualFormatCache[@(visual)] = @(format);
                    break;
                }
            }
            if (format != XCB_NONE) break;
        }
        if (format != XCB_NONE) break;
    }
    
    free(formats_reply);
    return format;
}

- (xcb_render_pictformat_t)findFormatForDepth:(uint8_t)depth {
    // OPTIMIZATION: Use cached depth-to-format mapping (built during init)
    NSNumber *cachedFormat = self.depthFormatCache[@(depth)];
    if (cachedFormat) {
        return [cachedFormat unsignedIntValue];
    }
    
    // Fallback: query server if not in cache
    xcb_connection_t *conn = [self.connection connection];
    
    xcb_render_query_pict_formats_cookie_t formats_cookie = 
        xcb_render_query_pict_formats(conn);
    xcb_render_query_pict_formats_reply_t *formats_reply = 
        xcb_render_query_pict_formats_reply(conn, formats_cookie, NULL);
    
    if (!formats_reply) {
        return XCB_NONE;
    }
    
    xcb_render_pictformat_t format = XCB_NONE;
    xcb_render_pictforminfo_iterator_t iter = 
        xcb_render_query_pict_formats_formats_iterator(formats_reply);
    
    for (; iter.rem; xcb_render_pictforminfo_next(&iter)) {
        if (iter.data->depth == depth) {
            format = iter.data->id;
            // Cache it for future lookups
            self.depthFormatCache[@(depth)] = @(format);
            break;
        }
    }
    
    free(formats_reply);
    return format;
}

- (uint8_t)damageEventBase {
    return _damageEventBase;
}

- (uint8_t)shapeEventBase {
    return _shapeEventBase;
}

/* The part of the window its bounding shape shows, relative to the
 * window's outer top left corner; for an unshaped window its whole
 * rectangle.  Independent of where the window is, it is fetched again only
 * when the window's size or shape changes. */
- (xcb_xfixes_region_t)shapeRegionForWindow:(URSCompositeWindow *)cw {
    if (self.shapeEventBase == 0) {
        return XCB_NONE;
    }

    xcb_connection_t *conn = [self.connection connection];
    uint16_t w = cw.width + 2 * cw.borderWidth;
    uint16_t h = cw.height + 2 * cw.borderWidth;

    if (cw.borderSize != XCB_NONE
        && (cw.borderSizeWidth != w || cw.borderSizeHeight != h)) {
        xcb_xfixes_destroy_region(conn, cw.borderSize);
        cw.borderSize = XCB_NONE;
    }
    if (cw.borderSize == XCB_NONE) {
        xcb_xfixes_region_t region = xcb_generate_id(conn);

        xcb_xfixes_create_region_from_window(conn, region, cw.windowId,
                                             XCB_SHAPE_SK_BOUNDING);
        /* Fetched relative to the inside of the window's border. */
        xcb_xfixes_translate_region(conn, region, cw.borderWidth, cw.borderWidth);
        cw.borderSize = region;
        cw.borderSizeWidth = w;
        cw.borderSizeHeight = h;
    }
    return cw.borderSize;
}

- (void)handleShapeNotify:(xcb_window_t)windowId {
    URSCompositeWindow *cw = [self findCWindow:windowId];
    if (!cw) {
        return;
    }

    xcb_connection_t *conn = [self.connection connection];
    if (cw.borderSize != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, cw.borderSize);
        cw.borderSize = XCB_NONE;
    }

    /* What the old shape showed and the new one hides has to be painted
     * over with what lies beneath. */
    xcb_rectangle_t extents = [self windowExtentsRect:cw];
    [self addDamageRects:&extents count:1];
}

- (uint8_t)randrEventBase {
    return _randrEventBase;
}

- (void)handleScreenChange:(xcb_randr_screen_change_notify_event_t *)event {
    [self handleScreenSizeChange:event->width height:event->height];
}

- (void)handleScreenSizeChange:(uint16_t)newW height:(uint16_t)newH {
    if (newW == self.screenWidth && newH == self.screenHeight)
        return;

    NSLog(@"[CompositingManager] Screen size changed: %ux%u -> %ux%u",
          self.screenWidth, self.screenHeight, newW, newH);

    // Update cached compositor dimensions
    self.screenWidth = newW;
    self.screenHeight = newH;

    xcb_connection_t *conn = [self.connection connection];
    if (!conn) return;

    // addDamage: intersects every region against screenRegion, so a stale
    // region would silently drop all damage outside the old screen bounds.
    // Reset it; it is recreated lazily at the new size.
    if (self.screenRegion != XCB_NONE) {
        xcb_xfixes_destroy_region(conn, self.screenRegion);
        self.screenRegion = XCB_NONE;
    }

    [self releaseBackdrop];

    // Recreate the backing pixmap and root buffer at the new size
    if (self.rootPixmap != XCB_NONE) {
        xcb_free_pixmap(conn, self.rootPixmap);
        self.rootPixmap = XCB_NONE;
    }
    if (self.rootBuffer != XCB_NONE) {
        xcb_render_free_picture(conn, self.rootBuffer);
        self.rootBuffer = XCB_NONE;
    }
    if (self.compositingActive) {
        self.rootPixmap = xcb_generate_id(conn);
        xcb_create_pixmap(conn, [[[self.connection screens] firstObject] screen]->root_depth,
                          self.rootPixmap, self.rootWindow,
                          newW, newH);
        self.rootBuffer = xcb_generate_id(conn);
        xcb_render_create_picture(conn, self.rootBuffer, self.rootPixmap,
                                  self.rootFormat, 0, NULL);
    }

    // Recreate output window at the new size
    if (self.outputWindow != XCB_NONE) {
        uint32_t vals[2] = {newW, newH};
        xcb_configure_window(conn, self.outputWindow,
                             XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT,
                             vals);
    }

    // The flip pixmaps have the old size: drop them, the next paint (the full
    // repaint below) makes them again at the new one.
    if (self.presentAvailable) {
        [self destroyPresentChain];
    }

    [self.connection flush];

    // Full screen repaint (compositor-only)
    if (self.compositingActive) {
        [self damageScreen];
        [self scheduleRepair];
    }
}

- (BOOL)handlePresentEvent:(xcb_generic_event_t *)event {
    xcb_ge_generic_event_t *ge = (xcb_ge_generic_event_t *)event;
    if ((event->response_type & ~0x80) != XCB_GE_GENERIC ||
        !self.presentAvailable || ge->extension != self.presentOpcode) {
        return NO;
    }
    if (ge->event_type == XCB_PRESENT_EVENT_COMPLETE_NOTIFY) {
        xcb_present_complete_notify_event_t *complete =
            (xcb_present_complete_notify_event_t *)event;
        if (complete->window == self.outputWindow &&
            complete->kind == XCB_PRESENT_COMPLETE_KIND_PIXMAP) {
            [self.framePacer notePresentationCompleted];
            // Painting right after the refresh samples every client's newest
            // frame and leaves a whole refresh period for the paint.
            if (self.allDamage != XCB_NONE) {
                [self scheduleRepair];
            }
        }
    }
    return YES;
}

#pragma mark - Deactivation & Cleanup

- (void)deactivateCompositing {
    if (!self.compositingActive) {
        return;
    }
    
    //NSLog(@"[CompositingManager] Deactivating compositing...");
    
    @try {
        xcb_connection_t *conn = [self.connection connection];
        
        // Unredirect windows
        xcb_composite_unredirect_subwindows(conn, self.rootWindow,
                                           XCB_COMPOSITE_REDIRECT_MANUAL);
        
        [self cleanup];
        self.compositingActive = NO;
        //NSLog(@"[CompositingManager] Compositing deactivated");
        
    } @catch (NSException *exception) {
        NSLog(@"[CompositingManager] EXCEPTION deactivating: %@", exception.reason);
    }
}

- (void)cleanup {
    @try {
        xcb_connection_t *conn = [self.connection connection];
        
        // Free all window data
        for (NSNumber *key in [self.cwindows allKeys]) {
            URSCompositeWindow *cw = self.cwindows[key];
            [self freeWindowData:cw delete:YES];
        }
        [self.cwindows removeAllObjects];
        [self.inputOnlyWindows removeAllObjects];

        [self.transparencyProbe invalidate];
        self.transparencyProbe = nil;

        [self.compositorSelection releaseSelection];
        self.compositorSelection = nil;
        
        // Free damage regions
        if (self.allDamage != XCB_NONE) {
            xcb_xfixes_destroy_region(conn, self.allDamage);
            self.allDamage = XCB_NONE;
        }
        
        if (self.screenRegion != XCB_NONE) {
            xcb_xfixes_destroy_region(conn, self.screenRegion);
            self.screenRegion = XCB_NONE;
        }
        
        // Free desktop background resources
        if (self.desktopBgPicture != XCB_NONE) {
            xcb_render_free_picture(conn, self.desktopBgPicture);
            self.desktopBgPicture = XCB_NONE;
        }
        if (self.desktopBgPixmap != XCB_NONE) {
            xcb_free_pixmap(conn, self.desktopBgPixmap);
            self.desktopBgPixmap = XCB_NONE;
        }

        // Free shadow resources
        if (self.blackPicture != XCB_NONE) {
            xcb_render_free_picture(conn, self.blackPicture);
            self.blackPicture = XCB_NONE;
        }
        
        if (self.shadowCorner) {
            free(self.shadowCorner);
            self.shadowCorner = NULL;
        }
        
        if (self.shadowTop) {
            free(self.shadowTop);
            self.shadowTop = NULL;
        }
        
        if (self.gaussianMap) {
            free(self.gaussianMap);
            self.gaussianMap = NULL;
        }
        
        [self releaseBackdrop];

        // Free root buffer and picture
        if (self.rootBuffer != XCB_NONE) {
            xcb_render_free_picture(conn, self.rootBuffer);
            self.rootBuffer = XCB_NONE;
        }
        
        if (self.rootPixmap != XCB_NONE) {
            xcb_free_pixmap(conn, self.rootPixmap);
            self.rootPixmap = XCB_NONE;
        }
        
        if (self.rootPicture != XCB_NONE) {
            xcb_render_free_picture(conn, self.rootPicture);
            self.rootPicture = XCB_NONE;
        }
        
        // Destroy output window (child of overlay)
        if (self.outputWindow != XCB_NONE) {
            xcb_destroy_window(conn, self.outputWindow);
            self.outputWindow = XCB_NONE;
        }
        
        // Release overlay window
        if (self.overlayWindow != XCB_NONE) {
            xcb_composite_release_overlay_window(conn, self.rootWindow);
            self.overlayWindow = XCB_NONE;
        }
        
        // Free present extension resources (flip chain)
        [NSObject cancelPreviousPerformRequestsWithTarget:self
                                                 selector:@selector(presentIdleCheck)
                                                   object:nil];
        self.presentIdleArmed = NO;
        [self.framePacer reset];
        [self destroyPresentChain];

        // Invalidate the animation timer to prevent it from continuing
        // to fire after cleanup (e.g. when compositing is deactivated).
        if (self.animationTimer) {
            [self.animationTimer invalidate];
            self.animationTimer = nil;
        }

        [self.connection flush];
        //NSLog(@"[CompositingManager] Cleanup complete");
        
    } @catch (NSException *exception) {
        NSLog(@"[CompositingManager] EXCEPTION during cleanup: %@", exception.reason);
    }
}

- (void)dealloc {
    [self cleanup];
}

#pragma mark - Non-Compositing Zoom Rect Animation

// Class method for non-compositing zoom rect animation
// Uses XOR drawing to show outline rectangles animating from startRect to endRect
+ (void)animateZoomRectsFromRect:(XCBRect)startRect
                          toRect:(XCBRect)endRect
                      connection:(XCBConnection *)connection
                          screen:(xcb_screen_t *)screen
                        duration:(NSTimeInterval)duration {
    if (!connection || !screen) {
        NSLog(@"[ZoomRectAnimation] Invalid connection or screen");
        return;
    }
    
    // Validate rectangles
    if (!FnCheckXCBRectIsValid(startRect) || !FnCheckXCBRectIsValid(endRect)) {
        NSLog(@"[ZoomRectAnimation] Invalid rectangle coordinates");
        return;
    }
    
    xcb_connection_t *conn = [connection connection];
    xcb_window_t root = screen->root;
    
    // Create a graphics context for XOR drawing
    xcb_gcontext_t gc = xcb_generate_id(conn);
    uint32_t mask = XCB_GC_FOREGROUND | XCB_GC_FUNCTION | XCB_GC_SUBWINDOW_MODE | XCB_GC_LINE_WIDTH;
    uint32_t values[4];
    values[0] = screen->white_pixel; // Foreground color (white)
    values[1] = XCB_GX_XOR;          // XOR function for drawing/erasing
    values[2] = XCB_SUBWINDOW_MODE_INCLUDE_INFERIORS; // Draw over child windows
    values[3] = 2;                   // Line width
    
    xcb_create_gc(conn, gc, root, mask, values);
    
    // Animation parameters
    const int numFrames = 12;
    const double frameDuration = duration / numFrames;
    
    // Draw animation frames
    for (int i = 0; i <= numFrames; i++) {
        double progress = (double)i / numFrames;
        
        // Ease-in-out interpolation
        double t = progress < 0.5 
            ? 2.0 * progress * progress 
            : 1.0 - 2.0 * (1.0 - progress) * (1.0 - progress);
        
        // Interpolate rectangle
        XCBRect currentRect;
        currentRect.position.x = startRect.position.x + (endRect.position.x - startRect.position.x) * t;
        currentRect.position.y = startRect.position.y + (endRect.position.y - startRect.position.y) * t;
        currentRect.size.width = startRect.size.width + (endRect.size.width - startRect.size.width) * t;
        currentRect.size.height = startRect.size.height + (endRect.size.height - startRect.size.height) * t;
        
        // Draw rectangle (XOR will automatically erase previous frame)
        xcb_rectangle_t rect;
        rect.x = currentRect.position.x;
        rect.y = currentRect.position.y;
        rect.width = currentRect.size.width;
        rect.height = currentRect.size.height;
        
        xcb_poly_rectangle(conn, root, gc, 1, &rect);
        xcb_flush(conn);
        
        // Don't sleep after last frame
        if (i < numFrames) {
            usleep(frameDuration * 1000000);
        }
        
        // Erase the rectangle for next frame (draw again with XOR)
        xcb_poly_rectangle(conn, root, gc, 1, &rect);
    }
    
    // Clean up
    xcb_free_gc(conn, gc);
    xcb_flush(conn);
}

@end
