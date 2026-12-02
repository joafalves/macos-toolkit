import AppKit
import SwiftUI

/// The "Window Layout" section.
struct LayoutSettingsView: View {
    @ObservedObject var layout: LayoutController
    @ObservedObject var mouse: MouseController
    @ObservedObject private var permissions = Permissions.shared

    private var config: LayoutConfig { layout.config }
    /// Screen Recording, checked again when the app comes back to the front.
    @StateObject private var recording = ViewState(SwitcherPreviews.permitted)

    private static let groups: [(LocalizedStringResource, [LayoutAction])] = [
        ("Halves", [.leftHalf, .rightHalf, .topHalf, .bottomHalf]),
        ("Quarters", [.topLeft, .topRight, .bottomLeft, .bottomRight]),
        ("Thirds", [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds]),
        ("Size and Position", [.maximize, .almostMaximize, .maximizeHeight, .center, .larger, .smaller, .restore]),
        ("Displays", [.previousDisplay, .nextDisplay]),
        ("Desktop", [.showDesktop]),
    ]

    private static let halvesNote: LocalizedStringKey = "They go by where the window is, however it got there. Left or right again moves the window on to the next display that way. Up again maximizes it, and once more moves it, maximized, to the display above. Down again moves it to the top half of the display below."

    private static let gridKeys: [(LocalizedStringResource, LocalizedStringKey)] = [
        ("Pick two corners", "two letter keys"),
        ("Move the selection", "←  ↑  →  ↓"),
        ("Grow or shrink it", "⇧ ←  ↑  →  ↓"),
        ("Place the window", "↩  or  space"),
        ("Start the corners again", "⌫"),
        ("Go to the next display", "⇥"),
        ("Cancel", "esc"),
        ("With the mouse", "drag across the cells"),
    ]

    /// While the snap grid is up after its shortcut, plain keys change the window.
    private static let snapKeys: [(LocalizedStringResource, LocalizedStringKey?, LocalizedStringKey)] = [
        ("Move it", nil, "←  ↑  →  ↓"),
        ("Size it", "→ wider, ← narrower, ↓ taller, ↑ shorter, as dragging its bottom right corner. A side against the edge of the display stays there.", "⇧ ←  ↑  →  ↓"),
        ("Size it from the middle", "The same at both ends at once, so it stays where it's centered.", "⇧⌥ ←  ↑  →  ↓"),
        ("Larger or smaller all round", "A step on every side, staying where it's centered.", "=   −"),
        ("Center it", nil, "C"),
        ("Done", "Or space, or the shortcut again.", "↩"),
        ("Undo", "Back where it was before the shortcut.", "esc"),
    ]

    private func caption(_ action: LayoutAction) -> LocalizedStringKey? {
        switch action {
        case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds:
            return action == .firstThird ? "Down the display instead of across on one that stands upright." : nil
        case .almostMaximize: return "Nine tenths of the display, centered."
        case .maximizeHeight: return "Full height, keeping the width."
        case .larger, .smaller: return "\(Int(LayoutGeometry.step)) points on every side."
        case .restore: return "Back to the size and place it had before it was snapped."
        case .previousDisplay, .nextDisplay: return action == .nextDisplay ? "A snapped window stays snapped the same way." : nil
        case .showDesktop: return "Every window slides aside, as with macOS's own gesture, and the same keys bring them back where they were, snapped ones still snapped. So does a click on one."
        case .snapToGrid: return "Lines the window in front up with the dots nearest its edges. It may change size a little."
        case .centerOnGrid: return "Puts the window in front in the middle of the display, about the size it is, lined up with the dots."
        case .joinTabs: return "The window you're in joins the window under it."
        case .takeOutOfTabs: return "It stays where it is, on its own."
        default: return nil
        }
    }

    private func binding(_ action: LayoutAction) -> Binding<Shortcut> {
        Binding(get: { layout.config.shortcut(action) }, set: { layout.config.setShortcut($0, for: action) })
    }

    /// Every other shortcut of this tool, so one can't be given twice.
    private func taken(except action: LayoutAction?) -> [Shortcut] {
        var all = LayoutAction.allCases.filter { $0 != action }.compactMap { config.shortcut($0).active }
        if action != nil, let grid = config.gridShortcut.active { all.append(grid) }
        return all
    }

