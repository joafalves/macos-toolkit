import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// The other tools' shortcuts a Windows key turns into, so each tool does its
/// own thing as if its own keys were pressed. Nil where the tool is off or has
/// none, and macOS's own is used instead. Kept current by the main thread.
struct KeyTargets: Equatable {
    /// The Window Switcher's; nil for macOS's ⌘Tab.
    var switcher: Shortcut?
    /// Window Layout's, for Win+D and Win+arrows.
    var showDesktop: Shortcut?
    var leftHalf: Shortcut?
    var rightHalf: Shortcut?
    var maximize: Shortcut?
    var restore: Shortcut?
    /// Screen Capture's area; nil for macOS's to the clipboard.
    var captureArea: Shortcut?
    /// Screen Capture's toolbar, for Print Screen; nil for macOS's ⇧⌘5.
    var captureToolbar: Shortcut?
}

/// What kind of app is in front, for the keys that depend on it. `raw`: a
/// virtual machine or remote desktop, which gets the keyboard as it is.
enum KeyApp: Equatable { case other, finder, terminal, raw }

/// Done on the main thread in place of a key, which is taken.
enum KeyAction: Equatable {
    case showDesktop, missionControl, finderWindow, closeWindow, back, forward
    case spotlight, menuBar
    /// The menu key: the right-click menu of what has the focus.
    case contextMenu
}

/// What becomes of a key event.
enum KeyOutput: Equatable {
    case pass
    /// The same event with another key and modifiers.
    case rewrite(code: Int64, flags: CGEventFlags)
    /// Taken, and `action` done on its way down.
    case action(KeyAction)
    /// Passed, and `action` done: a modifier pressed alone, let go.
    case passThen(KeyAction)
}

/// The Windows keyboard's keys turned into the Mac's, one event at a time, on
/// the tap's thread. By then the keyboard's own key mapping has made its
/// Ctrl ⌘ and its Windows key ⌃ (`KeyMapping`), so Ctrl+C is already ⌘C,
/// even in a password field, where no tap sees the keys. This only puts right
/// what Windows does differently. Its state is the tap thread's alone.
struct KeyTranslator {
    struct Context {
        var profile: KeyboardProfile
        var app: KeyApp
        var textFocus: Bool
        var targets: KeyTargets
        /// Which key types which letter in the input source in use.
        var letters = KeyLetters.qwerty
    }

    /// Alt+Tab going on: Alt stands for the switcher's modifiers until let go.
    /// With the key code of the modifier that holds it, for its release.
    private var switching: (held: CGEventFlags, code: Int64, release: Int64)?
    /// What each key down became, so its key up matches.
    private var downs: [Int64: KeyOutput] = [:]
    /// Alt or the Windows key pressed with nothing else since, and when.
    private var lone: (key: KeyAction, since: TimeInterval)?

    // Device-dependent bits, which say which side a modifier is on.
    static let leftAlt: UInt64 = 0x20
    static let rightAlt: UInt64 = 0x40
    private static let sideBits: UInt64 = 0x01 | 0x08 | 0x10 | 0x20 | 0x40 | 0x2000
    private static let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

    /// Anything else happened (a click): Alt or Win pressed alone no longer is.
    mutating func interrupted() { lone = nil }

    /// Forgets what's held, as when the tap was turned off for a while.
    mutating func reset() {
        switching = nil
        downs = [:]
        lone = nil
    }

    mutating func translate(_ type: CGEventType, code: Int64, flags: CGEventFlags, isRepeat: Bool,
                            now: TimeInterval, _ context: Context) -> KeyOutput {
        let profile = context.profile
        guard profile.windows else {
            switching = nil
            lone = nil
            return .pass
        }
        // A virtual machine or remote desktop: the key mapping's swap undone,
        // so its own system gets Ctrl, the Windows key and Alt+Tab as they are.
        if context.app == .raw {
            switching = nil
            lone = nil
            return Self.unswapped(type, code: code, flags: flags)
        }

        if let switching {
            if flags.contains(.maskAlternate) {
                var out = Self.with(flags, flags.subtracting(.maskAlternate).intersection(.maskShift).union(switching.held))
                if type == .flagsChanged { return .rewrite(code: code, flags: out) }
                // Tab again moves on; ⇧, Esc and the arrows go to the switcher as they are.
                let key = code == Int64(kVK_Tab) ? switching.code : code
                if type == .keyUp { out = Self.with(flags, switching.held) }
                return .rewrite(code: key, flags: out)
            }
            self.switching = nil
            // Alt let go: the switcher's modifiers go up with it.
            if type == .flagsChanged { return .rewrite(code: switching.release, flags: Self.with(flags, flags.intersection(.maskShift))) }
        }

        switch type {
        case .flagsChanged:
            return modifiersChanged(flags: flags, now: now, profile)
        case .keyUp:
            // An action's key up is taken too.
            return downs.removeValue(forKey: code) ?? .pass
        default:
            lone = nil
            if isRepeat, let down = downs[code], case .action = down { return down }
            let out = keyDown(code: code, flags: flags, context)
            if out == .pass { downs[code] = nil } else { downs[code] = out }
            return out
        }
    }

