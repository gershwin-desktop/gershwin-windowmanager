//
//  XCBWindow.m
//  XCBKit
//
//  Created by alex on 28/04/19.
//  Copyright (c) 2019 alex. All rights reserved.
//

#include <unistd.h>
#include <signal.h>

#import "XCBWindow.h"
#import "XCBConnection.h"
#import "URSInputFocusPolicy.h"
#import "XCBTitleBar.h"
#import <xcb/xcb_aux.h>
#import "ICCCMService.h"
#import "EIcccm.h"
#import "Transformers.h"
#import "TitleBarSettingsService.h"
#import "XCBFrame.h"
#import <AppKit/NSAlert.h>
#import "URSCloseRequestPlan.h"
#import "URSConfigureRequestPolicy.h"

#define BUTTONMASK  (XCB_EVENT_MASK_BUTTON_PRESS | XCB_EVENT_MASK_BUTTON_RELEASE)

/* The frame clips its children and the title bar covers the client, so a client
 * that starts above the content area is shown without its top rows, and X
 * itself keeps the pointer coordinates right.  Every rect of the window
 * manager stays the visible one; only what is sent to X and to the client
 * tells the whole height. */
void XCBConfigureClient(XCBWindow *client, uint16_t mask, const uint32_t *values)
{
    uint32_t v[7];
    unsigned i = 0;
    for (uint16_t bit = 1; bit <= XCB_CONFIG_WINDOW_STACK_MODE; bit <<= 1)
    {
        if (!(mask & bit))
        {
            continue;
        }
        v[i] = values[i];
        if (bit == XCB_CONFIG_WINDOW_Y)
        {
            v[i] -= [client cropTop];
        }
        if (bit == XCB_CONFIG_WINDOW_HEIGHT)
        {
            v[i] += [client cropTop];
        }
        i++;
    }
    xcb_configure_window([[client connection] connection], [client window], mask, v);
}

@implementation XCBWindow
@synthesize cropTop;

@synthesize graphicContextId;
@synthesize windowRect;
@synthesize originalRect;
@synthesize decorated;
@synthesize isCloseButton;
@synthesize isMinimizeButton;
@synthesize isMaximizeButton;
@synthesize oldRect;
@synthesize connection;
@synthesize needDestroy;
@synthesize pixmap;
@synthesize pointerGrabbed;
@synthesize firstRun;
@synthesize allowedActions;
@synthesize canMove;
@synthesize canResize;
@synthesize canMinimize;
@synthesize canMaximizeVert;
@synthesize canMaximizeHorz;
@synthesize canFullscreen;
@synthesize canChangeDesktop;
@synthesize canClose;
@synthesize canShade;
@synthesize canStick;
@synthesize pixmapSize;
@synthesize icons;
@synthesize screen;
@synthesize attributes;
@synthesize cachedWMHints;
@synthesize hasInputHint;
@synthesize cursor;
@synthesize windowClass;
@synthesize windowType;
@synthesize isUtilityPanel;
@synthesize documentEdited;
@synthesize leaderWindow;

@synthesize maximizedHorizontally;
@synthesize maximizedVertically;
@synthesize shape;
@synthesize dPixmap;

/*** _NET_WM_STATE ***/

@synthesize skipTaskBar;
@synthesize skipPager;
@synthesize isAbove;
@synthesize isBelow;
@synthesize shaded;
@synthesize isMaximized;
@synthesize isMinimized;
@synthesize fullScreen;
@synthesize gotAttention;
@synthesize alwaysOnTop;
@synthesize pid;
@synthesize use32BitDepth;
@synthesize argbVisualId;
@synthesize closeTimer;


- (id)initWithXCBWindow:(xcb_window_t)aWindow
          andConnection:(XCBConnection *)aConnection
{
    return [self initWithXCBWindow:aWindow
                  withParentWindow:XCB_NONE
                   withAboveWindow:XCB_NONE
                    withConnection:aConnection];
}

- (id)initWithXCBWindow:(xcb_window_t)aWindow
       withParentWindow:(XCBWindow *)aParent
          andConnection:(XCBConnection *)aConnection
{
    return [self initWithXCBWindow:aWindow
                  withParentWindow:aParent
                   withAboveWindow:XCB_NONE
                    withConnection:aConnection];
}

- (id) initWithXcbWindow:(xcb_window_t)aWindow
        withParentWindow:(XCBWindow*) aParent
           andConnection:(XCBConnection*) aConnection
{
    return [self initWithXCBWindow:aWindow
                  withParentWindow:aParent
                   withAboveWindow:XCB_NONE
                    withConnection:aConnection];
}

- (id)initWithXCBWindow:(xcb_window_t)aWindow
       withParentWindow:(XCBWindow *)aParent
        withAboveWindow:(XCBWindow *)anAbove
         withConnection:(XCBConnection *)aConnection
{
    self = [super init];
    window = aWindow;
    parentWindow = aParent;
    aboveWindow = anAbove;
    isMapped = NO;
    decorated = NO;
    isCloseButton = NO;
    isMinimizeButton = NO;
    isMaximizeButton = NO;
    connection = aConnection;
    needDestroy = NO;
    canMove = NO;
    canResize = NO;
    canMinimize = NO;
    canMaximizeVert = NO;
    canMaximizeHorz = NO;
    canFullscreen = NO;
    canShade = NO;
    canStick = NO;
    canChangeDesktop = NO;
    canClose = NO;

    cachedWMHints = [[NSMutableDictionary alloc] init];
    windowClass = [[NSMutableArray alloc] initWithCapacity:2];

    shape = [[XCBShape alloc] initWithConnection:connection withWinId:window];

    return self;
}

- (xcb_void_cookie_t)createGraphicContextWithMask:(uint32_t)aMask andValues:(uint32_t *)theValues
{
    /* -createPixmap runs again whenever a title bar changes size or depth;
     * the context it made before would otherwise stay with the X server. */
    if (graphicContextId != 0)
        xcb_free_gc([connection connection], graphicContextId);
    graphicContextId = xcb_generate_id([connection connection]);
    xcb_void_cookie_t gcCookie = xcb_create_gc([connection connection],
                                               graphicContextId,
                                               window,
                                               aMask,
                                               theValues);
    return gcCookie;

}

- (void)destroyGraphicsContext
{
    xcb_free_gc([connection connection], graphicContextId);
    graphicContextId = 0;
}

- (void) initCursor
{
    [self initCursorWithPixelSize:0];
}

- (void) initCursorWithPixelSize:(uint32_t)pixelSize
{
    cursor = [[XCBCursor alloc] initWithConnection:connection screen:[self onScreen]
                                         pixelSize:pixelSize];
}

- (void) showLeftPointerCursor
{
    [cursor selectLeftPointerCursor];
    xcb_cursor_t crs = [cursor cursor];
    [self changeAttributes:&crs withMask:XCB_CW_CURSOR checked:NO];
}

