//
// XCBCursor.m
// XCBKit
//
// Created by slex on 15/12/20.

#import "XCBCursor.h"
#import "XCBConnection.h"
#import "URSCursorTheme.h"
#import <xcb/xcb.h>

// X11 cursor font glyph indices (from X11/cursorfont.h)
#define XC_left_ptr              68
#define XC_bottom_side           16
#define XC_right_side            96
#define XC_left_side             70
#define XC_top_side              138
#define XC_bottom_right_corner   14
#define XC_top_left_corner       134
#define XC_top_right_corner      136
#define XC_bottom_left_corner    12

@implementation XCBCursor

@synthesize connection;
@synthesize screen;
@synthesize cursorPath;
@synthesize cursor;
@synthesize leftPointerName;
@synthesize resizeBottomCursorName;
@synthesize resizeRightCursorName;
@synthesize cursors;
@synthesize leftPointerSelected;
@synthesize resizeBottomSelected;
@synthesize resizeRightSelected;
@synthesize resizeLeftCursorName;
@synthesize resizeLeftSelected;
@synthesize resizeBottomRightCornerCursorName;
@synthesize resizeBottomRightCornerSelected;
@synthesize resizeTopLeftCornerCursorName;
@synthesize resizeTopLeftCornerSelected;
@synthesize resizeTopRightCornerCursorName;
@synthesize resizeTopRightCornerSelected;
@synthesize resizeBottomLeftCornerCursorName;
@synthesize resizeBottomLeftCornerSelected;
@synthesize resizeTopCursorName;
@synthesize resizeTopSelected;
@synthesize pixelSize;

- (instancetype)initWithConnection:(XCBConnection *)aConnection screen:(XCBScreen*)aScreen
{
    return [self initWithConnection:aConnection screen:aScreen pixelSize:0];
}

- (instancetype)initWithConnection:(XCBConnection *)aConnection screen:(XCBScreen*)aScreen
                         pixelSize:(uint32_t)aPixelSize
{
    self = [super init];

    if (self == nil)
    {
        NSLog(@"Unable to init...");
        return nil;
    }

    connection = aConnection;
    screen = aScreen;
    pixelSize = aPixelSize;
    cursors = [[NSMutableDictionary alloc] init];

    // Use standard X11 cursor font names (same as XCreateFontCursor)
    leftPointerName = @"left_ptr";
    resizeBottomCursorName = @"bottom_side";
    resizeRightCursorName = @"right_side";
    resizeLeftCursorName = @"left_side";
    resizeBottomRightCornerCursorName = @"bottom_right_corner";
    resizeTopLeftCornerCursorName = @"top_left_corner";
    resizeTopRightCornerCursorName = @"top_right_corner";
    resizeBottomLeftCornerCursorName = @"bottom_left_corner";
    resizeTopCursorName = @"top_side";

    [self loadCursors];

    return self;
}

- (void) changePixelSize:(uint32_t)aPixelSize
{
    if (aPixelSize == pixelSize)
        return;
    pixelSize = aPixelSize;
    [self loadCursors];
}

- (void) loadCursors
{
    [self loadCursor:leftPointerName glyphIndex:XC_left_ptr];
    [self loadCursor:resizeBottomCursorName glyphIndex:XC_bottom_side];
    [self loadCursor:resizeRightCursorName glyphIndex:XC_right_side];
    [self loadCursor:resizeLeftCursorName glyphIndex:XC_left_side];
    [self loadCursor:resizeBottomRightCornerCursorName glyphIndex:XC_bottom_right_corner];
    [self loadCursor:resizeTopLeftCornerCursorName glyphIndex:XC_top_left_corner];
    [self loadCursor:resizeTopRightCornerCursorName glyphIndex:XC_top_right_corner];
    [self loadCursor:resizeBottomLeftCornerCursorName glyphIndex:XC_bottom_left_corner];
    [self loadCursor:resizeTopCursorName glyphIndex:XC_top_side];
}

- (xcb_cursor_t) selectLeftPointerCursor
{
    cursor = [[cursors objectForKey:leftPointerName] unsignedIntValue];
    leftPointerSelected = YES;
    resizeBottomSelected = NO;
    resizeRightSelected = NO;
    resizeLeftSelected = NO;
    resizeTopSelected = NO;
    resizeBottomRightCornerSelected = NO;
    resizeTopLeftCornerSelected = NO;
    resizeTopRightCornerSelected = NO;
    resizeBottomLeftCornerSelected = NO;
    return cursor;
}