    private mutating func modifiersChanged(flags: CGEventFlags, now: TimeInterval, _ profile: KeyboardProfile) -> KeyOutput {
        let held = flags.intersection(Self.modifiers)
        let leftAltOnly = held == .maskAlternate && flags.rawValue & Self.rightAlt == 0
        if held.isEmpty {
            if let lone, now - lone.since < 0.6 {
                self.lone = nil
                return .passThen(lone.key)
            }
            lone = nil
        } else if lone == nil, held == .maskControl, Self.isWindowsKey(flags), profile.windowsKey {
            lone = (.spotlight, now)
        } else if lone == nil, leftAltOnly, profile.altKeys {
            lone = (.menuBar, now)
        } else {
            lone = nil
        }
        return .pass
    }

    private mutating func keyDown(code: Int64, flags: CGEventFlags, _ context: Context) -> KeyOutput {
        let profile = context.profile
        let held = flags.intersection(Self.modifiers)
        let shift = flags.intersection(.maskShift)
        // After the key mapping: ⌘ is the keyboard's Ctrl, ⌃ its Windows key.
        let ctrl = held.subtracting(.maskShift) == .maskCommand
        let win = held.subtracting(.maskShift) == .maskControl && Self.isWindowsKey(flags)
        // AltGr types, as it does on Windows: only the left Alt is Alt.
        let alt = held.subtracting(.maskShift) == .maskAlternate && flags.rawValue & Self.rightAlt == 0
        let none = held.subtracting(.maskShift).isEmpty
        func to(_ key: Int, _ mods: CGEventFlags) -> KeyOutput {
            .rewrite(code: Int64(key), flags: Self.keyFlags(Self.with(flags, mods), from: code, to: key))
        }
        func to(_ shortcut: Shortcut, plus extra: CGEventFlags = []) -> KeyOutput {
            .rewrite(code: Int64(shortcut.keyCode),
                     flags: Self.keyFlags(Self.with(flags, Self.cgFlags(shortcut.flags).union(extra)), from: code, to: shortcut.keyCode))
        }
        let key = Int(code)
        // Shortcuts are matched and sent by the letter, as apps match their
        // menus: on AZERTY the Y and Z keys aren't where QWERTY has them, and
        // on QWERTZ Z is where QWERTY has Y.
        let letter = context.letters.letter(key)
        func letterKey(_ letter: Character, _ fallback: Int) -> Int { context.letters.code(letter) ?? fallback }

        if alt, profile.altKeys {
            switch key {
            case kVK_Tab:
                let target = context.targets.switcher ?? .commandTab
                let mods = Self.cgFlags(target.flags)
                // ⇧ goes backwards, as Alt+Shift+Tab does.
                let release = mods.contains(.maskCommand) ? kVK_Command : mods.contains(.maskControl) ? kVK_Control : kVK_Option
                switching = (mods.subtracting(.maskShift), Int64(target.keyCode), Int64(release))
                return to(target, plus: shift)
            case kVK_F4: return .action(.closeWindow)
            case kVK_LeftArrow where shift.isEmpty: return .action(.back)
            case kVK_RightArrow where shift.isEmpty: return .action(.forward)
            default: return .pass
            }
        }

        if win, profile.windowsKey {
            let targets = context.targets
            switch key {
            case _ where letter == "d" && shift.isEmpty: return targets.showDesktop.map { to($0) } ?? .action(.showDesktop)
            case _ where letter == "e" && shift.isEmpty: return .action(.finderWindow)
            // Lock Screen is a menu item: matched by its letter.
            case _ where letter == "l" && shift.isEmpty: return to(letterKey("q", kVK_ANSI_Q), [.maskControl, .maskCommand])
            case kVK_Tab where shift.isEmpty: return .action(.missionControl)
            // macOS's screenshot keys are by key, wherever the layout puts its letters.
            case _ where letter == "s" && !shift.isEmpty:
                return targets.captureArea.map { to($0) } ?? to(kVK_ANSI_4, [.maskControl, .maskShift, .maskCommand])
            case _ where letter == "." && shift.isEmpty: return to(kVK_Space, [.maskControl, .maskCommand])
            case kVK_LeftArrow where shift.isEmpty: return targets.leftHalf.map { to($0) } ?? .pass
            case kVK_RightArrow where shift.isEmpty: return targets.rightHalf.map { to($0) } ?? .pass
            case kVK_UpArrow where shift.isEmpty: return targets.maximize.map { to($0) } ?? .pass
            case kVK_DownArrow where shift.isEmpty: return targets.restore.map { to($0) } ?? .pass
            default: return .pass
            }
        }

        // A PC keyboard's Print Screen reaches the Mac as F13: the toolbar; with
        // ⇧ an area; with Ctrl (⌘ by then) an area to the clipboard, as the
        // capture shortcuts with ⌃ are.
        if key == kVK_F13, profile.extraKeys, alt == false, win == false {
            let area = context.targets.captureArea ?? Shortcut(keyCode: kVK_ANSI_4, flags: [.shift, .command])
            if held.contains(.maskCommand) { return to(area, plus: .maskControl) }
            if !shift.isEmpty { return to(area) }
            if none { return to(context.targets.captureToolbar ?? Shortcut(keyCode: kVK_ANSI_5, flags: [.shift, .command])) }
        }

        if ctrl {
            let navigationKeys = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Delete, kVK_ForwardDelete, kVK_Home, kVK_End]
            if profile.navigation, navigationKeys.contains(key) {
                switch key {
                case kVK_Home: return to(kVK_UpArrow, CGEventFlags.maskCommand.union(shift))
                case kVK_End: return to(kVK_DownArrow, CGEventFlags.maskCommand.union(shift))
                // In a terminal ⌥ moves by word too, as its shell is set to.
                default: return to(key, CGEventFlags.maskAlternate.union(shift))
                }
            }
            if key == kVK_Tab, profile.ctrlShortcuts { return to(kVK_Tab, CGEventFlags.maskControl.union(shift)) }
            if context.app == .terminal, profile.terminalCtrl, !navigationKeys.contains(key), key != kVK_Tab {
                if !shift.isEmpty, letter == "c" || letter == "v" { return to(key, .maskCommand) }
                return to(key, CGEventFlags.maskControl.union(shift))
            }
            if profile.ctrlShortcuts {
                switch key {
                case _ where letter == "y" && shift.isEmpty: return to(letterKey("z", kVK_ANSI_Z), [.maskCommand, .maskShift])
                case kVK_F4 where shift.isEmpty: return to(letterKey("w", kVK_ANSI_W), .maskCommand)
                default: return .pass
                }
            }
            return .pass
        }

