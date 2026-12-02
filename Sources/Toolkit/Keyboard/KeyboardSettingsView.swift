import SwiftUI

/// The "Keyboard" section: the keyboards, and once one is clicked its own
/// page, as Mouse has it.
struct KeyboardSettingsView: View {
    @ObservedObject var keyboard: KeyboardController
    @ObservedObject private var permissions = Permissions.shared

    var body: some View {
        Group {
            if keyboard.config.enabled, let device = keyboard.devices.first(where: { $0.id == keyboard.openID }) {
                Page {
                    KeyboardPage(keyboard: keyboard, device: device)
                }
            } else {
                Page {
                    ToolHeader(section: .keyboard, subtitle: "Make a keyboard work as it does on Windows, and more for each keyboard.",
                               enabled: $keyboard.config.enabled)

                    if keyboard.config.enabled, !permissions.isGranted(.accessibility) {
                        Banner(text: "The keyboard's settings are not active yet. They need the Accessibility permission.",
                               button: "Grant Access…") { keyboard.requestAccessibility() }
                    }

                    WhenEnabled(enabled: keyboard.config.enabled && permissions.ready(keyboard.permissionNeeds)) {
                        KeyboardList(keyboard: keyboard)

                        Card(title: "All Keyboards") {
                            TerminalApps(keyboard: keyboard)
                        }
                    }
                }
            }
        }
        // Coming back to the section starts at the list.
        .onDisappear { if !keyboard.isPreview { keyboard.openID = nil } }
    }
}

/// The apps where a Windows keyboard's Ctrl stays Ctrl.
private struct TerminalApps: View {
    @ObservedObject var keyboard: KeyboardController

    var body: some View {
        SettingRow(title: "Apps where Ctrl stays Ctrl",
                   caption: "Terminals, where Ctrl+C stops what's running. Ctrl+Shift+C and Ctrl+Shift+V copy and paste there.") {
            Menu("Add") {
                ForEach(candidates, id: \.0) { bundleID, name in
                    Button(name) { keyboard.config.terminals[bundleID] = name }
                }
            }
            .fixedSize()
        }
        let apps = keyboard.config.terminals.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        ForEach(apps, id: \.key) { bundleID, name in
            RowDivider()
            SettingRow(title: .verbatim(name)) {
                Button("Remove") { keyboard.config.terminals[bundleID] = nil }
            }
        }
    }

    /// Open apps that aren't in the list yet.
    private var candidates: [(String, String)] {
        var seen = Set(keyboard.config.terminals.keys)
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (String, String)? in
                guard let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, seen.insert(id).inserted else { return nil }
                return (id, app.localizedName ?? id)
            }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
}

/// Every keyboard the toolkit knows: those connected, then those it keeps
/// settings for while they're away. A click on one opens its page.
private struct KeyboardList: View {
    @ObservedObject var keyboard: KeyboardController

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Keyboards").font(.headline)
                Spacer()
                Button {
                    keyboard.refresh()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("Look for connected keyboards again")
            }
            .padding(.leading, 2)

            Card(footnote: keyboard.devices.isEmpty ? nil : "Click a keyboard to change its settings. The Mac's own keyboard isn't listed.") {
                if keyboard.devices.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 34))
                            .foregroundStyle(.tertiary)
                        Text("No keyboard connected").font(.headline)
                        Text("Connect a keyboard to set it up. The Mac's own keyboard isn't listed.").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ViewThatFits(in: .vertical) {
                        rows
                        ScrollView { rows }
                    }
                    .frame(maxHeight: 5.5 * (KeyboardRow.height + 1))
                }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(keyboard.devices.enumerated()), id: \.element.id) { index, device in
                if index > 0 { RowDivider() }
                KeyboardRow(keyboard: keyboard, device: device)
            }
        }
    }
}

private struct KeyboardRow: View {
    static let height: CGFloat = 54
    @ObservedObject var keyboard: KeyboardController
    let device: KeyboardDevice
    @StateObject private var hovered = ViewState(false)

    var body: some View {
        Button {
            keyboard.openID = device.id
        } label: {
            HStack(spacing: 12) {
                IconTile(symbol: AppSection.keyboard.symbol, color: device.connected ? AppSection.keyboard.color : .gray, size: 30)
                    .opacity(device.connected ? 1 : 0.6)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: keyboard.label(for: device))
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if keyboard.config.profiles[device.id]?.windows == true {
                            TagBadge(text: .verbatim(String(localized: "Windows.system", defaultValue: "Windows", comment: "The operating system, not windows on screen")))
                        }
                    }
                    MouseConnection(device: device)
                }
                Spacer(minLength: 0)
                if let level = keyboard.battery(for: device) {
                    MouseBattery(level: level)
                }
                Image(systemName: "chevron.right")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(hovered.value ? .secondary : .tertiary)
            }
            .padding(.horizontal, 14)
            .frame(height: Self.height)
            .background(hovered.value ? Color.primary.opacity(0.05) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered.value = $0 }
        .help("Show this keyboard's settings")
    }
}

/// One keyboard's page: what it is, and its settings.
private struct KeyboardPage: View {
    @ObservedObject var keyboard: KeyboardController
    @ObservedObject private var permissions = Permissions.shared
    let device: KeyboardDevice
    @StateObject private var renaming = ViewState(false)
    @StateObject private var newName = ViewState("")
    @StateObject private var forgetting = ViewState(false)

