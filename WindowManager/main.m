//
//  main.m
//  Originally based on uroswm by Alessandro Sangiuliano.
//  Copyright (c) 2020 Alessandro Sangiuliano. All rights reserved.
//

#import <AppKit/AppKit.h>
#import "URSBackgroundRender.h"
#import "URSCommandLine.h"
#import "URSHybridEventHandler.h"
#import "UROSWMApplication.h"
#import "URSThemeIntegration.h"
#import "XCBTypes.h"
#import "TitleBarSettingsService.h"
#import "URSProfiler.h"
#import <signal.h>
#import <unistd.h>
#import <string.h>

// Write end of the pipe the run loop shuts the window manager down from.
static volatile sig_atomic_t terminationWriteFD = -1;

/* Only a byte down the pipe: the shutdown itself needs the X connection,
 * whose lock the interrupted code still holds, so doing it here left the
 * process hanging with the desktop unmanaged.  write() is one of the few
 * calls a signal handler may make. */
static void signalHandler(int sig)
{
    if (terminationWriteFD >= 0) {
        char wake = (char)sig;
        ssize_t written = write(terminationWriteFD, &wake, 1);
        (void)written;
    }
}

// Setup signal handlers for clean termination
static void setupSignalHandlers(void)
{
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = signalHandler;
    sigemptyset(&sa.sa_mask);
#ifdef SA_RESTART
    sa.sa_flags = SA_RESTART;
#else
    sa.sa_flags = 0;
#endif
    
    // Handle common termination signals
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);

    // Ignore SIGPIPE so NSLog writes to a closed/missing stderr
    // (e.g., when launched without a terminal) don't kill the process.
    signal(SIGPIPE, SIG_IGN);
    
    //NSLog(@"[WindowManager] Signal handlers installed for clean shutdown");
}

int main(int argc, const char * argv[])
{
    // Helper mode, started by the compositor: decode the wallpaper, write the
    // pixels to standard output and exit, so the decoding never grows the long-lived
    // window manager process.
    if (argc == 5 && strcmp(argv[1], [URSRenderBackgroundFlag UTF8String]) == 0) {
        @autoreleasepool {
            // Same as below: no application icon window, no user bundles
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"GSSuppressAppIcon"];
            [[NSUserDefaults standardUserDefaults] setObject:@[] forKey:@"GSAppKitUserBundles"];
            return URSRenderBackgroundMain([NSString stringWithUTF8String:argv[2]],
                                           (NSUInteger)strtoul(argv[3], NULL, 10),
                                           (NSUInteger)strtoul(argv[4], NULL, 10));
        }
    }

    @autoreleasepool {
        UROSWMApplication *app = nil;
        URSHybridEventHandler *hybridHandler = nil;

        // Its own pool, drained before the run loop starts: what setting up
        // (loading the theme above all) autoreleases would otherwise stay in
        // the outer pool for as long as the window manager runs.
        @autoreleasepool {
            // Suppress the GNUstep application icon window (NSIconWindow) so the
            // WindowManager does not appear as an application entry in the Dock.
            // Must be set before any AppKit initialization.
            [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"GSSuppressAppIcon"];

            URSCommandLine *commandLine = [URSCommandLine commandLineWithArguments:argv count:argc];
            if (commandLine.helpRequested) {
                printf("WindowManager - Objective-C Window Manager\n");
                printf("Usage: %s [options]\n\n", argv[0]);
                printf("Options:\n");
                printf("  -dc, --disable-compositing  Disable XRender compositing\n");
                printf("  -h, --help          Show this help message\n\n");
                printf("By default, windows use XRender compositing for transparency effects.\n");
                printf("Use -dc to force traditional direct rendering mode.\n");
                printf("A newly started WindowManager takes over from the window manager running\n");
                printf("on the display; --replace is accepted and changes nothing.\n");
                return 0;
            }
            BOOL enableCompositing = commandLine.compositingEnabled;

            // Prevent GNUstep from loading user-defined AppKit bundles (DriveUI, OnDemand)
            // into the WM process - they spin on idle sockets and waste CPU.
            // Must be set before +sharedApplication triggers bundle loading.
            [[NSUserDefaults standardUserDefaults] setObject:@[]
                                                      forKey:@"GSAppKitUserBundles"];

            // Store compositing preference directly on the event handler
            app = [UROSWMApplication sharedApplication];
            hybridHandler = [[URSHybridEventHandler alloc] init];
            hybridHandler.compositingRequested = enableCompositing;

            // Initialize TitleBar settings - height will be queried from GSTheme below (source: AppearanceMetrics.h)
            TitleBarSettingsService *settings = [TitleBarSettingsService sharedInstance];
            XCBPoint closePosition = XCBMakePoint(3.5, 3.8);
            XCBPoint minimizePosition = XCBMakePoint(3, 8);
            XCBPoint maximizePosition = XCBMakePoint(3, 3);
            [settings setClosePosition:closePosition];
            [settings setMinimizePosition:minimizePosition];
            [settings setMaximizePosition:maximizePosition];

            // Initialize GSTheme for titlebar decorations
            //NSLog(@"Initializing GSTheme titlebar integration...");
            [URSThemeIntegration initializeGSTheme];
            [URSThemeIntegration enableGSThemeTitleBars];

            // Read GSScaleFactor for HiDPI support (default 1.0)
            {
                CGFloat sf = [[NSUserDefaults standardUserDefaults] floatForKey:@"GSScaleFactor"];
                if (sf == 0) {
                    sf = [[NSScreen mainScreen] backingScaleFactor];
                }
                if (sf == 0) sf = 1.0;
                [settings setScaleFactor:sf];
            }

            // Set titlebar height from theme (authoritative source: AppearanceMetrics.h in Eau theme).
            // The theme now returns pixel-scaled height (multiplied by GSScaleFactor internally).
            {
                GSTheme *theme = [GSTheme theme];
                uint16_t themeHeight = [theme respondsToSelector:@selector(titlebarHeight)]
                    ? (uint16_t)[theme titlebarHeight]
                    : (uint16_t)(22 * [settings scaleFactor]);
                [settings setHeight:themeHeight];
            }

            // Create custom NSApplication and set the prepared hybrid event handler
            [app setDelegate:hybridHandler];
        
            // The run loop carries out the shutdown; the handlers only wake it.
            terminationWriteFD = [hybridHandler installTerminationPipe];
            setupSignalHandlers();

            // Install profiling signal handler (SIGUSR1 dumps stats)
            ursProfileInstallSignalHandler();
        }

        // Start NSApplication main loop (replaces blocking XCB event loop)
        @try {
            [app run];
        } @catch (NSException *e) {
            NSLog(@"[WM] Uncaught exception: %@ reason=%@", e.name, e.reason);
        }
    }
    return 0;
}