        if none, profile.extraKeys, key == Self.menuKey { return .action(.contextMenu) }

        if none {
            if profile.navigation, context.textFocus, context.app != .terminal {
                switch key {
                case kVK_Home: return to(kVK_LeftArrow, CGEventFlags.maskCommand.union(shift))
                case kVK_End: return to(kVK_RightArrow, CGEventFlags.maskCommand.union(shift))
                default: break
                }
            }
            if profile.finderKeys, context.app == .finder, !context.textFocus, shift.isEmpty {
                switch key {
                case kVK_Return: return to(kVK_DownArrow, .maskCommand)
                case kVK_F2: return to(kVK_Return, [])
                case kVK_ForwardDelete: return to(kVK_Delete, .maskCommand)
                default: break
                }
            }
        }
        return .pass
    }

    /// macOS marks the function keys (F1–F20, Home, End and the rest) with
    /// Fn, and the arrows with Fn and the keypad too. A key turned into another
    /// takes the new key's marks, not the old one's: Print Screen (F13) as ⇧⌘5
    /// kept its Fn, and ⇧⌘Fn5 is no one's shortcut.
    static func keyFlags(_ flags: CGEventFlags, from old: Int64, to new: Int) -> CGEventFlags {
        guard Int(old) != new else { return flags }
        var out = flags.subtracting([.maskSecondaryFn, .maskNumericPad])
        if arrowKeys.contains(new) {
            out.insert([.maskSecondaryFn, .maskNumericPad])
        } else if functionKeys.contains(new) {
            out.insert(.maskSecondaryFn)
        }
        return out
    }
    private static let arrowKeys: Set<Int> = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]
    private static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help,
    ]

    /// A PC keyboard's menu key (≣), as the Mac numbers it.
    static let menuKey = 110

    /// The key mapping's swap undone: the keyboard's Ctrl (⌘ by then) back to
    /// ⌃, its Windows key (the left ⌃) back to ⌘. Caps Lock as the right ⌃ stays.
    static func unswapped(_ type: CGEventType, code: Int64, flags: CGEventFlags) -> KeyOutput {
        let raw = flags.rawValue
        let ctrlKey = flags.contains(.maskCommand)
        let winKey = flags.contains(.maskControl) && raw & 0x01 != 0
        let capsAsControl = flags.contains(.maskControl) && raw & 0x2000 != 0
        guard ctrlKey || winKey || type == .flagsChanged else { return .pass }
        var out = flags.subtracting([.maskCommand, .maskControl]).rawValue & ~(0x01 | 0x08 | 0x10 | 0x2000)
        if ctrlKey { out |= CGEventFlags.maskControl.rawValue | (raw & 0x08 != 0 ? 0x01 : 0) | (raw & 0x10 != 0 ? 0x2000 : 0) }
        if capsAsControl { out |= CGEventFlags.maskControl.rawValue | 0x2000 }
        if winKey { out |= CGEventFlags.maskCommand.rawValue | 0x08 }
        var key = code
        if type == .flagsChanged {
            switch Int(code) {
            case kVK_Command: key = Int64(kVK_Control)
            case kVK_RightCommand: key = Int64(kVK_RightControl)
            case kVK_Control: key = Int64(kVK_Command)
            default: break
            }
        }
        let rewritten = CGEventFlags(rawValue: out)
        return rewritten == flags && key == code ? .pass : .rewrite(code: key, flags: rewritten)
    }

    /// The left ⌃, which the key mapping makes of the Windows key. Caps Lock
    /// as ⌃ is made the right one, so pressing it alone isn't the Windows key.
    static func isWindowsKey(_ flags: CGEventFlags) -> Bool {
        flags.rawValue & 0x2000 == 0
    }

    /// `flags` with its ⌘ ⌥ ⌃ ⇧ replaced by `mods`, and the side bits of the
    /// ones that changed dropped; the rest (fn, the keypad) kept.
    static func with(_ flags: CGEventFlags, _ mods: CGEventFlags) -> CGEventFlags {
        let kept = flags.subtracting(modifiers)
        let sides = flags.intersection(modifiers) == mods ? flags.rawValue & sideBits : 0
        return CGEventFlags(rawValue: (kept.rawValue & ~sideBits) | sides).union(mods)
    }

    static func cgFlags(_ flags: NSEvent.ModifierFlags) -> CGEventFlags {
        var out: CGEventFlags = []
        if flags.contains(.command) { out.insert(.maskCommand) }
        if flags.contains(.option) { out.insert(.maskAlternate) }
        if flags.contains(.control) { out.insert(.maskControl) }
        if flags.contains(.shift) { out.insert(.maskShift) }
        return out
    }
}

