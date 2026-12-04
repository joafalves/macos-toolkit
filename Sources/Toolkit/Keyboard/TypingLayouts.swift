import AppKit
import Carbon

/// A keyboard layout the toolkit brings, for a Windows keyboard whose keys
/// macOS has no layout for: its characters where the keycaps print them.
enum BundledLayout: String, CaseIterable {
    case portugueseWindows

    /// What a profile stores for it, so it's found whatever ID macOS gives it.
    var token: String { "toolkit:\(rawValue)" }
    static func from(token: String) -> BundledLayout? {
        allCases.first { $0.token == token }
    }

    /// As the input menu shows it, in every language: a layout's name is its
    /// own. "– PC", as macOS names its own layouts for Windows keyboards.
    var name: String {
        switch self {
        case .portugueseWindows: return "Portuguese – PC"
        }
    }

    /// The ID macOS gives it, as a layout file in the user's own folder.
    var expectedID: String { "org.unknown.keylayout." + name.replacingOccurrences(of: " ", with: "") }

    /// What it was called before, so a copy macOS still lists by that name
    /// until the next login isn't offered as a layout of its own.
    static let formerNames: Set<String> = ["Portuguese – Windows"]

    var fileName: String { "MacOS Toolkit \(rawValue).keylayout" }

    /// The language it's for, as macOS names languages, to suggest it.
    var language: String {
        switch self {
        case .portugueseWindows: return "pt"
        }
    }

    /// The keys, by the Mac's key code: plain, with ⇧, with AltGr (⌥). A
    /// character in `dead` starts an accent instead of typing.
    fileprivate var keys: [Int: (String, String, String?)] {
        switch self {
        case .portugueseWindows:
            return [
                // The key left of 1, and the one beside the left ⇧, as an ISO keyboard numbers them.
                10: ("\\", "|", nil), 50: ("<", ">", nil),
                18: ("1", "!", nil), 19: ("2", "\"", "@"), 20: ("3", "#", "£"), 21: ("4", "$", "§"),
                23: ("5", "%", "€"), 22: ("6", "&", nil), 26: ("7", "/", "{"), 28: ("8", "(", "["),
                25: ("9", ")", "]"), 29: ("0", "=", "}"), 27: ("'", "?", nil), 24: ("«", "»", nil),
                12: ("q", "Q", nil), 13: ("w", "W", nil), 14: ("e", "E", "€"), 15: ("r", "R", nil),
                17: ("t", "T", nil), 16: ("y", "Y", nil), 32: ("u", "U", nil), 34: ("i", "I", nil),
                31: ("o", "O", nil), 35: ("p", "P", nil), 33: ("+", "*", "¨"), 30: ("´", "`", nil),
                0: ("a", "A", nil), 1: ("s", "S", nil), 2: ("d", "D", nil), 3: ("f", "F", nil),
                5: ("g", "G", nil), 4: ("h", "H", nil), 38: ("j", "J", nil), 40: ("k", "K", nil),
                37: ("l", "L", nil), 41: ("ç", "Ç", nil), 39: ("º", "ª", nil), 42: ("~", "^", nil),
                6: ("z", "Z", nil), 7: ("x", "X", nil), 8: ("c", "C", nil), 9: ("v", "V", nil),
                11: ("b", "B", nil), 45: ("n", "N", nil), 46: ("m", "M", nil), 43: (",", ";", nil),
                47: (".", ":", nil), 44: ("-", "_", nil),
            ]
        }
    }

