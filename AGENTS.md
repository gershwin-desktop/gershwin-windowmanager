# AGENTS.md

Gershwin WindowManager: a standalone reparenting X11 window manager for the
GNUstep-based Gershwin desktop. Objective-C + XCB (no GNUstep display server).

## Build, install, restart

- Build the app: `cd WindowManager && make` (top-level `GNUmakefile` just
  forwards there). Single target, no framework. Must build warning-free.
  `make PROFILE=1` enables CPU instrumentation (summary every 10s and on
  SIGUSR1).
- Install: `sudo make install GNUSTEP_INSTALLATION_DOMAIN=SYSTEM`. The app is
  installed to `/System/Library/CoreServices/Applications/WindowManager.app/WindowManager`
  (that exact path is what the running WM is; there is no LOCAL copy).
- To test changes: install, then restart the WM process. The desktop start
  script (`gershwin-system/Library/Scripts/Gershwin.sh`) launches it via
  `(WindowManager &)`; killing and relaunching it manually works too. For a
  sandboxed smoke test on a nested server, `WindowManager/test-with-xephyr.sh`
  builds and runs the WM plus test windows in Xephyr (default `:10`).
- **Arc is ON**: sources are compiled with `-fobjc-arc`. Do not add
  retain/release/autorelease. This is unusual for GNUstep and easy to get
  wrong.

## Tests

- Every X server started for tests (a private Xvfb or Xorg) runs its
  programs with the desktop's fonts:
  `FONTCONFIG_FILE=/System/Library/Preferences/fonts.conf`, never DejaVu.
- Save-set suite (regression test for ICCCM §4.1.4): `gnustep-tests test-saveset`
  from the repo root. Uses the GNUstep ObjectTesting framework (`PASS()`);
  needs a live X server (`DISPLAY` set). Writes `tests.log`/`tests.sum`
  (gitignored).
- Focus after a sheet closes with its window: `gnustep-tests test-focusafterclose`
  (needs a live X server with the WM running).
- Window overview layout: `gnustep-tests test-overview` (headless).
- Alt-Tab flow layout: `gnustep-tests test-flowswitch` (headless).
- Alt-Tab deck layout: `gnustep-tests test-deck` (headless).
- Actions while switching (Q/W close, M minimize, H hide), type to find in the overview, and which keys are taken in which state: `gnustep-tests test-switcheractions` (headless).
- Alt-Tab and the overview against the running window manager (closes refused, dialogs, keys): `gnustep-tests test-switcherlive` (needs a live X server with the window manager running, with compositing; presses keys with XTest).
- Application source directory lookup (APP_NAME): `gnustep-tests test-sourcedir` (headless).
- _GNUSTEP_FRAME_OFFSETS for the final compositing decision: `gnustep-tests test-frameoffsets` (headless).
- Flip side layout, plan and orphans: `gnustep-tests test-flipside` (headless).
- Which previous window manager may be terminated: `gnustep-tests test-previouswm` (headless).
- Show Desktop layout: `gnustep-tests test-showdesktop` (headless).
- Live miniature geometry: `gnustep-tests test-liveminiature` (headless).
- Which window sizes may get a shadow: `gnustep-tests test-shadowsize` (headless).
- Wobbly window model: `gnustep-tests test-wobbly` (headless).
- Title bar button press tracking: `gnustep-tests test-titlebarpress` (headless).
- Grow box drag zone geometry: `gnustep-tests test-growbox` (headless).
- Dialogs kept above the window they belong to (WM_TRANSIENT_FOR): `gnustep-tests test-transientstack` (headless).
- Windows destroyed while the compositor animates them (open, minimize,
  effect, close, id reuse): `gnustep-tests test-destroyanimation` (needs a
  live X server, `DISPLAY` set).
- A click into the content of a window carrying `_GW_ORDERS_ON_CLICK` is left
  to its application (GershwinBehaviors orders it on the press, or on the
  release when the view asks to wait, so items can be dragged out of a window
  behind); its title bar still raises: `gnustep-tests test-clickordering`
  (needs a live X server with the WM running, clicks with XTest).
- An application resizing its own window takes the frame's resize zones and
  corner outline along: `gnustep-tests test-clientresize` (needs a live X
  server with the window manager running).
- An event that was read into memory while a reply was awaited is handled at
  once, not with the next one: `gnustep-tests test-queuedevents` (needs a live
  X server, `DISPLAY` set).