/// Which key types which letter (and full stop) in an input source, both
/// ways, for shortcuts that go by the letter.
struct KeyLetters: Equatable {
    private var byCode: [Int: Character] = [:]
    private var byLetter: [Character: Int] = [:]

    func letter(_ code: Int) -> Character? { byCode[code] }
    func code(_ letter: Character) -> Int? { byLetter[letter] }

    init(_ pairs: [(Int, Character)]) {
        for (code, letter) in pairs where byLetter[letter] == nil {
            byCode[code] = letter
            byLetter[letter] = code
        }
    }

    static let qwerty = KeyLetters([
        (kVK_ANSI_A, "a"), (kVK_ANSI_B, "b"), (kVK_ANSI_C, "c"), (kVK_ANSI_D, "d"), (kVK_ANSI_E, "e"), (kVK_ANSI_F, "f"),
        (kVK_ANSI_G, "g"), (kVK_ANSI_H, "h"), (kVK_ANSI_I, "i"), (kVK_ANSI_J, "j"), (kVK_ANSI_K, "k"), (kVK_ANSI_L, "l"),
        (kVK_ANSI_M, "m"), (kVK_ANSI_N, "n"), (kVK_ANSI_O, "o"), (kVK_ANSI_P, "p"), (kVK_ANSI_Q, "q"), (kVK_ANSI_R, "r"),
        (kVK_ANSI_S, "s"), (kVK_ANSI_T, "t"), (kVK_ANSI_U, "u"), (kVK_ANSI_V, "v"), (kVK_ANSI_W, "w"), (kVK_ANSI_X, "x"),
        (kVK_ANSI_Y, "y"), (kVK_ANSI_Z, "z"), (kVK_ANSI_Period, "."),
    ])
}