    var body: some View {
        header
            .alert("Rename Keyboard", isPresented: $renaming.value) {
                TextField("Name", text: $newName.value)
                Button("Rename") { keyboard.rename(device, to: newName.value) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Leave it empty for the name macOS gives it, \(keyboard.systemName(of: device)).")
            }
            .confirmationDialog(Text("Forget \(keyboard.label(for: device))?"), isPresented: $forgetting.value) {
                Button("Forget", role: .destructive) {
                    keyboard.openID = nil
                    keyboard.forget(device)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(device.connected ? "Its keys go back to macOS's." : "Its keys go back to macOS's, and it leaves this list.")
            }

        if !permissions.isGranted(.accessibility) {
            Banner(text: "The keyboard's settings are not active yet. They need the Accessibility permission.",
                   button: "Grant Access…") { keyboard.requestAccessibility() }
        } else if keyboard.profile(for: device).needsTap, keyboard.tapFailed {
            Banner(text: "Accessibility is granted, but the app has to restart before the Windows keys take effect.",
                   button: "Restart") { Relaunch.now() }
        }

        KeyboardProfileEditor(keyboard: keyboard, device: device)
    }

    private var header: some View {
        HStack(spacing: 12) {
            IconTile(symbol: AppSection.keyboard.symbol, color: device.connected ? AppSection.keyboard.color : .gray, size: 40)
                .opacity(device.connected ? 1 : 0.6)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: keyboard.label(for: device))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                MouseConnection(device: device, font: .subheadline)
            }
            Spacer(minLength: 0)
            if let level = keyboard.battery(for: device) {
                MouseBattery(level: level)
            }
            Menu {
                Button("Rename…") {
                    newName.value = device.name
                    renaming.value = true
                }
                Button("Reset to macOS") { keyboard.reset(device) }
                    .disabled(keyboard.profile(for: device).isAllMacOS)
                Divider()
                Button("Forget This Keyboard…", role: .destructive) { forgetting.value = true }
                    .disabled(keyboard.config.profiles[device.id] == nil)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Rename, reset or forget this keyboard")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// A keyboard's settings, saved as they change.
private struct KeyboardProfileEditor: View {
    @ObservedObject var keyboard: KeyboardController
    let device: KeyboardDevice

    private var profile: Binding<KeyboardProfile> {
        Binding(get: { keyboard.profile(for: device) }, set: { keyboard.setProfile($0, for: device) })
    }

    var body: some View {
        Card(title: "Like Windows") {
            ToggleRow(title: "Works like a Windows keyboard",
                      caption: "Its Ctrl works as ⌘ and its Windows key as ⌃, so Ctrl+C, Ctrl+V and Ctrl+click do what they do on Windows, even in password fields. If the keyboard has a Windows mode, use that one.",
                      isOn: profile.windows)
            // What Windows does differently from that swap, each its own choice;
            // only while it's on, since they're all about it.
            if profile.wrappedValue.windows {
                ChildRows {
                    RowDivider()
                    ToggleRow(title: "Ctrl+Tab, Ctrl+Y and Ctrl+F4",
                              caption: "Ctrl+Tab goes between tabs, Ctrl+Y redoes, Ctrl+F4 closes a tab.",
                              isOn: profile.ctrlShortcuts)
                    RowDivider()
                    ToggleRow(title: "Alt keys",
                              caption: "Alt+Tab goes between windows, with the Window Switcher if it's on. Alt+F4 closes the window, Alt+← and → go back and forward, and Alt alone goes to the menu bar. AltGr still types.",
                              isOn: profile.altKeys)
                    RowDivider()
                    ToggleRow(title: "Windows key",
                              caption: "Alone it opens Spotlight. With D it shows the desktop, E a Finder window, L locks the Mac, Tab opens Mission Control, Shift+S captures an area, and the arrows snap the window with Window Layout on. With any other key it's ⌃.",
                              isOn: profile.windowsKey)
                    RowDivider()
                    ToggleRow(title: "Home, End and Ctrl with the arrows",
                              caption: "Home and End go to the start and end of the line. Ctrl with the arrows moves by word, Ctrl+Backspace deletes one, and Ctrl+Home and End go to the top and bottom.",
                              isOn: profile.navigation)
                    RowDivider()
                    ToggleRow(title: "Finder keys",
                              caption: "Enter opens, F2 renames, and Delete moves to the Bin.",
                              isOn: profile.finderKeys)
                    RowDivider()
                    ToggleRow(title: "Except in terminals",
                              caption: "In the apps listed on the Keyboard page, Ctrl stays Ctrl, so Ctrl+C stops what's running. Ctrl+Shift+C and Ctrl+Shift+V copy and paste there. With Secure Keyboard Entry on, macOS hides a terminal's keys and Ctrl+C copies: the Windows key with C stops it.",
                              isOn: profile.terminalCtrl)
                }
            }
        }

        Card(title: "Keys") {
            OptionRow(title: "Caps Lock",
                      caption: "What the key does on this keyboard.",
                      selection: profile.capsLock,
                      options: CapsLockAction.allCases.map { ($0, $0.title) }, menu: true)
        }
    }
}