- (void) showResizeCursorForPosition:(MousePosition)position
{
    [cursor selectResizeCursorForPosition:position];
    xcb_cursor_t crs = [cursor cursor];
    [self changeAttributes:&crs withMask:XCB_CW_CURSOR checked:NO];
}

- (void)checkNetWMAllowedActions
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
    xcb_atom_t *allowed_actions = NULL;

    xcb_get_property_reply_t *reply = [ewmhService getProperty:[ewmhService EWMHWMAllowedActions]
                                                  propertyType:XCB_ATOM_ATOM
                                                     forWindow:self
                                                        delete:NO
                                                        length:UINT32_MAX];
    if (reply)
        allowed_actions = xcb_get_property_value(reply);

    int allowedActionSize = 0;

    (allowed_actions != NULL) ? (allowedActionSize = reply->length)
                              : (allowedActionSize = 0);

    if (allowedActionSize > 0)
    {
        allowedActions = [[NSMutableArray alloc] initWithCapacity:allowedActionSize];

        for (int i = 0; i < allowedActionSize; i++)
        {
            NSNumber *number = [NSNumber numberWithUnsignedInt:allowed_actions[i]];
            [allowedActions addObject:number];
            number = nil;
        }
    }

    // Free the reply (allowed_actions points into it, so don't free that separately)
    if (reply)
        free(reply);

    if (allowed_actions == NULL)
    {
        canMove = YES;
        canResize = YES;
        canMinimize = YES;
        canMaximizeVert = YES;
        canMaximizeHorz = YES;
        canFullscreen = YES;
        canShade = YES;
        canStick = YES;
        canChangeDesktop = YES;
        canClose = YES;

        ewmhService = nil;
        return;
    }

    XCBAtomService *atomService = [ewmhService atomService];

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionClose]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canClose = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionFullscreen]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canFullscreen = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionChangeDesktop]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canChangeDesktop = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionMaximizeHorz]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canMaximizeHorz = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionMaximizeVert]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canMaximizeVert = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionMinimize]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canMinimize = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionMove]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canMove = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionStick]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canStick = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionShade]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canShade = YES;

    for (int i = 0; i < [allowedActions count]; i++)
        if ([atomService atomFromCachedAtomsWithKey:[ewmhService EWMHWMActionResize]] ==
            [[allowedActions objectAtIndex:i] unsignedIntegerValue])

            canResize = YES;

    ewmhService = nil;
    atomService = nil;
    // reply was already freed above after extracting allowed_actions
}

- (void)createPixmap
{
    pixmap = xcb_generate_id([connection connection]);
    dPixmap = xcb_generate_id([connection connection]);
    //sleep(1);

    // Ensure we have a screen reference (required by xcb_aux helpers)
    if (screen == nil) {
        screen = [self onScreen];
    }

    // Fall back to parent window's screen if still unknown
    if (screen == nil && parentWindow != nil) {
        screen = [parentWindow onScreen];
    }

    // Final fallback: use the first screen from the connection if available
    if (screen == nil) {
        NSArray *scrs = [connection screens];
        if ([scrs count] > 0) {
            screen = [scrs objectAtIndex:0];
        }
    }

    if (screen == nil) {
        NSLog(@"[XCBWindow:createPixmap] Unable to determine screen for window %u - aborting pixmap creation", window);
        return;
    }

    xcb_visualid_t visualId = [[self attributes] visualId];
    // If visualId is 0, fall back to the screen's root visual
    if ((visualId == 0 || visualId == XCB_NONE) && screen != nil) {
        visualId = [screen screen]->root_visual;
    }

    uint32_t mask = XCB_GC_FOREGROUND | XCB_GC_BACKGROUND | XCB_GC_GRAPHICS_EXPOSURES;
    uint32_t values[] = {[screen screen]->white_pixel, [screen screen]->white_pixel, 0};
    [self createGraphicContextWithMask:mask andValues:values];

    /* Use the screen root depth to avoid calling into xcb_aux helpers which can
       crash if the screen structures aren't fully initialised yet for this window. */
    uint8_t depth = 0;
    if ([screen screen] != NULL) {
        depth = [screen screen]->root_depth;
    } else {
        // Last resort: try the first screen from the connection
        NSArray *scrs = [connection screens];
        if ([scrs count] > 0) {
            XCBScreen *first = [scrs objectAtIndex:0];
            if ([first screen] != NULL)
                depth = [first screen]->root_depth;
        }
    }

    if (depth == 0) {
        NSLog(@"[XCBWindow:createPixmap] Unable to determine root depth for window %u - aborting pixmap creation", window);
        return;
    }

    // ARGB support: Use 32-bit depth when compositor mode requires alpha transparency
    // The caller must set use32BitDepth=YES and argbVisualId before calling createPixmap
    xcb_drawable_t drawable = window;
    if (use32BitDepth && argbVisualId != 0) {
        depth = 32;
        // Use the window itself as drawable since it's already 32-bit ARGB
        // The drawable parameter only determines the screen association
    }

    xcb_create_pixmap([connection connection],
                      depth,
                      pixmap,
                      drawable,
                      windowRect.size.width,
                      windowRect.size.height);

    xcb_create_pixmap([connection connection],
                      depth,
                      dPixmap,
                      drawable,
                      windowRect.size.width,
                      windowRect.size.height);

    pixmapSize = XCBMakeSize(windowRect.size.width, windowRect.size.height);

    /*xcb_rectangle_t expose_rectangle = FnFromXCBRectToXcbRectangle(windowRect);

    xcb_rectangle_t rectangles[] = {expose_rectangle};

    xcb_poly_fill_rectangle([connection connection], pixmap, graphicContextId, 1, rectangles);*/

    /*xcb_copy_area([connection connection],
                  window,
                  pixmap,
                  graphicContextId,
                  0,
                  0,
                  0,
                  0,
                  windowRect.size.width,
                  windowRect.size.height);*/

}

- (void) clearArea:(XCBRect)aRect generatesExposure:(BOOL)aValue
{
    xcb_clear_area([connection connection],
                   aValue,
                   window,
                   aRect.position.x,
                   aRect.position.y,
                   aRect.size.width,
                   aRect.size.height);
}

- (void) drawArea:(XCBRect)aRect
{
    // Skip clearArea in compositor mode - transparent pixmap content should not be
    // overwritten by window background. The xcb_copy_area will replace all pixels.
    if (!use32BitDepth) {
        [self clearArea:aRect generatesExposure:NO];
    }
    xcb_copy_area([connection connection],
                  isAbove ? pixmap : dPixmap,
                  window,
                  graphicContextId,
                  aRect.position.x,
                  aRect.position.y,
                  aRect.position.x,
                  aRect.position.y,
                  aRect.size.width,
                  aRect.size.height);
}

