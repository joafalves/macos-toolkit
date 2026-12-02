import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let model = AppModel()
    private var mouse: MouseController!
    private var keyboard: KeyboardController!
    private var switcher: SwitcherController!
    private var layout: LayoutController!
    private var mixer: MixerController!
    private var finder: FinderController!
    private var capture: CaptureController!
    private var awake: AwakeController!
    private var dock: FloatingDockController!
    private var stats: StatsController!
    /// The panel hanging from a part: the toolkit's, or System Stats'.
    private var panel: MenuBarPopover!
    /// The mixer while it's open; nil from the moment it starts closing, so
    /// a click during its fade opens a new one rather than closing it again.
    private var mixerPopover: NSPopover?
    /// One fading out, until it has closed.
    private var closingMixer: NSPopover?
    private var popoverMonitors: [Any] = []
    private var resignObserver: NSObjectProtocol?
    /// The toolkit's one menu bar item, with a segment for each tool that has
    /// a place there.
    private var menuBar: MenuBarItem!
    private var menuBarUpdates: [AnyCancellable] = []
    private var window: NSWindow?
    private var termSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before the tools: their taps read it from their own threads.
        FrontApp.start()
        mouse = MouseController()
        keyboard = KeyboardController()
        switcher = SwitcherController()
        switcher.start()
        layout = LayoutController()
        layout.start()
        mixer = MixerController()
        mixer.openMixer = { [weak self] in self?.showMixer(from: .mixer) }
        mixer.start()
        finder = FinderController()
        finder.start()
        capture = CaptureController()
        capture.onOpenSettings = { [weak self] in self?.show(.capture) }
        capture.start()
        awake = AwakeController()
        awake.start()
        dock = FloatingDockController()
        dock.start()
        TweaksKeeper.shared.start()
        stats = StatsController()
        // `--measure-idle` with `--without-stats`: the cost of the rest, with
        // nothing saved to the user's settings.
        if measureIdlePath != nil, CommandLine.arguments.contains("--without-stats") {
            stats.persists = false
            stats.config.enabled = false
        }
        stats.start()
        model.permissionNeeds = { [unowned self] section in
            switch section {
            case .mouse: return mouse.permissionNeeds
            case .keyboard: return keyboard.permissionNeeds
            case .switcher: return switcher.permissionNeeds
            case .layout: return layout.permissionNeeds
            case .mixer: return mixer.permissionNeeds
            case .finder: return finder.permissionNeeds
            case .capture: return capture.permissionNeeds
            case .awake: return awake.permissionNeeds
            case .dock: return dock.permissionNeeds
            case .stats, .welcome, .general, .permissions, .about, .tweaks: return []
            }
        }

        model.restartNeeded = { [unowned self] section in
            switch section {
            case .mouse: return mouse.wheelTapFailed
            case .keyboard: return keyboard.tapFailed
            case .switcher: return switcher.tapFailed
            case .layout: return layout.tapFailed
            case .finder: return finder.tapFailed
            case .dock: return dock.tapFailed
            default: return false
            }
        }

        menuBar = MenuBarItem()
        menuBar.onClick = { [weak self] kind, rect, right in self?.menuBarClicked(kind, at: rect, right: right) }
        panel = MenuBarPopover(menuBar: menuBar)
        // Back to reading only what the menu bar needs.
        panel.onClose = { [weak self] in self?.stats.panel = [] }
        // Published values arrive before they're stored, so the item is drawn
        // again on the next pass, from the stored ones.
        let redraw: () -> Void = { [weak self] in DispatchQueue.main.async { self?.updateMenuBar() } }
        menuBarUpdates = [
            mixer.$config.sink { _ in redraw() },
            mixer.$mainVolume.sink { _ in redraw() },
            mixer.$mainMuted.sink { _ in redraw() },
            capture.$config.sink { _ in redraw() },
            capture.$recording.sink { _ in redraw() },
            awake.$config.sink { _ in redraw() },
            awake.$session.sink { _ in redraw() },
            awake.$minute.sink { _ in redraw() },
            stats.$config.sink { _ in redraw() },
            mouse.$config.sink { _ in redraw() },
            // What the Windows keyboard's keys turn into: the tools' own shortcuts.
            switcher.$config.sink { [weak self] _ in DispatchQueue.main.async { self?.updateKeyTargets() } },
            layout.$config.sink { [weak self] _ in DispatchQueue.main.async { self?.updateKeyTargets() } },
            capture.$config.sink { [weak self] _ in DispatchQueue.main.async { self?.updateKeyTargets() } },
            layout.$config.sink { _ in redraw() },
            stats.live.$tick.sink { _ in redraw() },
            // The AI usage stat is read apart from the others' timer.
            stats.ai.live.$usage.sink { _ in redraw() },
            stats.ai.live.$now.sink { _ in redraw() },
            // Mouse checks Accessibility every couple of seconds anyway: a
            // change it sees updates the pages' locks, banners and warnings.
            mouse.$accessibilityGranted.removeDuplicates().dropFirst().sink { _ in
                DispatchQueue.main.async { Permissions.shared.refresh() }
            },
            // Granted from a sheet or the Permissions list: the tools' own
            // checks, for their banners, without waiting for their timers.
            Permissions.shared.$states.removeDuplicates().dropFirst().sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.capture.refreshPermissions()
                    self?.mixer.refreshPermission()
                }
            },
            model.$general.sink { [weak self] general in
                self?.menuBar.spacing = general.menuBarSpacing
                self?.menuBar.setSeparators(between: general.menuBarSeparator, within: general.menuBarToolSeparator.resolved(general.menuBarSeparator))
                // Not for a `--measure-idle` run, which should do nothing.
                Updater.shared.betas = general.betaUpdates
                Updater.shared.automatic = general.checkForUpdates && measureIdlePath == nil
                redraw()
            },
        ]
        updateMenuBar()

        NSApp.mainMenu = makeMainMenu()

        // Restore on `kill` too, not only on a regular quit.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termSource = source

        // Read at every launch, so one at login doesn't leave it for later.
        let pending = model.pendingPermissions()
        // A launch from the login item should stay in the background.
        if let path = measureIdlePath {
            measureIdle(into: path)
        } else if !Self.launchedAsLoginItem {
            // Restarted while a tool's permissions sheet was open (macOS's
            // Quit & Reopen, or the sheet's own Restart): back to its page,
            // and the sheet while the tool still lacks something.
            if let section = pending {
                show(section)
                if !model.missingPermissions(section).isEmpty || model.restartNeeded(section) {
                    DispatchQueue.main.async { self.model.askingPermissions = section }
                }
            } else {
                show(model.launchSection())
            }
        }
    }

    /// The other tools' shortcuts, as they're set now, for the Keyboard tool:
    /// a Windows key does what that tool's own keys do, or macOS's when it's off.
    private func updateKeyTargets() {
        var targets = keyboard.targets
        targets.switcher = switcher.config.enabled ? switcher.config.shortcut.active : nil
        let snaps = layout.config.enabled ? layout.config : nil
        targets.showDesktop = snaps?.shortcut(.showDesktop).active
        targets.leftHalf = snaps?.shortcut(.leftHalf).active
        targets.rightHalf = snaps?.shortcut(.rightHalf).active
        targets.maximize = snaps?.shortcut(.maximize).active
        targets.restore = snaps?.shortcut(.restore).active
        targets.captureArea = capture.config.enabled ? capture.config.areaShortcut.active : nil
        targets.captureToolbar = capture.config.enabled ? capture.config.toolbarShortcut.active : nil
        keyboard.targets = targets
    }

    /// Actions from the Finder extension's right-click menu.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "macos-toolkit" { finder.handle(url) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(model.section ?? .welcome)
        return true
    }

    /// A recording in progress is finished first, or the file would be unplayable.
    /// Waited for ten seconds at most: a finish that hangs mustn't keep the
    /// toolkit, and with it logging out or shutting down, from ever ending.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard capture.isRecording else { return .terminateNow }
        var replied = false
        let reply = {
            guard !replied else { return }
            replied = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        capture.finishBeforeQuit(reply)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: reply)
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Window Layout lets the main queue run while it finishes: a `kill` now
        // mustn't quit a second time from inside this one.
        termSource?.cancel()
        if mouse.config.restoreOnQuit { mouse.restoreAll() }
        mouse.stop()
        keyboard.stop()
        switcher.stop()
        layout.stop()
        mixer.stop()
        mixer.flush()
        finder.stop()
        capture.stop()
        awake.stop()
        dock.stop()
        stats.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    // MARK: - Menus

    // MARK: - The menu bar item

    private func updateMenuBar() {
        var segments = [MenuBarSegment(kind: .toolkit, glyph: MenuBarArt.toolkit, label: "MacOS Toolkit")]
        segments += stats.segments()
        if let state = capture.recording {
            let config = capture.config
            // Two lines only with both settings on.
            segments.append(.recording(time: config.recordingTime ? MenuBarArt.duration(state.elapsed) : nil,
                                       size: config.recordingSize ? MenuBarArt.bytes(state.bytes) : nil,
                                       twoLines: config.recordingLayout == .twoLines && config.recordingTime && config.recordingSize,
                                       paused: state.paused,
                                       label: state.paused ? String(localized: "Recording paused. Click to stop, right-click for more.")
                                                           : String(localized: "Recording. Click to stop, right-click to pause.")))
        } else if capture.config.enabled, capture.config.standaloneIcon {
            segments.append(MenuBarSegment(kind: .capture, glyph: MenuBarArt.glyph(AppSection.capture.symbol), label: AppSection.capture.title))
        }
        if awake.config.enabled, awake.config.menuBarIcon != .none {
            let label = String(localized: "Keep Awake, \(awake.status.prefix(1).lowercased() + awake.status.dropFirst())")
            let fraction = awake.isOn ? awake.session?.fractionLeft() : nil
            switch awake.config.menuBarIcon {
            case .pill:
                segments.append(MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeBadge(fraction: fraction, time: awake.pillTime), label: label))
            case .smallPill:
                segments.append(MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeBadge(fraction: fraction, time: nil, small: true), label: label))
            default:
                let time = awake.menuBarTime
                segments.append(MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeIcon(on: awake.isOn, beforeText: time != nil), text: time?.text,
                                               widthOf: time?.widest, label: label))
            }
        }
        if mixer.config.enabled, mixer.config.menuBarIcon != .none {
            let volume = mixer.mainVolume, muted = mixer.mainMuted || mixer.mainVolume <= 0
            let label = mixer.mainMuted ? String(localized: "Audio Mixer, muted") : String(localized: "Audio Mixer, volume \(Int((volume * 100).rounded()))%")
            switch mixer.config.menuBarIcon {
            case .mixer:
                segments.append(MenuBarSegment(kind: .mixer, glyph: MenuBarArt.glyph(AppSection.mixer.symbol), label: AppSection.mixer.title))
            case .volume:
                segments.append(MenuBarSegment(kind: .mixer, glyph: MenuBarArt.speaker(volume: volume, muted: muted), label: label))
            case .volumePercent:
                // The volume next to the speaker, like the battery's percentage.
                // Muted keeps the number, greyed, so you can see what unmuting brings back.
                // As wide as two digits whatever the volume: room for "100%" left a
                // gap after "50%", so "100%" is fitted into the room of "99%".
                segments.append(MenuBarSegment(kind: .mixer, glyph: MenuBarArt.plainSpeaker(muted: muted),
                                               text: "\(Int((volume * 100).rounded()))%", dimText: mixer.mainMuted, widthOf: "99%", fitted: true, label: label))
            case .volumeBadge, .volumeSmallPill:
                segments.append(MenuBarSegment(kind: .mixer, glyph: MenuBarArt.volumeBadge(volume: volume, muted: muted, small: mixer.config.menuBarIcon == .volumeSmallPill),
                                               label: label))
            case .none:
                break
            }
        }
        if mouse.config.enabled, mouse.config.menuBarIcon {
            segments.append(MenuBarSegment(kind: .mouse, glyph: MenuBarArt.glyph(AppSection.mouse.symbol), label: AppSection.mouse.title))
        }
        if layout.config.enabled, layout.config.menuBarIcon {
            segments.append(MenuBarSegment(kind: .layout, glyph: MenuBarArt.glyph(AppSection.layout.symbol), label: AppSection.layout.title))
        }
        // In the order set in Settings; each tool's own parts stay together.
        let order = model.general.menuBarOrder
        segments = order.flatMap { tool in segments.filter { $0.kind.tool == tool } }
        menuBar.show(segments)
        // A panel whose part was just turned off has nothing to hang from.
        if let kind = panel?.kind, !segments.contains(where: { $0.kind == kind }) { panel.close() }
        panel?.follow()
    }

    private func menuBarClicked(_ kind: MenuBarSegment.Kind, at rect: NSRect, right: Bool) {
        if kind != .mixer { mixerPopover?.performClose(nil) }
        // A second click on the same part closes its panel.
        if panel.isShown {
            let same = panel.kind == kind
            panel.close()
            if same { return }
        }
        switch kind {
        case .stat(let stat):
            showStats([stat] + stats.config.panelOnly, from: kind)
        case .stats:
            showStats(stats.config.shown + stats.config.panelOnly, from: kind)
        case .toolkit:
            showToolkitPanel()
        case .capture:
            // After this click is done, so the toolbar gets the keyboard.
            DispatchQueue.main.async { self.capture.toggleToolbar() }
        case .recording:
            guard right else { return capture.stopRecording() }
            let menu = NSMenu()
            let paused = capture.recording?.paused == true
            menu.addItem(withTitle: paused ? String(localized: "Resume Recording") : String(localized: "Pause Recording"), action: #selector(pauseRecording), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "Stop Recording"), action: #selector(stopRecording), keyEquivalent: "").target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: String(localized: "Discard Recording"), action: #selector(discardRecording), keyEquivalent: "").target = self
            popUp(menu, from: .recording, at: rect)
        case .awake:
            showAwake(from: .awake)
        case .mouse:
            showMouse(from: .mouse)
        case .layout:
            showLayout(from: .layout)
        case .mixer:
            if mixerPopover != nil {
                mixerPopover?.performClose(nil)
            } else {
                showMixer(from: .mixer)
            }
        }
    }

    /// Its panel reads everything it shows while it's open, from when it shows.
    /// Not before: clicked quickly, the panel before it was seen to finish
    /// closing in between, and its close stopped the reading for good.
    private func showStats(_ kinds: [StatKind], from kind: MenuBarSegment.Kind) {
        panel.show(from: kind, opened: { [weak self] in self?.stats.panel = kinds }) {
            StatsPanelView(stats: stats, kinds: kinds, maxHeight: panel.room, close: { [weak self] in self?.panel.close() }) { [weak self] in
                self?.panel.close()
                self?.show(.stats)
            }
        }
    }

    /// Keep Awake's panel, from its own part or, with none, the toolkit's.
    private func showAwake(from kind: MenuBarSegment.Kind) {
        panel.show(from: kind) {
            AwakePanelView(awake: awake) { [weak self] in
                self?.panel.close()
                self?.show(.awake)
            }
        }
    }

    /// The mice and their charge, read afresh; one opens its own page.
    private func showMouse(from kind: MenuBarSegment.Kind) {
        mouse.refresh(force: false)
        panel.show(from: kind) {
            MousePanelView(mouse: mouse, open: { [weak self] device in
                self?.panel.close()
                self?.mouse.openID = device.id
                self?.show(.mouse)
            }) { [weak self] in
                self?.panel.close()
                self?.mouse.openID = nil
                self?.show(.mouse)
            }
        }
    }

    private func showKeyboard(from kind: MenuBarSegment.Kind) {
        keyboard.refresh()
        panel.show(from: kind) {
            KeyboardPanelView(keyboard: keyboard, open: { [weak self] device in
                self?.panel.close()
                self?.keyboard.openID = device.id
                self?.show(.keyboard)
            }) { [weak self] in
                self?.panel.close()
                self?.keyboard.openID = nil
                self?.show(.keyboard)
            }
        }
    }

    /// For the app in front as the panel opens: the panel doesn't take the
    /// focus, so its window is still the one acted on once it closes.
    private func showLayout(from kind: MenuBarSegment.Kind) {
        let front = NSWorkspace.shared.frontmostApplication
        let app = front.map { ($0.localizedName ?? "", $0.icon ?? NSImage()) }
        panel.show(from: kind) {
            LayoutPanelView(layout: layout, app: app, run: { [weak self] command in
                self?.panel.close()
                // Once the panel has gone, as after a shortcut.
                DispatchQueue.main.async { self?.layout.perform(command) }
            }, snap: { [weak self] action in
                self?.panel.close()
                DispatchQueue.main.async { self?.layout.snapFront(action) }
            }) { [weak self] in
                self?.panel.close()
                self?.show(.layout)
            }
        }
    }

    /// As the item's own menu, so macOS keeps the item lit while it's open.
    private func popUp(_ menu: NSMenu, from kind: MenuBarSegment.Kind, at rect: NSRect) {
        menuBar.open(menu, for: kind)
    }

    @objc private func pauseRecording() { capture.togglePause() }
    @objc private func discardRecording() { capture.discardRecording() }

    private func showToolkitPanel() {
        let actions = ToolkitPanelActions(
            open: { [weak self] section in
                self?.panel.close()
                self?.show(section)
            },
            openCapture: { [weak self] in
                self?.panel.close()
                self?.openCaptureToolbar()
            },
            stopRecording: { [weak self] in self?.capture.stopRecording() },
            openMixer: { [weak self] in
                self?.panel.close()
                self?.showMixer(from: .toolkit)
            },
            openAwake: { [weak self] in self?.showAwake(from: .toolkit) },
            openMouse: { [weak self] in self?.showMouse(from: .toolkit) },
            openLayout: { [weak self] in self?.showLayout(from: .toolkit) },
            openKeyboard: { [weak self] in self?.showKeyboard(from: .toolkit) },
            turnedOn: { [weak self] section in
                // Its page, with the sheet over it, for what it's missing.
                guard let self, !model.missingPermissions(section).isEmpty || model.restartNeeded(section) else { return }
                panel.close()
                show(section)
                DispatchQueue.main.async { self.model.askingPermissions = section }
            })
        panel.show(from: .toolkit) {
            ToolkitPanelView(mouse: mouse, keyboard: keyboard, switcher: switcher, layout: layout, mixer: mixer, finder: finder,
                             capture: capture, awake: awake, stats: stats, dock: dock, actions: actions)
        }
    }

    /// After the panel has closed, so the toolbar gets the keyboard.
    private func openCaptureToolbar() {
        DispatchQueue.main.async { self.capture.openToolbar() }
    }

    @objc private func stopRecording() {
        capture.stopRecording()
    }

    /// Opens on the next pass of the run loop, once any menu has closed,
    /// hanging from the segment it was opened from.
    private func showMixer(from kind: MenuBarSegment.Kind) {
        DispatchQueue.main.async { [self] in
            guard let button = menuBar.button, let rect = menuBar.rect(of: kind) else { return }
            // Before the panel, which takes a moment to build.
            menuBar.setPressed(kind)
            // One still closing (a quick second click) isn't reused: it's on its
            // way out, and a new one opens beside it.
            let popover = mixerPopover ?? makeMixerPopover()
            mixerPopover = popover
            mixer.refreshPermission()
            // Not activating the app: that brings every one of its windows to
            // the front, the settings window included. The popover works
            // without it, and closing is watched for below.
            popover.show(relativeTo: rect, of: button, preferredEdge: .minY)
            popover.keepsAppInactive()
            watchForDismissal()
            // After showing, so creating the listening taps doesn't hold up the panel.
            DispatchQueue.main.async { self.mixer.panelOpen = true }
        }
    }

    /// A transient popover only closes by itself while the app is active, and
    /// a menu bar app often isn't, so outside clicks and Esc are watched here.
    private func watchForDismissal() {
        guard popoverMonitors.isEmpty else { return }
        let close: () -> Void = { [weak self] in self?.mixerPopover?.performClose(nil) }
        // Not a click on the menu bar item, which toggles the mixer itself:
        // closing here too made that click close it and open it again.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            if self?.menuBar.contains(screenPoint: NSEvent.mouseLocation) != true { close() }
        }) {
            popoverMonitors.append(monitor)
        }
        // Esc while another app has the keyboard, which is the usual case now
        // that opening the mixer doesn't activate the toolkit.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: { event in
            if event.keyCode == 53 { close() }
        }) {
            popoverMonitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown], handler: { [weak self] event in
            if event.inCapturePanel { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                close()
                return nil
            }
            // A click in one of our windows other than the popover. The menu
            // bar item is left to its own action, which toggles.
            if event.type == .leftMouseDown, let window = event.window,
               window != self?.mixerPopover?.contentViewController?.view.window,
               window != self?.menuBar.button?.window {
                close()
            }
            return event
        }) {
            popoverMonitors.append(monitor)
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { _ in close() }
    }

    func popoverWillShow(_ notification: Notification) {
        NSPopover.joinsFullScreen(notification)
    }

    /// As it starts closing, not once its fade is over, it's no longer the
    /// open one: the next click opens.
    func popoverWillClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover, popover === mixerPopover else { return }
        closingMixer = popover
        mixerPopover = nil
        menuBar.setPressed(nil)
    }

    /// Done closing. If a new one opened meanwhile, it keeps the listening
    /// and the watching for clicks elsewhere.
    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === closingMixer else { return }
        // Let go of rather than kept for next time: a closed popover keeps its
        // SwiftUI view alive, and the playing bars went on animating unseen.
        closingMixer = nil
        guard mixerPopover == nil else { return }
        mixer.panelOpen = false
        popoverMonitors.forEach(NSEvent.removeMonitor)
        popoverMonitors.removeAll()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
    }

    private func makeMixerPopover() -> NSPopover {
        let popover = NSPopover()
        // Closed by us (clicks elsewhere, Esc, switching apps), not by AppKit:
        // its transient closing took the click on the menu bar item too, which
        // then toggled it open again, and a quick click to reopen was lost.
        popover.behavior = .applicationDefined
        popover.delegate = self
        let host = NSHostingController(rootView: MixerPopoverView(mixer: mixer, close: { [weak self] in
            self?.mixerPopover?.performClose(nil)
        }) { [weak self] in
            self?.mixerPopover?.performClose(nil)
            self?.show(.mixer)
        })
        // Grows and shrinks with the list of apps.
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        return popover
    }

    @objc private func openSettings() {
        show(.general)
    }

    @objc private func openAbout() {
        show(.about)
    }

    /// Menu bar shown while the main window is open.
    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "About MacOS Toolkit"), action: #selector(openAbout), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Settings…"), action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Hide MacOS Toolkit"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: String(localized: "Quit MacOS Toolkit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "MacOS Toolkit", action: nil, keyEquivalent: "").submenu = appMenu

        // A text field's ⌘A, ⌘C, ⌘V, ⌘X and ⌘Z are these items, sent to
        // whatever has the keyboard: without them, the settings' search field
        // and the rename field took none of them.
        let editMenu = NSMenu(title: String(localized: "Edit"))
        editMenu.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: String(localized: "Edit"), action: nil, keyEquivalent: "").submenu = editMenu

        let windowMenu = NSMenu(title: String(localized: "Window"))
        windowMenu.addItem(withTitle: String(localized: "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(withTitle: String(localized: "Window"), action: nil, keyEquivalent: "").submenu = windowMenu
        NSApp.windowsMenu = windowMenu
        return main
    }

    // MARK: - Window

    private func show(_ section: AppSection) {
        model.section = section
        if window == nil {
            let window = MainWindow.make(MainView(model: model, mouse: mouse, keyboard: keyboard, switcher: switcher, layout: layout, mixer: mixer, finder: finder, capture: capture, awake: awake, stats: stats, dock: dock))
            window.setContentSize(NSSize(width: 860, height: 640))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            // Made anew each time it opens, so it comes back where it was.
            window.setFrameAutosaveName("Main")
            self.window = window
        }
        // Behave like a regular app (Dock icon, Cmd-Tab) while the window is open.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Closed by hand, not by a restart: the sheet isn't wanted back.
        model.askingPermissions = nil
        NSApp.setActivationPolicy(.accessory)
        // Let go of it: kept, its views held on to their memory while
        // nothing showed them. It's quick to make again.
        DispatchQueue.main.async { self.window = nil }
    }

    /// `--measure-idle <file>`: memory with no window, with the settings
    /// window open, and after closing it, written to the file.
    private func measureIdle(into path: String) {
        var report = ""
        func note(_ label: String) {
            report += String(format: "%@: %.1f MB\n", label, Double(processFootprint()) / 1_048_576)
        }
        func cpu() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        }
        var start = 0.0
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { start = cpu() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 68) {
            report += String(format: "CPU idle, no window: %.2f%% of a core over a minute\n", (cpu() - start) / 60 * 100)
            note("idle, no window")
            self.show(.mouse)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                note("settings window open")
                weak let closed = self.window
                self.window?.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    note("after closing it")
                    // Most of what the window cost stays: AppKit and SwiftUI keep
                    // their caches once loaded. The window itself should be gone.
                    report += "window freed: \(closed == nil)\n"
                    try? report.write(toFile: path, atomically: true, encoding: .utf8)
                    NSApp.terminate(nil)
                }
            }
        }
    }
}
