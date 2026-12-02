import SwiftUI

/// The panel the Keyboard button in the toolkit panel opens, laid out like
/// the Mouse one: the tool on top, then each connected keyboard with its
/// charge and its Windows switch. A keyboard opens its own page in the settings.
struct KeyboardPanelView: View {
    @ObservedObject var keyboard: KeyboardController
    var open: (KeyboardDevice) -> Void = { _ in }
    var openSettings: () -> Void = {}

    private var connected: [KeyboardDevice] { keyboard.devices.filter(\.connected) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconTile(symbol: AppSection.keyboard.symbol, color: AppSection.keyboard.color, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(AppSection.keyboard.title)
                        .font(.system(size: 13, weight: .semibold))
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(ModuleBackground())

            if !connected.isEmpty {
                VStack(spacing: 2) {
                    ForEach(connected) { device in
                        KeyboardPanelRow(keyboard: keyboard, device: device) { open(device) }
                    }
                }
            }
            Divider().padding(.horizontal, 4)
            PanelFooter(openSettings: openSettings)
                .padding(.horizontal, 4)
        }
        .padding(10)
        // Wider than the Mouse panel: each row also has its Windows switch.
        .frame(width: 330)
    }

    private var status: String {
        switch connected.count {
        case 0: return String(localized: "No keyboard connected")
        case 1: return String(localized: "1 keyboard connected")
        default: return String(localized: "\(connected.count) keyboards connected")
        }
    }
}

/// A connected keyboard: its name, how it's connected, its charge, and its
/// Windows switch; the rest of the row opens its settings.
private struct KeyboardPanelRow: View {
    @ObservedObject var keyboard: KeyboardController
    let device: KeyboardDevice
    let action: () -> Void
    @StateObject private var hovered = ViewState(false)

    private var windows: Binding<Bool> {
        Binding(get: { keyboard.profile(for: device).windows },
                set: { on in
                    var profile = keyboard.profile(for: device)
                    profile.windows = on
                    keyboard.setProfile(profile, for: device)
                })
    }

    var body: some View {
        HStack(spacing: 8) {
            // The charge beside the name, the connection under it; the room
            // between them and the Windows switch is the row's, not the name's.
            Button(action: action) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: keyboard.label(for: device))
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let level = keyboard.battery(for: device) {
                            MouseBattery(level: level).fixedSize()
                        }
                    }
                    MouseConnection(device: device)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .help("Show this keyboard's settings")
            Spacer(minLength: 4)
            // The operating system, not windows on screen: a key of its own.
            let label = String(localized: "Windows.system", defaultValue: "Windows", comment: "The operating system, not windows on screen")
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(label, isOn: windows)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .help("Works like a Windows keyboard")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(hovered.value ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovered.value = $0 }
    }
}