- (XCBScreen*) onScreen
{
    NSUInteger size = [[connection screens] count];
    XCBQueryTreeReply *queryTreeReply = [self queryTree];

    if (queryTreeReply == nil || [queryTreeReply message] == BadWindow)
        return nil;
    
    XCBWindow *rootWindow = [queryTreeReply rootWindow];

    for (int i = 0; i < size; i++)
    {
        screen = [[connection screens] objectAtIndex:i];

        if ([[screen rootWindow] window] == [rootWindow window])
        {
            break;
        }
    }

    queryTreeReply = nil;
    rootWindow = nil;
    return screen;
}

- (void)destroyPixmap
{
    if (pixmap != 0)
    {
        xcb_free_pixmap([connection connection], pixmap);
        pixmap = 0;
    }

    if (dPixmap != 0)
    {
        xcb_free_pixmap([connection connection], dPixmap);
        dPixmap = 0;
    }

    pixmapSize = XCBMakeSize(0, 0);
}

- (xcb_window_t)window
{
    return window;
}

- (void)setWindow:(xcb_window_t)aWindow
{
    window = aWindow;
}

- (NSString *)windowIdStringValue
{
    NSString *stringId = [NSString stringWithFormat:@"%u", window];
    return stringId;
}

- (NSString *)title
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];

    NSString *title = [ewmhService utf8StringProperty:[ewmhService EWMHWMVisibleName] forWindow:self];
    if ([title length] == 0)
        title = [ewmhService utf8StringProperty:[ewmhService EWMHWMName] forWindow:self];
    if ([title length] == 0)
        title = [[ICCCMService sharedInstanceWithConnection:connection] getWmNameForWindow:self];

    return title ? title : @"";
}

- (XCBWindow *)parentWindow
{
    return parentWindow;
}

- (XCBWindow *)aboveWindow
{
    return aboveWindow;
}

- (void)setParentWindow:(XCBWindow *)aParent
{
    parentWindow = aParent;
}

- (void)setAboveWindow:(XCBWindow *)anAbove
{
    aboveWindow = anAbove;
}

- (void)setIsMapped:(BOOL)mapped
{
    isMapped = mapped;
}

- (BOOL)isMapped
{
    return isMapped;
}

- (void) updateAttributes
{
    xcb_generic_error_t *error;
    xcb_get_window_attributes_cookie_t cookie = xcb_get_window_attributes([connection connection], window);
    xcb_get_window_attributes_reply_t *attr = xcb_get_window_attributes_reply([connection connection], cookie, &error);

    if (attributes != nil)
        attributes = nil;

    if (error)
    {
        attributes = [[XCBAttributesReply alloc] initWithError:error];
        [attributes description];
        return;
    }

    if (attr == NULL)
    {
        // xcb returned no reply (connection in error state, or window
        // already destroyed). Leave attributes nil; callers handle it.
        return;
    }

    attributes = [[XCBAttributesReply alloc] initWithAttributesReply:attr];
}

- (BOOL) changeAttributes:(uint32_t[])values withMask:(uint32_t)aMask checked:(BOOL)check
{
    BOOL attributesChanged = NO;

    //NSLog(@"Changing attributes for window: %u", window);

    if (check)
    {
        xcb_void_cookie_t cookie = xcb_change_window_attributes_checked([connection connection], window, aMask, values);
        xcb_generic_error_t *error = xcb_request_check([connection connection], cookie);

        if (error != NULL)
        {
            NSLog(@"Unable to change the attributes for window %u with error code: %d", window,
                  error->error_code);
            free(error);
        }
        else
            attributesChanged = YES;
    }
    else
    {
        xcb_change_window_attributes([connection connection], window, aMask, values);
        attributesChanged = YES;
    }

    return attributesChanged;
}

- (XCBQueryTreeReply*) queryTree
{
    XCBQueryTreeReply *queryReply;
    xcb_generic_error_t *error;

    xcb_query_tree_cookie_t cookie = xcb_query_tree([connection connection], window);
    xcb_query_tree_reply_t *reply = xcb_query_tree_reply([connection connection], cookie, &error);

    if (error)
    {
        queryReply = [[XCBQueryTreeReply alloc] initWithError:error];
        [queryReply description];
        return queryReply;
    }
    /* Neither a reply nor an error: nothing can be said about this window. */
    if (reply == NULL)
        return nil;

    queryReply = [[XCBQueryTreeReply alloc] initWithReply:reply andConnection:connection];


    return queryReply;
}

- (uint32_t)windowMask
{
    return windowMask;
}

- (void)setWindowMask:(uint32_t)aMask
{
    windowMask = aMask;
}

- (void)setWindowBorderWidth:(uint32_t)border
{
    uint16_t tempMask = XCB_CONFIG_WINDOW_BORDER_WIDTH;
    uint32_t valueForBorder[1] = {border};

    xcb_configure_window([connection connection], window, tempMask, valueForBorder);
}

- (void)restoreDimensionAndPosition
{
    uint16_t mask = XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT;

    /*** restore to the previous dimension and position of the window ***/

    [self setWindowRect: oldRect];
    [self setOldRect:XCBInvalidRect];

    uint32_t valueList[4] =
            {
                    windowRect.position.x,
                    windowRect.position.y,
                    windowRect.size.width,
                    windowRect.size.height
            };

    xcb_configure_window([connection connection], window, mask, &valueList);

    [self setIsMaximized:NO];

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];

    xcb_atom_t state[1] = {ICCCM_WM_STATE_NORMAL};

    [ewmhService changePropertiesForWindow:self
                                  withMode:XCB_PROP_MODE_REPLACE
                              withProperty:@"WM_STATE"
                                  withType:XCB_ATOM_ATOM
                                withFormat:32
                            withDataLength:1
                                  withData:state];

    /*** what i should set for ewmh? iconifying a window will set _NET_WM_STATE to _HIDDEN as required by EWMH docs, and IconicState for ICCCM.
     The docs are not saying what I should set after restoring a window from iconified for EWMH,
     but the ICCCM says I have to set WM_STATE to NormalState as I do above ****/

    ewmhService = nil;

    return;
}

- (void)maximizeToSize:(XCBSize)aSize andPosition:(XCBPoint)aPosition
{
    uint16_t mask = XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT;


    /*** save previous dimensions and position of the window **/

    [self setOldRect:windowRect];

    /*** redraw and resize the window ***/

    uint32_t valueList[4];

    /*** set the new position and window rect dimension for the frame ***/

    XCBSize newSize = aSize;
    XCBPoint newPoint = XCBMakePoint(aPosition.x, aPosition.y);
    XCBRect newRect = XCBMakeRect(newPoint, newSize);
    [self setWindowRect:newRect];


    valueList[0] = aPosition.x;
    valueList[1] = aPosition.y;
    valueList[2] = aSize.width;
    valueList[3] = aSize.height;

    xcb_configure_window([connection connection], [self window], mask, &valueList);

    isMaximized = YES;
    maximizedVertically = YES;
    maximizedHorizontally = YES;

    return;
}