    /// Keeps a key from being on two drag settings at once: given to one,
    /// it's taken off the others.
    private func dragKey(_ path: WritableKeyPath<LayoutConfig, DragModifier>) -> Binding<DragModifier> {
        Binding(get: { layout.config[keyPath: path] }, set: { key in
            var config = layout.config
            config[keyPath: path] = key
            for other in [\LayoutConfig.dragSlots, \LayoutConfig.dragGrid, \LayoutConfig.tabsKey] where other != path {
                if key != .none, config[keyPath: other] == key { config[keyPath: other] = .none }
            }
            layout.config = config
        })
    }

    @ViewBuilder private var snapping: some View {
        Card(title: "Dragging",
             footnote: "Esc while dragging drops the window without snapping. macOS's own tiling by dragging is off while any of these is on, and turned on when you turn them off. If the app quits, it's put back as it was.") {
            ToggleRow(title: "Snap at the edges",
                      caption: "Drag a window to a side or the bottom for half the display, to a corner for a quarter, or to the top to fill it. Where a side meets another display, stop just short of the edge.",
                      isOn: $layout.config.edgeSnapping)
            RowDivider()
            OptionRow(title: "Layouts while dragging",
                      caption: "Hold this key while dragging a window: a bar of layouts shows by the pointer. Move onto a part of one and let go.",
                      selection: dragKey(\.dragSlots), options: DragModifier.allCases.map { ($0, $0.title) })
            RowDivider()
            OptionRow(title: "Grid while dragging",
                      caption: "Hold this key while dragging a window to drop it on the grid. The cell under the pointer is one corner: move to the other and let go. Let go of the key to start again.",
                      selection: dragKey(\.dragGrid), options: DragModifier.allCases.map { ($0, $0.title) })
            RowDivider()
            OptionRow(title: "Suggest windows for the rest",
                      caption: "After you drop a window into part of a display, the other windows are offered for the part that's left. Previews need Screen Recording.",
                      selection: $layout.config.suggest,
                      options: SuggestStyle.allCases.map { ($0, $0.title) })
            if layout.config.suggest != .off {
                ChildRows {
                    RowDivider()
                    OptionRow(title: "Windows from other displays",
                              caption: "Whether windows on the other displays are offered too.",
                              selection: $layout.config.suggestFrom,
                              options: SuggestFrom.allCases.map { ($0, $0.title) }, menu: true)
                }
            }
            RowDivider()
            ToggleRow(title: "Stop at the edge between displays",
                      caption: "While dragging a window, the pointer stops where one display meets another, so the snap there is easy to hit. Moving away or along the edge lets go; keep pushing to cross. Once per drag.",
                      isOn: $layout.config.holdAtEdges)
            RowDivider()
            ToggleRow(title: "Restore the size when dragged away",
                      caption: "A snapped window you drag away gets back the size it had.",
                      isOn: $layout.config.restoreOnDragOut)
        }

        Card(title: "Placement") {
            SettingRow(title: "Gap", caption: "Space between windows and around the edges of the display. macOS's own window margins follow it.") {
                EmptyView()
            } extra: {
                ValueSlider(value: $layout.config.gap, range: 0...40, step: 2, low: "0", high: "40") {
                    String(localized: "\(Int($0)) pt")
                }
            }
        }

        Card(title: "Grids",
             footnote: "For the grid while dragging and the one from the keyboard. Each display keeps its own.") {
            ForEach(Array(layout.displays.enumerated()), id: \.element.uuid) { index, display in
                if index > 0 { RowDivider() }
                GridRow(layout: layout, display: display)
            }
        }

        Card(title: "Snap Grid",
             footnote: "For \(config.shortcut(.snapToGrid).display) and \(config.shortcut(.centerOnGrid).display). Apart from the grids above: finer, and only where the edges of windows land.") {
            ForEach(Array(layout.displays.enumerated()), id: \.element.uuid) { index, display in
                if index > 0 { RowDivider() }
                SnapGridRow(layout: layout, display: display)
            }
            RowDivider()
            ToggleRow(title: "Show the dots",
                      caption: "After the shortcut, the grid shows over the display as dots. Off, only the window's outline shows.",
                      isOn: $layout.config.snapDots)
        }
    }