- A window made override-redirect after it was created (GNUstep creates
  every window managed) is taken for one when it is shown, without a shadow:
  `gnustep-tests test-lateoverride` (needs a live X server, `DISPLAY` set).
- A translucent window (an application's menu bar) looks the same wherever
  a paint pass reaches it, also where only the bounding box of an L-shaped
  damage does: `gnustep-tests test-translucentrepaint` (needs a live X
  server with no compositor running, `DISPLAY` set).
- A press on an application's own menu bar, on Menu.app's bar or on another
  window outside a frame keeps the focus in the application's key window
  (a dock window that takes keys still gets it): `gnustep-tests
  test-menubarfocus` (needs a live X server with the window manager running,
  clicks with XTest).
- While a palette has the keyboard the document window it belongs to keeps its
  active title bar, and a sheet lies above the palettes of its application
  also after they are raised: `gnustep-tests test-palettes` (needs a live X
  server with the window manager running).
- The dot in the close button of a window with unsaved changes:
  `gnustep-tests test-documentedited` (needs a live X server with the window
  manager running).
- The suites that need "the window manager running" do not start one: start
  a private X server and the window manager built in this tree first, then
  run them from the repo root, e.g.
  `Xvfb :312 -screen 0 1280x800x24 +extension Composite & DISPLAY=:312
  WindowManager/WindowManager.app/WindowManager &` (wait a few seconds), then
  `DISPLAY=:312 gnustep-tests --sequential test-menubarfocus`.  Without a
  window manager test-clickordering and test-focusafterclose fail (nothing
  focuses or activates their windows) and test-menubarfocus skips.
- `test/` is a manual app (KillTest.app), not part of the automated suite.

## Branching

- Work on `dev` (ahead of `master`; `origin/HEAD -> origin/master`). Never
  commit to `master`/`main`.

## Architecture (see ARCHITECTURE.md)

- All code under `WindowManager/`, one binary. XCB layer in `WindowManager/xcb/`
  (plus `services/`, `enums/`, `utils/`). Build adds `-Ixcb -Ixcb/services
  -Ixcb/enums -Ixcb/utils`, so import headers by name only (`#import "XCBConnection.h"`),
  never by path.
- Event coordinator: `URSHybridEventHandler` (bridges the XCB fd into the
  NSRunLoop and dispatches). Managers: `URSFocusManager`, `URSKeyboardManager`,
  `URSWorkareaManager`, `URSTitlebarController`, `URSSnappingMenuController`.
- Compositing is ON by default; disable with `-dc`/`--disable-compositing`
  (see `main.m`). `URSCompositingManager` owns animations.

## Window outline protocol (cross-repo contract)

- Documented in SHAPES.md. WM advertises `_WM_SHAPE_PATH` in
  `_NET_SUPPORTED`; apps (gershwin-components `Player/PlayerViews.m`) set the
  vector outline on their client window. If you change the property layout, update
  URSShapePath, its test (`test-shapepath`), the apps and SHAPES.md together.

## Window open/close animation protocol (cross-repo contract)

- Documented in ANIMATIONS.md. WM advertises `_WINDOW_BIRTH_ANIMATION` and
  `_WINDOW_CLOSE_ANIMATION` in `_NET_SUPPORTED`; Workspace (gershwin-workspace,
  `GWViewersManager.m` / `X11AppSupport.m`) is the producer. If you change the
  property layout or atom names, update BOTH sides and ANIMATIONS.md.
- Birth animation reads the property in `XCBConnection.m` (map request);
  close animation is driven by `UnmapNotify`. The property is deleted after
  reading (one-shot); a re-mapped window without a fresh property must NOT
  reuse it.

## Live miniature protocol (cross-repo contract)

- Documented in `URSLiveMiniatureController.h`. WM advertises
  `_WINDOW_LIVE_MINIATURE` in `_NET_SUPPORTED` and lists minimizing and
  live-minimized client windows in the root's `_WINDOW_LIVE_MINIATURES`; the
  Dock (gershwin-workspace `Desktop/Dock/DockMiniatureWatcher.m`) answers per
  window with its tile rect (`_NET_WM_ICON_GEOMETRY`) and then its own window
  in `_WINDOW_LIVE_MINIATURE`. Change both sides together.
- A live miniature stays mapped with an empty input shape and WM_STATE Iconic;
  every restore path goes through `-[XCBFrame setNormalState]`, which hands it
  back to its own place. An application's own raise of it (ConfigureRequest
  Above) restores it too, since no MapRequest comes for a mapped window.

## Hidden top rows (cross-repo contract)