- (void)minimize
{
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:connection];
    xcb_atom_t changeStateAtom = [atomService atomFromCachedAtomsWithKey:@"WM_CHANGE_STATE"];

    /*** TODO: check if the if the window is already miniaturized ***/

    xcb_client_message_event_t event;

    event.response_type = XCB_CLIENT_MESSAGE;
    event.format = 32;
    event.sequence = 0;
    event.window = window;
    event.type = changeStateAtom;
    event.data.data32[0] = ICCCM_WM_STATE_ICONIC;
    event.data.data32[1] = 0;
    event.data.data32[2] = 0;
    event.data.data32[3] = 0;
    event.data.data32[4] = 0;

    xcb_send_event([connection connection],
                   0,
                   [[screen rootWindow] window],
                   XCB_EVENT_MASK_STRUCTURE_NOTIFY | XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT,
                   (const char *) &event);

    /*** set iconic hints? or normal if not iconized hints? ***/

    atomService = nil;
}

- (void)restoreFromIconified
{
    XCBWindow *rootWindow = [[self onScreen] rootWindow];
    XCBFrame *frame;

    // The window's own rect (windowRect) is preserved through minimize; it is
    // the maximized rect when the window was maximized before minimizing, or
    // the normal rect otherwise.  oldRect is the PRE-maximize rect saved only
    // by maximizeToSize:, so it must not be used here: restoring a maximized
    // window from its icon would shrink it back to the pre-maximize size.
    // Minimize never saves to oldRect, so oldRect may even be invalid.
    if (!FnCheckXCBRectIsValid(windowRect) ||
        windowRect.size.width == 0 || windowRect.size.height == 0) {
        [self setNormalState];
        return;
    }

    if ([[frame parentWindow] window] != [rootWindow window])
    {
        frame = (XCBFrame*)self;
        [connection reparentWindow:frame toWindow:rootWindow position:windowRect.position];
    }

    XCBPoint position = windowRect.position;
    XCBSize size = windowRect.size;

    uint16_t mask = XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT;
    uint32_t valueList[4] = {position.x, position.y, size.width, size.height};

    xcb_configure_window([connection connection], window, mask, &valueList);

    // TODO: ripristinate eventual mask values

    if ([self isKindOfClass:[XCBFrame class]]) //FIXME: ??
    {
        frame = (XCBFrame *) self;

        XCBTitleBar *titleBar = (XCBTitleBar *) [frame childWindowForKey:TitleBar];
        XCBWindow *clientWindow = [frame childWindowForKey:ClientWindow];

        [titleBar setWindowRect:[titleBar windowRect]];
        [clientWindow setWindowRect:[clientWindow windowRect]];
        [connection mapWindow:titleBar];

        [titleBar drawTitleBarComponents];

        [connection mapWindow:clientWindow];

        [clientWindow setNormalState];

        [frame setNormalState];

        titleBar = nil;
        clientWindow = nil;
        frame = nil;
    }

    frame = nil;
    rootWindow = nil;
}

- (void)destroy
{
    xcb_destroy_window([connection connection], window);
    [connection unregisterWindow:self];
    [connection setNeedFlush:YES];
}

- (void)hide
{
    [connection unmapWindow:self];
    [connection setNeedFlush:YES];
}

- (BOOL) close
{
    id<XCBCloseRequestRouting> router = [connection closeRequestRouter];
    if ([router closeRequestTakenOverForClient:self])
    {
        return NO;
    }

    xcb_client_message_event_t event;
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:connection];
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];

    URSCloseRequestAction action =
        [URSCloseRequestPlan actionWithRequestPending:closeTimer != nil
                                           showsSheet:[router clientShowsSheet:self]
                                  acceptsCloseRequest:[icccmService hasProtocol:[icccmService WMDeleteWindow]
                                                                      forWindow:self]
                                      hasCloseHandler:self.closeHandler != nil];
    if (action == URSCloseRequestActionWaitForUser)
    {
        // The client is asking the user whether to close; a pending watch
        // would offer force quit while the user is still reading the sheet.
        [self cancelCloseTimer];
        return NO;
    }
    if (action == URSCloseRequestActionOfferForceQuit)
    {
        // The first request was ignored.
        [self cancelCloseTimer];
        [self closeTimerFired:nil];
        return YES;
    }

    if (action == URSCloseRequestActionRunHandler)
    {
        self.closeHandler();
    }
    else if (action == URSCloseRequestActionAskClient)
    {
        event.type = [atomService atomFromCachedAtomsWithKey:[icccmService WMProtocols]];
        event.format = 32;
        event.response_type = XCB_CLIENT_MESSAGE;
        event.window = window;
        event.data.data32[0] = [atomService atomFromCachedAtomsWithKey:[icccmService WMDeleteWindow]];
        event.data.data32[1] = XCB_CURRENT_TIME; // Use server's current time
        event.data.data32[2] = 0;
        event.data.data32[3] = 0;
        event.sequence = 0;

        [connection sendEvent:(const char*) &event toClient:self propagate:NO];
    }

    atomService = nil;
    icccmService = nil;

    // Start a 5-second watchdog timer.  If the window is still alive when it
    // fires we show a force-quit dialog.  Cancelled in handleDestroyNotify:
    // via cancelCloseTimer.
    closeTimer = [NSTimer scheduledTimerWithTimeInterval:5.0
                                                  target:self
                                                selector:@selector(closeTimerFired:)
                                                userInfo:nil
                                                 repeats:NO];
    return YES;
}

- (BOOL) zoomsItself
{
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];
    return [icccmService hasProtocol:[icccmService GNUstepZoomWindow] forWindow:self];
}

- (void) askClientToZoom
{
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:connection];
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];
    xcb_client_message_event_t event;
    memset(&event, 0, sizeof(event));
    event.response_type = XCB_CLIENT_MESSAGE;
    event.format = 32;
    event.window = window;
    event.type = [atomService atomFromCachedAtomsWithKey:[icccmService WMProtocols]];
    event.data.data32[0] = [atomService atomFromCachedAtomsWithKey:[icccmService GNUstepZoomWindow]];
    event.data.data32[1] = XCB_CURRENT_TIME;
    [connection sendEvent:(const char *)&event toClient:self propagate:NO];
}

- (BOOL)supportsCloseRequest
{
    if (self.closeHandler != nil)
    {
        return YES;
    }
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];
    return [icccmService hasProtocol:[icccmService WMDeleteWindow] forWindow:self];
}

- (void)cancelCloseTimer
{
    if (closeTimer != nil)
    {
        [closeTimer invalidate];
        closeTimer = nil;
    }
}

- (void)forceQuit
{
    xcb_kill_client([connection connection], window);
    [connection setNeedFlush:YES];

    if (pid > 0)
    {
        kill(pid, SIGKILL);
    }
}

