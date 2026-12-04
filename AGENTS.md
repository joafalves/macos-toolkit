# MacOS Toolkit

Personal macOS tooling, packaged as one menu bar app. Each tool is a section in the sidebar of the
main window, and some also live in the menu bar. `README.md` is the user-facing description of every
tool; keep it in step with the code.

## Stack

- Swift 5 language mode, SwiftUI plus AppKit, Swift Package Manager (`Package.swift`). macOS 15+,
  Apple silicon. No dependencies, no Xcode project. Two executable targets: `Toolkit` (the app) and
  `FinderExtension` (a Finder Sync extension, linked with `NSExtensionMain` as its entry point).
- Built with the Command Line Tools only (`swift build`), then wrapped into an app bundle by
  `scripts/build.sh`, which also puts the extension in `Contents/PlugIns` with the app's version and
  signs it (sandboxed, with its entitlements) before the app, both with the hardened runtime
  (`Resources/Toolkit.entitlements` has the microphone, which the runtime blocks otherwise). It also writes the short commit
  (`ToolkitCommit`, and `ToolkitModified` if the tree had changes) into the app's Info.plist for About. The app runs as an accessory (menu bar) app and only shows a Dock icon while its
  main window is open.
- Uses private APIs on purpose: SkyLight and others for the Window Switcher, TCC for the audio
  permission check, `responsibility_get_pid_responsible_for_pid` for grouping helper processes,
  `CGSSetSymbolicHotKeyEnabled` to take ⌘Tab and ⇧⌘3/4/5 from macOS, the Dock's
  `CoreDockSendNotification` (through `dlsym`) for Window Layout's Show the desktop, `SetsCursorInBackground`
  so the capture overlay can set the cursor without activating the app, AppKit's
  `_setPreventsActivation:` so a click in a menu bar panel (a popover) doesn't activate the app, and IOReport (through
  `dlopen`) for System Stats' CPU and GPU watts, subscribed to only while the power panel is open (or, on a
  Mac without a battery, which reports the whole draw, while the power stat is read).
- Nothing runs as root. Keep Awake's lid-closed option did before 0.19.3, through a rule in
  `/etc/sudoers.d` for `pmset -a disablesleep`; sudo can't tell which program asks, so any process
  could use it, and it was taken out. `LidSleep.swift` now only removes that rule at launch, putting
  sleep back on first. Don't bring back a sudoers rule or anything else another process could use.

## Layout