    /// The accents that wait for the next key, and what they make of it.
    fileprivate static let dead: [String: (state: String, alone: String, marks: [Character: Character])] = [
        "´": ("acute", "´", ["a": "á", "e": "é", "i": "í", "o": "ó", "u": "ú", "y": "ý",
                             "A": "Á", "E": "É", "I": "Í", "O": "Ó", "U": "Ú", "Y": "Ý"]),
        "`": ("grave", "`", ["a": "à", "e": "è", "i": "ì", "o": "ò", "u": "ù",
                             "A": "À", "E": "È", "I": "Ì", "O": "Ò", "U": "Ù"]),
        "~": ("tilde", "~", ["a": "ã", "o": "õ", "n": "ñ", "A": "Ã", "O": "Õ", "N": "Ñ"]),
        "^": ("circumflex", "^", ["a": "â", "e": "ê", "i": "î", "o": "ô", "u": "û",
                                  "A": "Â", "E": "Ê", "I": "Î", "O": "Ô", "U": "Û"]),
        "¨": ("diaeresis", "¨", ["a": "ä", "e": "ë", "i": "ï", "o": "ö", "u": "ü", "y": "ÿ",
                                 "A": "Ä", "E": "Ë", "I": "Ï", "O": "Ö", "U": "Ü"]),
    ]

    /// Keys every layout has, the same way: what they send, by key code.
    private static let fixed: [Int: String] = {
        var keys: [Int: String] = [
            36: "\r", 48: "\t", 49: " ", 51: "\u{8}", 53: "\u{1B}", 76: "\u{3}", 117: "\u{7F}",
            115: "\u{1}", 119: "\u{4}", 116: "\u{B}", 121: "\u{C}", 114: "\u{5}",
            123: "\u{1C}", 124: "\u{1D}", 125: "\u{1F}", 126: "\u{1E}",
            65: ".", 67: "*", 69: "+", 71: "\u{1B}", 75: "/", 78: "-", 81: "=",
            82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9",
        ]
        // The function keys, F1 to F20.
        for code in [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90] {
            keys[code] = "\u{10}"
        }
        return keys
    }()

    /// The layout as macOS reads it (a `.keylayout` file), made once.
    var keylayout: String {
        if let made = Self.made.value[self] { return made }
        let text = makeKeylayout()
        Self.made.update { $0[self] = text }
        return text
    }
    private static let made = Locked<[BundledLayout: String]>([:])