- (void)closeTimerFired:(NSTimer *)timer
{
    XCBWindow *existingWindow = [connection windowForXCBId:window];
    if (existingWindow != self)
    {
        closeTimer = nil;
        return;
    }

    // Only show the dialog if this window is still the frontmost window.
    // The user might have switched away after clicking close, in which
    // case the close was probably handled and we should not bother them.
    {
        xcb_get_input_focus_cookie_t focCookie = xcb_get_input_focus([connection connection]);
        xcb_get_input_focus_reply_t *focReply = xcb_get_input_focus_reply([connection connection], focCookie, NULL);
        BOOL frontmost = NO;
        if (focReply)
        {
            xcb_window_t fw = focReply->focus;
            frontmost = (fw == window);
            if (!frontmost && [parentWindow isKindOfClass:[XCBFrame class]])
            {
                XCBFrame *frame = (XCBFrame *)parentWindow;
                frontmost = (fw == [frame window]);
                if (!frontmost)
                {
                    XCBTitleBar *tb = (XCBTitleBar *)[frame childWindowForKey:TitleBar];
                    frontmost = (tb != nil && fw == [tb window]);
                }
            }
            free(focReply);
        }
        BOOL showsSheet = [[connection closeRequestRouter] clientShowsSheet:self];
        if (![URSCloseRequestPlan offersForceQuitWithSheet:showsSheet frontmost:frontmost])
        {
            closeTimer = nil;
            return;
        }
    }

    NSString *windowTitle = [self title];
    if ([windowTitle length] == 0)
        windowTitle = [NSString stringWithFormat:@"0x%x", window];

    NSAlert *alert = [[NSAlert alloc] init];
    [alert setMessageText:NSLocalizedString(@"Force Quit Application", nil)];
    NSString *infoText = [NSString stringWithFormat:
        NSLocalizedString(@"The window \"%@\" has not closed.\n"
                          @"Do you want to force quit the application?", nil),
        windowTitle];
    [alert setInformativeText:infoText];
    [alert addButtonWithTitle:NSLocalizedString(@"Force Quit", nil)];
    [alert addButtonWithTitle:NSLocalizedString(@"Wait", nil)];
    [alert setAlertStyle:NSWarningAlertStyle];

    NSInteger result = [alert runModal];

    if (result == NSAlertFirstButtonReturn)
    {
        [self forceQuit];
    }
}

- (void)stackAbove
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
    if ([[self windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]]) {
        return;
    }

    uint32_t values[1] = {XCB_STACK_MODE_ABOVE};
    xcb_configure_window([connection connection], window, XCB_CONFIG_WINDOW_STACK_MODE, &values);

    // Deliberately does NOT touch isAbove/isBelow: those flag the EWMH
    // keep-above / keep-below state and must only change through explicit
    // _NET_WM_STATE handling.  Ordinary raises (click-to-focus, map,
    // unminimize) happen constantly and would otherwise corrupt the state
    // reported to pagers.  Active-look is driven separately via setIsAbove:
    // on titlebars from the focus code.

    [ewmhService updateNetClientList];
    ewmhService = nil;
}

- (void)stackBelow
{
    uint32_t values[1] = {XCB_STACK_MODE_BELOW};
    xcb_configure_window([connection connection], window, XCB_CONFIG_WINDOW_STACK_MODE, &values);

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
    [ewmhService updateNetClientList];
    ewmhService = nil;
}

- (void)grabButton
{
    if (firstRun)
    {
        firstRun = NO;
        return;
    }

    [self ungrabButton];

    xcb_grab_button([connection connection],
                    YES,
                    window,
                    BUTTONMASK,
                    XCB_GRAB_MODE_SYNC,
                    XCB_GRAB_MODE_ASYNC,
                    XCB_NONE,
                    XCB_NONE,
                    XCB_BUTTON_INDEX_1, //for now just grab the left button
                    XCB_MOD_MASK_ANY); // for now any mask.
}

- (void)ungrabButton
{
    xcb_ungrab_button([connection connection], XCB_BUTTON_INDEX_ANY, window, XCB_BUTTON_MASK_ANY);
}

- (BOOL)grabPointer
{
    uint16_t mask = XCB_EVENT_MASK_BUTTON_MOTION | XCB_EVENT_MASK_POINTER_MOTION;
    xcb_grab_pointer_reply_t *reply = xcb_grab_pointer_reply([connection connection],
                                                             xcb_grab_pointer([connection connection],
                                                                              0,
                                                                              window,
                                                                              BUTTONMASK | mask,
                                                                              XCB_GRAB_MODE_ASYNC,
                                                                              XCB_GRAB_MODE_ASYNC,
                                                                              XCB_NONE,
                                                                              XCB_NONE,
                                                                              XCB_CURRENT_TIME), NULL);

    if (!reply || reply->status != XCB_GRAB_STATUS_SUCCESS)
    {
        free(reply);
        return NO;
    }

    pointerGrabbed = YES;
    //NSLog(@"Pointer grabbed");

    free(reply);
    return YES;

}

- (void)ungrabPointer
{
    if (pointerGrabbed)
    {
        xcb_ungrab_pointer([connection connection], XCB_CURRENT_TIME);
        pointerGrabbed = NO;
        //NSLog(@"Pointer ungrabbed");
    }
}

- (void) setInputFocus:(uint8_t)revertTo time:(xcb_timestamp_t)timestamp
{
    xcb_set_input_focus([connection connection], revertTo, window, timestamp);
    [connection flush];
}

- (BOOL) acceptsInputFocus
{
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];

    // Windows the WM never mapped itself (docks, panels) may not have had
    // their hints read yet.
    if ([cachedWMHints count] == 0)
        [self refreshCachedWMHints];
    return URSWindowAcceptsInputFocus(hasInputHint,
        [icccmService hasProtocol:[icccmService WMTakeFocus] forWindow:self]);
}

- (void) focus
{
    xcb_client_message_event_t event;
    XCBAtomService *atomService = [XCBAtomService sharedInstanceWithConnection:connection];
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];

    // CRITICAL SAFETY: Ungrab keyboard once to prevent stuck keyboard focus
    xcb_ungrab_keyboard([connection connection], XCB_CURRENT_TIME);

    // Set expected focus BEFORE calling setInputFocus to prevent race condition
    // with handleFocusIn: processing the FocusIn event before we update _NET_ACTIVE_WINDOW
    [connection setExpectedFocusWindow:window];
    [connection setExpectedFocusTimestamp:[connection currentTime]];

    // ALWAYS set input focus, regardless of hasInputHint
    // This ensures we can type in the window even if hints are incorrect.
    // Stamped with the server's own time: the X server ignores a request
    // older than the last focus change, and the connection's currentTime is
    // the time of the last event that set it (a close button press, a key),
    // older than any focus a client took itself or a closed window reverted
    // since.  The window then showed as active but never got the keys.
    [self setInputFocus:XCB_INPUT_FOCUS_PARENT time:XCB_CURRENT_TIME];

    // Always update _NET_ACTIVE_WINDOW to this window first.  For apps that don't
    // support WM_TAKE_FOCUS (e.g. Chrome, Qt apps) this is the only place that
    // sets the property to the client window — without it Menu.app never sees the
    // correct active window after a titlebar or frame click.
    [ewmhService updateNetActiveWindow:self];

    /*** check for the WMTakeFocus protocol ***/

    if ([icccmService hasProtocol:[icccmService WMTakeFocus] forWindow:self])
    {
        event.type = [atomService atomFromCachedAtomsWithKey:[icccmService WMProtocols]];
        event.format = 32;
        event.response_type = XCB_CLIENT_MESSAGE;
        event.window = window;
        event.data.data32[0] = [atomService atomFromCachedAtomsWithKey:[icccmService WMTakeFocus]];
        event.data.data32[1] = XCB_CURRENT_TIME;
        event.data.data32[2] = 0;
        event.data.data32[3] = 0;
        event.sequence = 0;

        [connection sendEvent:(const char*) &event toClient:self propagate:NO];
    }

    atomService = nil;
    icccmService = nil;
    ewmhService = nil;
}

