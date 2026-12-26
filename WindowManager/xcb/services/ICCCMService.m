//
//  Pova.m
//  XCBKit
//
//  Created by Alessandro Sangiuliano on 12/04/20.
//  Copyright (c) 2020 alex. All rights reserved.
//

#import "ICCCMService.h"

// Text property types WM_NAME may carry besides STRING
static NSString * const kUTF8StringAtom = @"UTF8_STRING";
static NSString * const kCompoundTextAtom = @"COMPOUND_TEXT";

@implementation ICCCMService

@synthesize WMDeleteWindow;
@synthesize GNUstepZoomWindow;
@synthesize WMProtocols;
@synthesize atomsArray;
@synthesize WMName;
@synthesize WMNormalHints;
@synthesize WMSizeHints;
@synthesize WMTakeFocus;
@synthesize WMState;
@synthesize WMHints;
@synthesize WMChangeState;
@synthesize WMClass;

- (id) initWithConnection:(XCBConnection*)aConnection
{
    self = [super initWithConnection:aConnection];
    
    if (self == nil)
    {
        NSLog(@"Unable to init...");
        return nil;
    }
    
    WMDeleteWindow = @"WM_DELETE_WINDOW";
    WMProtocols = @"WM_PROTOCOLS";
    WMTakeFocus = @"WM_TAKE_FOCUS";
    WMName = @"WM_NAME";
    WMNormalHints = @"WM_NORMAL_HINTS";
    WMSizeHints = @"WM_SIZE_HINS";
    WMState = @"WM_STATE";
    WMHints = @"WM_HINTS";
    WMChangeState = @"WM_CHANGE_STATE";
    WMClass = @"WM_CLASS";
    GNUstepZoomWindow = @"_GNUSTEP_WM_ZOOM_WINDOW";
    
    NSString* icccmAtoms[] =
    {
        WMProtocols,
        WMDeleteWindow,
        WMName,
        WMNormalHints,
        WMSizeHints,
        WMTakeFocus,
        WMState,
        WMHints,
        WMChangeState,
        WMClass,
        GNUstepZoomWindow,
        kUTF8StringAtom,
        kCompoundTextAtom
    };
    
    atomsArray = [NSArray arrayWithObjects:icccmAtoms count:sizeof(icccmAtoms)/sizeof(NSString*)];
    [[super atomService] cacheAtoms:atomsArray];
    
    return self;
}

+ (id) sharedInstanceWithConnection:(XCBConnection*)aConnection
{
    static ICCCMService* sharedInstance;
    
    if (sharedInstance == nil)
    {
        sharedInstance = [[self alloc] initWithConnection:aConnection];
    }
    
    return sharedInstance;
}

- (BOOL) hasProtocol:(NSString *)protocol forWindow:(XCBWindow*)window
{
    BOOL hasProtocol = NO;
    
    xcb_atom_t atom = [[super atomService] atomFromCachedAtomsWithKey:protocol];

    xcb_get_property_reply_t* reply = [self getProperty:WMProtocols
                                           propertyType:XCB_GET_PROPERTY_TYPE_ANY
                                              forWindow:window
                                                 delete:NO
                                                 length:UINT32_MAX];

    if (!reply)
    {
        return hasProtocol;
    }

    xcb_atom_t* windowProtocols = xcb_get_property_value(reply);

    for(int i = 0; i < reply->length; i++)
    {
        if (windowProtocols[i] == atom)
            hasProtocol = YES;
    }
    
    windowProtocols = NULL;
    free(reply);
    return hasProtocol;
}

- (xcb_size_hints_t*) wmNormalHintsForWindow:(XCBWindow *)aWindow
{
    xcb_connection_t *connection = [[aWindow connection] connection];
    xcb_get_property_cookie_t cookie = xcb_icccm_get_wm_normal_hints(connection, [aWindow window]);

    xcb_size_hints_t *sizeHints = malloc(sizeof(xcb_size_hints_t));

    xcb_generic_error_t *error = NULL;
    if (!xcb_icccm_get_wm_normal_hints_reply(connection, cookie, sizeHints, &error))
    {
        if (error)
            free(error);
        free(sizeHints);
        connection = NULL;
        return NULL;
    }

    connection = NULL;
    return sizeHints;
}

/* ICCCM WM_NORMAL_HINTS position flags.  USPosition means the position was
   explicitly requested (user geometry string); PPosition means the program
   chose one itself.  Both are app-set screen coordinates that the WM must
   honor instead of overriding with cascade/centering placement.  Exception:
   PPosition (0,0) is the classic "flag set but no real position" pattern of
   lazy toolkits and is NOT treated as a request — otherwise every default
   window would pile up in the top-left corner instead of cascading. */
- (BOOL)windowSpecifiesPosition:(XCBWindow *)aWindow
{
    xcb_size_hints_t *sizeHints = [self wmNormalHintsForWindow:aWindow];
    if (!sizeHints) {
        return NO;
    }

    BOOL specifies = NO;
    if (sizeHints->flags & XCB_ICCCM_SIZE_HINT_US_POSITION) {
        specifies = YES;
    } else if (sizeHints->flags & XCB_ICCCM_SIZE_HINT_P_POSITION) {
        specifies = !(sizeHints->x == 0 && sizeHints->y == 0);
    }
    free(sizeHints);
    return specifies;
}