    @ViewBuilder private var tabsPage: some View {
        Card(title: "Stacks", badge: "Preview",
             footnote: "Still rough in places. The windows not shown wait behind the shown one, at the same size. One dragged out, resized so it no longer fits, closed or minimized leaves the stack; with one left, it gets the whole slot back.") {
            ToggleRow(title: "Stack windows",
                      caption: "Several windows in one slot, one shown at a time, with tabs to switch between them.",
                      isOn: Binding(get: { layout.config.tabsJoin != .off }, set: { on in
                          var config = layout.config
                          config.tabsJoin = on ? .key : .off
                          // Its key may have gone to another drag setting while it was off.
                          let used = [config.dragSlots, config.dragGrid]
                          if on, config.tabsKey == .none || used.contains(config.tabsKey),
                             let free = [DragModifier.control, .option, .command, .shift].first(where: { !used.contains($0) }) {
                              config.tabsKey = free
                          }
                          layout.config = config
                      }))
            if config.tabsJoin != .off {
                ChildRows {
                    RowDivider()
                    OptionRow(title: "Key", caption: "Hold it while dragging a window: the windows you can stack it with are outlined. Let go over one.",
                              selection: dragKey(\.tabsKey), options: DragModifier.allCases.filter { $0 != .none }.map { ($0, $0.title) })
                    // RowDivider()
                    // OptionRow(title: "Look", caption: "Tabs with titles, in a band of their own, or a small pill of app icons over the window.",
                    //           selection: $layout.config.tabsStyle, options: TabsStyle.allCases.map { ($0, $0.title) })
                    RowDivider()
                    OptionRow(title: "Place", caption: "Along the slot's bottom edge, or its top.",
                              selection: $layout.config.tabsPosition, options: TabsPosition.allCases.map { ($0, $0.title) })
                }
            }
        }

        if config.tabsJoin != .off {
            Card(title: "Stack Shortcuts", footnote: "For the stack of the window you're in. Right-click a tab to take its window out, or to close it.") {
                ForEach(Array([LayoutAction.nextTab, .previousTab, .takeOutOfTabs, .joinTabs].enumerated()), id: \.offset) { index, action in
                    if index > 0 { RowDivider() }
                    ShortcutRow(title: .verbatim(action.title), caption: caption(action), shortcut: binding(action),
                                defaultValue: action.defaultShortcut, taken: taken(except: action))
                }
                RowDivider()
                OptionRow(title: "Pick one", caption: "That window of the stack, by number.",
                          selection: $layout.config.tabNumbers, options: TabNumbers.allCases.map { ($0, $0.title) })
            }
        }
    }

    @ViewBuilder private var keyboard: some View {
        Card(title: "Grid",
             footnote: "The letters are the keys in the grid's place on the keyboard, whatever the layout: the top left cell is always the key where Q is on a US keyboard.") {
            ShortcutRow(title: "Open the grid", caption: "Over the display with the focused window.",
                        shortcut: $layout.config.gridShortcut, defaultValue: LayoutConfig.defaultGridShortcut,
                        taken: taken(except: nil))
            ForEach(Array(Self.gridKeys.enumerated()), id: \.offset) { _, key in
                RowDivider()
                SettingRow(title: key.0) {
                    Text(key.1).font(.callout).foregroundStyle(.secondary)
                }
            }
        }

        Card(title: "Snap Grid",
             footnote: "The snap grid of each display is on the Snapping tab.") {
            ForEach(Array([LayoutAction.snapToGrid, .centerOnGrid].enumerated()), id: \.offset) { index, action in
                if index > 0 { RowDivider() }
                ShortcutRow(title: .verbatim(action.title), caption: caption(action), shortcut: binding(action),
                            defaultValue: action.defaultShortcut, taken: taken(except: action))
            }
        }

        Card(title: "Then, Until You're Done",
             footnote: "For example, to make a maximized window smaller: \(config.shortcut(.snapToGrid).display), then − a few times.") {
            SettingRow(title: "Plain keys adjust the window",
                       caption: "The dots stay after the shortcut until you press ↩ or esc. Nothing has to be held down.") {
                EmptyView()
            }
            ForEach(Array(Self.snapKeys.enumerated()), id: \.offset) { _, key in
                RowDivider()
                SettingRow(title: key.0, caption: key.1) {
                    Text(key.2).font(.callout).foregroundStyle(.secondary)
                }
            }
        }

        // The first group is the halves, with their note and setting.
        ForEach(Array(Self.groups.enumerated()), id: \.offset) { number, group in
            Card(title: group.0, footnote: number == 0 ? Self.halvesNote : nil) {
                ForEach(Array(group.1.enumerated()), id: \.offset) { index, action in
                    if index > 0 { RowDivider() }
                    ShortcutRow(title: .verbatim(action.title), caption: caption(action), shortcut: binding(action),
                                defaultValue: action.defaultShortcut, taken: taken(except: action))
                }
                if number == 0 {
                    RowDivider()
                    ToggleRow(title: "Sizes at the outer edge",
                              caption: "At the outer edge of the last display, left or right pressed again goes through ⅔ and ⅓ instead of stopping.",
                              isOn: $layout.config.cycleAtEdge)
                }
            }
        }
    }