/// The characters a rewritten key types, with its new modifiers, through the
/// input source in use: an app reads these, not only the key code. The
/// layout is copied on the main thread (Text Input Sources are its alone) and
/// read on the tap's.
enum KeyCharacters {
    private static let layout = Locked<Data?>(nil)
    private static var observer: NSObjectProtocol?

    /// On the main thread.
    static func start() {
        guard observer == nil else { return }
        read()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { _ in read() }
    }

    /// At once, as after switching the input source, before the keys held
    /// for it are sent again.
    static func refresh() { read() }

    /// Which key types which letter in the input source in use, for the tap.
    static let letters = Locked(KeyLetters.qwerty)

    private static func read() {
        let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        let data = source.flatMap { TISGetInputSourceProperty($0, kTISPropertyUnicodeKeyLayoutData) }
            .map { Unmanaged<CFData>.fromOpaque($0).takeUnretainedValue() as Data }
        layout.value = data
        letters.value = data.map(lettersOf) ?? .qwerty
    }

    /// The letters of an input source, by its key data.
    static func letters(of source: TISInputSource) -> KeyLetters? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return lettersOf(Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data)
    }

    /// The letters each key types with nothing held, by the ⌘ map apps read
    /// shortcuts from; QWERTY where a layout has no Latin letters.
    private static func lettersOf(_ data: Data) -> KeyLetters {
        var pairs: [(Int, Character)] = []
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in 0..<128 {
                var chars = [UniChar](repeating: 0, count: 4), length = 0, dead: UInt32 = 0
                UCKeyTranslate(base, UInt16(code), UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                guard length == 1, let letter = String(utf16CodeUnits: chars, count: 1).lowercased().first,
                      letter.isASCII, letter.isLetter || letter == "." else { continue }
                pairs.append((code, letter))
            }
        }
        return pairs.count >= 26 ? KeyLetters(pairs) : .qwerty
    }

    /// What AppKit gives the keys that type no character: its function-key
    /// characters, not the layout's control codes.
    private static let special: [Int: UInt16] = {
        var keys: [Int: UInt16] = [
            kVK_LeftArrow: 0xF702, kVK_RightArrow: 0xF703, kVK_UpArrow: 0xF700, kVK_DownArrow: 0xF701,
            kVK_Home: 0xF729, kVK_End: 0xF72B, kVK_PageUp: 0xF72C, kVK_PageDown: 0xF72D,
            kVK_ForwardDelete: 0xF728, kVK_Help: 0xF746, kVK_Delete: 0x7F,
            kVK_Return: 0x0D, kVK_Tab: 0x09, kVK_Space: 0x20, kVK_Escape: 0x1B,
        ]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (index, code) in functionKeys.enumerated() { keys[code] = UInt16(0xF704 + index) }
        return keys
    }()

    /// `deadKeys`: an accent key types nothing yet, as a real press of it does,
    /// rather than the accent alone.
    static func set(on event: CGEvent, code: Int64, flags: CGEventFlags, deadKeys: Bool = false) {
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        var dead: UInt32 = 0
        if let special = special[Int(code)] {
            chars[0] = special
            length = 1
        } else if let data = layout.value {
            var mods: UInt32 = 0
            if flags.contains(.maskShift) { mods |= UInt32(shiftKey) }
            if flags.contains(.maskAlternate) { mods |= UInt32(optionKey) }
            if flags.contains(.maskControl) { mods |= UInt32(controlKey) }
            if flags.contains(.maskCommand) { mods |= UInt32(cmdKey) }
            let type = UInt32(event.getIntegerValueField(.keyboardEventKeyboardType))
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
                UCKeyTranslate(base, UInt16(code), UInt16(kUCKeyActionDown), (mods >> 8) & 0xFF, type,
                               deadKeys ? 0 : OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
            }
        }
        if deadKeys, length == 0, dead != 0 {
            event.keyboardSetUnicodeString(stringLength: 0, unicodeString: chars)
            return
        }
        guard length > 0 else { return }
        event.keyboardSetUnicodeString(stringLength: length, unicodeString: chars)
    }
}
