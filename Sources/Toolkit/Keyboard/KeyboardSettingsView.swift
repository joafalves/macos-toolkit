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

                        Card(title: "Windows Keyboards in Other Apps",
                             footnote: "For keyboards set to work like a Windows keyboard. Add an app while it's open.") {
                            AppList(title: "Apps where Ctrl stays Ctrl",
                                    caption: "Terminals, where Ctrl+C stops what's running. Ctrl+Shift+C and Ctrl+Shift+V copy and paste there.",
                                    apps: $keyboard.config.terminals)
                            RowDivider()
                            AppList(title: "Apps that get the keys as they are",
                                    caption: "Virtual machines and remote desktops, where the other computer wants Ctrl, the Windows key and Alt+Tab for itself.",
                                    apps: $keyboard.config.rawApps)
                        }
                    }
                }
            }
        }
        // Coming back to the section starts at the list.
        .onDisappear { if !keyboard.isPreview { keyboard.openID = nil } }
    }
}

/// A list of apps, by bundle ID with their names, added from those open.
private struct AppList: View {
    let title: LocalizedStringResource
    let caption: LocalizedStringKey
    @Binding var apps: [String: String]

    var body: some View {
        SettingRow(title: title, caption: caption) {
            Menu("Add") {
                ForEach(candidates, id: \.0) { bundleID, name in
                    Button(name) { apps[bundleID] = name }
                }
            }
            .fixedSize()
        }
        let sorted = apps.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        ChildRows {
            ForEach(sorted, id: \.key) { bundleID, name in
                RowDivider()
                SettingRow(title: .verbatim(name)) {
                    Button("Remove") { apps[bundleID] = nil }
                }
            }
        }
    }