- (void)updateWMNormalHints:(xcb_size_hints_t*)sizeHints forWindow:(XCBWindow*)aWindow
{
    xcb_icccm_set_wm_size_hints([[aWindow connection] connection], [aWindow window], XCB_ATOM_WM_NORMAL_HINTS, sizeHints);
}

- (NSString*) getWmNameForWindow:(XCBWindow *)aWindow
{
    xcb_connection_t *conn = [[aWindow connection] connection];
    xcb_get_property_cookie_t cookie = xcb_icccm_get_wm_name(conn, [aWindow window]);
    xcb_icccm_get_text_property_reply_t property;
    memset(&property, 0, sizeof(property));

    xcb_generic_error_t *error = NULL;
    if (!xcb_icccm_get_wm_name_reply(conn, cookie, &property, &error))
    {
        free(error);
        return nil;
    }

    // ICCCM defines STRING as ISO Latin-1.  COMPOUND_TEXT without escape
    // sequences is Latin-1 too (ASCII in GL, the Latin-1 right half in GR);
    // text switching to other character sets would need an ISO 2022 decoder,
    // so it is left undecoded rather than shown garbled.
    XCBAtomService *atoms = [super atomService];
    NSStringEncoding encoding = 0;
    if (property.encoding == [atoms atomFromCachedAtomsWithKey:kUTF8StringAtom])
        encoding = NSUTF8StringEncoding;
    else if (property.encoding == XCB_ATOM_STRING)
        encoding = NSISOLatin1StringEncoding;
    else if (property.encoding == [atoms atomFromCachedAtomsWithKey:kCompoundTextAtom]
             && memchr(property.name, 0x1b, property.name_len) == NULL)
        encoding = NSISOLatin1StringEncoding;

    // The value is not NUL-terminated: read as a C string it runs into the
    // bytes that follow it in the reply buffer and picks up stray characters.
    NSString *name = nil;
    if (encoding != 0)
        name = [[NSString alloc] initWithBytes:property.name
                                        length:property.name_len
                                      encoding:encoding];
    xcb_icccm_get_text_property_reply_wipe(&property);

    return name;
}

- (xcb_icccm_wm_hints_t) wmHintsFromWindow:(XCBWindow*)aWindow
{
    xcb_icccm_wm_hints_t wmHints;
    memset(&wmHints, 0, sizeof(wmHints));

    if (!aWindow) return wmHints;

    xcb_get_property_cookie_t cookie = xcb_icccm_get_wm_hints([[super connection] connection],
                                                              [aWindow window]);
    xcb_generic_error_t *error = NULL;
    uint8_t success = xcb_icccm_get_wm_hints_reply([[super connection] connection],
                                                   cookie,
                                                   &wmHints,
                                                   &error);

    if (error)
        free(error);

    if (!success)
        NSLog(@"[ICCCM] No WM_HINTS for window %u", [aWindow window]);

    return wmHints;
}

- (void) setWMStateForWindow:(XCBWindow*)aWindow state:(WindowState)state
{
    xcb_atom_t atom = [[super atomService] atomFromCachedAtomsWithKey:WMState];
    uint32_t data[] = { state, XCB_NONE };

    [super changePropertiesForWindow:aWindow
                            withMode:XCB_PROP_MODE_REPLACE
                        withProperty:WMState
                            withType:atom
                          withFormat:32
                      withDataLength:2
                            withData:data];
}

- (WindowState)wmStateFromWindow:(XCBWindow*)aWindow
{
    WindowState state;

            xcb_get_property_reply_t *reply = [super
            getProperty:WMState
           propertyType:[[super atomService] atomFromCachedAtomsWithKey:WMState]
              forWindow:aWindow
                 delete:NO
                 length:2];

    // A window that never had a WM_STATE answers with no value.
    if (!reply || xcb_get_property_value_length(reply) < (int)sizeof(int))
    {
        free(reply);
        return -1;
    }
    int *value = xcb_get_property_value(reply);

    if (*value == 0)
        state = ICCCM_WM_STATE_WITHDRAWN;
    else if (*value == 1)
        state = ICCCM_WM_STATE_NORMAL;
    else if (*value == 3)
        state = ICCCM_WM_STATE_ICONIC;
    else
        state = -1;

    free(reply);

    return state;
}

- (void) wmClassForWindow:(XCBWindow*)aWindow
{
    xcb_get_property_cookie_t cookie = xcb_icccm_get_wm_class([[super connection] connection], [aWindow window]);
    xcb_icccm_get_wm_class_reply_t reply;

    xcb_generic_error_t *error = NULL;
    if (!xcb_icccm_get_wm_class_reply([[super connection] connection],
                                      cookie,
                                      &reply, &error))
    {
        if (error)
            free(error);
        NSLog(@"Error while checking WM_CLASS");
        return;
    }
    
    [[aWindow windowClass] addObject:[[NSString alloc] initWithCString:reply.class_name]];
    [[aWindow windowClass] addObject:[[NSString alloc] initWithCString:reply.instance_name]];

    xcb_icccm_get_wm_class_reply_wipe(&reply);
}

- (void) dealloc
{
    WMDeleteWindow = nil;
    GNUstepZoomWindow = nil;
    WMProtocols = nil;
    WMName = nil;
    atomsArray = nil;
    WMTakeFocus = nil;
    WMSizeHints = nil;
    WMHints = nil;
    WMState = nil;
    WMNormalHints = nil;
    WMClass = nil;
}


@end