    /// Maps: 0 plain, 1 ⇧, 2 Caps Lock, 3 ⌥ (AltGr), 4 ⇧⌥, 5 ⌘ (shortcuts read
    /// the plain keys), 6 ⌃.
    private func makeKeylayout() -> String {
        let keys = keys
        func escape(_ text: String) -> String {
            text.unicodeScalars.map { scalar in
                // As numbers, as Apple's own layouts have them: macOS's reader
                // drops a key whose output is `&lt;` or `&gt;`.
                let special = "&<>\"'".unicodeScalars.contains(scalar) || scalar.value < 0x20 || scalar.value == 0x7F
                return special ? String(format: "&#x%04X;", scalar.value) : String(scalar)
            }.joined()
        }
        // A character an accent changes is typed through an action that knows each accent.
        let composable = Set(Self.dead.values.flatMap(\.marks.keys).map(String.init)).union([" "])
        // By code point: an action's ID is plain ASCII, whatever it types.
        func actionID(_ text: String) -> String { "char " + text.unicodeScalars.map { String(format: "%04X", $0.value) }.joined() }
        func element(_ code: Int, _ text: String) -> String {
            if let accent = Self.dead[text] { return "<key code=\"\(code)\" action=\"dead \(accent.state)\"/>" }
            if composable.contains(text) { return "<key code=\"\(code)\" action=\"\(actionID(text))\"/>" }
            return "<key code=\"\(code)\" output=\"\(escape(text))\"/>"
        }
        func controlCharacter(_ text: String) -> String {
            guard let scalar = text.lowercased().unicodeScalars.first, scalar.properties.isAlphabetic, scalar.isASCII else { return text }
            return String(UnicodeScalar(UInt8(scalar.value - 0x60)))
        }
        // macOS numbers a PC keyboard's key left of 1 as 50 and its key beside
        // the left ⇧ as 10, unless it takes the keyboard for an ISO one, when
        // it swaps them to match Apple's, which are wired the other way.
        func maps(pcNumbering: Bool) -> String {
            var maps: [String] = []
            for index in 0...6 {
                var lines: [String] = []
                for code in 0..<128 {
                    if let text = Self.fixed[code] {
                        lines.append(code == 49 && index != 6 ? element(code, text) : "<key code=\"\(code)\" output=\"\(escape(text))\"/>")
                        continue
                    }
                    let source = pcNumbering && (code == 10 || code == 50) ? 60 - code : code
                    guard let (plain, shifted, altGr) = keys[source] else { continue }
                    let isLetter = plain.count == 1 && plain.first!.isLetter
                    let text: String
                    switch index {
                    case 1: text = shifted
                    case 2: text = isLetter ? shifted : plain
                    case 3: text = altGr ?? plain
                    case 4: text = shifted
                    case 6: text = controlCharacter(plain)
                    default: text = plain
                    }
                    // Shortcuts and ⌃ don't start accents.
                    lines.append(index >= 5 ? "<key code=\"\(code)\" output=\"\(escape(text))\"/>" : element(code, text))
                }
                maps.append("<keyMap index=\"\(index)\">\n" + lines.joined(separator: "\n") + "\n</keyMap>")
            }
            return maps.joined(separator: "\n")
        }
        // Each keyboard type to its numbering, in runs.
        var runs: [(first: Int, last: Int, iso: Bool)] = []
        for type in 0...255 {
            let iso = KBGetLayoutType(Int16(type)) == kKeyboardISO
            if let last = runs.last, last.iso == iso { runs[runs.count - 1].last = type } else { runs.append((type, type, iso)) }
        }
        let layouts = runs.map { "<layout first=\"\($0.first)\" last=\"\($0.last)\" modifiers=\"mods\" mapSet=\"\($0.iso ? "iso" : "pc")\"/>" }
        var actions: [String] = []
        for accent in Self.dead.values.sorted(by: { $0.state < $1.state }) {
            actions.append("<action id=\"dead \(accent.state)\"><when state=\"none\" next=\"\(accent.state)\"/><when state=\"\(accent.state)\" output=\"\(escape(accent.alone))\"/></action>")
        }
        for text in composable.sorted() {
            var whens = ["<when state=\"none\" output=\"\(escape(text))\"/>"]
            for accent in Self.dead.values.sorted(by: { $0.state < $1.state }) {
                if text == " " {
                    whens.append("<when state=\"\(accent.state)\" output=\"\(escape(accent.alone))\"/>")
                } else if let mark = accent.marks[Character(text)] {
                    whens.append("<when state=\"\(accent.state)\" output=\"\(escape(String(mark)))\"/>")
                }
            }
            actions.append("<action id=\"\(actionID(text))\">" + whens.joined() + "</action>")
        }
        let terminators = Self.dead.values.sorted(by: { $0.state < $1.state })
            .map { "<when state=\"\($0.state)\" output=\"\(escape($0.alone))\"/>" }
        return """
        <?xml version="1.1" encoding="UTF-8"?>
        <!DOCTYPE keyboard SYSTEM "file://localhost/System/Library/DTDs/KeyboardLayout.dtd">
        <keyboard group="0" id="14271" name="\(escape(name))" maxout="1">
        <layouts>
        \(layouts.joined(separator: "\n"))
        </layouts>
        <modifierMap id="mods" defaultIndex="0">
        <keyMapSelect mapIndex="0"><modifier keys=""/></keyMapSelect>
        <keyMapSelect mapIndex="1"><modifier keys="anyShift caps?"/></keyMapSelect>
        <keyMapSelect mapIndex="2"><modifier keys="caps"/></keyMapSelect>
        <keyMapSelect mapIndex="3"><modifier keys="anyOption caps?"/></keyMapSelect>
        <keyMapSelect mapIndex="4"><modifier keys="anyShift anyOption caps?"/></keyMapSelect>
        <keyMapSelect mapIndex="5"><modifier keys="command anyShift? anyOption? caps?"/></keyMapSelect>
        <keyMapSelect mapIndex="6"><modifier keys="anyControl anyShift? anyOption? caps? command?"/></keyMapSelect>
        </modifierMap>
        <keyMapSet id="pc">
        \(maps(pcNumbering: true))
        </keyMapSet>
        <keyMapSet id="iso">
        \(maps(pcNumbering: false))
        </keyMapSet>
        <actions>
        \(actions.joined(separator: "\n"))
        </actions>
        <terminators>
        \(terminators.joined(separator: "\n"))
        </terminators>
        </keyboard>

        """
    }
}