- (xcb_cursor_t) selectResizeCursorForPosition:(MousePosition)position
{
    switch (position)
    {
        case BottomBorder:
            cursor = [[cursors objectForKey:resizeBottomCursorName] unsignedIntValue];
            leftPointerSelected = NO;
            resizeBottomSelected = YES;
            resizeRightSelected = NO;
            resizeLeftSelected = NO;
            resizeBottomRightCornerSelected = NO;
            resizeTopLeftCornerSelected = NO;
            resizeTopRightCornerSelected = NO;
            resizeBottomLeftCornerSelected = NO;
            resizeTopSelected = NO;
            break;
        case RightBorder:
            cursor = [[cursors objectForKey:resizeRightCursorName] unsignedIntValue];
            leftPointerSelected = NO;
            resizeBottomSelected = NO;
            resizeRightSelected = YES;
            resizeLeftSelected = NO;
            resizeBottomRightCornerSelected = NO;
            resizeTopLeftCornerSelected = NO;
            resizeTopRightCornerSelected = NO;
            resizeBottomLeftCornerSelected = NO;
            resizeTopSelected = NO;
            break;
        case LeftBorder:
            cursor = [[cursors objectForKey:resizeLeftCursorName] unsignedIntValue];
            leftPointerSelected = NO;
            resizeBottomSelected = NO;
            resizeRightSelected = NO;
            resizeLeftSelected = YES;
            resizeBottomRightCornerSelected = NO;
            resizeTopLeftCornerSelected = NO;
            resizeTopRightCornerSelected = NO;
            resizeBottomLeftCornerSelected = NO;
            resizeTopSelected = NO;
            break;
        case BottomRightCorner:
            cursor = [[cursors objectForKey:resizeBottomRightCornerCursorName] unsignedIntValue];
            leftPointerSelected = NO;
            resizeBottomSelected = NO;
            resizeRightSelected = NO;
            resizeLeftSelected = NO;
            resizeBottomRightCornerSelected = YES;
            resizeTopLeftCornerSelected = NO;
            resizeTopRightCornerSelected = NO;
            resizeBottomLeftCornerSelected = NO;
            resizeTopSelected = NO;
            break;
        case TopBorder:
            cursor = [[cursors objectForKey:resizeTopCursorName] unsignedIntValue];
            leftPointerSelected = NO;
            resizeBottomSelected = NO;
            resizeRightSelected = NO;
            resizeLeftSelected = NO;
            resizeBottomRightCornerSelected = NO;
            resizeTopLeftCornerSelected = NO;
            resizeTopRightCornerSelected = NO;
            resizeBottomLeftCornerSelected = NO;
            resizeTopSelected = YES;
            break;
        case TopLeftCorner:
            cursor = [[cursors objectForKey:resizeTopLeftCornerCursorName] unsignedIntValue];
            leftPointerSelected = NO;
            resizeBottomSelected = NO;
            resizeRightSelected = NO;
            resizeLeftSelected = NO;
            resizeBottomRightCornerSelected = NO;
            resizeTopLeftCornerSelected = YES;
            resizeTopRightCornerSelected = NO;
            resizeBottomLeftCornerSelected = NO;
            resizeTopSelected = NO;
            break;
        case TopRightCorner:
            cursor = [[cursors objectForKey:resizeTopRightCornerCursorName] unsignedIntValue];
            leftPointerSelected = NO;
            resizeBottomSelected = NO;
            resizeRightSelected = NO;
            resizeLeftSelected = NO;
            resizeBottomRightCornerSelected = NO;
            resizeTopLeftCornerSelected = NO;
            resizeTopRightCornerSelected = YES;
            resizeBottomLeftCornerSelected = NO;
            resizeTopSelected = NO;
            break;
        case BottomLeftCorner:
            cursor = [[cursors objectForKey:resizeBottomLeftCornerCursorName] unsignedIntValue];
            leftPointerSelected = NO;
            resizeBottomSelected = NO;
            resizeRightSelected = NO;
            resizeLeftSelected = NO;
            resizeBottomRightCornerSelected = NO;
            resizeTopLeftCornerSelected = NO;
            resizeTopRightCornerSelected = NO;
            resizeBottomLeftCornerSelected = YES;
            resizeTopSelected = NO;
            break;

        default:
            break;
    }

    return cursor;
}

/* Every frame shows the same cursors: they come from the shared
 * URSCursorTheme cache, which makes each one once, so a frame owns no X
 * cursor and closing its window leaves none behind. */
- (void) loadCursor:(NSString *)name glyphIndex:(uint16_t)glyph
{
    cursor = [[URSCursorTheme sharedThemeWithConnection:[connection connection]
                                                   root:[screen screen]->root]
              cursorNamed:name size:pixelSize glyph:glyph screen:[screen screen]];
    [cursors setObject:[NSNumber numberWithUnsignedInt:cursor] forKey:name];
}

- (xcb_cursor_t) cursorIdForPosition:(MousePosition)position
{
    NSString *name = nil;
    switch (position)
    {
        case BottomBorder:      name = resizeBottomCursorName; break;
        case RightBorder:       name = resizeRightCursorName; break;
        case LeftBorder:        name = resizeLeftCursorName; break;
        case TopBorder:         name = resizeTopCursorName; break;
        case BottomRightCorner: name = resizeBottomRightCornerCursorName; break;
        case TopLeftCorner:     name = resizeTopLeftCornerCursorName; break;
        case TopRightCorner:    name = resizeTopRightCornerCursorName; break;
        case BottomLeftCorner:  name = resizeBottomLeftCornerCursorName; break;
        default:                name = leftPointerName; break;
    }
    return [[cursors objectForKey:name] unsignedIntValue];
}

- (void) dealloc
{
    connection = nil;
    screen = nil;
    cursorPath = nil;
    cursors = nil;

    resizeTopCursorName = nil;
    resizeBottomRightCornerCursorName = nil;
    resizeTopLeftCornerCursorName = nil;
    resizeTopRightCornerCursorName = nil;
    resizeBottomLeftCornerCursorName = nil;
    resizeLeftCursorName = nil;
    resizeRightCursorName = nil;
    resizeBottomCursorName = nil;
    leftPointerName = nil;
}

@end