- `Sources/Toolkit/App`: shell. `main.swift` (dev flags, single instance), `AppDelegate` (the menu
  bar item's segments, the mixer popover, the main window), `MenuBar` (the one menu bar item), `AppModel` (`AppSection`, the sidebar sections),
  `MainView`, `GeneralConfig` (the app's own settings, such as the menu bar spacing and order),
  `AppNavigation` (how each app is told to go back or forward: a navigation swipe, or its Back and
  Forward menu items; Mouse's Back and Forward actions and the Finder tool's swipes share it),
  `MenuBarOrderView` (the order list on the Settings page), `Permissions`/`PermissionsView`/`PermissionsSheet` (see Permissions below), `ToolkitPanel` (the panel the toolkit's mark opens: every tool with its switch),
  `SettingsTransfer` (export and import of all settings), `Snapshot`, `WindowUnderPointer`
  (which app owns the window under a point, for tools that act on it), `Navigator` (the settings
  window: `MainWindow.make`, its history, `WindowTitle`, `SwipeNavigation`), `MenuBarPopover` (the
  panels that hang from the menu bar item), and `SettingsSearch`/`SettingsIndex` (see Search).
- `Sources/Toolkit/Mouse`, `Keyboard`, `Switcher`, `Layout`, `Mixer`, `Finder`, `Capture`, `Awake`, `Stats`, `AIUsage`, `Dock`: one folder per tool. Screen
  Capture uses ScreenCaptureKit for stills and recordings (AVAssetWriter, H.264), Carbon hotkeys for
  ⇧⌘2/3/4/5, Vision for the text in an area (`TextReader`), and non-activating panels (`CapturePanel`) so the app being captured keeps focus.
  The Audio Mixer sends all sound through Core Audio process taps while it's on (`MixerController.applyTaps`):
  one per app with sound open, by bundle ID, and a global one for the rest (software volume), each
  running the equalizer. Sound moved between two taps while it plays clicks unless both are already
  running, and a new tap never is: so a process only moves while it's quiet (heard by a listen-only
  tap meanwhile), unless its app has a volume of its own, and every change is made in place
  (`AppTap.update`), the taking tap first. A tap's device starts by itself when what it takes plays,
  but never stops by itself, which keeps the output and the Mac awake: `rearm` puts it back to
  waiting once nothing it takes has its output running. `--test-mixer-engine` checks all of it.
  Its equalizer is ten overlapping peaks an octave apart: `EqualizerCurve` sets them on the main
  thread so the curve meets each slider at its band (an accurate cascade graphic equalizer); the
  preamp is the user's, 0 dB to start, as in the Music app, and nothing is turned down on its own.
  Each tap's `EqualizerFilters` glides to it in double precision, then a look-ahead `PeakLimiter`
  just below full scale. Every sound through a tap is held back by that
  look-ahead (1.5 ms), equalized or not, so taps stay in line. `--test-equalizer` checks the curves,
  the filters and the limiter; `--measure-headroom <folder>` measures on real music how far each
  curve lifts peaks and how the limiter works (keep the music out of the repo).
  Mouse tells mice apart by `MouseIdentity` (`Mouse/HID.swift`): the Bluetooth address, or the serial
  number over USB, read from the I/O Registry, so two of the same model are two mice with their own
  settings, as the Bluetooth settings show them. A mouse with neither falls back to its model and
  transport (`modelKey`, the key before 0.20.0); a profile saved under that is copied to each
  connected mouse of the model that has an address or serial number, then dropped.
  A button can be given an action (`ButtonAssignment`, `Mouse/ButtonActions.swift`): one macOS numbers goes
  through the wheel tap, and one the mouse keeps to itself (a DPI switch) is diverted through its HID++ 2.0
  channel (`Mouse/HIDPP.swift`, `HIDPPButtons`: feature 0x1B04, on a thread of its own). A divert is gone
  when the mouse disconnects, so it's made again on each connection and undone on quit (`MouseController.stop`).
  Only mice connected directly: behind a receiver the channel is the receiver's.
  Back, Forward and Autoscroll are actions like the rest (Navigate and Autoscroll were switches before 0.28.0,
  migrated in `Profile.init(from:)`). Fixed and Curve give a notch a distance in points, not lines: the wheel
  tap makes the event continuous, as a trackpad's, with whole points and the lines carried
  (`WheelEngine.setDistance`). Smooth scrolling (`Mouse/Glide.swift`) steps once per frame of the display
  under the pointer, from its display link (paused between glides), never a timer, which beat against the frames. Apps size a line their own way (10 px in one, 40 or 50 in others, and some
  read only that the wheel moved), but most scroll a distance as given; don't go back to lines.
  `AIUsage` is System Stats' AI usage stat (`StatKind.ai`), owned by `StatsController` (`ai`), which sets it `active`
  while the stat isn't off; its card goes on System Stats' page. It reads only what a tool writes down itself, on a
  queue of its own (`AIUsageReader`: FSEvents and a slow timer, not System Stats' tick): no credentials, no network,
  no screen scraping, no changes to another tool's settings. Codex writes its
  limits into its session files (`CodexSource`, read from the end of the latest few). Claude Code's limits are only in
  its own `/usage` (no file, no documented interface without its credential), so it has tokens only, and it's off
  until turned on as its transcripts hold conversations. A provider is a source (`AIUsageSource`) and a tab. Token
  reading (`ClaudeTranscripts`) picks the figures out of each line's bytes (`TranscriptLine`) into a buffer from
  `ReadPages`: decoding lines whole took 280 MB on a first read, and malloc kept the large blocks it freed. A
  response's lines are counted once, at its last figure.
- The Keyboard tool (`Sources/Toolkit/Keyboard`): settings for each keyboard, by `MouseIdentity` as mice are,
  in two layers. Its key mapping (`UserKeyMapping` on that keyboard's own HID service, `KeyMapping`) swaps keys
  below every app, password fields included, merged with and given back to macOS's own Modifier Keys mapping.
  An event tap at the HID level (`KeyTranslator`, pure, `--test-keyboard`) puts right what Windows does
  differently, for keys from that keyboard alone: each key event's HID event names its sender
  (`KeySender`, through `dlsym`). Shortcuts go by the letter the layout in use types (`KeyLetters`), not
  QWERTY key codes; other tools' shortcuts and macOS's screenshot keys go by key code, as macOS matches them.
  A Windows key that belongs to another tool sends that tool's own shortcut (`KeyTargets`), so the tools
  stay as they are. Typing layouts switch the input source as each keyboard is typed on, holding the keys
  in batches until the main thread has; the bundled Portuguese – PC layout is generated in
  `TypingLayouts.swift` (`--test-keyboard-layout`) and numbers the keys left of 1 and beside the left ⇧ per
  keyboard type, as macOS swaps them on ISO ones.
- The Floating Dock (`Sources/Toolkit/Dock`): a ring of apps at the pointer, opened by the right ⌘, a
  shortcut or a mouse button with its action, and picked by direction. `DockOpening`: `.toggle` opens as
  the key goes up (the right ⌘ held waits for a letter or a ⌘ shortcut, never shows the ring), `.press`
  the moment it goes down, held open until it's let go. One event tap for its keys, clicks,
  wheel and moves. While it's open the real pointer is held still and hidden (`CGAssociateMouseAndMouseCursorPosition(0)`,
  `CGDisplayHideCursor` with `SetsCursorInBackground`) and the ring draws its own, moved by each event's deltas,
  which the tap then swallows, so apps below see no hover. Both are undone on close and belong to the process's
  connection, so a crash undoes them. A mouse button held for it lets its drags through the wheel tap to the dock's.
  Over macOS's Dock the pointer can't be hidden (the Dock keeps it showing), so a ring opened there draws no pointer of its
  own and follows the real one instead.
  It reads the Dock's `persistent-apps`, never writes it, and leaves the Dock alone.
- `Sources/Toolkit/System`: the pages under **System** in the sidebar, apart from the tools. For
  now **Tweaks** (`Tweaks.swift`, `TweaksView.swift`): macOS's own settings that System Settings
  doesn't show. See System pages below.
- `Sources/FinderExtension`: the Finder extension. It is sandboxed, so it only builds the right-click
  menu (reading `finder.json`, which its entitlements allow) and opens a `macos-toolkit://` URL that
  `FinderController.handle` acts on. Its `Info.plist` and entitlements are in `Resources/FinderExtension`.
- `Driver` (`ToolkitAudio.c`, its `Info.plist`) and `Sources/DriverShared`: the Audio Mixer's driver, an
  AudioServerPlugIn in plain C that `build.sh` compiles with clang, signs and puts in the app's Resources,
  and the memory it shares with the app (`Mixer/DriverLink.swift`). See The audio driver below.
- `Sources/Toolkit/UI/Components.swift`: shared settings-page building blocks (`Page`, `Card`,
  `SettingRow`, `ToggleRow`, `Banner`, `ViewState`, ...). Use these rather than new ad-hoc styling.
- `Resources`: `Info.plist` (the only place the version lives), app icon, and the translations:
  `<lang>.lproj/Localizable.strings` (and `InfoPlist.strings` for the permission prompts), the
  extension's in `Resources/FinderExtension/<lang>.lproj`. `build.sh` copies them into the bundles.
- Window Layout's placements (what's snapped where, and where each window was before) are saved
  to `layout-placements.json` a second after they change and on quit, with the boot time; windows
  closed since are dropped then. At launch only those still true are kept: the same window number,
  owned by the same process, still at the frame it was put at, on a display that's there (by UUID:
  a display's number can change), since the same boot. When a display goes, its snapped windows are
  snapped again where macOS moved them and remember it (`home`); when it's back, they return. A display
  that arrives as the main one renumbers every frame, leaving windows on it at their old size: those
  are snapped again where they are, and a record for a window on another display than it says is dropped.
- `App/Updater.swift`: updates from GitHub's list of releases (release candidates only with Include
  betas: see Release candidates). It looks at launch and once a day
  and only says so; installing is a click. A download is installed only if it's the app at the
  release's version and passes `SecStaticCodeCheckValidity` against the running app's designated
  requirement (same certificate, Finder extension included), then swapped in with
  `replaceItemAt` and relaunched by a small shell that waits for this process to end.
- `CHANGELOG.md`: what each version adds, changes and fixes (see Versions and releases).
- `LICENSE`: the Apache License 2.0, unchanged; the copyright line is in the README and on About.
- `scripts`: `build.sh`, `make-cert.sh` (local signing identity), `signing.sh` (unlocks its keychain
  for `build.sh` and `test-update.sh`, for a day, and puts it on the search list only while they sign:
  codesign finds no identity off it, so `signing_start` is always followed by `signing_end`; one build
  signs at a time, the others wait on a lock in `$TMPDIR`), `test-update.sh` (the updater
  against made-up releases), `test-persist.sh` (snaps kept across restarts), `strings.py` (the translations'
  check), `make-icon.swift` (the app icon;
  `KitIcon` in `Components.swift` and `MenuBarArt.toolkit` draw it too, keep them in step).
- `docs/images`: the README's screenshots. **None of them is a screenshot of the desktop**: every
  one is rendered from the app's own views with `--snapshot`, through the tools' `preview()`
  controllers, which use made-up data (a "Wireless Mouse", invented mixer apps and outputs, invented
  switcher rows, every known terminal rather than the installed ones, default shortcuts and
  folders). Never commit an image that shows anything from this Mac: real devices, apps, windows,
  window titles, files or folders. Screen captures made while testing stay in a scratch folder and
  are deleted.

## Conventions

- **A tool = a controller plus a config.** The controller is an `ObservableObject` that owns a
  `@Published var config` whose `didSet` saves it and applies the change. The config is a `Codable`
  struct with a tolerant `init(from:)` (every key optional, with a default) stored as JSON in
  `~/Library/Application Support/MacOS Toolkit/<tool>.json`.
- **Adding a tool:** a case in `AppSection` (title, symbol, colour), a view in `MainView`, a field in
  `SettingsFile` (optional, so old exports still import), a section in `README.md`.
- **System pages are not tools.** A tool is something the toolkit does: it has an Enabled switch,
  works while the app runs, and is undone when turned off or on quit. A System page changes macOS
  itself: no switch for the page, nothing undone on quit, and the Mac is the only record. Tweaks
  reads every value when the page shows and when the app comes to the front, writes straight to
  macOS (`CFPreferences` for preferences, `launchctl disable`/`enable` in the `gui/<uid>` domain for
  background tasks), and keeps nothing in a config or the settings export. The one exception, only when
  asked for: Keep my choices (`TweaksKeeper`, off to start with) remembers what was changed in the local
  defaults, not an export, and puts it back when the app starts and the Mac wakes, since a macOS update
  can reset these. No timer: an update means a restart. A service can't be stopped once it's running:
  launchd refuses to signal it and SIP to unload it (both measured), a plain SIGTERM can be declined, and
  we don't force it, so its row says it stops at the next restart. A tweak qualifies only if
  it's macOS's own setting, System Settings doesn't offer it, it needs no root, it can be read back,
  it has a known macOS default (what deleting the key gives, or a service running), and its row can
  say plainly what it changes and what turning it off breaks. Each is a `Tweak` case (its kind and
  what restarts) and a `TweakRow` on the page, worded so on means macOS's feature is on. Settings
  about something a tool also does stay in Tweaks, linked from the tool's page (Finder's), not
  mixed into it. The page reads every value as it's made (about 10 ms), so its first frame is the
  Mac's, not macOS's defaults turning into it; commands run through `posix_spawn`, since `Process`
  took 75 ms for one `launchctl`. A few Dock switches flipped in a row restart it once, after the
  last; Finder is restarted only from the button the page shows, since quitting it stops a copy.
  Never write one of macOS's settings to test: `--test-tweaks` reads them, times the read, and
  round-trips a scratch domain of our own.