/// The input sources a keyboard can type in, and switching between them as
/// keyboards are typed on. On the main thread: Text Input Sources are its alone.
enum TypingLayouts {
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keyboard Layouts", isDirectory: true)
    }

    /// Every keyboard layout macOS has, or only those in the input menu.
    static func sources(enabledOnly: Bool) -> [TISInputSource] {
        let filter = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String] as CFDictionary
        let list = TISCreateInputSourceList(filter, !enabledOnly)?.takeRetainedValue() as? [TISInputSource] ?? []
        return list.filter { string($0, kTISPropertyInputSourceType) == kTISTypeKeyboardLayout as String
            || string($0, kTISPropertyInputSourceType) == kTISTypeKeyboardInputMode as String }
    }

    static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let value = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    static func bool(_ source: TISInputSource, _ key: CFString) -> Bool {
        guard let value = TISGetInputSourceProperty(source, key) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue())
    }

    static func source(id: String) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        return (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource])?.first
    }

    static var currentID: String? {
        TISCopyCurrentKeyboardInputSource().map { string($0.takeRetainedValue(), kTISPropertyInputSourceID) } ?? nil
    }

    /// A bundled layout, written where macOS looks for the user's own and
    /// registered, so it can be picked at once, without logging out.
    @discardableResult
    static func install(_ layout: BundledLayout) -> TISInputSource? {
        let url = folder.appendingPathComponent(layout.fileName)
        // Never rewritten when it's this version's already, whatever macOS's
        // list says: a file that changes isn't kept allowed, so macOS turned it
        // off and refused to switch to it (-50) on every write.
        let current = (try? String(contentsOf: url, encoding: .utf8)) == layout.keylayout
        if current, let found = installed(layout) { return found }
        if !current {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try layout.keylayout.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                Log.keyboard.error("layout not written: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        let status = TISRegisterInputSource(url as CFURL)
        Log.keyboard.notice("layout \(layout.rawValue, privacy: .public) registered: \(status), file \(current ? "as it was" : "written", privacy: .public)")
        return installed(layout)
    }

    /// The bundled layout as macOS has registered it: by the ID macOS gives a
    /// layout file of the user's own (its name without spaces), which a stale
    /// entry under an older name doesn't share; by its name otherwise.
    static func installed(_ layout: BundledLayout) -> TISInputSource? {
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(layout.fileName).path) else { return nil }
        if let byID = source(id: layout.expectedID) { return byID }
        return sources(enabledOnly: false).first { string($0, kTISPropertyLocalizedName) == layout.name }
    }

    /// Taken out of the input menu and its file deleted. macOS keeps it listed
    /// until the next login, but not offered.
    static func remove(_ layout: BundledLayout) {
        if let source = installed(layout) { TISDisableInputSource(source) }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(layout.fileName))
    }

    /// The input source a stored choice means: a bundled one by its token, the
    /// rest by their own ID.
    static func resolve(_ choice: String) -> TISInputSource? {
        if let bundled = BundledLayout.from(token: choice) { return install(bundled) }
        return source(id: choice)
    }

    /// The Windows version of a Mac layout, where there's one: macOS's own
    /// "– PC" ones, or the toolkit's.
    static func windowsVersion(of id: String) -> String? {
        let pc: [String: String] = [
            "com.apple.keylayout.Portuguese": BundledLayout.portugueseWindows.token,
            "com.apple.keylayout.British": "com.apple.keylayout.British-PC",
            "com.apple.keylayout.French": "com.apple.keylayout.French-PC",
            "com.apple.keylayout.Canadian": "com.apple.keylayout.CanadianFrench-PC",
            "com.apple.keylayout.Ukrainian": "com.apple.keylayout.Ukrainian-PC",
            "com.apple.keylayout.Arabic": "com.apple.keylayout.ArabicPC",
            "com.apple.keylayout.Hebrew": "com.apple.keylayout.Hebrew-PC",
            "com.apple.keylayout.Turkish-QWERTY": "com.apple.keylayout.Turkish-QWERTY-PC",
        ]
        return pc[id]
    }

    /// The input sources in the input menu. macOS counts some input modes as
    /// enabled that aren't in it (Japanese, Ainu): a mode counts only when
    /// the menu lists it.
    static func menuSources() -> [TISInputSource] {
        let menuModes = Set((CFPreferencesCopyAppValue("AppleEnabledInputSources" as CFString, "com.apple.HIToolbox" as CFString)
            as? [[String: Any]] ?? []).compactMap { $0["Input Mode"] as? String })
        return sources(enabledOnly: true).filter { source in
            guard bool(source, kTISPropertyInputSourceIsSelectCapable) else { return false }
            guard string(source, kTISPropertyInputSourceType) == kTISTypeKeyboardInputMode as String else { return true }
            return string(source, kTISPropertyInputModeID).map(menuModes.contains) ?? false
        }
    }

    /// One the toolkit brought, or put in the input menu itself.
    static func isToolkits(_ id: String) -> Bool {
        bundledToken(id) != nil || (UserDefaults.standard.stringArray(forKey: enabledKey) ?? []).contains(id)
    }

    /// The token of a bundled layout, by the ID macOS gave it.
    static func bundledToken(_ id: String) -> String? {
        BundledLayout.allCases.first { layout in installed(layout).flatMap { string($0, kTISPropertyInputSourceID) } == id }?.token
    }

    /// What the picker offers, by ID (or token) with their names. Suggested:
    /// the layouts in the input menu, their Windows versions, and the other
    /// layouts for the same languages. Then every keyboard layout macOS has.
    static func choices() -> (suggested: [(id: String, name: String)], all: [(id: String, name: String)]) {
        func base(_ language: String) -> String { String(language.prefix { $0 != "-" && $0 != "_" }) }
        func languages(_ source: TISInputSource) -> [String] {
            guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else { return [] }
            return (Unmanaged<CFArray>.fromOpaque(value).takeUnretainedValue() as? [String]) ?? []
        }
        let bundledNames = Set(BundledLayout.allCases.map(\.name)).union(BundledLayout.formerNames)
        let installed = sources(enabledOnly: false).filter {
            string($0, kTISPropertyInputSourceType) == kTISTypeKeyboardLayout as String
                && !bundledNames.contains(string($0, kTISPropertyLocalizedName) ?? "")
        }
        let enabled = menuSources().filter { !bundledNames.contains(string($0, kTISPropertyLocalizedName) ?? "") }
        // The language each is for, by its first: a layout's main one.
        let used = Set(enabled.compactMap { languages($0).first.map(base) })

        var suggested: [(id: String, name: String)] = []
        var seen = Set<String>()
        func add(_ id: String, _ name: String) { if seen.insert(id).inserted { suggested.append((id, name)) } }
        for source in enabled {
            guard let id = string(source, kTISPropertyInputSourceID) else { continue }
            add(id, string(source, kTISPropertyLocalizedName) ?? id)
            // Its Windows version right after it.
            if let pc = windowsVersion(of: id) {
                if let bundled = BundledLayout.from(token: pc) {
                    add(pc, bundled.name)
                } else if let other = self.source(id: pc) {
                    add(pc, string(other, kTISPropertyLocalizedName) ?? pc)
                }
            }
        }
        for layout in BundledLayout.allCases where used.contains(layout.language) { add(layout.token, layout.name) }
        let sameLanguage = installed
            .filter { languages($0).first.map(base).map(used.contains) == true }
            .compactMap { source in string(source, kTISPropertyInputSourceID).map { ($0, string(source, kTISPropertyLocalizedName) ?? $0) } }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        for (id, name) in sameLanguage { add(id, name) }

        var all = BundledLayout.allCases.filter { !seen.contains($0.token) }.map { ($0.token, $0.name) }
        // macOS lists some layouts twice (Wubihua, for one): each once, as the
        // picker tells its rows apart by ID.
        for source in installed {
            guard let id = string(source, kTISPropertyInputSourceID), seen.insert(id).inserted else { continue }
            all.append((id, string(source, kTISPropertyLocalizedName) ?? id))
        }
        all.sort { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        return (suggested, all)
    }

    /// Makes it the one typed in, putting it in the input menu first if it
    /// isn't. Returns its ID, as notices of the change name it.
    @discardableResult
    static func select(_ choice: String, enable: Bool = true) -> String? {
        guard let source = resolve(choice) else { return nil }
        let id = string(source, kTISPropertyInputSourceID)
        if !bool(source, kTISPropertyInputSourceIsEnabled) {
            guard enable else { return nil }
            let status = TISEnableInputSource(source)
            Log.keyboard.notice("input source \(id ?? "?", privacy: .public) enabled: \(status)")
            remember(enabled: id)
        }
        let status = TISSelectInputSource(source)
        if status != noErr { Log.keyboard.error("input source \(id ?? "?", privacy: .public) not selected: \(status)") }
        return id
    }

    // The input sources the toolkit put in the input menu, so it takes them
    // out again when nothing uses them, as it found it.
    private static let enabledKey = "keyboardEnabledLayouts"
    private static func remember(enabled id: String?) {
        guard let id else { return }
        var ids = Set(UserDefaults.standard.stringArray(forKey: enabledKey) ?? [])
        ids.insert(id)
        UserDefaults.standard.set(Array(ids), forKey: enabledKey)
    }

    /// Everything the toolkit added that `inUse` no longer needs, out of the
    /// input menu, and the bundled layouts' files deleted.
    static func tidy(keeping inUse: Set<String>) {
        var resolved = Set<String>()
        for choice in inUse {
            if let bundled = BundledLayout.from(token: choice), let source = installed(bundled) {
                resolved.insert(string(source, kTISPropertyInputSourceID) ?? "")
            } else {
                resolved.insert(choice)
            }
        }
        let current = currentID
        var ids = Set(UserDefaults.standard.stringArray(forKey: enabledKey) ?? [])
        for id in ids where !resolved.contains(id) {
            // Never the one being typed in: the toolkit switches back to the
            // user's own first, and it goes at the next tidy.
            guard id != current, let source = source(id: id) else { continue }
            TISDisableInputSource(source)
            ids.remove(id)
        }
        UserDefaults.standard.set(Array(ids), forKey: enabledKey)
        for layout in BundledLayout.allCases where !inUse.contains(layout.token) {
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(layout.fileName).path) else { continue }
            if let source = installed(layout), string(source, kTISPropertyInputSourceID) == current { continue }
            remove(layout)
        }
    }
}