    /// Open apps that aren't in the list yet.
    private var candidates: [(String, String)] {
        var seen = Set(apps.keys)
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

        // Locked until Accessibility is granted, as a tool's page is.
        WhenEnabled(enabled: permissions.ready(keyboard.permissionNeeds)) {
            KeyboardProfileEditor(keyboard: keyboard, device: device)
        }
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
    /// The input sources to pick from, read once the page shows.
    @StateObject private var layouts = ViewState<(suggested: [(id: String, name: String)], all: [(id: String, name: String)])>(([], []))

    private var profile: Binding<KeyboardProfile> {
        Binding(get: { keyboard.profile(for: device) }, set: { keyboard.setProfile($0, for: device) })
    }

    var body: some View {
        WindowsIsland(profile: profile)

        if keyboard.refusedLayout(for: device) != nil, let choice = profile.wrappedValue.layout {
            Banner(text: "macOS hasn't let the toolkit switch to \(KeyboardController.layoutName(choice)) yet. Allow it if macOS asks, or add it in Keyboard settings, under Input Sources: the keyboard types in it as soon as it's selected.",
                   button: "Open Keyboard Settings…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
            }
        }

        Card(title: "Typing") {
            SettingRow(title: "Typing layout",
                       caption: "macOS switches to it as you type on this keyboard, and back as you type on another. Layouts named “– PC” type the symbols where a Windows keyboard prints them; Portuguese – PC, the toolkit's own, has AltGr+7 for { among them.") {
                Picker("Typing layout", selection: Binding(get: { profile.wrappedValue.typingLayout ?? "" },
                                                           set: { profile.wrappedValue.typingLayout = $0 }).afterUpdate) {
                    Text("Don't change").tag("")
                    let choices = layoutChoices
                    Section("Suggested") {
                        ForEach(choices.suggested, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                    }
                    Section("All Layouts") {
                        ForEach(choices.all, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
        .onAppear { if !keyboard.isPreview { layouts.value = TypingLayouts.choices() } }

        Card(title: "Keys") {
            OptionRow(title: "Caps Lock",
                      caption: "What the key does on this keyboard.",
                      selection: profile.capsLock,
                      options: CapsLockAction.allCases.map { ($0, $0.title) }, menu: true)
            RowDivider()
            ToggleRow(title: "Swap ⌥ and ⌘",
                      caption: profile.wrappedValue.windows
                          ? "Not while it works like a Windows keyboard, which gives these keys their Windows jobs."
                          : "For a Windows keyboard used the Mac way: ⌘ goes next to the space bar, where a Mac has it.",
                      isOn: profile.swapOptionCommand)
                .disabled(profile.wrappedValue.windows)
        }

        Card(title: "Key Repeat", footnote: "For this keyboard alone. macOS's are in System Settings, under Keyboard.") {
            OptionRow(title: "Repeat speed",
                      caption: "The time between repeats while a key is held.",
                      selection: profile.repeatInterval,
                      options: [(nil, String(localized: "macOS"))] + [30, 45, 60, 90, 120, 180].map { (Optional($0), String(localized: "\($0) ms")) },
                      menu: true)
            RowDivider()
            OptionRow(title: "Delay until repeat",
                      caption: "How long a key is held before it repeats.",
                      selection: profile.repeatDelay,
                      options: [(nil, String(localized: "macOS"))] + [150, 225, 300, 375, 500, 750, 1000].map { (Optional($0), String(localized: "\($0) ms")) },
                      menu: true)
        }

        if keyboard.hasBuiltIn {
            Card(title: "The Mac's Own Keyboard") {
                ToggleRow(title: "Turn it off while this keyboard is connected",
                          caption: "For a keyboard laid over the laptop's, so the keys underneath aren't pressed. It types again as soon as this one disconnects. macOS still lets it type into password fields.",
                          isOn: profile.turnsOffBuiltIn)
            }
        }
    }

    /// The input sources, and the stored one if it's no longer among them.
    private var layoutChoices: (suggested: [(id: String, name: String)], all: [(id: String, name: String)]) {
        var suggested: [(id: String, name: String)] = layouts.value.suggested
        let all: [(id: String, name: String)] = layouts.value.all
        if keyboard.isPreview { suggested = BundledLayout.allCases.map { (id: $0.token, name: $0.name) } }
        if let current = profile.wrappedValue.layout,
           !suggested.contains(where: { $0.id == current }), !all.contains(where: { $0.id == current }) {
            suggested.append((id: current, name: KeyboardController.layoutName(current)))
        }
        return (suggested, all)
    }
}

/// Works like a Windows keyboard: a switch of its own, set apart as the
/// tool's header is, with what it does differently under it once it's on.
private struct WindowsIsland: View {
    @Binding var profile: KeyboardProfile

    var body: some View {
        let on = profile.windows
        let tint = AppSection.keyboard.color
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                IconTile(symbol: "pc", color: on ? tint : .gray, size: 34)
                    .opacity(on ? 1 : 0.6)
                    .padding(.leading, 14)
                ToggleRow(title: "Works like a Windows keyboard",
                          caption: "Its Ctrl works as ⌘ and its Windows key as ⌃, so Ctrl+C, Ctrl+V and Ctrl+click do what they do on Windows, even in password fields. If the keyboard has a Windows mode, use that one.",
                          isOn: $profile.windows)
            }
            .padding(.vertical, 4)
            if on {
                Rectangle().fill(tint.opacity(0.22)).frame(height: 1)
                Text("What Windows does differently, each with its own switch:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                ChildRows {
                    ToggleRow(title: "Ctrl+Tab, Ctrl+Y and Ctrl+F4",
                              caption: "Ctrl+Tab goes between tabs, Ctrl+Y redoes, Ctrl+F4 closes a tab.",
                              isOn: $profile.ctrlShortcuts)
                    RowDivider()
                    ToggleRow(title: "Alt keys",
                              caption: "Alt+Tab goes between windows, with the Window Switcher if it's on. Alt+F4 closes the window, Alt+← and → go back and forward, and Alt alone goes to the menu bar. AltGr still types.",
                              isOn: $profile.altKeys)
                    RowDivider()
                    ToggleRow(title: "Windows key",
                              caption: "Alone it opens Spotlight. With D it shows the desktop, E a Finder window, L locks the Mac, Tab opens Mission Control, Shift+S captures an area, the full stop opens the emoji, and the arrows snap the window with Window Layout on. With any other key it's ⌃.",
                              isOn: $profile.windowsKey)
                    RowDivider()
                    ToggleRow(title: "Print Screen and the menu key",
                              caption: "Print Screen opens Screen Capture's toolbar, or macOS's if it's off. With ⇧ it captures an area, and with Ctrl an area to the clipboard; Ctrl held as a capture ends copies it too. The menu key opens the right-click menu of what you're in.",
                              isOn: $profile.extraKeys)
                    RowDivider()
                    ToggleRow(title: "Home, End and Ctrl with the arrows",
                              caption: "Home and End go to the start and end of the line. Ctrl with the arrows moves by word, Ctrl+Backspace deletes one, and Ctrl+Home and End go to the top and bottom.",
                              isOn: $profile.navigation)
                    RowDivider()
                    ToggleRow(title: "Finder keys",
                              caption: "Enter opens, F2 renames, and Delete moves to the Bin.",
                              isOn: $profile.finderKeys)
                    RowDivider()
                    ToggleRow(title: "Except in terminals",
                              caption: "In the apps listed on the Keyboard page, Ctrl stays Ctrl, so Ctrl+C stops what's running. Ctrl+Shift+C and Ctrl+Shift+V copy and paste there. With Secure Keyboard Entry on, macOS hides a terminal's keys and Ctrl+C copies: the Windows key with C stops it.",
                              isOn: $profile.terminalCtrl)
                }
                .padding(.bottom, 4)
            }
        }
        .background(on ? tint.opacity(0.09) : Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(on ? tint.opacity(0.28) : Color.primary.opacity(0.08)))
        .animation(.easeOut(duration: 0.15), value: on)
    }
}