- **Import merges, setting by setting** (`SettingsTransfer.merge`): what a file lacks stays as it is
  here. A setting that only holds on this Mac, because it goes with a grant made here, goes in
  `SettingsTransfer.localOnly`: never exported, never imported (none at the moment).
- **Search** (`App/SettingsSearch.swift`) finds the rows (`TweakRow`s too) listed in `App/SettingsIndex.swift`, which
  `scripts/settings-index.py generate` writes from the pages: a row is anchored by its title's key
  (row titles are `LocalizedStringResource`s for that), and search goes to it through
  `\.pageGoTo`. A new or renamed row is regenerated in the same commit; `check` must be clean.
  A title that only makes sense on its page ("Updates", "Speed") gets a `name:` written by hand in
  the index, as System Settings names its results ("Check for updates", "Cursor speed"), with its
  pt-PT; generating keeps it.
- **Settings pages** use `Page` and `Card`. Controls that change behaviour go through the config.
  A tool's page starts with `ToolHeader` (its name and the Enabled switch, bound to the config's
  `enabled`) and wraps the rest in `WhenEnabled`. Shortcuts are `Shortcut` values set with
  `ShortcutRow` (`UI/Shortcut.swift`); a tool lets its own shortcuts through while
  `ShortcutRecording.active`, so they can be recorded. A tool that can be in the menu bar passes
  `menuBar: MenuBarSwitch(...)` to `ToolHeader`, which puts "Show in the menu bar" under the
  Enabled switch, smaller, as the one place to turn it on. Its panel there is built like the others
  (header, rows, `PanelFooter`) and shown through `MenuBarPopover`, never a system menu.
  Rows that only show or count while the row above them is on (a switch's own options) go in
  `ChildRows`, set in under it as System Settings does, with nothing unrelated between them.
- **The settings window** is laid out as System Settings: a `NavigationSplitView` in an
  `NSHostingController` with the toolbar and title bridged from SwiftUI (`MainWindow.make`), and one
  history for the whole window (`Navigator`): every change of place, from the sidebar, a link, a
  search result or a menu bar panel, goes through `moved(to:)`, so back and forward (the toolbar's
  capsule, ⌘[ ⌘], a two-finger swipe) retrace it. A page within a page (a mouse's) is a place of its
  own, not a back button on the page.
- **Segmented pickers and the sidebar's list** bind through `.afterUpdate` (`Components.swift`): their
  selection is set during the view update, and setting a published value there is SwiftUI's "publishing
  changes from within view updates", which can leave the setting unapplied. `--test-publishing` checks the
  made-up Mouse page's controls, the segmented controls of most other pages, Tweaks' switches and the sidebar.
- **Linked settings** (`UI/LinkedSettings.swift`): when one setting holds another (Stay available
  keeps the display on), pass a `SettingLink` to both rows while it's in force, `.heldBy(...)` on the
  held one, which locks its control, and `.holds(...)` on the holder, and mark each row with
  `.settingAnchor(_:)`. Both show a badge, and clicking one scrolls to the other row and lights it up.
  The held setting keeps its own stored value, so it comes back when the link ends.
- **`@State` does not compile** here: in the macOS 27 SDK it is a macro and the Command Line Tools lack
  its plugin. Use `@StateObject private var x = ViewState(value)` instead (`ViewState` is in
  `Components.swift`). `@GestureState` and `@StateObject` are fine.
- **Event taps** go through `EventTap` (`App/EventTap.swift`), which runs each on a thread of its
  own: a tap in the path of the events holds up every key or click until it returns. The callback
  decides from state it owns or from `Locked` values the main thread keeps current, and hands
  anything else to the main queue; it never reads a controller's main-thread state directly.
  Returning nil swallows the event, so a handler that means to pass it returns it; never
  `?? Unmanaged.passUnretained(event)` a result that is nil on purpose. The front app comes from
  `FrontApp` (start it on the main thread before any tap), not from `NSWorkspace` on the tap thread.
- **The menu bar is one item** (`MenuBarItem` in `App/MenuBar.swift`): each tool that shows there
  adds a `MenuBarSegment`. A `MenuBarRow` of views (`MenuBarPartView`, `MenuBarImage`,
  `MenuBarText`, `MenuBarDivider`) lays the parts out but isn't in the button: the item shows them
  as one image, the button's own, drawn from a `MenuBarDrawing` (plain data, compared with the last
  so an unchanged reading makes no new image). macOS draws an item's image itself on every display,
  sharp at each one's resolution, and dims a template one on a display that isn't active; views in
  the button were copied there as a picture, never dimmed and blurry beside a 1x display. The image
  is a template while everything is in the label colours, and drawn in its colours (the
  recording's dot, memory under pressure) otherwise. The views draw through the same functions,
  so a `--snapshot` matches the item. Clicks
  arrive as if at the button's centre, so the part is found from `NSEvent.mouseLocation`. macOS
  ignores the button's highlight and state, so menus open with `MenuBarItem.open` (it sets the
  item's menu and clicks it, which keeps the item lit); panels hang from a part with
  `MenuBarPopover`, which lights it and closes on a click elsewhere or Esc.
  - A template image filled with a colour uses `.sourceIn`, keeping the colour's own opacity as
    macOS does.
  - **Up and down is macOS's**, as for every other item: never move the drawing display by display
    (it was, until 0.26.2: wrong on macOS 26, and jumping as the focus moved between displays). The
    item's image is a point taller than the row (23 pt), the row in its lower 22, the same at every
    scale. macOS centres an item's image in a 33 pt window: a 22 pt one lands half a point off, which
    the item rounds down and macOS's copy on the other displays doesn't, so it jumped a pixel (and
    blurred) with the focus; a 23 pt one lands on a whole point. The copy is made from the image as
    drawn for the active display, scaled, so the row can't sit differently at 1x and 2x either: half
    a point at 2x blurred once scaled to 1x. It ends level with the symbols on a 1x display with a
    30 pt bar and half a point under the middle on a notched one, on every focus. An alignment rect
    like a symbol's centres it too, but blurred on 1x: our hard edges showed it.
    `--test-menu-bar-focus <report> [rounds] [folder]` puts the focus on each display in turn (a
    window of its own, clicked) and measures a plain image, the toolkit's item and a symbol on every
    bar, item and copy; `--test-menu-bar-center` does one display at a time.
  - The row isn't in a window, so nothing lays it out later: a part lays its content out as soon
    as its size or insets change.
  - **No `NSTextField` in it**, not even a hidden one: on macOS 27 a text field inside a status item
    keeps the whole item redrawing, at 25–90% of a core while nothing changes. Text is
    `MenuBarText`, drawn by the item's image. Nothing is vibrant: macOS draws template icons in the
    plain label colour, and vibrancy gave ours a cast of the desktop behind. `--test-menu-bar-idle`
    puts real items in the menu bar and should read 0.0% for each kind of part; an observer of the
    button's appearance that draws again on every notice (setting the image sends one) loops.
  - **Parts don't change width** as their figures change: a segment's `widthOf` (or a column line's)
    is the widest its text gets, and the part keeps that width with the text against its right edge
    (`--test-menu-bar-widths`). Keep templates as small as what's really shown (stats stop at 99%,
    except in a pill).
    The volume keeps the width of "99%" (room for "100%" left a gap): `fitted` sets "100%" a little
    tighter, into the label's margins and the gap after the speaker.
  - **Pills are one design** (`MenuBarArt.pill`): System Stats, Keep Awake and the mixer all draw
    through it, so every pill is one width (44 pt) and every small pill another (20 pt), whatever
    it shows: 10 pt symbols and bold digits, room for "8:88", each part centred by its measured
    ink, not its box. A tool's pill passes a symbol, a share (nil for empty: off, muted) and text,
    a symbol, or nothing for the small one; never a pill of its own.
  - The spacing setting goes between parts only, not at the item's two ends, where macOS leaves its
    own gap as for any item.
  - An update costs about 5 ms (`--test-menu-bar`, release build), most of it macOS's, so only
    when something shown changes; System Stats updates it every couple of seconds.
  - `MenuBarArt` keeps every image it draws by what's in it, so only a fixed set goes through
    `cached`. An image with a changing time or figure in it goes through `latest`, which keeps the
    last one only: cached, the Keep Awake pill grew by ~80 MB a day.
- **Overlays are layers.** Full-screen overlays build `CALayer`s, not `draw(_:)`, which keeps a
  bitmap the size of each display (about 100 MB on large displays). Panels that call back into
  their owner hold it, or themselves, weakly; a cycle there kept every overlay alive.
- **Accessibility values are type-checked** (`attribute<T>` in `LayoutWindow` and
  `WindowCatalog`): an app can answer with anything, and a forced cast crashes the toolkit.
- **The Finder extension's URLs carry a token** that the app writes at launch (`finder-token`,
  0600) and checks in constant time; any app can open a `macos-toolkit://` URL. Actions only ever
  work on folders.
- **Logging** goes through `Log` (`App/Log.swift`): the system's `Logger`, subsystem
  `dev.jalves.macos-toolkit`, a category per tool. Never `NSLog`, whose text the system log shows as
  `<private>`. Errors are `.error`, what a trace needs (a tap started, a shortcut registered, an
  update installed) `.notice`, which is kept on disk; chatty detail `.info` or `.debug`. Mark what
  the toolkit chose (bundle IDs, pids, device UIDs, statuses, error descriptions) `privacy: .public`,
  and leave the user's own data (paths, text read from the screen, device names) private. A trace:
  `/usr/bin/log show --predicate 'subsystem == "dev.jalves.macos-toolkit"' --info --last 30m`.
- **Memory and CPU:** the settings window is released when it closes. Background work runs on
  change or on a slow timer, not on a fast poll; check with `--measure-idle` and `footprint`.
- Clean up after yourself (except Tweaks, which are macOS's settings set on purpose, and the Keyboard tool's
  typing layouts, which stay in the input menu while a keyboard uses them: macOS asks the user again each time
  a layout from outside Apple is turned on, so taking one out on quit asked at every launch): anything the app changes outside itself (Cmd-Tab, the screenshot keys,
  macOS's window tiling, device properties, Core Audio taps) is restored on quit, on `kill`, and at the next launch if the
  app crashed.
- **Languages:** English (the code's own text, no table) and Portuguese (Portugal), `pt-PT`. The app
  follows macOS unless Settings picks one (`GeneralConfig.language`, applied as the app's
  `AppleLanguages` at launch; a change takes a restart). Every text a person reads goes through the
  compiler's localization: `Text("…")`, `LocalizedStringKey` parameters (the `Components` all take
  one), or `String(localized: "…")` for a `String` (menus, alerts, AppKit, model titles). A
  `String` already in the reader's words goes into a key with `.verbatim(_:)`. A whole sentence is
  one key: never build one from pieces (`"When the \(grid ? "grid" : "list") appears"` leaves the
  inner words in English); write each sentence out. Numbers with decimals use
  `String(format:locale: .current, …)`. Names of macOS apps come from the system
  (`PanelFooter.name(ofAppAt:)`). Every new or changed text gets its `pt-PT` translation in the
  same commit, in the words macOS itself uses in pt-PT: look them up in the system's `.loctable`
  files rather than translating literally ("aplicação", "monitor" for a display and "ecrã" for
  the screen, "Sair", "pausa" for sleep, "o clipboard", "Spaces", "Gravação do ecrã",
  "deslocação" for scrolling, "menu de atalhos" for the right-click menu, "Verificar" for checking
  for updates, "Conceder acesso", "Permitido", the Music app's equalizer preset names). A system
  word for the same English text wins over a translation of our own. Tool names
  in pt-PT, in Portuguese only where it's what someone would say, and in English as a proper name
  otherwise (as Apple keeps Mission Control): Rato, Window Switcher, Gestor de Janelas, Misturador
  de Áudio, Finder, Captura de Ecrã, Keep Awake, Monitor do Sistema. `scripts/strings.py check` must be clean.
- Comments say why, not what; match the surrounding density. Prose in the UI and README is plain and
  short, no marketing words.
- Permissions: Accessibility (mouse wheel and buttons, switcher, Window Layout, Finder cut and swipes, the capture's Content
  Only window style, Keep Awake's Stay available, whose posted events macOS drops without it), System Audio Recording (mixer), Screen Recording (capture, and the switcher's
  previews) and Microphone (capture). Not Input Monitoring: Mouse listens to each mouse to tell them
  apart, which macOS allows with Accessibility, and no app can ask for it alone. `App/Permissions.swift`
  reads and asks for them, and says what each tool needs with its settings as they are
  (`permissionNeeds`): turning a tool on shows `PermissionsSheet` for what's missing, and Overview
  warns from the same lists. A tool that comes to need a new permission adds it there, as
  `.required` (what the tool is for: its page's settings stay locked, through `WhenEnabled` and
  `Permissions.ready`, until it's granted) or `.optional` (one feature, which says so itself).
  Anything that uses a permission must pick it up when it's granted while the app runs, by
  checking again on a timer or at each use, never once at launch. Screen
  Recording granted after launch reads as `needsRestart` (TCC's record says yes, the process
  still no) until the app restarts itself with `Relaunch`. The Finder extension is a separate switch macOS keeps off
  until it is turned on
  (`pluginkit -e use -i dev.jalves.macos-toolkit.finder`, which the Finder page's button runs).
  The app is signed with a local self-signed identity (`MacOS Toolkit Dev`) so macOS keeps the grants
  across rebuilds; ad-hoc signing makes macOS forget them. The identity is in a keychain of its own
  (`~/Library/Keychains/macos-toolkit-signing.keychain-db`), with its own password, which `build.sh`
  asks for when it's locked; it then stays unlocked until 24 hours pass without a build
  (`scripts/signing.sh`). Anything that can sign with it gets the toolkit's permissions, and installed
  copies take updates signed with it. Never make a new one: every installed copy would refuse its
  updates, and macOS would forget the grants.
  An agent can't type that password. Before a `build.sh` (an install, a publish), check without a
  prompt whether it's unlocked: `source scripts/signing.sh; signing_unlocked && echo unlocked`.
  If it's locked, run the build in the user's Terminal panel, where they type the password; never
  call `security unlock-keychain` yourself or let a build fall back to ad-hoc signing.
- **The audio driver** is a preview (`MixerConfig.usesDriver`, local-only), and is meant to replace taps
  altogether once it's stable. Taps stay the default for now, and the mixer goes back to them if the
  driver can't link or its device never shows (`MixerController.startDriver`).
  - It's installed only by the switch on the mixer's page, through macOS's password dialog
    (`DriverInstall.run`), never by an update or a launch. Nothing stays running as root. The app's folder
    is the user's, so the driver is copied first to a place only root can write, stripped of ACLs and
    open modes, and has to pass `codesign` against the app's own certificate there before it goes into
    `HAL`. A copy signed ad hoc has no certificate to name and refuses to install it.
  - It has its own version, `CFBundleVersion` in `Driver/Info.plist`, not the app's: a release that leaves
    the driver alone asks nothing of anyone. **Any change to `Driver/` or `DriverShared.h` that ships goes up
    by one there**, and a change to the shared memory's layout also raises `DRIVER_SHARED_VERSION`. A driver
    update matters, so a copy with another driver than it brought doesn't carry on without it: the mixer
    is off (`driverBlocked`, sound plays as usual), an alert says so once per driver version, and the sidebar's
    warning and the page's Update stay until it's done. One that's been removed is its own case
    (`driverRemoved`): a watch on its folder (a kqueue source, no polling) says so as soon as it goes, while
    coreaudiod still has it loaded and it keeps working, with an alert once each time it goes and Install.
  - The driver gives its memory's name only to a process signed like the toolkit, by the certificate's hash
    compiled in by `build.sh`, so a new identity would also orphan every installed driver. It reads the app
    from disk to check, which `_coreaudiod` can't under a home folder: test through a copy in `/Applications`.
  - While it's on, its device is macOS's default output and `output` is the real one behind it, chosen in
    the mixer's list. macOS's own picker works too: another output made the default is followed, and the
    device goes back in front (`MixerDriver.follow`). macOS has nothing to move while the default stays, so
    `DriverRoutes` does what it would: headphones take over as they appear, when an output goes the latest
    choice still there comes back, and the chosen output gets the sound back when it returns (a monitor
    unplugged or asleep). Only a choice counts, not an output the sound fell back to; the list is saved
    (`driverOutputsChosen`, in the defaults, so not in an export). The real output starts and stops off the main thread, since Bluetooth can take a second.
  - Sound is played by time, not by how much is queued, which is what keeps a picture with it. macOS tells
    an app when what it writes is due (`mOutputTime`, a whole buffer after the write), and the app adds the
    device's reported latency to time its picture. The driver passes that time with each write
    (`lastWriteOutputHost`, read whole through `writeSequence`), and each cycle of the real output plays the
    frame due at its own time stamp, less what's held back: its buffer, its safety offset and the slack, all in the
    reported latency with the limiter's look-ahead. The driver's clock follows the real output and is nudged to
    hold that; nothing is resampled. `--test-driver-sync` measures it: within a few ms with large buffers.
  - The real output comes up after a sound has started. With a long write (20 ms or more, a player's), what's
    past its time is dropped, so the picture stays with it. With a short one, what's come since is played
    rather than dropped, up to 0.3 s and with no leading silence, or a short sound would be lost, and the clock
    (up to 8 ms a second) or a moment of silence takes the extra away. It stays up 3 s after the sound stops. After
    a gap in what's playing, the backlog is dropped.
  - Its device exists only while the toolkit does: a killed toolkit is noticed within a second, a hung one
    in 15, and macOS moves sound to a real output. `--test-driver-crash` checks it.
  - Nothing on its audio thread allocates, logs or takes more than the shortest lock. A bug there stops
    sound for the whole Mac.
- **Development flags** (`--test-*`, `--list-*`, `--dump-*`, `--snapshot`, `--measure-idle`, the
  `layoutTrace` default) are compiled in only with `TOOLKIT_DEV`: debug builds, and `build.sh --dev`.
  Started through `open`, the app is the one macOS asks about, so in a released build any process
  could use them to capture the screen or post input with the app's permissions. A new flag or
  dev-only default goes inside `#if TOOLKIT_DEV`. Tests run through the app bundle need
  `build.sh --dev` (and `--install` for the installed app's); install a plain build afterwards.

## Building and checking

```bash
swift build                                  # compile check
./scripts/build.sh                           # build "build/MacOS Toolkit.app"
./scripts/build.sh --install                 # also copy to /Applications and relaunch (and Finder, if the extension is on)
./scripts/build.sh --dev [--install]         # with the development flags, for the tests run through the app bundle
.build/debug/Toolkit --snapshot out.png [mouse|switcher|layout|mixer|finder|capture|stats|general|tweaks] [light]   # tweaks: macOS's defaults with two changed, not this Mac's (with `running`, Tips off and still running)
.build/debug/Toolkit --snapshot out.png mouse device [scrolling|buttons] [light]   # the made-up mouse's own page, not the list, on that tab (Pointer otherwise)
.build/debug/Toolkit --snapshot out.png general search=battery  # the sidebar with that search's results
.build/debug/Toolkit --snapshot out.png mixer tall [light]      # any page, twice as tall, for the whole of a long one
.build/debug/Toolkit --snapshot out.png stats <cpu|memory|network|disk|gpu|power> [light]   # that stat's tab of the System Stats page
.build/debug/Toolkit --snapshot out.png stats disk tall [inside] [light]   # the Disk tab with a made-up disk's map; inside, opened at its home folder
.build/debug/Toolkit --snapshot out.png disk-map [inside] [light]   # What Takes Space alone, from the made-up disk, for the README
.build/debug/Toolkit --snapshot out.png mixer driver=<installing|removing|starting|on|outdated|removed|removed-loaded|failed-install> [light]   # the mixer's page, tall enough for the driver's line in that state
.build/debug/Toolkit --snapshot out.png capture text [light]   # Screen Capture's page with Copy text from the screen on
.build/debug/Toolkit --snapshot out.png switcher rows=6 [light]   # the Window Switcher's page with that many rows set, more than the made-up laptop has room for
.build/debug/Toolkit --snapshot out.png mixer-popover [light] [outputs] [software] [equalizer] [per-output] [simple]
.build/debug/Toolkit --snapshot out.png capture-toolbar [light] [video]
.build/debug/Toolkit --snapshot out.png capture-text [light] [none|reading]   # the card after ⇧⌘2, with made-up text
.build/debug/Toolkit --snapshot out.png volume-hud [light]      # the volume keys' bar: whole steps, part of one, muted
.build/debug/Toolkit --snapshot out.png switcher-grid [light]   # drawn stand-ins, no real windows
.build/debug/Toolkit --snapshot out.png switcher-list [light] [colors] [many] [search=text]   # the list, with app colours, fourteen apps, or a search
.build/debug/Toolkit --snapshot out.png switcher-grid [light] [colors] [many|crowded] [medium|large] [row]   # the grid, with medium or large app icons rather than small, or in one row some way along; crowded: 70 windows, scrolled some way down
.build/debug/Toolkit --snapshot out.png menu-bar [light]        # the menu bar item in a few states, on a drawn strip
.build/debug/Toolkit --snapshot out.png stats-bar [light]       # System Stats in each look and layout, from made-up readings
.build/debug/Toolkit --snapshot out.png stats-panel [cpu|memory|network|disk|gpu|power|ai ...] [claude] [light]   # claude: AI usage with Claude Code alone, on its chart
.build/debug/Toolkit --snapshot out.png toolkit-panel [light]   # the panel the toolkit's mark opens, from the tools' previews
.build/debug/Toolkit --snapshot out.png permissions [light]     # the Permissions page, every one granted
.build/debug/Toolkit --snapshot out.png switcher no-access [light]   # any page as without Accessibility: locked settings, sidebar warnings
.build/debug/Toolkit --snapshot out.png permissions-sheet [light] [done|restart]   # the sheet a tool shows as it's turned on
.build/debug/Toolkit --snapshot out.png mouse-panel [light]     # the Mouse panel, with the made-up mice
.build/debug/Toolkit --snapshot out.png mouse-copy [light]      # Copy Settings from the made-up mouse, one of the others ticked
.build/debug/Toolkit --snapshot out.png layout-panel [light]    # the Window Layout panel, for a TextEdit window
.build/debug/Toolkit --snapshot out.png awake-panel [light] [off]   # Keep Awake's panel, part way through a session or off
.build/debug/Toolkit --snapshot out.png menu-bar-strip [light]  # the item in a drawn menu bar, for the top of the README
.build/debug/Toolkit --snapshot out.png layout-grid [light]     # the Window Layout grid over a drawn desktop
.build/debug/Toolkit --snapshot out.png layout-slots [light]    # its layouts bar while dragging
.build/debug/Toolkit --snapshot out.png layout-suggest [light] [many]  # the windows it offers for the rest of a display; many: more than fit, scrolled some way down
.build/debug/Toolkit --snapshot out.png layout-tabs [light]     # windows sharing a slot, with their tabs
.build/debug/Toolkit --snapshot out.png layout-snap [light]     # the snap grid's dots, and where ⌃⌥S puts a window a little off them
.build/debug/Toolkit --snapshot out.png layout [tabs|keyboard] [light]  # that tab of the Window Layout page
.build/debug/Toolkit --test-capture <folder> [app]   # each screenshot kind and short recordings, with a report
.build/debug/Toolkit --test-recording        # the app's recording path: start, stop button, discard
.build/debug/Toolkit --test-layout [report]  # geometry, then a helper's windows placed for real (run with open -n)
.build/debug/Toolkit --test-snap [report]   # the installed app's snaps, for real, on a helper's windows: edges, corners, gaps, out and back, every display (install first; open -n; leave the mouse alone)
.build/debug/Toolkit --test-show-desktop [report]   # Show Desktop on and off, called and by its keys through the installed app (open -n; every window moves a moment)
.build/debug/Toolkit --test-displays [report]   # snaps follow a display that goes and comes back: one made a mirror for a moment (two displays; open -n; they flicker)
.build/debug/Toolkit --test-gap [report]    # a maximized and a half window follow each change of gap (open -n)
.build/debug/Toolkit --test-drag [report]   # real drags on a helper's window macOS tiled, and resizes: which the drag watcher takes for a move (open -n; leave the mouse alone)
.build/debug/Toolkit --measure-idle <file>   # memory idle, with the settings window, and after (run with open -n, app quit first)
.build/debug/Toolkit --test-wheel <report>   # one scroll notch through the installed app's wheel tap: what comes out (open -n)
.build/debug/Toolkit --log-wheel <file> [s]  # every scroll event for a while, as macOS hands it over and as apps get it (open -n)
.build/debug/Toolkit --test-menu-bar         # CPU per update of a real menu bar item, minus the idle loop
.build/debug/Toolkit --test-menu-bar-clicks  # every point across the item goes to the part it's over
.build/debug/Toolkit --test-menu-bar-idle    # each kind of part, in a real menu bar item, costs nothing left alone
.build/debug/Toolkit --test-menu-bar-widths  # each part keeps its width as its figure changes
.build/debug/Toolkit --test-menu-bar-tint <png>   # coloured text in a real menu bar item, captured (open -n; delete the png)
.build/debug/Toolkit --test-menu-bar-center <report>   # where test items, the toolkit's and everyone else's are drawn against the middle of each menu bar (build.sh --dev; open -n the bundle)
.build/debug/Toolkit --test-menu-bar-focus <report> [rounds] [folder]   # the same with the focus on each display in turn, the item and macOS's copies; keeps the bars' pictures in folder (as above; clicks its own window, so leave the mouse alone)
.build/debug/Toolkit --test-stats            # every stat read from this Mac, what a reading costs, and nothing read while off
.build/debug/Toolkit --test-ai-usage         # the sources on made-up files: limits, a response counted once, half a line, a restart, a new format; the transcript scanner; warnings
.build/debug/Toolkit --list-ai-usage         # what's read from this Mac's own files, as figures, and what the first read costs
.build/debug/Toolkit --measure-ai-usage [s]  # the reader on this Mac's files: time to the first figures, its cost left alone, stopping, and a changed file read
.build/debug/Toolkit --test-disk-history    # the settings window's back and forward through the made-up disk map, by ⌘[ and ⌘], in a window never shown
.build/debug/Toolkit --test-disk-space      # the disk map of a made-up folder against what went in, then this Mac's disk scanned for real (changes nothing): time, items kept, memory, a cancel
.build/debug/Toolkit --test-stats-panels     # each stats panel costs nothing left alone, and one closed from a real menu bar item is let go of; the page's tabs read their stat, and nothing once the window closes
.build/debug/Toolkit --test-glide            # smooth scrolling against the main display's real frames: a 120 Hz timer's ticks per frame, then a notch and a spin by the old glide and the new, frame by frame (posts nothing)
.build/debug/Toolkit --test-navigation       # what Back and Forward do with each button in each kind of app, posting nothing; settings from before 0.28.0 read into button actions and points; a notch's distance and lines as apps get them; with Accessibility (open -n the dev bundle), Finder's Back and Forward found
.build/debug/Toolkit --test-tweaks           # every tweak read from this Mac (changes nothing of macOS's), and the preference round trip on a scratch domain
.build/debug/Toolkit --test-taps [report]    # a tap keeps up while the main thread is stuck (run with open -n)
.build/debug/Toolkit --test-awake <report>   # Keep Awake's assertion, times and one mouse drift (open -n)
.build/debug/Toolkit --test-nudge <report>   # which posted input resets the idle time chat apps read (open -n; leave the mouse alone)
.build/debug/Toolkit --test-settings        # export leaves out local-only settings; import merges and keeps the rest
.build/debug/Toolkit --test-shortcuts        # config migration, and which macOS screenshot shortcuts clash
.build/debug/Toolkit --test-text             # drawn text and QR codes through the text reader, against what went in; the helper's time and our memory
.build/debug/Toolkit --test-toolbar          # the capture toolbar's panel against its content
.build/debug/Toolkit --test-overlay [png]    # what the capture overlay costs in memory; with open -n, a picture of it
.build/debug/Toolkit --test-highlight        # the window highlight sits right above its window
./scripts/test-update.sh                     # the updater against made-up releases served from this Mac (build first)
./scripts/test-persist.sh                    # snaps kept across a quit, a kill and a crash of the installed app, which it restarts (install first; leave the mouse alone)
.build/debug/Toolkit --test-switcher-displays [report]   # the list for each display, with the windows open now: each where most of it is (open -n)
.build/debug/Toolkit --test-switcher-previews   # times the grid's pictures of real windows; keeps none
.build/debug/Toolkit --test-catalog-startup [report]   # how the list fills from nothing, when apps don't answer at first, and when it has missed everything (build.sh --dev; open -n the bundle)
.build/debug/Toolkit --test-switcher-search     # what a search finds and how app colours are chosen, from made-up apps
.build/debug/Toolkit --list-search <text> [file]   # what a search finds on this Mac; with Accessibility (build.sh --dev; open -n the bundle), the open windows too
.build/debug/Toolkit --list-badges              # the numbers on Dock icons, and what reading them costs (build.sh --dev; open -n the bundle)
.build/debug/Toolkit --list-windows [--counts <file>]   # what the Window Switcher would list; with --counts, how many and the lookups it took
.build/debug/Toolkit --list-suggestions [file]  # per display, what Window Layout would offer for the rest
.build/debug/Toolkit --dump-menus <app> [file]  # an app's menu items with key equivalents and identifiers
.build/debug/Toolkit --list-audio            # what the Audio Mixer sees
.build/debug/Toolkit --list-mice             # the mice the Mouse tool sees, what each is saved under, and its charge
.build/debug/Toolkit --list-mouse-controls [file]   # each device's HID++ features and controls, which can be diverted, asked without changing anything (build.sh --dev; open -n the bundle; a Bluetooth one asleep doesn't answer)
.build/debug/Toolkit --snapshot out.png dock-ring [light] [far] [letters] [slot=N]   # the Floating Dock's ring, made-up apps, one pointed at (the top one, or place N, to see where its cards go); far, out on one of its windows
.build/debug/Toolkit --capture-dock <folder>   # the real ring, glass and all, at the pointer with this Mac's apps, pictured with what's behind it (build.sh --dev; open -n the bundle; delete the pictures)
.build/debug/Toolkit --test-dock-cursor <report>   # the pointer put over macOS's Dock and in the middle, the ring opened: whether one pointer shows (build.sh --dev; open -n the bundle; moves the pointer, so ask and leave the mouse alone)
.build/debug/Toolkit --test-hidpp           # the HID++ channel and diverted buttons on a made-up mouse: an open refused as on a wake (kIOReturnNotReady), retried until it works, a mouse slow to answer, 30 arrivals and removals, each open closed once and every buffer freed (touches no mouse)
.build/debug/Toolkit --test-publishing       # each control on the made-up mouse's page, then the other pages' segmented controls, Tweaks' switches and the sidebar, changed in code in a window never shown: no SwiftUI publishing-in-update issue, and the mouse's setting changes
.build/debug/Toolkit --test-audio-access <report>   # the microphone and an audio tap work as signed (build.sh --dev; open -n the bundle)
.build/debug/Toolkit --test-mixer-engine <report>   # the mixer on a quiet tone from a helper app: clicks when it pauses, has its volume changed or the equalizer switched, and sleep once it stops (build.sh --dev; open -n the bundle; nothing else using the mixer, so quit the installed app)
.build/debug/Toolkit --test-mixer-mic <report>   # a helper opens the microphone alone, as a call app's preview does, with the mixer's taps waiting: whether its input starts, which taps go and which run, on a path forced on where inputs aren't held up, and what a tap running in silence costs (build.sh --dev; open -n the bundle; quit the installed app)
.build/debug/Toolkit --test-driver <report>        # the audio driver end to end, installed: a tone through it, a volume, its cost, the microphone (build.sh --dev; open -n a copy in /Applications; quit the installed app)
.build/debug/Toolkit --test-driver-long <report> <seconds>   # a tone through the driver with others joining: what's queued, how the clocks settle, gaps (as above)
.build/debug/Toolkit --test-driver-sync <report>   # a click from a client with each buffer size: when it's heard against when the device says it would be, which a picture is timed by (as above; plays quiet clicks)
.build/debug/Toolkit --test-driver-sounds <report>  # short sounds from a stopped output: how much of each is heard; and a recording's system audio, leaving this process out and not (as above; nothing else playing, or the output never stops)
.build/debug/Toolkit --test-driver-outputs   # where sound goes on the driver as outputs come and go: headphones, a display, the last one used (no sound)
.build/debug/Toolkit --test-driver-eq <report>     # the same equalizer through taps and the driver, measured at each band against its slider (as above)
.build/debug/Toolkit --test-driver-crash <report>  # the toolkit killed and frozen with the driver the default output: how soon sound moves back (as above)
./scripts/driver.sh install|remove           # the last build's driver on this Mac, for development: asks for your password, restarts coreaudiod
.build/debug/Toolkit --test-volume           # the volume keys' steps, and saved software volumes on the even scale
.build/debug/Toolkit --test-keyboard         # a Windows keyboard's keys through the translator, on made-up events, and its cost per key
.build/debug/Toolkit --test-keyboard-layout [keep]   # Portuguese – PC installed in ~/Library/Keyboard Layouts, typed through, removed (keep leaves it)
.build/debug/Toolkit --list-keyboards        # the keyboards the Keyboard tool sees, which count as keyboards, their key mapping
.build/debug/Toolkit --log-keys <file> [s]   # every key event with the keyboard it came from, key codes only (build.sh --dev; open -n the bundle)
build/MacOS\ Toolkit.app/Contents/MacOS/Toolkit --measure-headroom <folder>   # each curve on the music in a folder: how far it lifts peaks, and the limiter's work (build.sh --dev, release speed)
.build/debug/Toolkit --test-equalizer        # each preset's curve against its sliders, tones through the filters, the limiter at full scale, a preset change mid-tone, five-band equalizers read into ten
.build/debug/Toolkit --show-hud              # the volume bar, for a few seconds
```

`defaults write dev.jalves.macos-toolkit layoutTrace <file>` (read at launch, `defaults delete`
to stop) makes the app write each decision of Window Layout's drag path to that file: the window
under the press, why a drag was ignored, the target, what was placed. Use it when a snap doesn't
happen, with `--test-snap` or by hand.

```bash
python3 scripts/strings.py check             # every text has its pt-PT, none left over, the same %@ in each
python3 scripts/settings-index.py check      # every settings row is in the search's index, none left over
python3 scripts/strings.py update            # adds the missing keys to the tables, in English, to translate
python3 scripts/strings.py audit             # literals that look shown but are never looked up (noisy)
"build/MacOS Toolkit.app/Contents/MacOS/Toolkit" --snapshot out.png general -AppleLanguages '(pt-PT)'  # a page in Portuguese (after build.sh --dev: the tables are in the bundle)
```

`Package.swift` links with `-platform_version macos 15.0 27.0`: the Command Line Tools otherwise
record the deployment target as the SDK, and macOS then draws the app in its pre-26 style (old window
buttons, toolbar, sidebar and controls). Keep the second number at the SDK in use. Window snapshots
(`--snapshot` of a page) are drawn by the views, in a window that's never shown, like every other
snapshot: nothing appears on screen and nothing is read from it. The glass sidebar and toolbar are
drawn by the window server, not the views, so `MainView.drawnChrome` draws stand-ins for them
(the search field, the sidebar's rows, the back and forward capsule with the title).

There is no test suite. Check UI changes by rendering `--snapshot` images in both light and dark and
looking at them (in Portuguese too, where words run longer), and check behaviour by running the installed app. Keep idle CPU near zero: a hidden
SwiftUI view that animates still costs CPU. The mixer's Core Audio taps stay up while it's on (see
the Audio Mixer note above) and must stay idle in silence.

## Versions and releases

Version `X.Y.Z` follows semver. A version goes through three stages: it's **worked on**, it's
**released** (a local commit and tag), and it may be **published** (pushed to GitHub). Only the user
starts a release or a publish.

### While a version is worked on

The version being worked on is the one after the last release: the **next minor** by default
(`0.9.0` after `0.8.0`). It's a major only when the user says so, and a patch only when the user
asks for a fix-only release. From the first change after a release:

- `Resources/Info.plist` carries it: `CFBundleShortVersionString` is `X.Y.Z`, and `CFBundleVersion`
  is one more than at the last release (a plain integer build number, never reset). The **Overview**
  page reads `CFBundleShortVersionString`, so don't hard-code a version anywhere else.
- `CHANGELOG.md` has it as its top entry, headed `## X.Y.Z (unreleased)`.
- Every user-visible change goes into that entry **in the same commit as the change**, under
  `### Added`, `### Changed` or `### Fixed` (leave out a heading with nothing under it). Each item
  starts with the bold tool name (`- **Window Layout:** …`) and is a line or two in the README's
  plain voice. Internal-only changes (refactors, dev flags, tests) stay out.

### Releasing X.Y.Z

When the user asks for a release, in one commit:

1. `CHANGELOG.md`: replace `(unreleased)` with the release date, so the heading reads
   `## X.Y.Z (YYYY-MM-DD)`. Check the entry covers everything user-visible since the last tag
   (`git log vPREVIOUS..HEAD`), and drop empty headings. If the user wants a different number than
   the one worked on, rename the entry and the plist to it here.
2. `Resources/Info.plist`: confirm it says `X.Y.Z`. Search for the previous version with
   `grep -rIn "<previous>" . --exclude-dir=.git --exclude-dir=.build --exclude-dir=build` and update
   any other hit (README, docs). `CHANGELOG.md` keeps its old versions, of course.
3. `README.md`: the tool table, the tool's section, and the project layout tree if a folder was
   added. If a page changed visibly, render new screenshots into `docs/images` (a `-light` and a
   `-dark` image each, from `--snapshot`) so the README doesn't show an old UI.
4. Look at every image in `docs/images` and check it shows only preview data, nothing from this Mac.
5. Commit as `chore: release X.Y.Z` and tag `vX.Y.Z` on that commit. Both stay local until the user
   asks to publish.

### Publishing

Only when asked; it pushes to GitHub:

```bash
./scripts/build.sh
ditto -c -k --keepParent --norsrc "build/MacOS Toolkit.app" "MacOS-Toolkit-X.Y.Z.zip"
git push origin main vX.Y.Z
gh release create vX.Y.Z "MacOS-Toolkit-X.Y.Z.zip" --title "X.Y.Z" --notes-file notes.md
```

The installed apps update themselves from this: the zip must be named `MacOS-Toolkit-X.Y.Z.zip`,
hold `MacOS Toolkit.app` at its top, and be built by `build.sh` with the `MacOS Toolkit Dev`
identity, without `--dev`. Check `codesign -dv` on the built app first: `build.sh` falls back to
ad-hoc signing when the identity is missing, and an ad-hoc build is refused by every installed copy;
`flags=0x10000(runtime)` should show, and `ToolkitDev` must not be in its Info.plist.
`Authority=MacOS Toolkit Dev` should show for the app, for `Contents/PlugIns/FinderExtension.appex` and for
`Contents/Resources/ToolkitAudio.driver` alike, `ToolkitCommit` should be the tagged commit, and `ToolkitModified` should be false (built
from a clean tree).

The release is named `X.Y.Z` with tag `vX.Y.Z`. Its notes are the version's `CHANGELOG.md` entry
(without the heading), then the install block from the previous release (unzip into
`/Applications`, `xattr -dr com.apple.quarantine`, grant Accessibility; the app is self-signed, not
notarized), ending with the Claude Code attribution line. Delete the zip and notes file afterwards.

### Release candidates (betas)

A beta is a release candidate of the version being worked on, and only `-rc.N` counts: `0.26.0-rc.1`,
then `0.26.0-rc.2`, then `0.26.0`. Only when the user asks for one; it's for trying a version on real
installs before it's final. Installed copies from 0.25.0 on take it if **About → Include betas** is on
(`GeneralConfig.betaUpdates`, off to start with). Earlier copies never do.

It's published as above, with these differences:

- `Resources/Info.plist`: `CFBundleShortVersionString` is `X.Y.Z-rc.N` (the updater refuses a download
  whose version isn't the release's) and `CFBundleVersion` goes up by one, as ever. Back to `X.Y.Z` for the final one.
- The tag is `vX.Y.Z-rc.N`, the zip `MacOS-Toolkit-X.Y.Z-rc.N.zip`, and the commit `chore: release X.Y.Z-rc.N`.
- `CHANGELOG.md` stays `## X.Y.Z (unreleased)`: a candidate has no entry of its own. Its notes are that
  entry so far, under a line saying it's a release candidate.
- **Always `--prerelease`:** it's what keeps it from every copy before 0.25.0, which read an unmarked
  `-rc.1` as newer than its final version, and off GitHub's "latest". Copies from 0.25.0 on go by the name.

```bash
gh release create vX.Y.Z-rc.N "MacOS-Toolkit-X.Y.Z-rc.N.zip" --title "X.Y.Z-rc.N" --notes-file notes.md --prerelease
```

A final version is offered over its candidates, with the toggle on or off, and its notes don't repeat
theirs. `scripts/test-update.sh` checks the order and what's offered, and installs a candidate.

### After a release

The next change starts the next version: bump `Resources/Info.plist` to the next minor (and
`CFBundleVersion` up by one), and add a new `## X.Y.Z (unreleased)` entry at the top of
`CHANGELOG.md`, in the same commit as that first change.

## Git

Conventional commit subjects (`feat:`, `fix:`, `docs:`, `refactor:`, `chore:`), lowercase, no period;
a body when the why isn't obvious. Commit to `main` directly for this personal repo, unless asked for
a branch. Don't push, tag-and-push or publish a release without being asked.

Several agents may work in this same worktree at once, each on a different feature. Changes you
didn't make (modified or untracked files in `git status`) are another agent's work in progress:
ignore them, don't revert, stash, reformat or commit them, and stage only the files you changed.