- A client whose menus Menu.app shows can ask for its own menu row to be
  hidden: `_GERSHWIN_CROP_TOP` (CARDINAL, one value, pixels) on the client
  window. gershwin-components `Menu/ToolkitModules/egui` sets it for
  PhotoCraft; removing the property brings the rows back.
- The client starts that much above its place in the frame, under the title
  bar, and is that much taller; X clips it, so pointer positions need no
  translation. Every rect in the window manager is the visible one: size and
  move a framed client with `XCBConfigureClient` only, never with
  `xcb_configure_window`. Full screen shows the whole client.
- `gnustep-tests test-croptop` (needs a live X server with the window
  manager running).

## Titlebar button property (cross-repo contract)

- The theme draws the titlebar buttons as pixels, not windows, so the WM puts
  their places on each titlebar window as `_WINDOW_TITLEBAR_BUTTONS`
  (CARDINAL, five per shown button: 0 close / 1 minimize / 2 zoom, x, y,
  width, height in titlebar pixels from the top left), written in
  `URSThemeIntegration` when the titlebar is rendered and the layout changed.
  `drive_ui titlebar_click` / `click titlebar "T" zoom` in uitests
  (gershwin-developer DriveUI) read it; change both sides together.
- Hit testing and the property share `+[URSThemeIntegration buttonRect:...]`,
  so a click lands where the property says.

## Unsaved changes in the close button (cross-repo contract)

- GNUstep says in `extra_flags` (bit 0) of a window's `_GNUSTEP_WM_ATTR` that
  its document has unsaved changes. The WM shows them as a dot in the close
  button and lists `_GNUSTEP_WM_DOCUMENT_EDITED` in `_NET_SUPPORTED`;
  libs-back (`wm-shows-edited-document.patch` of gershwin-developer) then
  leaves out the asterisk it otherwise puts before the title.

## Flip side terminal (cross-repo contract)

- The WM starts gershwin-terminal as `Terminal -FlipSideDirectory <dir>
  -FlipSideParent <decimal client xid>`; its one window carries
  `WM_WINDOW_ROLE` `flipside` and `WM_TRANSIENT_FOR` = that client, set
  after the map request (the WM holds the map until they arrive). The WM
  rewrites `WM_TRANSIENT_FOR` itself when the terminal outlives its window
  (deleted) and goes back onto a restarted application's window (the new
  client), and ends an orphaned terminal with SIGTERM, since its borderless
  window offers no `WM_DELETE_WINDOW`. Change both sides together; see
  ARCHITECTURE.md "Flip side".

## Document windows without a frame (cross-repo contract)

- A window that draws its own decorations is listed in the F9 overview and in
  Alt-Tab, and is raised no further than right below the Dock, when it carries
  `_GERSHWIN_DOCUMENT_WINDOW` (CARDINAL, 1): see `URSDocumentWindow.h`.
  gershwin-blue (`BlueWindows.m`) sets it on the guest's windows and follows
  `_NET_ACTIVE_WINDOW` to bring the picked one forward inside the guest.
- Such a window cannot be minimized, so M and H in the switcher leave it.

## Logging / error-noise conventions

- `XCBReply description` is **intentionally silent** about BadWindow/BadDrawable
  errors (they are expected during window teardown). Do not "fix" it by adding
  logging there.
- A `BadWindow` flood from **Menu.app** (gershwin-components) after opening/
  closing menus comes from Menu doing X11 work on undecorated popup/drop-down
  windows that the WM no longer manages. The WM-side fix direction is to ignore
  undecorated / override-redirect / popup windows earlier and more aggressively;
  startup adoption already skips `overrideRedirect`. Menu-side code lives in
  gershwin-components, not here.
- The WM itself logs a WARNING when a Workspace window maps without the birth
  property; keep that, it flags a producer regression.

## Other gotchas

- The build links `-ldispatch` and `dispatch_async`/`dispatch_after` is used in
  `XCBConnection.m`. Note: global project rules forbid adding new
  libdispatch/GCD usage - follow the existing style if you must touch these
  call sites, but prefer not to introduce new dispatch code.
- `GSScaleFactor` (HiDPI) is monitored live; scale changes re-frame windows and
  re-render titlebars. `TitleBarSettingsService` holds titlebar height from the
  GSTheme.
- The WM reparents every managed client into a frame and adds it to the X
  save-set so clients survive a WM crash/SIGKILL (see test-saveset).
- Don't `git add`/commit `tests.log`, `tests.sum`, `obj/`, `*.app` (already in
  `.gitignore`).
