import AppKit
import SwiftUI

enum Snapshot {
    /// `noAccess`: as without Accessibility, for the tools' locked pages and
    /// the sidebar's warnings.
    /// `tall`: a window twice the height, for the whole of a long page.
    static func write(to path: String, section: AppSection, light: Bool, noAccess: Bool = false, tall: Bool = false) {
        _ = NSApplication.shared
        let model = AppModel()
        model.persists = false
        model.general = GeneralConfig()
        model.section = section
        // macOS's defaults with two changed, not this Mac's.
        TweaksModel.previewing = true
        Permissions.shared.preview(missing: noAccess ? [.accessibility: .notAsked] : [:])
        let (mouse, switcher, layout, mixer) = (MouseController.preview(), SwitcherController.preview(), LayoutController.preview(),
                                               MixerController.preview(perOutput: CommandLine.arguments.contains("per-output"),
                                                                       simple: CommandLine.arguments.contains("simple")))
        let (finder, capture, awake) = (FinderController.preview(), CaptureController.preview(), AwakeController.preview())
        let dock = FloatingDockController.preview()
        let keyboard = KeyboardController.preview()
        // More rows than a display has room for, to show the warning.
        if let rows = CommandLine.arguments.first(where: { $0.hasPrefix("rows=") }).flatMap({ Int($0.dropFirst(5)) }) {
            switcher.config.gridRows = rows
        }
        model.permissionNeeds = { section in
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
            default: return []
            }
        }
        // Never shown, and drawn by its views: nothing on screen, and nothing
        // read from it. The glass sidebar and toolbar are drawn by the window
        // server, not the views, so the page draws stand-ins for them here.
        MainView.drawnChrome = true
        let window = NSWindow(contentViewController: NSHostingController(rootView: MainView(model: model, mouse: mouse, keyboard: keyboard, switcher: switcher, layout: layout, mixer: mixer, finder: finder, capture: capture, awake: awake, stats: StatsController.preview(), dock: dock)))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        // The driver's line is at the very bottom of the mixer's long page.
        window.setContentSize(NSSize(width: 860, height: MixerController.previewDriver != nil ? 2700 : tall ? 1520 : 760))
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))

        guard let view = window.contentView?.superview ?? window.contentView else { return }
        save(view, to: path)
    }

    /// The window switcher's list, or with `grid` its previews, filled with
    /// made-up rows and drawn stand-ins for windows: nothing from the screen.
    static func writeSwitcher(to path: String, light: Bool, grid: Bool = false, colors: Bool = false, many: Bool = false, crowded: Bool = false, oneRow: Bool = false, query: String? = nil) {
        _ = NSApplication.shared
        func icon(_ app: String) -> NSImage {
            let path = ["/System/Applications/\(app).app", "/System/Applications/Utilities/\(app).app", "/Applications/\(app).app"]
                .first(where: FileManager.default.fileExists) ?? "/System/Applications/\(app).app"
            return NSWorkspace.shared.icon(forFile: path)
        }
        // Each its own made-up process, so one can be making sound.
        func row(_ id: Int, _ title: String, _ app: String, _ state: SwitcherItem.State = .window) -> SwitcherItem {
            SwitcherItem(id: "\(id)", window: state == .window || state == .minimized ? CGWindowID(id) : nil, pid: pid_t(1000 + id),
                         title: title, appName: app, icon: icon(app), state: state, appURL: URL(fileURLWithPath: "/\(app).app"))
        }
        let model = SwitcherListModel()
        model.badges = ["Mail.app": "3", "Notes.app": "1"]
        let apps = ["Mail", "Safari", "App Store", "Messages", "FaceTime", "Maps", "Photos", "Terminal", "Notes", "Calendar", "System Settings", "Reminders", "Finder", "Music"]
        // Crowded: five windows of each, more than a grid has room for.
        model.items = crowded ? (0..<apps.count * 5).map { row($0 + 1, $0 < apps.count ? apps[$0] : "\(apps[$0 % apps.count]) \($0 / apps.count + 1)", apps[$0 % apps.count]) }
            : many ? apps.enumerated().map { row($0.offset + 1, $0.element, $0.element) } : [
            row(1, "Inbox — 3 new messages", "Mail"),
            row(2, "macos-toolkit — zsh — 120×40", "Terminal"),
            row(3, "A very long window title that will not fit in the space the row has for it at all", "TextEdit"),
            row(4, "Notes", "Notes"),
            row(5, "October 2026", "Calendar"),
            row(6, "Untitled", "TextEdit", .minimized),
            row(7, "Music", "Music", .hiddenApp),
            row(8, "Calculator", "Calculator", .noWindows),
        ]
        if colors { tint(&model.items) }
        model.sounding = Set(model.items.filter { ["Music", "Safari"].contains($0.appName) }.map(\.pid))
        model.previewIcons = SwitcherPanel.previewIcons
        model.selection = 1
        // A search for this, with an app that isn't running among what it finds.
        if let query {
            let notes = model.items.filter { $0.appName == "Notes" }
            let other = SwitcherItem(id: "i", window: nil, pid: -1, title: "Notebook", appName: "Notebook", icon: icon("Freeform"), state: .notListed)
            model.items = notes + [other]
            model.query = query
            model.selection = 0
        }
        model.shown = model.items.count
        var size = NSSize(width: 620, height: CGFloat(max(model.shown, 1)) * SwitcherListView.rowHeight + SwitcherListView.padding * 2 + (query == nil ? 0 : 44))
        if grid {
            model.style = .previews
            model.layout = GridLayout(count: model.items.count, maxTileWidth: PreviewSize.medium.maxTileWidth,
                                      area: SwitcherPanel.gridArea(on: CGSize(width: 2560, height: 1409), percent: GridWidth.suggested(points: 2560, tile: PreviewSize.medium.maxTileWidth)), oneRow: oneRow,
                                      maxRows: SwitcherConfig.gridRowsDefault)
            // Some way along the one row, or down the grid.
            if model.layout.scrolls {
                model.selection = min(oneRow ? 6 : 24, model.items.count - 1)
                model.layout = model.layout.showing(model.selection)
            }
            let colors: [NSColor] = [.systemBlue, .darkGray, .systemOrange, .systemYellow, .systemRed, .systemGray]
            for (index, item) in model.items.enumerated() where item.state == .window || item.state == .minimized {
                guard let id = item.window, let image = fakeWindow(accent: colors[index % colors.count], dark: !light, wide: index % 3 != 2) else { continue }
                model.previews[id] = image
            }
            size = model.layout.size
        }
        model.size = size
        let window = NSWindow(contentViewController: NSHostingController(rootView: SwitcherView(model: model).background(Color(nsColor: .windowBackgroundColor))))
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.setContentSize(size)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    /// Colours chosen as for a Mac that has only ever seen these apps.
    private static func tint(_ items: inout [SwitcherItem]) {
        var choices = AppColorChoices()
        let open = Set(items.compactMap(\.colorKey))
        for item in items { if let key = item.colorKey { choices.assign(key, iconHue: item.icon.flatMap(AppPalette.dominantHue), open: open) } }
        for index in items.indices { items[index].tint = items[index].colorKey.flatMap(choices.color) }
    }

    /// A drawn window: a title bar, a sidebar and a few lines of "text".
    private static func fakeWindow(accent: NSColor, dark: Bool, wide: Bool) -> CGImage? {
        let size = NSSize(width: wide ? 640 : 480, height: 400)
        let image = NSImage(size: size, flipped: true) { rect in
            let base = dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.98, alpha: 1)
            let line = dark ? NSColor(white: 0.32, alpha: 1) : NSColor(white: 0.85, alpha: 1)
            base.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
            (dark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(x: 0, y: 0, width: rect.width * 0.26, height: rect.height).fill()
            for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: 18 + CGFloat(i) * 22, y: 16, width: 13, height: 13)).fill()
            }
            accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.width * 0.3, y: 50, width: rect.width * 0.4, height: 26), xRadius: 6, yRadius: 6).fill()
            line.setFill()
            for row in 0..<8 {
                let width = rect.width * (0.62 - CGFloat(row % 3) * 0.12)
                NSBezierPath(roundedRect: NSRect(x: rect.width * 0.3, y: 100 + CGFloat(row) * 32, width: width, height: 12), xRadius: 6, yRadius: 6).fill()
            }
            for row in 0..<6 {
                NSBezierPath(roundedRect: NSRect(x: 18, y: 60 + CGFloat(row) * 30, width: rect.width * 0.18, height: 12), xRadius: 6, yRadius: 6).fill()
            }
            return true
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// The Window Layout grid over a made-up desktop: a drawn backdrop and
    /// stand-in windows, nothing from the screen. With `slots`, the bar of
    /// layouts shown while a window is dragged with ⌥.
    static func writeLayoutGrid(to path: String, light: Bool, slots: Bool = false, snap: Bool = false) {
        _ = NSApplication.shared
        let size = CGSize(width: 1512, height: 982)
        let display = LayoutDisplay(id: 1, uuid: "preview", name: "Built-in Display",
                                    frame: CGRect(origin: .zero, size: size), usable: CGRect(x: 0, y: 33, width: size.width, height: 949 - 70))
        let grid = GridSize(columns: 4, rows: 3)
        var range = CellRange(CellRange.Cell(column: 0, row: 0))
        range.cursor = CellRange.Cell(column: 2, row: 1)
        let gap: CGFloat = 8
        let overlay = LayoutOverlayView(display: display)
        // A window just put on the snap grid by ⌃⌥S, with the grid still up.
        let snapGrid = SnapGrid.suggested(for: display.usable.size)
        let snapCells = SnapCells(left: 3, top: 2, right: 13, bottom: 10)
        if snap {
            overlay.content = LayoutOverlayContent(
                highlight: LayoutGeometry.place(snapGrid.unit(of: snapCells), in: display.usable, gap: gap),
                gap: gap, snapGrid: snapGrid, snapCells: snapCells,
                hintParts: ["←↑↓→ move", "⇧ + arrows size", "= − all round", "C center", "↩ done", "esc undo"],
                hintNote: .init(parts: 1...1, text: "with ⌥, from the middle"))
        } else if slots {
            var picker = SlotPicker(display: display, pointer: CGPoint(x: 560, y: 360))
            picker.hovered = SlotPicker.Hit(layout: 4, zone: 0)
            overlay.content = LayoutOverlayContent(
                highlight: LayoutGeometry.place(picker.unit(of: picker.hovered!), in: display.usable, gap: gap),
                hint: "Let go over a layout  ·  esc: don't snap", gap: gap, picker: picker)
        } else {
            overlay.content = LayoutOverlayContent(
                grid: grid, selection: range, highlight: LayoutGeometry.place(range.unit(in: grid), in: display.usable, gap: gap),
                labels: GridKeys.usLabels(for: grid), dim: 0.45, title: "Notes — Shopping list",
                hint: ["Type two corners", "←↑↓→ move", "⇧ extends", "↩ place", "⇥ next display", "esc cancel"].joined(separator: "  ·  "), gap: gap)
        }

        let desktop = NSImage(size: size, flipped: true) { rect in
            let colors: [NSColor] = light ? [NSColor(calibratedRed: 0.55, green: 0.7, blue: 0.95, alpha: 1), NSColor(calibratedRed: 0.85, green: 0.75, blue: 0.95, alpha: 1)]
                                          : [NSColor(calibratedRed: 0.1, green: 0.14, blue: 0.3, alpha: 1), NSColor(calibratedRed: 0.3, green: 0.15, blue: 0.35, alpha: 1)]
            NSGradient(colors: colors)?.draw(in: rect, angle: 60)
            (light ? NSColor(white: 1, alpha: 0.7) : NSColor(white: 0.1, alpha: 0.7)).setFill()
            NSRect(x: 0, y: 0, width: rect.width, height: 33).fill()
            let windows: [(NSColor, CGRect, Bool)] = snap ? [
                (.systemOrange, CGRect(x: 960, y: 420, width: 420, height: 330), true),
                (.systemBlue, CGRect(x: 196, y: 165, width: 619, height: 490), true),
            ] : [
                (.systemOrange, CGRect(x: 820, y: 120, width: 600, height: 420), true),
                (.systemBlue, CGRect(x: 150, y: 300, width: 640, height: 400), true),
            ]
            for (accent, frame, wide) in windows {
                guard let image = fakeWindow(accent: accent, dark: !light, wide: wide) else { continue }
                NSImage(cgImage: image, size: frame.size).draw(in: frame)
            }
            return true
        }
        // The overlay is layers, which don't draw into a view's cache, so the
        // picture is put together by hand: the desktop, then the layers.
        overlay.scale = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return }
        NSAppearance(named: light ? .aqua : .darkAqua)?.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x: 2, y: 2)
            desktop.draw(in: CGRect(origin: .zero, size: size))
            // Rendering by hand doesn't apply the root layer's top-down
            // geometry the way the screen does, so the image is turned here.
            context.cgContext.translateBy(x: 0, y: size.height)
            context.cgContext.scaleBy(x: 1, y: -1)
            overlay.layer?.render(in: context.cgContext)
            NSGraphicsContext.restoreGraphicsState()
        }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The toolkit's menu bar item in a few states, on a drawn strip of menu
    /// bar: plain, with a segment pressed, recording, and with the percentage.
    static func writeMenuBar(to path: String, light: Bool) {
        _ = NSApplication.shared
        let toolkit = MenuBarSegment(kind: .toolkit, glyph: MenuBarArt.toolkit, label: "MacOS Toolkit")
        let capture = MenuBarSegment(kind: .capture, glyph: MenuBarArt.glyph(AppSection.capture.symbol), label: "Screen Capture")
        let badge = MenuBarSegment(kind: .mixer, glyph: MenuBarArt.volumeBadge(volume: 0.6, muted: false), label: "Audio Mixer")
        let percent = MenuBarSegment(kind: .mixer, glyph: MenuBarArt.plainSpeaker(muted: false), text: "60%", widthOf: "99%", fitted: true, label: "Audio Mixer")
        let recording = MenuBarSegment(kind: .recording, colored: MenuBarArt.recordingDot(paused: false), text: "0:42 · 3.1 MB", label: "Recording")
        let awake = MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeBadge(fraction: 0.7, time: "1:24"), label: "Keep Awake")
        let awakeOff = MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeBadge(fraction: nil, time: nil), label: "Keep Awake")
        let awakeTime = MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeIcon(on: true, beforeText: true), text: "1:24", widthOf: "2:00", label: "Keep Awake")
        let awakeFull = MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeBadge(fraction: 1, time: nil), label: "Keep Awake")
        let awakeSmall = MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeBadge(fraction: 0.7, time: nil, small: true), label: "Keep Awake")
        let rows: [([MenuBarSegment], MenuBarSegment.Kind?)] = [
            ([toolkit, capture, awake, badge], nil),
            ([toolkit, capture, awake, badge], .mixer),
            ([toolkit, recording, awakeTime, percent], nil),
            ([toolkit, awakeOff], nil),
            ([toolkit, awakeFull], .toolkit),
            ([toolkit, awakeSmall], nil),
        ]
        // The real views, as the menu bar item has them, on drawn strips of menu bar.
        let strip = NSSize(width: 360, height: 30)
        let gap: CGFloat = 8
        let size = NSSize(width: strip.width, height: strip.height * CGFloat(rows.count) + gap * CGFloat(rows.count - 1))
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        for (index, row) in rows.enumerated() {
            let y = size.height - CGFloat(index + 1) * strip.height - CGFloat(index) * gap
            let bar = NSView(frame: NSRect(x: 0, y: y, width: strip.width, height: strip.height))
            bar.wantsLayer = true
            bar.layer?.backgroundColor = (light ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.16, alpha: 1)).cgColor
            container.addSubview(bar)
            let view = MenuBarRow()
            view.show(row.0)
            view.setPressed(row.1)
            view.setFrameOrigin(NSPoint(x: strip.width - view.frame.width - 12, y: ((strip.height - view.frame.height) / 2).rounded()))
            bar.addSubview(view)
        }
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = container
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        save(container, to: path)
    }

    /// The menu bar item as it sits in a menu bar, for the top of the README:
    /// next to drawn stand-ins for macOS's own icons and a made-up clock.
    static func writeMenuBarStrip(to path: String, light: Bool) {
        _ = NSApplication.shared
        let row = MenuBarRow()
        row.show([
            MenuBarSegment(kind: .toolkit, glyph: MenuBarArt.toolkit, label: "MacOS Toolkit"),
        ] + StatsController.preview().segments() + [
            MenuBarSegment(kind: .capture, glyph: MenuBarArt.glyph(AppSection.capture.symbol), label: "Screen Capture"),
            MenuBarSegment(kind: .awake, glyph: MenuBarArt.awakeBadge(fraction: 0.7, time: "1:24"), label: "Keep Awake"),
            MenuBarSegment(kind: .mixer, glyph: MenuBarArt.volumeBadge(volume: 0.6, muted: false), label: "Audio Mixer"),
        ])
        let size = NSSize(width: 600, height: 30)
        let bar = NSView(frame: NSRect(origin: .zero, size: size))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = (light ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.16, alpha: 1)).cgColor
        var x = size.width - 14
        let clock = NSTextField(labelWithString: "Tue 21 Oct  9:41")
        clock.font = .menuBarFont(ofSize: 0)
        clock.textColor = .labelColor
        clock.sizeToFit()
        x -= clock.frame.width
        clock.setFrameOrigin(NSPoint(x: x, y: ((size.height - clock.frame.height) / 2).rounded()))
        bar.addSubview(clock)
        for symbol in ["switch.2", "wifi", "battery.75percent"] {
            let ink: NSColor = light ? .black : .white
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular).applying(.init(paletteColors: [ink]))) else { continue }
            let icon = NSImageView(image: image)
            icon.frame.size = image.size
            x -= icon.frame.width + 16
            icon.setFrameOrigin(NSPoint(x: x, y: ((size.height - icon.frame.height) / 2).rounded()))
            bar.addSubview(icon)
        }
        x -= row.frame.width + 12
        row.setFrameOrigin(NSPoint(x: x, y: ((size.height - row.frame.height) / 2).rounded()))
        bar.addSubview(row)
        let window = NSWindow(contentRect: bar.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = bar
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        save(bar, to: path)
    }

    /// System Stats in the menu bar, in each layout and look, from made-up readings.
    static func writeStatsBar(to path: String, light: Bool) {
        _ = NSApplication.shared
        let toolkit = MenuBarSegment(kind: .toolkit, glyph: MenuBarArt.toolkit, label: "MacOS Toolkit")
        let all = StatKind.allCases
        // The default, every stat as a number, then the pills, small and not, then the charts.
        let looks: [[StatKind: StatLook]] = [
            [.cpu: .number, .memory: .number, .network: .number, .power: .number],
            [.cpu: .pill, .memory: .pill, .gpu: .pill, .disk: .pill, .ai: .pill],
            [.cpu: .smallPill, .memory: .smallPill, .gpu: .smallPill, .disk: .smallPill, .ai: .smallPill],
            [.cpu: .chart, .memory: .chart, .network: .chart, .power: .chart],
        ]
        var rows: [[MenuBarSegment]] = [[toolkit] + StatsController.preview().segments()]
        for look in looks {
            rows.append([toolkit] + StatsController.preview(looks: look, shown: Array(look.keys)).segments())
        }
        rows.append([toolkit] + StatsController.preview(layout: .compact, shown: [.cpu, .memory]).segments())
        rows.append([toolkit] + StatsController.preview(layout: .compact, shown: all).segments())
        let strip = NSSize(width: 520, height: 30)
        let gap: CGFloat = 8
        let size = NSSize(width: strip.width, height: strip.height * CGFloat(rows.count) + gap * CGFloat(rows.count - 1))
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        for (index, row) in rows.enumerated() {
            let y = size.height - CGFloat(index + 1) * strip.height - CGFloat(index) * gap
            let bar = NSView(frame: NSRect(x: 0, y: y, width: strip.width, height: strip.height))
            bar.wantsLayer = true
            bar.layer?.backgroundColor = (light ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.16, alpha: 1)).cgColor
            container.addSubview(bar)
            let view = MenuBarRow()
            view.show(row)
            view.setFrameOrigin(NSPoint(x: strip.width - view.frame.width - 12, y: ((strip.height - view.frame.height) / 2).rounded()))
            bar.addSubview(view)
        }
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = container
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        save(container, to: path)
    }

    /// The toolkit panel, from the tools' previews: some on, some off, and
    /// the three that can sit in it there, Keep Awake part way through a time.
    static func writeToolkitPanel(to path: String, light: Bool) {
        _ = NSApplication.shared
        let (mouse, switcher, layout, mixer, finder, capture, awake, stats) = (MouseController.preview(), SwitcherController.preview(), LayoutController.preview(),
            MixerController.preview(menuBarIcon: MixerMenuBarIcon.none), FinderController.preview(), CaptureController.preview(), AwakeController.preview(), StatsController.preview())
        // Two off, to show how that looks; the previews start with every tool on.
        finder.config.enabled = false
        stats.config.enabled = false
        capture.config.standaloneIcon = false
        awake.config.menuBarIcon = .none
        let view = ToolkitPanelView(mouse: mouse, keyboard: KeyboardController.preview(), switcher: switcher, layout: layout, mixer: mixer, finder: finder,
                                    capture: capture, awake: awake, stats: stats, dock: FloatingDockController.preview())
        let host = NSHostingController(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.setContentSize(host.view.fittingSize)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    /// Keep Awake's panel, on part way through a session, or `off`.
    /// The Floating Dock's ring over a drawn desktop: made-up apps and windows, the first pointed at.
    static func writeDockRing(to path: String, light: Bool, far: Bool) {
        _ = NSApplication.shared
        func icon(_ symbol: String, _ hue: CGFloat, saturation: CGFloat = 0.7) -> NSImage {
            NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
                let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 3), xRadius: 14, yRadius: 14)
                NSGradient(starting: NSColor(hue: hue, saturation: saturation, brightness: 0.85, alpha: 1),
                           ending: NSColor(hue: hue, saturation: saturation, brightness: 0.62, alpha: 1))?.draw(in: shape, angle: -90)
                if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 28, weight: .medium).applying(.init(paletteColors: [.white]))) {
                    let s = glyph.size
                    glyph.draw(in: NSRect(x: (64 - s.width) / 2, y: (64 - s.height) / 2, width: s.width, height: s.height))
                }
                return true
            }
        }
        func windows(_ app: String, _ titles: [String]) -> [SwitcherItem] {
            titles.enumerated().map { SwitcherItem(id: "\(app)\($0.offset)", window: CGWindowID(100 + $0.offset), pid: 1, title: $0.element, appName: app, icon: nil, state: .window) }
        }
        let apps: [(String, String, CGFloat, [String])] = [
            ("Navigator", "safari", 0.57, ["Morning news", "Documentation", "Neighbourhood map", "Order 4471"]),
            ("Mail", "envelope.fill", 0.6, ["Inbox", "Re: March budget"]),
            ("Messages", "message.fill", 0.36, []), ("Editor", "chevron.left.forwardslash.chevron.right", 0.75, ["main.swift"]),
            ("Terminal", "terminal.fill", 0.62, []), ("Notes", "note.text", 0.13, []), ("Files", "folder.fill", 0.58, []),
        ]
        var slots = apps.enumerated().map { i, app -> RingSlot in
            var slot = RingSlot(id: "app\(i)", kind: .app(DockApp(path: "/Applications/\(app.0).app", bundleID: nil, name: app.0)), name: app.0,
                                icon: icon(app.1, app.2, saturation: app.0 == "Terminal" ? 0.1 : 0.7))
            slot.windows = windows(app.0, app.3)
            slot.running = true
            return slot
        }
        let letters = DockRings.letters(for: slots.compactMap(\.app), chosen: [:])
        for i in slots.indices { slots[i].letter = slots[i].app.flatMap { letters[$0.path] } }
        slots[1].badge = "3"
        var folder = RingSlot(id: "folder", kind: .folder([]), name: "Create", icon: nil)
        folder.minis = [icon("paintbrush.fill", 0.05), icon("camera.fill", 0.45), icon("music.note", 0.95), icon("photo.fill", 0.8)]
        slots.append(folder)
        let model = DockRingModel()
        model.slots = slots
        model.geometry = RingGeometry(n: slots.count, room: 10)
        model.title = "Pinned"
        model.layers = 2
        // `slot=N`: pointed at another place, with the same windows, to see where its cards go.
        let pointed = CommandLine.arguments.compactMap { $0.hasPrefix("slot=") ? Int($0.dropFirst(5)) : nil }.first ?? 0
        model.hover = pointed
        model.moved = true
        let g = model.geometry
        // As the dock lays it out: two windows of four, the rest at the start.
        let kinds: [FanItem.Kind] = Array(slots[0].windows.prefix(2).map { .window($0) }) + [.all(2)]
        let offsets: [CGFloat] = [0, 1, -1]
        let centres = g.cardCentres(slot: pointed, places: offsets)
        model.fan = kinds.enumerated().map { k, kind in FanItem(id: "fan\(k)", kind: kind, center: centres[k]) }
        if far { model.far = true; model.fanHover = 1 }
        // Drawn stand-ins for the windows' pictures: a dark window and a light one.
        func window(dark: Bool) -> CGImage? {
            let image = NSImage(size: NSSize(width: 320, height: 200), flipped: true) { rect in
                (dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
                rect.fill()
                (dark ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.9, alpha: 1)).setFill()
                NSRect(x: 0, y: 0, width: 320, height: 28).fill()
                for (k, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                    color.setFill()
                    NSBezierPath(ovalIn: NSRect(x: 10 + CGFloat(k) * 16, y: 9, width: 10, height: 10)).fill()
                }
                (dark ? NSColor(white: 1, alpha: 0.22) : NSColor(white: 0, alpha: 0.14)).setFill()
                for row in 0..<6 {
                    NSBezierPath(roundedRect: NSRect(x: 20, y: 48 + CGFloat(row) * 22, width: row % 3 == 2 ? 170 : 270, height: 9), xRadius: 4, yRadius: 4).fill()
                }
                return true
            }
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        model.previews = [100: window(dark: true), 101: window(dark: false)].compactMapValues { $0 }
        // As after a tap, when the letters show.
        model.letters = CommandLine.arguments.contains("letters")
        DockRingView.drawnGlass = true
        let view = DockRingView(model: model)
            // A plain desktop: a gradient made the README's picture five times the size.
            .background(light ? Color(red: 0.62, green: 0.68, blue: 0.82) : Color(red: 0.13, green: 0.16, blue: 0.27))
        let host = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.setContentSize(NSSize(width: g.ex * 2, height: g.ey * 2))
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    static func writeAwakePanel(to path: String, light: Bool, off: Bool) {
        _ = NSApplication.shared
        let awake = AwakeController.preview()
        if off { awake.turnOff() }
        let host = NSHostingController(rootView: AwakePanelView(awake: awake).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.setContentSize(host.view.fittingSize)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    /// The sheet a tool turned on shows, for Window Layout with grid
    /// suggestions: one permission granted, the other next; with `done`,
    /// both; with `restart`, Screen Recording waiting for a restart.
    static func writePermissionsSheet(to path: String, light: Bool, done: Bool, restart: Bool) {
        Permissions.shared.preview(missing: restart ? [.screenRecording: .needsRestart] : done ? [:] : [.accessibility: .notAsked])
        let needs = LayoutController.preview().permissionNeeds
        writePanel(PermissionsSheet(section: .layout, needs: needs, restartNeeded: { false }) {}, to: path, light: light)
    }

    /// The Mouse panel, with the made-up mice.
    static func writeMousePanel(to path: String, light: Bool) {
        writePanel(MousePanelView(mouse: .preview()), to: path, light: light)
    }

    /// The Keyboard panel, with the made-up keyboards.
    static func writeKeyboardPanel(to path: String, light: Bool) {
        writePanel(KeyboardPanelView(keyboard: .preview()), to: path, light: light)
    }

    /// Copy Settings for the first made-up mouse, with one of the others ticked.
    static func writeMouseCopy(to path: String, light: Bool) {
        let mouse = MouseController.preview()
        guard let device = mouse.devices.first else { return }
        writePanel(CopySettingsSheet(mouse: mouse, device: device, chosen: [mouse.devices[1].id]) {}, to: path, light: light)
    }

    /// The Window Layout panel, for a window of TextEdit (macOS's own, the
    /// same on any Mac), with two displays so every command shows.
    static func writeLayoutPanel(to path: String, light: Bool) {
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/TextEdit.app")
        writePanel(LayoutPanelView(layout: .preview(), app: ("TextEdit", icon)), to: path, light: light)
    }

    private static func writePanel(_ panel: some View, to path: String, light: Bool) {
        _ = NSApplication.shared
        let host = NSHostingController(rootView: panel.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.setContentSize(host.view.fittingSize)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    /// A System Stats panel, from made-up readings.
    /// `claudeOnly`: AI usage with Claude Code alone, which opens on its tokens' chart.
    /// What Takes Space as the Disk tab shows it, from the made-up disk, at the page's width.
    static func writeDiskMap(to path: String, light: Bool) {
        _ = NSApplication.shared
        let card = DiskMapCard(space: DiskSpace.preview())
            .frame(width: 564)
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingController(rootView: card)
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.setContentSize(host.view.fittingSize)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    static func writeStatsPanel(to path: String, light: Bool, kinds: [StatKind], claudeOnly: Bool = false) {
        _ = NSApplication.shared
        let stats = StatsController.preview()
        if claudeOnly { stats.ai.live.usage = stats.ai.live.usage.filter { $0.provider == .claude } }
        let host = NSHostingController(rootView: StatsPanelView(stats: stats, kinds: kinds).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.setContentSize(host.view.fittingSize)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    /// Window Layout's suggestions after a drop on the left edge: a drawn
    /// window in the left half, and the switcher's grid of made-up windows
    /// in the right half. Nothing from the screen.
    /// The part offered is a frosted surface, the windows straight on it.
    static func writeLayoutSuggest(to path: String, light: Bool, many: Bool = false) {
        _ = NSApplication.shared
        let size = CGSize(width: 1512, height: 982)
        let usable = CGRect(x: 0, y: 33, width: size.width, height: 949 - 70)
        let gap: CGFloat = 8
        let leftHalf = LayoutGeometry.place(CGRect(x: 0, y: 0, width: 0.5, height: 1), in: usable, gap: gap)
        let rightHalf = LayoutGeometry.place(CGRect(x: 0.5, y: 0, width: 0.5, height: 1), in: usable, gap: gap)
        // Core Graphics frames, top left origin, into this unflipped view.
        func local(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }

        let desktop = NSImage(size: size, flipped: true) { rect in
            let colors: [NSColor] = light ? [NSColor(calibratedRed: 0.55, green: 0.7, blue: 0.95, alpha: 1), NSColor(calibratedRed: 0.85, green: 0.75, blue: 0.95, alpha: 1)]
                                          : [NSColor(calibratedRed: 0.1, green: 0.14, blue: 0.3, alpha: 1), NSColor(calibratedRed: 0.3, green: 0.15, blue: 0.35, alpha: 1)]
            NSGradient(colors: colors)?.draw(in: rect, angle: 60)
            (light ? NSColor(white: 1, alpha: 0.7) : NSColor(white: 0.1, alpha: 0.7)).setFill()
            NSRect(x: 0, y: 0, width: rect.width, height: 33).fill()
            if let image = fakeWindow(accent: .systemBlue, dark: !light, wide: false) {
                NSImage(cgImage: image, size: leftHalf.size).draw(in: leftHalf)
            }
            return true
        }
        let container = NSView(frame: CGRect(origin: .zero, size: size))
        let background = NSImageView(frame: container.bounds)
        background.image = desktop
        background.imageScaling = .scaleAxesIndependently
        container.addSubview(background)

        // Terminal is in Utilities.
        func icon(_ app: String) -> NSImage {
            let path = ["/System/Applications/\(app).app", "/System/Applications/Utilities/\(app).app"]
                .first(where: FileManager.default.fileExists) ?? "/System/Applications/\(app).app"
            return NSWorkspace.shared.icon(forFile: path)
        }
        let five: [(String, String, NSColor)] = [("Inbox — 3 new messages", "Mail", .systemBlue), ("Notes", "Notes", .systemYellow),
                                                 ("October 2026", "Calendar", .systemRed), ("macos-toolkit — zsh", "Terminal", .darkGray),
                                                 ("Untitled", "TextEdit", .systemOrange)]
        let model = SwitcherListModel()
        // Many: five of each, more than the half has room for.
        let rows = many ? (0..<five.count * 5).map { five[$0 % five.count] } : five
        model.items = rows.enumerated().map { index, row in
            SwitcherItem(id: "\(index)", window: CGWindowID(index + 1), pid: 0, title: row.0, appName: row.1, icon: icon(row.1), state: .window)
        }
        for (index, row) in rows.enumerated() {
            if let image = fakeWindow(accent: row.2, dark: !light, wide: index % 2 == 0) { model.previews[CGWindowID(index + 1)] = image }
        }
        model.style = .previews
        model.layout = GridLayout(count: rows.count, maxTileWidth: PreviewSize.large.maxTileWidth,
                                  area: CGSize(width: rightHalf.width - 24, height: rightHalf.height - 24),
                                  minTileWidth: SwitcherPanel.suggestionsMinTileWidth)
        model.selection = many ? 9 : 0
        model.layout = model.layout.showing(model.selection)
        let panelSize = model.layout.size
        model.size = panelSize
        // As the app's panel: the whole part, frosted, its corners rounded.
        let panel = NSView(frame: local(rightHalf))
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 14
        panel.layer?.backgroundColor = (light ? NSColor(white: 0.97, alpha: 0.78) : NSColor(white: 0.12, alpha: 0.72)).cgColor
        panel.layer?.borderWidth = 0.5
        panel.layer?.borderColor = NSColor(white: light ? 0 : 1, alpha: 0.12).cgColor
        let grid = NSHostingView(rootView: SwitcherView(model: model))
        grid.frame = panel.bounds
        panel.addSubview(grid)
        container.addSubview(panel)

        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = container
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        save(container, to: path)
    }

    /// Window Layout's tabs: a drawn window in the left half, and three
    /// made-up ones sharing the right half, with their tab strip at the
    /// bottom. Nothing from the screen.
    static func writeLayoutTabs(to path: String, light: Bool) {
        _ = NSApplication.shared
        let size = CGSize(width: 1512, height: 982)
        let usable = CGRect(x: 0, y: 33, width: size.width, height: 949 - 70)
        let gap: CGFloat = 8
        let leftHalf = LayoutGeometry.place(CGRect(x: 0, y: 0, width: 0.5, height: 1), in: usable, gap: gap)
        let rightHalf = LayoutGeometry.place(CGRect(x: 0.5, y: 0, width: 0.5, height: 1), in: usable, gap: gap)
        let shown = TabGeometry.member(in: rightHalf, style: .strip, position: .bottom)
        let strip = TabGeometry.tabs(in: rightHalf, style: .strip, position: .bottom, count: 3)
        func local(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }

        let desktop = NSImage(size: size, flipped: true) { rect in
            let colors: [NSColor] = light ? [NSColor(calibratedRed: 0.55, green: 0.7, blue: 0.95, alpha: 1), NSColor(calibratedRed: 0.85, green: 0.75, blue: 0.95, alpha: 1)]
                                          : [NSColor(calibratedRed: 0.1, green: 0.14, blue: 0.3, alpha: 1), NSColor(calibratedRed: 0.3, green: 0.15, blue: 0.35, alpha: 1)]
            NSGradient(colors: colors)?.draw(in: rect, angle: 60)
            (light ? NSColor(white: 1, alpha: 0.7) : NSColor(white: 0.1, alpha: 0.7)).setFill()
            NSRect(x: 0, y: 0, width: rect.width, height: 33).fill()
            if let image = fakeWindow(accent: .systemBlue, dark: !light, wide: false) { NSImage(cgImage: image, size: leftHalf.size).draw(in: leftHalf) }
            if let image = fakeWindow(accent: .systemOrange, dark: !light, wide: true) { NSImage(cgImage: image, size: shown.size).draw(in: shown) }
            return true
        }
        let container = NSView(frame: CGRect(origin: .zero, size: size))
        let background = NSImageView(frame: container.bounds)
        background.image = desktop
        background.imageScaling = .scaleAxesIndependently
        container.addSubview(background)

        func icon(_ app: String) -> NSImage { NSWorkspace.shared.icon(forFile: "/System/Applications/\(app).app") }
        let model = TabStripModel()
        model.tabs = [TabItem(id: 1, title: "Notes — Shopping list", appName: "Notes", icon: icon("Notes")),
                      TabItem(id: 2, title: "Inbox — 3 new messages", appName: "Mail", icon: icon("Mail")),
                      TabItem(id: 3, title: "October 2026", appName: "Calendar", icon: icon("Calendar"))]
        model.shown = 1
        let tabs = NSHostingView(rootView: TabStripView(model: model))
        tabs.frame = local(strip)
        container.addSubview(tabs)

        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = container
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        save(container, to: path)
    }

    /// The menu bar mixer, filled with made-up rows.
    static func writeMixer(to path: String, light: Bool, outputs: Bool, software: Bool, equalizer: Bool, perOutput: Bool = false) {
        _ = NSApplication.shared
        let mixer = MixerController.preview(software: software, equalizer: equalizer, perOutput: perOutput,
                                            simple: CommandLine.arguments.contains("simple"))
        let host = NSHostingController(rootView: MixerPopoverView(mixer: mixer, showOutputs: outputs, showEqualizer: equalizer).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.setContentSize(host.view.fittingSize)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    /// The Screen Capture toolbar, as ⇧⌘5 shows it.
    static func writeCaptureToolbar(to path: String, light: Bool, video: Bool) {
        _ = NSApplication.shared
        let capture = CaptureController.preview()
        capture.config.kind = video ? .video : .photo
        let host = NSHostingController(rootView: CaptureToolbarView(capture: capture).padding(16))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.backgroundColor = light ? NSColor(white: 0.86, alpha: 1) : NSColor(white: 0.16, alpha: 1)
        window.setContentSize(host.view.fittingSize)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    /// The card after text is copied from the screen, with made-up text, or
    /// with `none` the one when there was none, with `reading` while it reads.
    static func writeCaptureText(to path: String, light: Bool, none: Bool, reading: Bool) {
        _ = NSApplication.shared
        let text = "Build failed: 2 errors\n\nSources/App/Main.swift:42:7\nCannot find 'config' in scope\nSources/App/Main.swift:57:12"
        let card = TextThumbnailView(reading ? .reading : none ? .none : .copied(text))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: card.frame.width + 32, height: card.frame.height + 32)),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.backgroundColor = light ? NSColor(white: 0.86, alpha: 1) : NSColor(white: 0.16, alpha: 1)
        card.frame.origin = NSPoint(x: 16, y: 16)
        window.contentView?.addSubview(card)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let view = window.contentView { save(view, to: path) }
    }

    /// The volume keys' bar at a few volumes and press sizes (its segments):
    /// whole presses, part of one (⇧⌥, the slider), and muted.
    static func writeVolumeHUD(to path: String, light: Bool) {
        _ = NSApplication.shared
        let cases: [(Float, Int)] = [(0.2, 20), (0.2, 16), (0.5, 16), (0.53, 16), (0.6, 10), (0.0625, 16), (1, 20)]
        let rows = VStack(spacing: 12) {
            ForEach(cases.indices, id: \.self) { i in
                VolumeHUD.view(volume: cases[i].0, muted: false, segments: cases[i].1)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            VolumeHUD.view(volume: 0.5, muted: true)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        let host = NSHostingController(rootView: rows.padding(16))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.borderless]
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.backgroundColor = light ? NSColor(white: 0.86, alpha: 1) : NSColor(white: 0.16, alpha: 1)
        window.setContentSize(host.view.fittingSize)
        onRetina(window)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        if let view = window.contentView { save(view, to: path) }
    }

    /// Images come out at the scale of the display the window is on, so the
    /// window goes to a Retina one when there is one.
    private static func onRetina(_ window: NSWindow) {
        if let screen = NSScreen.screens.first(where: { $0.backingScaleFactor >= 2 }) {
            window.setFrameOrigin(screen.frame.origin)
        }
    }

    /// At 2x whatever display the Mac has: an image of its own twice the
    /// view's size in pixels, which the view draws into at that scale.
    private static func save(_ view: NSView, to path: String) {
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