#if TOOLKIT_DEV
extension TypingLayouts {
    /// `--test-keyboard-layout [keep]`: the bundled layout installed and read
    /// back through macOS, then the keys that matter typed through it; taken
    /// out again unless `keep`.
    static func selfTest(keep: Bool) {
        let layout = BundledLayout.portugueseWindows
        // As it was found: a keyboard using it keeps it, and macOS doesn't ask again.
        let wasThere = installed(layout) != nil
        let xml = layout.keylayout
        print("keyboard type \(LMGetKbdType()), layout file \(xml.count) characters")
        if CommandLine.arguments.contains("dump") {
            for line in xml.split(separator: "\n") where line.contains("code=\"50\"") || line.contains("code=\"10\"") { print(line) }
        }
        guard let source = install(layout) else { return print("FAIL macOS didn't register it") }
        print("ok   registered as \(string(source, kTISPropertyInputSourceID) ?? "?")")
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return print("FAIL no key data") }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        func type(_ keys: [(UInt16, UInt32)], keyboard: UInt32 = 40) -> String {
            var dead: UInt32 = 0, out = ""
            for (code, mods) in keys {
                var chars = [UniChar](repeating: 0, count: 4), length = 0
                data.withUnsafeBytes { bytes in
                    _ = UCKeyTranslate(bytes.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), code, UInt16(kUCKeyActionDown),
                                       (mods >> 8) & 0xFF, keyboard, 0, &dead, 4, &length, &chars)
                }
                out += String(utf16CodeUnits: chars, count: length)
            }
            return out
        }
        let shift = UInt32(shiftKey), altGr = UInt32(optionKey), none: UInt32 = 0
        let cases: [(String, [(UInt16, UInt32)], String)] = [
            ("AltGr+7", [(26, altGr)], "{"), ("AltGr+8", [(28, altGr)], "["), ("AltGr+9", [(25, altGr)], "]"),
            ("AltGr+0", [(29, altGr)], "}"), ("AltGr+2", [(19, altGr)], "@"), ("AltGr+3", [(20, altGr)], "£"),
            ("AltGr+4", [(21, altGr)], "§"), ("AltGr+5", [(23, altGr)], "€"), ("AltGr+E", [(14, altGr)], "€"),
            ("the « key", [(24, none)], "«"), ("⇧ with it", [(24, shift)], "»"), ("the + key", [(33, none)], "+"),
            ("the º key", [(39, none)], "º"), ("ç", [(41, none)], "ç"),
            ("left of 1 (50)", [(50, none)], "\\"), ("beside ⇧ (10)", [(10, none)], "<"), ("⇧ beside ⇧", [(10, shift)], ">"),
            ("⇧7", [(26, shift)], "/"), ("⇧0", [(29, shift)], "="),
            ("´ then a", [(30, none), (0, none)], "á"), ("` then e", [(30, shift), (14, none)], "è"),
            ("~ then a", [(42, none), (0, none)], "ã"), ("~ then o", [(42, none), (31, none)], "õ"),
            ("^ then e", [(42, shift), (14, none)], "ê"), ("¨ then u", [(33, altGr), (32, none)], "ü"),
            ("´ then ⇧A", [(30, none), (0, shift)], "Á"), ("´ then space", [(30, none), (49, none)], "´"),
            ("~ then s", [(42, none), (1, none)], "~s"), ("Caps Lock a", [(0, UInt32(alphaLock))], "A"),
        ]
        var failures = 0
        for (name, keys, want) in cases {
            let got = type(keys)
            if got != want { failures += 1 }
            print("\(got == want ? "ok  " : "FAIL") \(name): \(got)" + (got == want ? "" : ", want \(want)"))
        }
        // A keyboard macOS takes for an ISO one has the two keys numbered the other way.
        if let iso = (0...255).first(where: { KBGetLayoutType(Int16($0)) == kKeyboardISO }).map(UInt32.init) {
            for (name, code, want) in [("ISO: left of 1 (10)", UInt16(10), "\\"), ("ISO: beside ⇧ (50)", 50, "<")] {
                let got = type([(code, none)], keyboard: iso)
                if got != want { failures += 1 }
                print("\(got == want ? "ok  " : "FAIL") \(name), keyboard type \(iso): \(got)" + (got == want ? "" : ", want \(want)"))
            }
        }
        if !keep, !wasThere { remove(layout) }
        print(failures == 0 ? "ok: types as the Windows Portuguese keyboard prints" : "FAIL: \(failures)")
    }
}
#endif