- (XCBGeometryReply *)geometries
{
    xcb_get_geometry_cookie_t cookie = xcb_get_geometry([connection connection], window);
    xcb_generic_error_t *error;
    xcb_get_geometry_reply_t *pixmapReply;
    xcb_get_geometry_reply_t *reply = xcb_get_geometry_reply([connection connection], cookie, &error);
    XCBGeometryReply *geometry;

    if (reply == NULL)
    {
        //NSLog(@"Reply is NULL");

        if (error)
        {
           geometry = [[XCBGeometryReply alloc] initWithError:(error)];
           [geometry setRect:XCBInvalidRect];
           [geometry description];
        }

        return nil;
    }

    geometry = [[XCBGeometryReply alloc] initWithGeometryReply:reply];

    if (pixmap)
    {
        cookie = xcb_get_geometry([connection connection], pixmap);
        pixmapReply = xcb_get_geometry_reply([connection connection], cookie, &error);

        if (error)
        {
            NSLog(@"Failed to retrieve the pixmap geometries");
            [geometry setPixmapRect:XCBInvalidRect];
        }
        else
        {
            XCBPoint position = XCBMakePoint(pixmapReply->x, pixmapReply->y);
            XCBSize size = XCBMakeSize(pixmapReply->width, pixmapReply->height);
            XCBRect rect = XCBMakeRect(position, size);
            [geometry setPixmapRect:rect];
            free(pixmapReply);

            /** bPixmap is the same of the pixmap. For now don't get it **/
        }
    }

    return geometry;
}

- (void) refreshBorder
{
    //NSLog(@"Refreshing borders");
    uint32_t values[] = {0};
    xcb_configure_window([connection connection], window, XCB_CONFIG_WINDOW_BORDER_WIDTH, values);
}

- (XCBRect)rectFromGeometries
{
    XCBGeometryReply *geo = [self geometries];
    XCBRect rect = [geo rect];
    geo = nil;
    return rect;
}

// The client lives inside the frame, so its stacking requests are carried
// out on the frame; on the client they would only reorder it under its own
// titlebar.  Focus is left alone: a raise request is not an activation.
- (void) applyStackAction:(URSFrameStackAction)action
                ofRequest:(xcb_configure_request_event_t *)anEvent
                  toFrame:(XCBFrame *)frame
{
    switch (action)
    {
        case URSFrameStackNone:
            break;

        case URSFrameStackRaise:
            // The same raise _NET_ACTIVE_WINDOW does, so the Dock, menus and
            // the application's floating panels stay above the window.
            [frame stackAbove];
            [connection restackDockWindowsAbove];
            break;

        case URSFrameStackLowerAmongPeers:
            [connection lowerNormalWindowBeneathAllPeers:frame];
            break;

        case URSFrameStackToBottom:
            [frame stackBelow];
            break;

        case URSFrameStackRelative:
        {
            uint16_t mask = XCB_CONFIG_WINDOW_STACK_MODE;
            uint32_t vals[2];
            unsigned short i = 0;

            if (anEvent->value_mask & XCB_CONFIG_WINDOW_SIBLING)
            {
                // A decorated sibling is a child of its own frame; only that
                // frame is a sibling of ours at the root.
                XCBWindow *sibling = [connection windowForXCBId:anEvent->sibling];
                xcb_window_t siblingId = anEvent->sibling;
                if ([sibling decorated] && [[sibling parentWindow] isKindOfClass:[XCBFrame class]])
                    siblingId = [[sibling parentWindow] window];
                mask |= XCB_CONFIG_WINDOW_SIBLING;
                vals[i++] = siblingId;
            }
            vals[i++] = anEvent->stack_mode;
            xcb_configure_window([connection connection], [frame window], mask, vals);
            [connection restackDockWindowsAbove];
            break;
        }
    }
}

