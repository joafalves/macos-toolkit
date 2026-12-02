import Foundation

/// What Caps Lock does on a keyboard, set in its own key mapping.
enum CapsLockAction: String, Codable, CaseIterable {
    case capsLock, control, escape, option, command

    var title: String {
        switch self {
        case .capsLock: return String(localized: "Caps Lock")
        case .control: return String(localized: "Control (⌃)")
        case .escape: return String(localized: "Escape (⎋)")
        case .option: return String(localized: "Option (⌥)")
        case .command: return String(localized: "Command (⌘)")
        }
    }
}

/// One keyboard's settings, by `MouseIdentity.key` in `KeyboardConfig.profiles`.
struct KeyboardProfile: Codable, Equatable {
    /// What macOS calls it, to list it while it's away.
    var name: String
    /// A name given in the toolkit.
    var label: String?
    var transport: String?
    var shortUnit: String?

    /// Works as a keyboard does on Windows: its Ctrl as ⌘ and its Windows key
    /// as ⌃, in its key mapping. The groups below are what Windows does
    /// differently from that swap, and only count while it's on.
    var windows = false
    /// Ctrl+Tab between tabs, Ctrl+Y to redo, Ctrl+F4 to close a tab.
    var ctrlShortcuts = true
    /// Alt+Tab, Alt+F4, Alt+← and →, Alt alone for the menu bar.
    var altKeys = true
    /// The Windows key alone for Spotlight, and with D, E, L, Tab, arrows.
    var windowsKey = true
    /// Home and End, Ctrl with the arrows and Backspace.
    var navigation = true
    /// Enter opens, F2 renames, Delete moves to the Bin.
    var finderKeys = true
    /// In terminals Ctrl stays Ctrl, and Ctrl+Shift+C and V copy and paste.
    var terminalCtrl = true

    var capsLock = CapsLockAction.capsLock

    init(name: String) { self.name = name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        label = try? c.decodeIfPresent(String.self, forKey: .label)
        transport = try? c.decodeIfPresent(String.self, forKey: .transport)
        shortUnit = try? c.decodeIfPresent(String.self, forKey: .shortUnit)
        windows = (try? c.decodeIfPresent(Bool.self, forKey: .windows)) ?? false
        ctrlShortcuts = (try? c.decodeIfPresent(Bool.self, forKey: .ctrlShortcuts)) ?? true
        altKeys = (try? c.decodeIfPresent(Bool.self, forKey: .altKeys)) ?? true
        windowsKey = (try? c.decodeIfPresent(Bool.self, forKey: .windowsKey)) ?? true
        navigation = (try? c.decodeIfPresent(Bool.self, forKey: .navigation)) ?? true
        finderKeys = (try? c.decodeIfPresent(Bool.self, forKey: .finderKeys)) ?? true
        terminalCtrl = (try? c.decodeIfPresent(Bool.self, forKey: .terminalCtrl)) ?? true
        capsLock = (try? c.decodeIfPresent(CapsLockAction.self, forKey: .capsLock)) ?? .capsLock
    }

    /// Nothing changed from how macOS has the keyboard.
    var isAllMacOS: Bool { !windows && capsLock == .capsLock }

    /// Needs the event tap, not only the key mapping.
    var needsTap: Bool { windows && (ctrlShortcuts || altKeys || windowsKey || navigation || finderKeys || terminalCtrl) }

    mutating func resetToMacOS() {
        let reset = KeyboardProfile(name: name)
        windows = reset.windows
        ctrlShortcuts = reset.ctrlShortcuts
        altKeys = reset.altKeys
        windowsKey = reset.windowsKey
        navigation = reset.navigation
        finderKeys = reset.finderKeys
        terminalCtrl = reset.terminalCtrl
        capsLock = reset.capsLock
    }
}

struct KeyboardConfig: Codable, Equatable {
    /// Off to start with: nothing in it is wanted by everyone.
    var enabled = false
    /// Keyed by `MouseIdentity.key`, as mice are.
    var profiles: [String: KeyboardProfile] = [:]
    /// Where Ctrl stays Ctrl, by bundle ID with their names; the known
    /// terminals to start with.
    var terminals: [String: String] = Self.defaultTerminals

    static var defaultTerminals: [String: String] {
        Dictionary(Terminals.known.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        profiles = (try? c.decodeIfPresent([String: KeyboardProfile].self, forKey: .profiles)) ?? [:]
        terminals = (try? c.decodeIfPresent([String: String].self, forKey: .terminals)) ?? Self.defaultTerminals
    }

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacOS Toolkit", isDirectory: true)
            .appendingPathComponent("keyboard.json")
    }

    static func load() -> KeyboardConfig {
        guard let data = try? Data(contentsOf: fileURL) else { return KeyboardConfig() }
        return (try? JSONDecoder().decode(KeyboardConfig.self, from: data)) ?? KeyboardConfig()
    }

    func save() {
        let url = Self.fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) { try? data.write(to: url, options: .atomic) }
    }
}
