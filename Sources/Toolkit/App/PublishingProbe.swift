#if TOOLKIT_DEV
import AppKit
import OSLog
import SwiftUI

/// `--test-publishing`: SwiftUI's "Publishing changes from within view
/// updates" runtime issue, which it logs and otherwise lets go. The made-up
/// mouse's page (its changes reach no real one), in a
/// window that's never shown: each segmented control and switch on it is
/// changed as a click would, through its action, and the process's own log
/// is read for the issue after each. Then the other pages and the sidebar.
enum PublishingProbe {
    static func run() {
        _ = NSApplication.shared
        TweaksModel.previewing = true
        let model = AppModel()
        model.persists = false
        model.general = GeneralConfig()
        model.section = .mouse
        // The made-up mouse's own page, where its settings are.
        MouseController.previewOpen = true
        let mouse = MouseController.preview()
        let window = MainWindow.make(MainView(
            model: model, mouse: mouse, keyboard: KeyboardController.preview(), switcher: SwitcherController.preview(), layout: LayoutController.preview(),
            mixer: MixerController.preview(), finder: FinderController.preview(), capture: CaptureController.preview(),
            awake: AwakeController.preview(), stats: StatsController.preview(), dock: FloatingDockController.preview()))
        window.setContentSize(NSSize(width: 780, height: 2400))
        settle()

        let start = Date()
        var failed = 0
        // Each of the mouse's tabs in turn; the tabs' own picker changes no setting.
        let tabTitles = Set(MouseTab.allCases.map(\.title))
        for tab in MouseTab.allCases {
            mouse.tab = tab
            settle()
            print("mouse: \(tab.rawValue)")
            for (index, control) in controls(in: window.contentView!).enumerated() {
                let before = issues(since: start)
                let config = mouse.config
                let what: String
                if let segments = control as? NSSegmentedControl {
                    let labels = (0..<segments.segmentCount).compactMap { segments.label(forSegment: $0) }
                    if Set(labels) == tabTitles { continue }
                    what = "segments \(index) (\(labels.joined(separator: "/")))"
                    segments.selectedSegment = (segments.selectedSegment + 1) % segments.segmentCount
                } else if let toggle = control as? NSSwitch {
                    what = "switch \(index)"
                    toggle.state = toggle.state == .on ? .off : .on
                } else {
                    continue
                }
                // An earlier change can take a control away (Smooth off, its glide).
                guard control.window != nil else { print("\(what): gone with an earlier change"); continue }
                _ = control.sendAction(control.action, to: control.target)
                settle()
                let found = issues(since: start) - before
                // The change still has to reach the settings.
                let changed = mouse.config != config
                if found > 0 || !changed { failed += 1 }
                print("\(what): \(found == 0 ? "ok" : "\(found) issue(s)")\(changed ? "" : ", but the setting didn't change")")
            }
        }
        // The tabs' picker itself, as a click would.
        if let picker = controls(in: window.contentView!).compactMap({ $0 as? NSSegmentedControl })
            .first(where: { s in Set((0..<s.segmentCount).compactMap { s.label(forSegment: $0) }) == tabTitles }) {
            let before = issues(since: start)
            let tab = mouse.tab
            picker.selectedSegment = (picker.selectedSegment + 1) % picker.segmentCount
            _ = picker.sendAction(picker.action, to: picker.target)
            settle()
            let found = issues(since: start) - before
            if found > 0 || mouse.tab == tab { failed += 1 }
            print("mouse tabs: \(found == 0 ? "ok" : "\(found) issue(s)")\(mouse.tab != tab ? "" : ", but the tab didn't change")")
        }

        // The other pages, made up too: segmented controls, and any menu that's an
        // ordinary one (SwiftUI's aren't found this way). Switches only
        // on Tweaks, whose preview writes nothing: a tool's can start it for real.
        // Not Finder's or Settings', whose changes aren't all held back in a preview.
        for section in [AppSection.switcher, .layout, .mixer, .capture, .awake, .stats, .tweaks] {
            model.section = section
            settle()
            for control in controls(in: window.contentView!, menus: true) {
                let before = issues(since: start)
                var what = String(describing: type(of: control))
                if let segments = control as? NSSegmentedControl {
                    what = "segments (\((0..<segments.segmentCount).compactMap { segments.label(forSegment: $0) }.joined(separator: "/")))"
                    segments.selectedSegment = (segments.selectedSegment + 1) % segments.segmentCount
                } else if let menu = control as? NSPopUpButton, menu.numberOfItems > 1 {
                    what = "menu (\(menu.titleOfSelectedItem ?? "?"))"
                    menu.selectItem(at: (menu.indexOfSelectedItem + 1) % menu.numberOfItems)
                } else if let toggle = control as? NSSwitch, section == .tweaks {
                    what = "switch"
                    toggle.state = toggle.state == .on ? .off : .on
                } else {
                    continue
                }
                _ = control.sendAction(control.action, to: control.target)
                settle()
                let found = issues(since: start) - before
                if found > 0 { failed += 1 }
                print("\(section.rawValue) \(what): \(found == 0 ? "ok" : "\(found) issue(s)")")
            }
        }

        // The sidebar, row by row, as clicks on it.
        func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first
        }
        if let sidebar = table(in: window.contentView!) {
            for row in stride(from: 0, to: sidebar.numberOfRows, by: 3) {
                let before = issues(since: start)
                sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                settle()
                let found = issues(since: start) - before
                if found > 0 { failed += 1 }
                print("sidebar row \(row) (\(model.section?.rawValue ?? "none")): \(found == 0 ? "ok" : "\(found) issue(s)")")
            }
        } else {
            print("sidebar: not found")
        }
        print(failed == 0 ? "ok: no control published from within a view update" : "FAIL: \(failed) control(s) did")
    }

    private static func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    /// Segmented controls and switches, top to bottom, and with `menus`, menus.
    private static func controls(in view: NSView, menus: Bool = false) -> [NSControl] {
        var found: [NSControl] = []
        func walk(_ view: NSView) {
            if let segments = view as? NSSegmentedControl, !segments.isHidden {
                found.append(segments)
            } else if let toggle = view as? NSSwitch, !toggle.isHidden {
                found.append(toggle)
            } else if menus, let menu = view as? NSPopUpButton, !menu.isHidden {
                found.append(menu)
            }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found
    }

    private static func issues(since date: Date) -> Int {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(at: store.position(date: date))
        else { return 0 }
        return entries.reduce(0) { count, entry in
            count + ((entry as? OSLogEntryLog)?.composedMessage.contains("Publishing changes from within view updates") == true ? 1 : 0)
        }
    }
}
#endif