    var body: some View {
        Page {
            ToolHeader(section: .layout, subtitle: "Snap windows to halves, quarters and thirds, or place them on a grid.",
                       enabled: $layout.config.enabled,
                       menuBar: MenuBarSwitch(isOn: $layout.config.menuBarIcon, caption: "A click places the window in front."))

            if config.enabled {
                if !permissions.isGranted(.accessibility) {
                    Banner(text: "Window Layout needs the Accessibility permission to move windows and to notice them being dragged.",
                           button: "Grant Access…") { mouse.requestAccessibility() }
                } else if layout.tapFailed {
                    Banner(text: "Accessibility is granted, but the app has to restart before snapping by dragging takes effect.",
                           button: "Restart") { Relaunch.now() }
                }
                if let rival = layout.rivalRunning {
                    Banner(text: "\(rival) is running. It has the same shortcuts and snaps windows too, so the two get in each other's way.",
                           button: "Quit \(rival)") { layout.quitRival() }
                }
                // Granted since launch: only a restart lets this process use it.
                if config.suggest == .previews, !recording.value, !layout.isPreview,
                   permissions.state(.screenRecording) == .needsRestart {
                    RestartBanner()
                } else if config.suggest == .previews, !recording.value, !layout.isPreview {
                    Banner(text: "Suggestions show pictures of your windows with the Screen Recording permission. Until then they show the list.",
                           button: "Allow…") {
                        Permissions.shared.request(.screenRecording)
                        recording.value = SwitcherPreviews.permitted
                    }
                }
                if !layout.failedShortcuts.isEmpty {
                    Banner(text: "Another app already has \(layout.failedShortcuts.joined(separator: ", ")). Change them below, or quit that app and turn Window Layout off and on.",
                           button: "Retry") { layout.retryShortcuts() }
                }
            }

            // Locked, as when off, until it has what it needs.
            WhenEnabled(enabled: config.enabled && permissions.ready(layout.permissionNeeds)) {
                Picker("Page", selection: $layout.page.afterUpdate) {
                    ForEach(LayoutPage.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)
                .frame(maxWidth: .infinity)

                switch layout.page {
                case .snapping: snapping
                case .tabs: tabsPage
                case .keyboard: keyboard
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            recording.value = SwitcherPreviews.permitted
        }
        .onAppear {
            if layout.isPreview, let preview = LayoutController.previewPage { layout.page = preview }
        }
    }
}

/// The parts of the Window Layout page, most used first, the preview last.
/// The page's tabs. The raw values name them in the search's index.
enum LayoutPage: String, CaseIterable {
    case snapping, keyboard, tabs

    var title: String {
        switch self {
        case .snapping: return String(localized: "Snapping")
        case .tabs: return String(localized: "Stacks (Preview)")
        case .keyboard: return String(localized: "Keyboard")
        }
    }
}

/// One display's grid: a picture of it, and its columns and rows.
private struct GridRow: View {
    @ObservedObject var layout: LayoutController
    let display: LayoutDisplay

    private var size: GridSize { layout.gridSize(for: display) }
    private var custom: Bool { layout.config.grids[display.uuid] != nil }

    private func set(columns: Int? = nil, rows: Int? = nil) {
        layout.config.grids[display.uuid] = GridSize(columns: columns ?? size.columns, rows: rows ?? size.rows)
    }

    var body: some View {
        SettingRow(title: .verbatim(display.name), caption: custom ? "\(size.columns) × \(size.rows)" : "\(size.columns) × \(size.rows), to suit its shape") {
            HStack(spacing: 14) {
                GridThumbnail(size: size, aspect: display.frame.width / max(display.frame.height, 1))
                Stepper(value: Binding(get: { size.columns }, set: { set(columns: $0) }), in: GridSize.columnRange) {
                    Text("\(size.columns) across").monospacedDigit()
                }
                Stepper(value: Binding(get: { size.rows }, set: { set(rows: $0) }), in: GridSize.rowRange) {
                    Text("\(size.rows) down").monospacedDigit()
                }
                Button { layout.config.grids[display.uuid] = nil } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless)
                    .help("Back to the grid that suits its shape")
                    .opacity(custom ? 1 : 0)
                    .disabled(!custom)
            }
            .fixedSize()
        }
    }
}

/// One display's snap grid: its dots, and its columns and rows.
private struct SnapGridRow: View {
    @ObservedObject var layout: LayoutController
    let display: LayoutDisplay

    private var grid: SnapGrid { layout.snapGrid(for: display) }
    private var custom: Bool { layout.config.snapGrids[display.uuid] != nil }

    private func set(columns: Int? = nil, rows: Int? = nil) {
        layout.config.snapGrids[display.uuid] = SnapGrid(columns: columns ?? grid.columns, rows: rows ?? grid.rows)
    }

    var body: some View {
        SettingRow(title: .verbatim(display.name), caption: custom ? "\(grid.columns) × \(grid.rows)" : "\(grid.columns) × \(grid.rows), to suit its shape") {
            HStack(spacing: 14) {
                SnapGridThumbnail(grid: grid, aspect: display.usable.width / max(display.usable.height, 1))
                Stepper(value: Binding(get: { grid.columns }, set: { set(columns: $0) }), in: SnapGrid.columnRange) {
                    Text("\(grid.columns) across").monospacedDigit()
                }
                Stepper(value: Binding(get: { grid.rows }, set: { set(rows: $0) }), in: SnapGrid.rowRange) {
                    Text("\(grid.rows) down").monospacedDigit()
                }
                Button { layout.config.snapGrids[display.uuid] = nil } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless)
                    .help("Back to the grid that suits its shape")
                    .opacity(custom ? 1 : 0)
                    .disabled(!custom)
            }
            .fixedSize()
        }
    }
}

/// A dot where each line of the snap grid crosses another, as on screen.
private struct SnapDots: Shape {
    let grid: SnapGrid

