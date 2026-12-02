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
    /// Print Screen opens Screen Capture's toolbar, the menu key the
    /// right-click menu.
    var extraKeys = true
    /// The input source to type in on this keyboard, by its ID: nil until one
    /// is picked (turning on `windows` picks the Windows version of the one in
    /// use), "" for leaving macOS's as it is.
    var typingLayout: String?

    var capsLock = CapsLockAction.capsLock
    /// ⌘ next to the space bar on a Windows keyboard used the Mac way. Not
    /// with `windows`, which gives those keys other jobs.
    var swapOptionCommand = false
    /// Milliseconds between repeats, and before the first; nil for macOS's.
    var repeatInterval: Int?
    var repeatDelay: Int?
    /// The Mac's own keyboard types nothing while this one is connected.
    var turnsOffBuiltIn = false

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
        extraKeys = (try? c.decodeIfPresent(Bool.self, forKey: .extraKeys)) ?? true
        typingLayout = try? c.decodeIfPresent(String.self, forKey: .typingLayout)
        capsLock = (try? c.decodeIfPresent(CapsLockAction.self, forKey: .capsLock)) ?? .capsLock
        swapOptionCommand = (try? c.decodeIfPresent(Bool.self, forKey: .swapOptionCommand)) ?? false
        repeatInterval = try? c.decodeIfPresent(Int.self, forKey: .repeatInterval)
        repeatDelay = try? c.decodeIfPresent(Int.self, forKey: .repeatDelay)
        turnsOffBuiltIn = (try? c.decodeIfPresent(Bool.self, forKey: .turnsOffBuiltIn)) ?? false
    }

    /// The input source to switch to, if any.
    var layout: String? { typingLayout.flatMap { $0.isEmpty ? nil : $0 } }

    /// Nothing changed from how macOS has the keyboard.
    var isAllMacOS: Bool {
        !windows && capsLock == .capsLock && !swapOptionCommand && repeatInterval == nil && repeatDelay == nil
            && !turnsOffBuiltIn && layout == nil
    }

    /// The Windows keys that need the event tap, not only the key mapping.
    var windowsNeedsTap: Bool {
        windows && (ctrlShortcuts || altKeys || windowsKey || navigation || finderKeys || terminalCtrl || extraKeys)
    }

    /// Needs the event tap: the Windows keys, a typing layout to switch to
    /// as it's typed on, or the Mac's own keyboard to hold back.
    var needsTap: Bool { windowsNeedsTap || layout != nil || turnsOffBuiltIn }

    mutating func resetToMacOS() {
        let reset = KeyboardProfile(name: name)
        windows = reset.windows
        ctrlShortcuts = reset.ctrlShortcuts
        altKeys = reset.altKeys
        windowsKey = reset.windowsKey
        navigation = reset.navigation
        finderKeys = reset.finderKeys
        terminalCtrl = reset.terminalCtrl
        extraKeys = reset.extraKeys
        typingLayout = reset.typingLayout
        capsLock = reset.capsLock
        swapOptionCommand = reset.swapOptionCommand
        repeatInterval = reset.repeatInterval
        repeatDelay = reset.repeatDelay
        turnsOffBuiltIn = reset.turnsOffBuiltIn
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
    /// Where a Windows keyboard is left as it is, Ctrl, Windows key and Alt+Tab
    /// alike: virtual machines and remote desktops, whose own system wants them.
    var rawApps: [String: String] = [:]

    static var defaultTerminals: [String: String] {
        Dictionary(Terminals.known.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        profiles = (try? c.decodeIfPresent([String: KeyboardProfile].self, forKey: .profiles)) ?? [:]
        terminals = (try? c.decodeIfPresent([String: String].self, forKey: .terminals)) ?? Self.defaultTerminals
        rawApps = (try? c.decodeIfPresent([String: String].self, forKey: .rawApps)) ?? [:]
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
