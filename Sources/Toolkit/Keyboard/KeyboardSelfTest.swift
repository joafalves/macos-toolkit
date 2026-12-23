#if TOOLKIT_DEV
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// `--test-keyboard`: the Windows keyboard's keys through the translator, as
/// they arrive after its key mapping (Ctrl as ⌘, the Windows key as the left
/// ⌃), against what should come out. Posts nothing, changes nothing.
enum KeyboardSelfTest {
    static func run() {
        var failures = 0
        var profile = KeyboardProfile(name: "Test")
        profile.windows = true
        var targets = KeyTargets()
        let cmd = CGEventFlags.maskCommand, ctrl = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x01)
        let alt = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | KeyTranslator.leftAlt)
        let altGr = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | KeyTranslator.rightAlt)
        let shift = CGEventFlags.maskShift

        func check(_ name: String, _ got: KeyOutput, _ want: KeyOutput) {
            let ok = got == want
            if !ok { failures += 1 }
            print("\(ok ? "ok  " : "FAIL") \(name)" + (ok ? "" : ": got \(got), want \(want)"))
        }
        func key(_ code: Int, _ flags: CGEventFlags, app: KeyApp = .other, text: Bool = false,
                 profile p: KeyboardProfile? = nil, _ t: inout KeyTranslator) -> KeyOutput {
            let context = KeyTranslator.Context(profile: p ?? profile, app: app, textFocus: text, targets: targets)
            let out = t.translate(.keyDown, code: Int64(code), flags: flags, isRepeat: false, now: 0, context)
            _ = t.translate(.keyUp, code: Int64(code), flags: flags, isRepeat: false, now: 0, context)
            return out
        }
        func plain(_ out: KeyOutput) -> KeyOutput {
            // Side bits aside: what an app reads is ⌘ ⌥ ⌃ ⇧.
            guard case .rewrite(let code, let flags) = out else { return out }
            return .rewrite(code: code, flags: flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]))
        }
        var t = KeyTranslator()

        check("Ctrl+C stays ⌘C", key(kVK_ANSI_C, cmd, &t), .pass)
        check("Ctrl+Tab is ⌃Tab", plain(key(kVK_Tab, cmd, &t)), .rewrite(code: Int64(kVK_Tab), flags: .maskControl))
        check("Ctrl+Shift+Tab is ⌃⇧Tab", plain(key(kVK_Tab, cmd.union(shift), &t)), .rewrite(code: Int64(kVK_Tab), flags: [.maskControl, .maskShift]))
        check("Ctrl+Y redoes", plain(key(kVK_ANSI_Y, cmd, &t)), .rewrite(code: Int64(kVK_ANSI_Z), flags: [.maskCommand, .maskShift]))
        check("Ctrl+F4 closes the tab", plain(key(kVK_F4, cmd, &t)), .rewrite(code: Int64(kVK_ANSI_W), flags: .maskCommand))
        check("Ctrl+← by word", plain(key(kVK_LeftArrow, cmd, &t)), .rewrite(code: Int64(kVK_LeftArrow), flags: .maskAlternate))
        check("Ctrl+Shift+→ selects a word", plain(key(kVK_RightArrow, cmd.union(shift), &t)), .rewrite(code: Int64(kVK_RightArrow), flags: [.maskAlternate, .maskShift]))
        check("Ctrl+Backspace a word", plain(key(kVK_Delete, cmd, &t)), .rewrite(code: Int64(kVK_Delete), flags: .maskAlternate))
        check("Ctrl+Home to the top", plain(key(kVK_Home, cmd, &t)), .rewrite(code: Int64(kVK_UpArrow), flags: .maskCommand))
        check("Home in a text field", plain(key(kVK_Home, [], text: true, &t)), .rewrite(code: Int64(kVK_LeftArrow), flags: .maskCommand))
        check("Shift+End in a text field", plain(key(kVK_End, shift, text: true, &t)), .rewrite(code: Int64(kVK_RightArrow), flags: [.maskCommand, .maskShift]))
        check("Home elsewhere stays", key(kVK_Home, [], &t), .pass)
        check("Home in a terminal stays", key(kVK_Home, [], app: .terminal, text: true, &t), .pass)

        check("terminal: Ctrl+C is ⌃C", plain(key(kVK_ANSI_C, cmd, app: .terminal, &t)), .rewrite(code: Int64(kVK_ANSI_C), flags: .maskControl))
        check("terminal: Ctrl+Shift+C copies", plain(key(kVK_ANSI_C, cmd.union(shift), app: .terminal, &t)), .rewrite(code: Int64(kVK_ANSI_C), flags: .maskCommand))
        check("terminal: Ctrl+Shift+V pastes", plain(key(kVK_ANSI_V, cmd.union(shift), app: .terminal, &t)), .rewrite(code: Int64(kVK_ANSI_V), flags: .maskCommand))
        check("terminal: Ctrl+← by word", plain(key(kVK_LeftArrow, cmd, app: .terminal, &t)), .rewrite(code: Int64(kVK_LeftArrow), flags: .maskAlternate))
        var keepCtrl = profile
        keepCtrl.terminalCtrl = false
        check("terminal, switch off: Ctrl+C copies", key(kVK_ANSI_C, cmd, app: .terminal, profile: keepCtrl, &t), .pass)

        check("Finder: Enter opens", plain(key(kVK_Return, [], app: .finder, &t)), .rewrite(code: Int64(kVK_DownArrow), flags: .maskCommand))
        check("Finder: F2 renames", plain(key(kVK_F2, [], app: .finder, &t)), .rewrite(code: Int64(kVK_Return), flags: []))
        check("Finder: Delete to the Bin", plain(key(kVK_ForwardDelete, [], app: .finder, &t)), .rewrite(code: Int64(kVK_Delete), flags: .maskCommand))
        check("Finder renaming: Enter stays", key(kVK_Return, [], app: .finder, text: true, &t), .pass)

        check("Win+D, Layout off", key(kVK_ANSI_D, ctrl, &t), .action(.showDesktop))
        targets.showDesktop = LayoutAction.showDesktop.defaultShortcut
        check("Win+D, Layout on", plain(key(kVK_ANSI_D, ctrl, &t)), .rewrite(code: Int64(kVK_ANSI_D), flags: [.maskControl, .maskAlternate, .maskCommand]))
        check("Win+E", key(kVK_ANSI_E, ctrl, &t), .action(.finderWindow))
        check("Win+L locks", plain(key(kVK_ANSI_L, ctrl, &t)), .rewrite(code: Int64(kVK_ANSI_Q), flags: [.maskControl, .maskCommand]))
        check("Win+Tab", key(kVK_Tab, ctrl, &t), .action(.missionControl))
        check("Win+Shift+S, Capture off", plain(key(kVK_ANSI_S, ctrl.union(shift), &t)), .rewrite(code: Int64(kVK_ANSI_4), flags: [.maskControl, .maskShift, .maskCommand]))
        check("Win+← with Layout off stays ⌃←", key(kVK_LeftArrow, ctrl, &t), .pass)
        targets.leftHalf = LayoutAction.leftHalf.defaultShortcut
        check("Win+← with Layout on", plain(key(kVK_LeftArrow, ctrl, &t)), .rewrite(code: Int64(kVK_LeftArrow), flags: [.maskControl, .maskAlternate]))
        check("Win+Space stays ⌃Space", key(kVK_Space, ctrl, &t), .pass)
        let capsAsCtrl = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x2000)
        check("Caps Lock as ⌃ isn't the Windows key", key(kVK_ANSI_D, capsAsCtrl, &t), .pass)

        check("Alt+F4", key(kVK_F4, alt, &t), .action(.closeWindow))
        check("Alt+←", key(kVK_LeftArrow, alt, &t), .action(.back))
        check("AltGr+2 types", key(kVK_ANSI_2, altGr, &t), .pass)
        check("Alt+letter types", key(kVK_ANSI_E, alt, &t), .pass)

        // Alt+Tab through the switcher, Alt held all along.
        let context = KeyTranslator.Context(profile: profile, app: .other, textFocus: false, targets: targets)
        func event(_ type: CGEventType, _ code: Int, _ flags: CGEventFlags, now: TimeInterval = 0) -> KeyOutput {
            plain(t.translate(type, code: Int64(code), flags: flags, isRepeat: false, now: now, context))
        }
        check("Alt down passes", event(.flagsChanged, kVK_Option, alt), .pass)
        check("Alt+Tab is ⌘Tab", event(.keyDown, kVK_Tab, alt), .rewrite(code: Int64(kVK_Tab), flags: .maskCommand))
        check("its Tab up", event(.keyUp, kVK_Tab, alt), .rewrite(code: Int64(kVK_Tab), flags: .maskCommand))
        check("Shift while switching is ⌘⇧", event(.flagsChanged, kVK_Shift, alt.union(shift)), .rewrite(code: Int64(kVK_Shift), flags: [.maskCommand, .maskShift]))
        check("Alt+Shift+Tab backwards", event(.keyDown, kVK_Tab, alt.union(shift)), .rewrite(code: Int64(kVK_Tab), flags: [.maskCommand, .maskShift]))
        _ = event(.keyUp, kVK_Tab, alt.union(shift))
        check("Shift up", event(.flagsChanged, kVK_Shift, alt), .rewrite(code: Int64(kVK_Shift), flags: .maskCommand))
        check("Esc while switching", event(.keyDown, kVK_Escape, alt), .rewrite(code: Int64(kVK_Escape), flags: .maskCommand))
        _ = event(.keyUp, kVK_Escape, alt)
        check("Alt up lets ⌘ go", event(.flagsChanged, kVK_Option, []), .rewrite(code: Int64(kVK_Command), flags: []))
        check("then Alt+letter types again", event(.keyDown, kVK_ANSI_E, alt), .pass)
        _ = event(.keyUp, kVK_ANSI_E, alt)

        var otherSwitcher = context
        otherSwitcher.targets.switcher = Shortcut(keyCode: kVK_Tab, flags: [.control, .option])
        _ = t.translate(.flagsChanged, code: Int64(kVK_Option), flags: alt, isRepeat: false, now: 0, otherSwitcher)
        check("Alt+Tab follows the switcher's own shortcut",
              plain(t.translate(.keyDown, code: Int64(kVK_Tab), flags: alt, isRepeat: false, now: 0, otherSwitcher)),
              .rewrite(code: Int64(kVK_Tab), flags: [.maskControl, .maskAlternate]))
        _ = t.translate(.flagsChanged, code: Int64(kVK_Option), flags: [], isRepeat: false, now: 0, otherSwitcher)

        // Alone: Win for Spotlight, Alt for the menu bar; not after a key, not held long.
        check("Win down", event(.flagsChanged, kVK_Control, ctrl, now: 1), .pass)
        check("Win up alone: Spotlight", event(.flagsChanged, kVK_Control, [], now: 1.2), .passThen(.spotlight))
        _ = event(.flagsChanged, kVK_Option, alt, now: 2)
        check("Alt up alone: menu bar", event(.flagsChanged, kVK_Option, [], now: 2.1), .passThen(.menuBar))
        _ = event(.flagsChanged, kVK_Control, ctrl, now: 3)
        _ = event(.keyDown, kVK_ANSI_E, ctrl, now: 3.1)
        _ = event(.keyUp, kVK_ANSI_E, ctrl, now: 3.1)
        check("Win up after Win+E: nothing", event(.flagsChanged, kVK_Control, [], now: 3.2), .pass)
        _ = event(.flagsChanged, kVK_Control, ctrl, now: 4)
        check("Win held a while: nothing", event(.flagsChanged, kVK_Control, [], now: 5), .pass)
        _ = event(.flagsChanged, kVK_Control, ctrl, now: 6)
        t.interrupted()
        check("Win+click: nothing", event(.flagsChanged, kVK_Control, [], now: 6.1), .pass)

        // A key turned into another takes the new key's Fn and keypad marks, as macOS gives them.
        let fn = CGEventFlags.maskSecondaryFn, pad = CGEventFlags.maskNumericPad
        func full(_ out: KeyOutput) -> KeyOutput {
            guard case .rewrite(let code, let flags) = out else { return out }
            return .rewrite(code: code, flags: flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn, .maskNumericPad]))
        }
        check("Print Screen (F13, with Fn) is ⇧⌘5 with no Fn", full(key(kVK_F13, fn, &t)), .rewrite(code: Int64(kVK_ANSI_5), flags: [.maskShift, .maskCommand]))
        check("Home (Fn) in a text field is ⌘← with Fn and keypad", full(key(kVK_Home, fn, text: true, &t)),
              .rewrite(code: Int64(kVK_LeftArrow), flags: [.maskCommand, .maskSecondaryFn, .maskNumericPad]))
        check("Ctrl+← (Fn, keypad) keeps them as ⌥←", full(key(kVK_LeftArrow, cmd.union(fn).union(pad), &t)),
              .rewrite(code: Int64(kVK_LeftArrow), flags: [.maskAlternate, .maskSecondaryFn, .maskNumericPad]))
        check("Ctrl+Home (Fn) is ⌘↑ with Fn and keypad", full(key(kVK_Home, cmd.union(fn), &t)),
              .rewrite(code: Int64(kVK_UpArrow), flags: [.maskCommand, .maskSecondaryFn, .maskNumericPad]))
        check("Win+L takes no Fn", full(key(kVK_ANSI_L, ctrl, &t)), .rewrite(code: Int64(kVK_ANSI_Q), flags: [.maskControl, .maskCommand]))
        check("Ctrl+F4 (Fn) is ⌘W with no Fn", full(key(kVK_F4, cmd.union(fn), &t)), .rewrite(code: Int64(kVK_ANSI_W), flags: .maskCommand))

        // Print Screen and the menu key.
        targets.captureToolbar = nil
        check("Print Screen, Capture off: ⇧⌘5", plain(key(kVK_F13, [], &t)), .rewrite(code: Int64(kVK_ANSI_5), flags: [.maskShift, .maskCommand]))
        targets.captureToolbar = Shortcut(keyCode: kVK_ANSI_6, flags: [.shift, .command])
        check("Print Screen, Capture on: its toolbar", plain(key(kVK_F13, [], &t)), .rewrite(code: Int64(kVK_ANSI_6), flags: [.maskShift, .maskCommand]))
        check("the menu key", key(KeyTranslator.menuKey, [], &t), .action(.contextMenu))
        var noExtras = profile
        noExtras.extraKeys = false
        check("Print Screen, its switch off: F13", key(kVK_F13, [], profile: noExtras, &t), .pass)
        targets.captureArea = nil
        check("⇧ Print Screen: an area (⇧⌘4)", full(key(kVK_F13, shift.union(fn), &t)), .rewrite(code: Int64(kVK_ANSI_4), flags: [.maskShift, .maskCommand]))
        check("Ctrl+Print Screen: an area to the clipboard (⌃⇧⌘4)", full(key(kVK_F13, cmd.union(fn), &t)),
              .rewrite(code: Int64(kVK_ANSI_4), flags: [.maskControl, .maskShift, .maskCommand]))
        targets.captureArea = Shortcut(keyCode: kVK_ANSI_7, flags: [.shift, .command])
        check("Ctrl+Print Screen, Capture on: its area with ⌃", full(key(kVK_F13, cmd.union(fn), &t)),
              .rewrite(code: Int64(kVK_ANSI_7), flags: [.maskControl, .maskShift, .maskCommand]))
        targets.captureArea = nil

        // A virtual machine or remote desktop: the keys as the keyboard has them.
        let leftCmd = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x08)
        check("VM: Ctrl+C is ⌃C", plain(key(kVK_ANSI_C, leftCmd, app: .raw, &t)), .rewrite(code: Int64(kVK_ANSI_C), flags: .maskControl))
        check("VM: Win+D is ⌘D", plain(key(kVK_ANSI_D, ctrl, app: .raw, &t)), .rewrite(code: Int64(kVK_ANSI_D), flags: .maskCommand))
        check("VM: Alt+Tab stays", key(kVK_Tab, alt, app: .raw, &t), .pass)
        check("VM: a letter stays", key(kVK_ANSI_A, [], app: .raw, &t), .pass)
        check("VM: Caps Lock as ⌃ stays ⌃", key(kVK_ANSI_A, capsAsCtrl, app: .raw, &t), .pass)
        let rawContext = KeyTranslator.Context(profile: profile, app: .raw, textFocus: false, targets: targets)
        check("VM: Ctrl going down is ⌃'s key",
              plain(t.translate(.flagsChanged, code: Int64(kVK_Command), flags: leftCmd, isRepeat: false, now: 0, rawContext)),
              .rewrite(code: Int64(kVK_Control), flags: .maskControl))

        // AZERTY puts A and Q, Z and W where QWERTY swaps them; QWERTZ swaps Y and Z.
        let azerty = KeyLetters([(kVK_ANSI_Q, "a"), (kVK_ANSI_A, "q"), (kVK_ANSI_W, "z"), (kVK_ANSI_Z, "w"), (kVK_ANSI_Y, "y"), (kVK_ANSI_L, "l")])
        let qwertz = KeyLetters([(kVK_ANSI_Y, "z"), (kVK_ANSI_Z, "y"), (kVK_ANSI_W, "w"), (kVK_ANSI_Q, "q"), (kVK_ANSI_L, "l")])
        func on(_ letters: KeyLetters, _ code: Int, _ flags: CGEventFlags) -> KeyOutput {
            var u = KeyTranslator()
            return plain(u.translate(.keyDown, code: Int64(code), flags: flags, isRepeat: false, now: 0,
                                     KeyTranslator.Context(profile: profile, app: .other, textFocus: false, targets: KeyTargets(), letters: letters)))
        }
        check("AZERTY: Ctrl+F4 is ⌘ and the W key", on(azerty, kVK_F4, cmd), .rewrite(code: Int64(kVK_ANSI_Z), flags: .maskCommand))
        check("AZERTY: Ctrl+Y is ⇧⌘ and the Z key", on(azerty, kVK_ANSI_Y, cmd), .rewrite(code: Int64(kVK_ANSI_W), flags: [.maskShift, .maskCommand]))
        check("AZERTY: Win+L is ⌃⌘ and the Q key", on(azerty, kVK_ANSI_L, ctrl), .rewrite(code: Int64(kVK_ANSI_A), flags: [.maskControl, .maskCommand]))
        check("QWERTZ: Ctrl+Z (the key QWERTY has Y on) stays ⌘Z", on(qwertz, kVK_ANSI_Y, cmd), .pass)
        check("QWERTZ: Ctrl+Y redoes with the Z key", on(qwertz, kVK_ANSI_Z, cmd), .rewrite(code: Int64(kVK_ANSI_Y), flags: [.maskShift, .maskCommand]))

        var off = profile
        off.windows = false
        check("Windows keyboard off: nothing", key(kVK_Tab, cmd, profile: off, &t), .pass)

        // Turned off part way through an Alt+Tab, then on again: Alt types again.
        var u = KeyTranslator()
        let on = KeyTranslator.Context(profile: profile, app: .other, textFocus: false, targets: KeyTargets())
        let offContext = KeyTranslator.Context(profile: off, app: .other, textFocus: false, targets: KeyTargets())
        _ = u.translate(.flagsChanged, code: Int64(kVK_Option), flags: alt, isRepeat: false, now: 0, on)
        _ = u.translate(.keyDown, code: Int64(kVK_Tab), flags: alt, isRepeat: false, now: 0, on)
        _ = u.translate(.keyDown, code: Int64(kVK_ANSI_E), flags: alt, isRepeat: false, now: 0, offContext)
        check("Alt+Tab forgotten once it's off", u.translate(.keyDown, code: Int64(kVK_ANSI_E), flags: alt, isRepeat: false, now: 0, on), .pass)

        // What the tap adds to each key: the translation, and reading which keyboard sent it.
        let timing = KeyTranslator.Context(profile: profile, app: .other, textFocus: false, targets: KeyTargets())
        var bench = KeyTranslator()
        let rounds = 200_000
        var start = DispatchTime.now().uptimeNanoseconds
        for i in 0..<rounds {
            let code = Int64([kVK_ANSI_C, kVK_Tab, kVK_ANSI_Y, kVK_LeftArrow][i % 4])
            _ = bench.translate(.keyDown, code: code, flags: cmd, isRepeat: false, now: 0, timing)
            _ = bench.translate(.keyUp, code: code, flags: cmd, isRepeat: false, now: 0, timing)
        }
        let translate = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(rounds * 2)
        let posted = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)!
        start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds { _ = KeySender.id(of: posted) }
        let sender = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(rounds)
        print(String(format: "cost per key event: translation %.2f µs, sender lookup %.2f µs (a made-up event, with no HID event behind it)", translate / 1000, sender / 1000))

        // Typing layouts around a lock or a wake: macOS switches by itself then,
        // and only the user's own pick should stop a keyboard switching.
        func layoutState() -> LayoutState {
            var state = LayoutState()
            state.bySender = [1: "pc"]
            state.home = "pt"
            state.current = "pc"
            state.lastSender = 1
            return state
        }
        var state = layoutState()
        state.changed(to: "pt", byMacOS: true)
        check("lock screen: macOS's switch isn't a pick by hand", state.manual == nil && state.current == "pt" ? .pass : .action(.menuBar), .pass)
        state = layoutState()
        state.lastSender = nil
        state.changed(to: "us", byMacOS: true)
        check("lock screen: its layout isn't the one to go back to", state.home == "pt" ? .pass : .action(.menuBar), .pass)
        state = layoutState()
        state.changed(to: "pt", byMacOS: false)
        check("a pick by hand on the keyboard still counts", state.manual == 1 ? .pass : .action(.menuBar), .pass)
        state.refused = ["pc"]
        state.resumed(current: "pt")
        check("a wake lets the pick and a refusal go", state.manual == nil && state.refused.isEmpty && state.current == "pt" ? .pass : .action(.menuBar), .pass)
        state = layoutState()
        state.refused = ["pc"]
        state.changed(to: "pc", byMacOS: true)
        check("a refused layout selected after all is used", state.refused.isEmpty ? .pass : .action(.menuBar), .pass)
        state = layoutState()
        state.changed(to: "pt", byMacOS: false)
        state.changed(to: "pc", byMacOS: false)
        check("picking the keyboard's own layout clears the manual override", state.manual == nil ? .pass : .action(.menuBar), .pass)
        state = layoutState()
        check("never-used layout failing switch is refused",
              state.switched(to: "pc", current: "pt", now: 10, secureInput: false) && state.refused.contains("pc") ? .pass : .action(.menuBar), .pass)
        state = layoutState()
        state.allowed.insert("pc")
        check("already-used layout failing switch backs off instead of refusing",
              !state.switched(to: "pc", current: "pt", now: 10, secureInput: false) && state.refused.isEmpty && state.retryAfter["pc"] == 12 ? .pass : .action(.menuBar), .pass)
        state = layoutState()
        check("switch failing during secure input backs off instead of refusing",
              !state.switched(to: "pc", current: "pt", now: 10, secureInput: true) && state.refused.isEmpty && state.retryAfter["pc"] == 12 ? .pass : .action(.menuBar), .pass)

        print(failures == 0 ? "ok: every key as on Windows" : "FAIL: \(failures)")
    }
}
#endif