    func path(in area: CGRect) -> Path {
        var path = Path()
        let inset: CGFloat = 3
        let r: CGFloat = grid.columns > 32 ? 0.55 : 0.75
        let w = (area.width - inset * 2) / CGFloat(grid.columns), h = (area.height - inset * 2) / CGFloat(grid.rows)
        for i in 0...grid.columns {
            for j in 0...grid.rows {
                path.addEllipse(in: CGRect(x: inset + CGFloat(i) * w - r, y: inset + CGFloat(j) * h - r, width: r * 2, height: r * 2))
            }
        }
        return path
    }
}

/// A display drawn small, at its shape, with the snap grid's dots: dots
/// rather than cells, so it doesn't read as the grid above.
private struct SnapGridThumbnail: View {
    let grid: SnapGrid
    let aspect: CGFloat

    var body: some View {
        // Taller than the grids' pictures: a dot every two points runs together.
        let height: CGFloat = 52
        SnapDots(grid: grid)
            .fill(Color.primary.opacity(0.5))
            .frame(width: min(max(height * aspect, 30), 150), height: height)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.2)))
    }
}

/// The cells of a grid, two points apart and from the edges.
private struct GridCells: Shape {
    let size: GridSize

    func path(in area: CGRect) -> Path {
        var path = Path()
        let gap: CGFloat = 2
        let width = (area.width - gap * CGFloat(size.columns + 1)) / CGFloat(size.columns)
        let cellHeight = (area.height - gap * CGFloat(size.rows + 1)) / CGFloat(size.rows)
        for row in 0..<size.rows {
            for column in 0..<size.columns {
                let rect = CGRect(x: gap + CGFloat(column) * (width + gap), y: gap + CGFloat(row) * (cellHeight + gap),
                                  width: width, height: cellHeight)
                path.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            }
        }
        return path
    }
}

/// A display drawn small, at its shape, with its cells.
private struct GridThumbnail: View {
    let size: GridSize
    let aspect: CGFloat

    var body: some View {
        let height: CGFloat = 34
        // A shape rather than a `Canvas`, which holds tens of MB of graphics
        // memory once it's redrawn.
        GridCells(size: size)
            .fill(Color.accentColor.opacity(0.45))
            .frame(width: min(max(height * aspect, 24), 92), height: height)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.2)))
    }
}