- (void) configureForEvent:(xcb_configure_request_event_t *)anEvent
{
    uint16_t config_frame_mask = 0;
    uint16_t config_win_mask = 0;
    uint16_t config_title_mask = 0;
    uint32_t config_frame_vals[7];
    uint32_t config_win_vals[7];
    uint32_t config_title_vals[7];
    unsigned short frame_i = 0;
    unsigned short win_i = 0;
    unsigned short title_i = 0;

    XCBFrame *frame = (XCBFrame*)parentWindow;
    XCBRect frameRect = [frame windowRect];//[[frame geometries] rect];
    int titleHeight = [self decorationTitleHeight];
    int cb = [frame clientBorder];

    /* The client asks for its whole height; the frame shows less of it. */
    if ((anEvent->value_mask & XCB_CONFIG_WINDOW_HEIGHT) && anEvent->height > cropTop)
    {
        anEvent->height -= cropTop;
    }

    /*** Handle windows we manage ***/

    if (anEvent->parent == [[connection rootWindowForScreenNumber:0] window])
        return;

    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
    URSConfigureRequestInput input;
    input.valueMask = anEvent->value_mask;
    input.stackMode = anEvent->stack_mode;
    input.isDesktop = [[self windowType] isEqualToString:[ewmhService EWMHWMWindowTypeDesktop]];
    input.keepBelow = [self isBelow];
    input.fixedSize = ![self canResize];
    URSConfigureRequestDecision decision = URSDecideConfigureRequest(input);
    ewmhService = nil;

    if (anEvent->value_mask & XCB_CONFIG_WINDOW_X)
    {
        // GNUstep's DPSplacewindow uses _XFrameToXHints which sets the client to the
        // desired FRAME position. anEvent->x is therefore the frame X directly.
        config_frame_mask |= XCB_CONFIG_WINDOW_X;
        config_frame_vals[frame_i++] = anEvent->x;
        frameRect.position.x = anEvent->x;
    }

    if (anEvent->value_mask & XCB_CONFIG_WINDOW_Y)
    {
        // Same rationale as X: anEvent->y is the frame Y directly.
        // Never honor a client-requested move that would put the titlebar
        // inside a strut (menu bar) - clamp before it reaches the frame.
        int32_t requestedY = anEvent->y;
        XCBPoint clamped = [connection clampFramePosition:XCBMakePoint(frameRect.position.x, requestedY)
                                                      size:frameRect.size];
        config_frame_mask |= XCB_CONFIG_WINDOW_Y;
        config_frame_vals[frame_i++] = (uint32_t)(int32_t)clamped.y;
        frameRect.position.y = clamped.y;
    }

    if (decision.clientValueMask & XCB_CONFIG_WINDOW_WIDTH)
    {
        config_frame_mask |= XCB_CONFIG_WINDOW_WIDTH;
        config_win_mask |= XCB_CONFIG_WINDOW_WIDTH;
        config_title_mask |= XCB_CONFIG_WINDOW_WIDTH;
        config_frame_vals[frame_i++] = anEvent->width + 2 * cb;
        config_win_vals[win_i++] = anEvent->width;
        config_title_vals[title_i++] = anEvent->width + 2 * cb;
        frameRect.size.width = anEvent->width + 2 * cb;
    }

    if (decision.clientValueMask & XCB_CONFIG_WINDOW_HEIGHT)
    {
        config_frame_mask |= XCB_CONFIG_WINDOW_HEIGHT;
        config_win_mask |= XCB_CONFIG_WINDOW_HEIGHT;
        config_frame_vals[frame_i++] = anEvent->height + titleHeight + cb;
        config_win_vals[win_i++] = anEvent->height;
        frameRect.size.height = anEvent->height + titleHeight + cb;
    }

    /* Struts stay reserved for docks such as the menu bar even when the
       client moves its own window there. */
    if ((anEvent->value_mask & (XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y)) && ![self fullScreen])
    {
        XCBPoint origin = [connection frameOriginConstrainedToWorkarea:frameRect.position
                                                                  size:frameRect.size];
        /* X and Y are the two lowest value-mask bits, so their values lead
           the frame value list. */
        unsigned short v = 0;
        if (anEvent->value_mask & XCB_CONFIG_WINDOW_X)
        {
            config_frame_vals[v++] = origin.x;
            frameRect.position.x = origin.x;
        }
        if (anEvent->value_mask & XCB_CONFIG_WINDOW_Y)
        {
            config_frame_vals[v++] = origin.y;
            frameRect.position.y = origin.y;
        }
    }

    if (anEvent->value_mask & XCB_CONFIG_WINDOW_BORDER_WIDTH)
    {
        config_frame_mask |= XCB_CONFIG_WINDOW_BORDER_WIDTH;
        config_frame_vals[frame_i++] = anEvent->border_width;
    }

    XCBTitleBar *titleBar = (XCBTitleBar*)[frame childWindowForKey:TitleBar];
    XCBConfigureClient(self, config_win_mask, config_win_vals);
    xcb_configure_window([connection connection], [frame window], config_frame_mask, config_frame_vals);
    xcb_configure_window([connection connection], [titleBar window], config_title_mask, config_title_vals);

    // Flush immediately and update frame state (critical for proper resizing)
    xcb_flush([connection connection]);
    [frame setOriginalRect:frameRect];
    // The resize zones and the corner outline are laid out from the frame's
    // rect, so it must be the new one first; laid out from the old one, a
    // window the application grew kept its grow box and edges inside it.
    [frame setWindowRect:frameRect];
    [frame updateAllResizeZonePositions];
    [frame applyRoundedCornersShapeMask];

    [titleBar updateRectsFromGeometries];
    //[titleBar drawTitleBarComponents]; FIXME: why this draw here?

    [self applyStackAction:decision.stackAction ofRequest:anEvent toFrame:frame];

    /*** required by ICCCM compliance ***/

    [frame configureClient];

    frame = nil;
    titleBar = nil;
}

- (void)readCropTopKeepingFrame:(BOOL)keepFrame
{
    XCBFrame *frame = (XCBFrame *)parentWindow;
    if (!decorated || ![frame isKindOfClass:[XCBFrame class]])
    {
        return;
    }
    xcb_connection_t *c = [connection connection];
    xcb_atom_t atom = [[XCBAtomService sharedInstanceWithConnection:connection] cacheAtom:URSCropTopProperty];
    xcb_get_property_reply_t *reply = xcb_get_property_reply(
        c, xcb_get_property(c, 0, window, atom, XCB_ATOM_CARDINAL, 0, 1), NULL);
    uint32_t crop = 0;
    if (reply != NULL && reply->format == 32 && xcb_get_property_value_length(reply) == 4)
    {
        crop = *(uint32_t *)xcb_get_property_value(reply);
    }
    free(reply);
    /* Full screen covers the menu bar, so the client needs its own rows
     * there; and never may a client hide most of itself. */
    if (fullScreen || crop > windowRect.size.height / 2)
    {
        crop = 0;
    }
    if (crop == cropTop)
    {
        return;
    }
    cropTop = (uint16_t)crop;
    /* Below the title bar, which covers the hidden rows. */
    uint32_t below = XCB_STACK_MODE_BELOW;
    xcb_configure_window(c, window, XCB_CONFIG_WINDOW_STACK_MODE, &below);
    if (!fullScreen)
    {
        XCBRect rect = [frame windowRect];
        if (!keepFrame)
        {
            /* What is seen of it stays in its place too. */
            rect.position.y += cropTop;
            rect.size.height -= cropTop;
        }
        [frame programmaticResizeToRect:rect];
    }
    xcb_flush(c);
}

- (void)updateRectsFromGeometries
{
    XCBRect rect = [self rectFromGeometries];
    rect.position.y += cropTop;
    rect.size.height -= cropTop;
    oldRect = windowRect;
    windowRect = rect;
    originalRect = rect;
}

/* Re-apply the frame geometry after anything that changes how a window is
 * decorated - a GSScaleFactor change or a theme change: resize the frame and
 * titlebar to the titlebar height in force now and re-position the client. */
- (uint16_t)decorationTitleHeight
{
    if ([parentWindow isKindOfClass:[XCBFrame class]])
        return [(XCBFrame *)parentWindow decorationTitleHeight];
    return [[TitleBarSettingsService sharedInstance] heightForUtility:[self isUtilityPanel]];
}

- (void)reframeForDecorationChange
{
    /* Only decorated client windows live in a frame; titlebars and frames
     * (also in the windows map) must be skipped. */
    if (!decorated)
        return;
    if (![parentWindow isKindOfClass:[XCBFrame class]])
        return;

    XCBFrame *frame = (XCBFrame *)parentWindow;
    XCBTitleBar *titleBar = (XCBTitleBar *)[frame childWindowForKey:TitleBar];
    int titleHeight = [self decorationTitleHeight];
    int cb;

    /* A theme that draws a window frame of its own decides the inset, so it
     * has to be read again and not taken from what the last theme left. */
    [frame updateClientBorder];
    cb = [frame clientBorder];

    /* Keep the frame's cached titlebar height in sync with the service so
     * later interactive resizes (which read frame.titleHeight) place the
     * client correctly below the titlebar at the new scale. */
    [frame setTitleHeight:(uint16_t)titleHeight];

    XCBGeometryReply *geo = [self geometries];
    if (geo == nil)
        return;
    uint16_t cw = (uint16_t)geo.rect.size.width;
    uint16_t ch = (uint16_t)geo.rect.size.height - cropTop;

    uint16_t nw = cw + 2 * cb;
    uint16_t nh = ch + titleHeight + cb;

    uint32_t fvals[] = { nw, nh };
    xcb_configure_window([connection connection], [frame window],
                         XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT, fvals);

    uint32_t cvals[] = { (uint32_t)cb, (uint32_t)titleHeight, cw, ch };
    XCBConfigureClient(self,
                         XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y |
                         XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT, cvals);

    if (titleBar != nil)
    {
        uint32_t tvals[] = { nw, (uint32_t)titleHeight };
        xcb_configure_window([connection connection], [titleBar window],
                             XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT, tvals);

        /* Keep the titlebar's internal rect and pixmap in sync with the new
         * size so the GSTheme re-render draws at the new scale. */
        XCBRect tbRect = [titleBar windowRect];
        tbRect.size.width = nw;
        tbRect.size.height = titleHeight;
        [titleBar setWindowRect: tbRect];
        [titleBar createPixmap];
    }

    xcb_flush([connection connection]);

    XCBRect frameRect = [frame windowRect];
    frameRect.size.width = nw;
    frameRect.size.height = nh;
    [frame setWindowRect:frameRect];
}

- (XCBVisual*) visual
{
    xcb_visualid_t visualId = [attributes visualId];

    XCBVisual *visual = [[XCBVisual alloc]
                         initWithVisualId:visualId
                           withVisualType:xcb_aux_find_visual_by_id([screen screen], visualId)];

    return visual;
}

// _NET_WM_STATE_HIDDEN goes along with WM_STATE, as EWMH asks, and before
// it: GNUstep takes a window for miniaturized only when both say so as it
// sees WM_STATE change, and only then tells it that it came back, which
// views drawn outside the window's backing store (OpenGL) need to redraw.
- (void) setIconicState
{
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];
    isMinimized = YES;
    [[EWMHService sharedInstanceWithConnection:connection] updateNetWmState:self];
    [icccmService setWMStateForWindow:self state:ICCCM_WM_STATE_ICONIC];
    icccmService = nil;
}

- (void) setNormalState
{
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];
    isMinimized = NO;
    [[EWMHService sharedInstanceWithConnection:connection] updateNetWmState:self];
    [icccmService setWMStateForWindow:self state:ICCCM_WM_STATE_NORMAL];
    icccmService = nil;
}

- (void) refreshCachedWMHints
{
    ICCCMService *icccmService = [ICCCMService sharedInstanceWithConnection:connection];
    xcb_icccm_wm_hints_t hints = [icccmService wmHintsFromWindow:self];


    if ([cachedWMHints count] != 0)
        [cachedWMHints removeAllObjects];

    [cachedWMHints setValue:[NSNumber numberWithInt:hints.input] forKey:FnFromNSIntegerToNSString(ICCCMInputHint)];
    [cachedWMHints setValue:[NSNumber numberWithInt:hints.icon_mask] forKey:FnFromNSIntegerToNSString(ICCCMIconMaskHint)];
    [cachedWMHints setValue:[NSNumber numberWithInt:hints.icon_pixmap] forKey:FnFromNSIntegerToNSString(ICCCMIconPixmapHint)];
    [cachedWMHints setValue:[NSNumber numberWithInt:hints.icon_window] forKey:FnFromNSIntegerToNSString(ICCCMIconWindowHint)];
    [cachedWMHints setValue:[NSNumber numberWithInt:hints.window_group] forKey:FnFromNSIntegerToNSString(ICCCMWindowGroupHint)];
    [cachedWMHints setValue:[NSNumber numberWithInt:hints.initial_state] forKey:FnFromNSIntegerToNSString(ICCCMStateHint)];
    [cachedWMHints setValue:[NSNumber numberWithInt:hints.flags]forKey:FnFromNSIntegerToNSString(ICCCMFlags)];
    [cachedWMHints setValue:[NSNumber numberWithInt:hints.icon_x] forKey:FnFromNSIntegerToNSString(ICCCMIconPositionHintX)];
    [cachedWMHints setValue:[NSNumber numberWithInt:hints.icon_y] forKey:FnFromNSIntegerToNSString(ICCCMIconPositionHintY)];

    // ICCCM 4.1.7: Proper handling of InputHint flag
    if ([[cachedWMHints valueForKey:FnFromNSIntegerToNSString(ICCCMFlags)] intValue] & ICCCMInputHint)
    {
        // InputHint flag is set, use the actual input field value
        hasInputHint = (hints.input == 1);
    }
    else
    {
        // InputHint flag not set, default to TRUE (assume client wants input)
        hasInputHint = YES;
    }

    icccmService = nil;
}

- (void) putWindowBackgroundWithPixmap:(xcb_pixmap_t)aPixmap
{
    uint32_t mask = XCB_CW_BACK_PIXMAP;
    uint32_t values[] = {aPixmap};

    [self changeAttributes:values withMask:mask checked:NO];
}

- (BOOL)updatePid
{
    EWMHService *ewmhService = [EWMHService sharedInstanceWithConnection:connection];
    
    uint32_t lpid = [ewmhService netWMPidForWindow:self];
    
    if (lpid == -1)
        return NO;
    
    pid = lpid;
    
    return YES;
}

- (BOOL)updateLeaderWindow
{
    xcb_window_t leader = 0;
    [self refreshCachedWMHints];
    
    leader = [[cachedWMHints valueForKey:FnFromNSIntegerToNSString(ICCCMWindowGroupHint)] unsignedIntValue];
    
    if (leader == 0)
        return NO;
    
    leaderWindow = [[XCBWindow alloc] initWithXCBWindow:leader andConnection:connection];
    
    return YES;
}


- (void)dealloc
{
    [self cancelCloseTimer];
    parentWindow = nil;
    aboveWindow = nil;
    [allowedActions removeAllObjects]; //not needed probably
    allowedActions = nil;
    screen = nil;
    attributes = nil;
    cachedWMHints = nil;
    cursor = nil;
    windowClass = nil;
    windowType = nil;
    leaderWindow = nil;
    shape = nil;

    if (pixmap != 0)
    {
        xcb_free_pixmap([connection connection], pixmap);
        xcb_free_pixmap([connection connection], dPixmap);
    }

    if (graphicContextId != 0)
        xcb_free_gc([connection connection], graphicContextId);

    if (_contentSnapshot)
    {
        free(_contentSnapshot);
        _contentSnapshot = NULL;
    }
}

@end
