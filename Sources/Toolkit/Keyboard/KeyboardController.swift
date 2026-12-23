import AppKit
import ApplicationServices
import Carbon.HIToolbox
import IOKit.hid

/// A keyboard in the list: one connected, or one with settings that's away.
/// The same as a mouse's, so the list and the page share their parts.
typealias KeyboardDevice = MouseDevice

final class KeyboardController: ObservableObject {
    @Published var config: KeyboardConfig {
        didSet {
            guard config != oldValue, !isPreview else { return }
            config.save()
            // Settings changed: let go of any manual override or refusal, and
            // re-read macOS's current layout so a switch takes effect at once.
            selecting = nil
            layouts.update { $0.resumed(current: TypingLayouts.currentID) }
            if !refusedLayouts.isEmpty { refusedLayouts = [] }
            terminals.value = Set(config.terminals.keys)
            rawApps.value = Set(config.rawApps.keys)
            refresh()
        }
    }

    @Published private(set) var devices: [KeyboardDevice] = []
    /// The keyboard whose page is open in the settings window; nil for the list.
    @Published var openID: String?
    @Published private(set) var batteries: [String: Int] = [:]
    /// Input sources macOS didn't switch to when asked, by ID: one from
    /// outside Apple waits for the user to allow it. Not asked for again
    /// until it's selected (allowed), or the settings or keyboards change.
    @Published private(set) var refusedLayouts: Set<String> = []
    /// The Mac has a keyboard of its own (a laptop), which one can turn off.
    @Published private(set) var hasBuiltIn = false
    /// Accessibility is granted but macOS still refused the tap, as when the
    /// grant came after the app started.
    @Published private(set) var tapFailed = false

    /// The other tools' shortcuts that keys turn into; set by whoever has the tools.
    var targets = KeyTargets() {
        didSet { if targets != oldValue { targetsLocked.value = targets } }
    }

    /// Every keyboard service but the Mac's own, and the keyboards listed
    /// among them: a keyboard can have more than one service, and keys may
    /// come from any of them.
    private var services: [KeyboardService] = []
    private var listed: Set<String> = []
    /// Keyboards whose mapping the toolkit set, kept in the defaults so a
    /// crash's are given back at the next launch, and no other keyboard's.
    private var changed = Set(UserDefaults.standard.stringArray(forKey: "keyboardChanged") ?? []) {
        didSet { if changed != oldValue { UserDefaults.standard.set(Array(changed), forKey: "keyboardChanged") } }
    }
    /// Layout choices that didn't resolve, not looked for again until a rescan.
    private var unresolved: Set<String> = []
    private var builtIn: [KeyboardService] = []
    /// Registry IDs whose mapping we set, to give back.
    private var mapped: [UInt64: KeyboardService] = [:]
    private var tap: EventTap?
    private let tapState = TapState()
    private let focus = TextFocus()
    private var watcher: IOHIDManager?
    private var timer: Timer?

    // Read on the tap's thread.
    private let active = Locked<[UInt64: KeyboardProfile]>([:])
    private let terminals = Locked<Set<String>>([])
    private let rawApps = Locked<Set<String>>([])
    /// The Mac's own keyboard's services while a keyboard that turns it off
    /// is connected: their keys are dropped.
    private let heldBack = Locked<Set<UInt64>>([])
    /// Which input source each keyboard types in, and the one for the rest.
    private let layouts = Locked(LayoutState())
    /// Keys held while the input source changes, sent again after it.
    private let held = Locked(HeldKeys())
    /// What each stored layout choice is as macOS names it, found once.
    private var resolved: [String: String] = [:]
    /// The input source the toolkit just picked, and until when (uptime) to
    /// treat its notice as ours, so a missed notice never leaves it stuck.
    private var selecting: (id: String, until: TimeInterval)?
    private var sourceObserver: NSObjectProtocol?
    private var sleepObservers: [NSObjectProtocol] = []
    /// Between macOS's notices that the screen locked and unlocked.
    private var screenLocked = false
    /// Until then (uptime), an input source change is macOS's, after a wake or unlock.
    private var quietUntil: TimeInterval = 0
    private let targetsLocked = Locked(KeyTargets())

    /// A Windows keyboard's Ctrl is down. The key mapping makes it ⌘, so where
    /// ⌃ held means something as it's read (Screen Capture copies to the
    /// clipboard), that keyboard's Ctrl counts as well.
    static let windowsCtrlDown = Locked(false)

    /// Marks the keys we post, which the tap lets through as they are.
    static let marker: Int64 = 0x4B45_5953  // "KEYS"

    private(set) var isPreview = false
    static var previewOpen = false
    /// For `--snapshot keyboard device refused`: its layout not allowed by macOS yet.
    static var previewRefused = false
    /// The one the app runs, for the settings export.
    static private(set) weak var shared: KeyboardController?

    static func preview() -> KeyboardController {
        let keyboard = KeyboardController(preview: true)
        let id = "unit:00:00:00:00:00:11"
        var profile = KeyboardProfile(name: "Wireless Keyboard")
        profile.windows = true
        keyboard.config.enabled = true
        keyboard.config.profiles[id] = profile
        keyboard.config.profiles["unit:00:00:00:00:00:13"] = KeyboardProfile(name: "Travel Keyboard")
        keyboard.devices = [
            KeyboardDevice(id: id, name: "Wireless Keyboard", transport: "Bluetooth Low Energy", connected: true,
                           shortUnit: "00:11", batteryIDs: ["00:00:00:00:00:11"]),
            KeyboardDevice(id: "unit:00:00:00:00:00:12", name: "USB Keyboard", transport: "USB", connected: true, shortUnit: "00:12"),
            KeyboardDevice(id: "unit:00:00:00:00:00:13", name: "Travel Keyboard", transport: "Bluetooth", connected: false, shortUnit: "00:13"),
        ]
        keyboard.batteries = ["00:00:00:00:00:11": 64]
        keyboard.hasBuiltIn = true
        keyboard.config.profiles[id]?.typingLayout = BundledLayout.portugueseWindows.token
        if previewRefused {
            keyboard.resolved[BundledLayout.portugueseWindows.token] = "toolkit.preview"
            keyboard.refusedLayouts = ["toolkit.preview"]
        }
        if previewOpen { keyboard.openID = id }
        return keyboard
    }

    private init(preview: Bool) {
        isPreview = true
        config = KeyboardConfig()
    }

    init() {
        config = KeyboardConfig.load()
        Self.shared = self
        terminals.value = Set(config.terminals.keys)
        rawApps.value = Set(config.rawApps.keys)
        KeyCharacters.start()
        targetsLocked.value = targets
        layouts.update {
            $0.current = TypingLayouts.currentID
            $0.home = $0.current
            if let id = $0.current { $0.allowed.insert(id) }
        }
        sourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { [weak self] _ in
            self?.sourceChanged()
        }
        watchSleepAndLock()
        watch()
        // The mapping goes back to macOS's on a reconnect, and an app or
        // System Settings can set its own; seen to, slowly.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    // MARK: - Keyboards

    /// Keyboards coming and going, without opening them: no keys are read here.
    private func watch() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                                                kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let changed: IOHIDDeviceCallback = { context, _, _, _ in
            let controller = Unmanaged<KeyboardController>.fromOpaque(context!).takeUnretainedValue()
            // The event service shows up a little after the device.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { controller.refresh() }
        }
        IOHIDManagerRegisterDeviceMatchingCallback(manager, changed, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, changed, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        watcher = manager
    }

    private var ticks = 0

    private func tick() {
        // Off, it has nothing to look after: not even the charge to show.
        guard config.enabled else { return }
        ticks += 1
        if ticks % 6 == 0 {
            let levels = MouseController.batteryLevels()
            if levels != batteries { batteries = levels }
        }
        // Granted since, or the tap turned down while it wasn't.
        applyAll()
        // A notice of a change missed (asleep), and the tool would think the
        // keyboard's layout already in use: read again, as a fact, not a pick.
        let selectingActive = selecting.map { ProcessInfo.processInfo.systemUptime < $0.until } ?? false
        if !selectingActive {
            selecting = nil
            if layouts.value.bySender.isEmpty == false, let id = TypingLayouts.currentID, id != layouts.value.current {
                layouts.update { $0.current = id }
            }
        }
    }

    /// The mappings, then the tap; and the mappings again if the tap came or
    /// went, as the Windows swap and the Mac's own keyboard held back wait for it.
    private func applyAll() {
        applyMappings()
        if updateTap() { applyMappings() }
    }

    func refresh() {
        guard !isPreview else { return }
        resolved = [:]
        unresolved = []
        let all = KeyboardService.all()
        builtIn = all.filter(\.builtIn)
        if hasBuiltIn == builtIn.isEmpty { hasBuiltIn = !builtIn.isEmpty }
        services = all.filter { !$0.builtIn }
        listed = Set(services.filter(\.looksLikeKeyboard).map(\.identity.key))
        var list: [KeyboardDevice] = []
        for service in services where listed.contains(service.identity.key) && !list.contains(where: { $0.id == service.identity.key }) {
            let identity = service.identity
            list.append(KeyboardDevice(id: identity.key, name: config.profiles[identity.key]?.label ?? service.name,
                                       transport: identity.transport, connected: true,
                                       shortUnit: identity.shortUnit, batteryIDs: identity.batteryIDs))
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        list += config.profiles
            .filter { key, _ in !list.contains { $0.id == key } }
            .map { key, profile in
                KeyboardDevice(id: key, name: profile.label ?? profile.name, transport: profile.transport ?? "",
                               connected: false, shortUnit: profile.shortUnit)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if list != devices { devices = list }
        if let openID, !list.contains(where: { $0.id == openID }) { self.openID = nil }
        let levels = MouseController.batteryLevels()
        if levels != batteries { batteries = levels }
        applyAll()
    }

    /// Each keyboard's mapping: ours on top of macOS's while its profile wants
    /// one, macOS's alone otherwise.
    private func applyMappings() {
        var profiles: [UInt64: KeyboardProfile] = [:]
        var present: Set<UInt64> = []
        for service in services {
            present.insert(service.registryID)
            let identity = service.identity
            // A device saved before it was known not to be a keyboard (a security key) is given back too.
            guard config.enabled, listed.contains(identity.key), let profile = config.profiles[identity.key], !profile.isAllMacOS else {
                // Only a keyboard we've changed is given back, once (this run, or
                // the last if it crashed): the others are macOS's, or another app's, to keep.
                if mapped.removeValue(forKey: service.registryID) != nil || changed.contains(identity.key) {
                    KeyMapping.setRepeat(interval: nil, delay: nil, on: service)
                    if KeyMapping.set(KeyMapping.system(vendor: identity.vendorID, product: identity.productID), on: service) {
                        Log.keyboard.notice("mapping given back to macOS for \(identity.key, privacy: .public)")
                    }
                    changed.remove(identity.key)
                }
                continue
            }
            let system = KeyMapping.system(vendor: identity.vendorID, product: identity.productID)
            changed.insert(identity.key)
            let swap = !profile.windowsNeedsTap || tap != nil
            let wanted = system.merging(KeyMapping.pairs(for: profile, swap: swap)) { _, ours in ours }
            if KeyMapping.set(wanted, on: service) {
                Log.keyboard.notice("mapping set for \(identity.key, privacy: .public): \(wanted.count) keys")
            }
            KeyMapping.setRepeat(interval: profile.repeatInterval, delay: profile.repeatDelay, on: service)
            mapped[service.registryID] = service
            if profile.needsTap { profiles[service.registryID] = profile }
        }
        // Gone with the keyboard: its next connection starts from macOS's.
        for id in mapped.keys where !present.contains(id) { mapped[id] = nil }
        if active.value != profiles {
            // A key held across the change (Alt in an Alt+Tab) isn't carried into the next.
            tap?.perform { [tapState] in tapState.translator.reset() }
            if !profiles.values.contains(where: \.windows) { Self.windowsCtrlDown.value = false }
        }
        active.value = profiles
        updateLayouts(profiles)
        // Only while that keyboard is here: gone, and the Mac's own types again.
        // Only with the tap that drops its other keys: muted modifiers alone
        // would leave its letters typing without ⇧.
        let holdBack = profiles.values.contains(where: \.turnsOffBuiltIn) && tap != nil
        heldBack.value = holdBack ? Set(builtIn.map(\.registryID)) : []
        holdBackBuiltIn(holdBack)
    }

    /// The Mac's own keyboard's modifiers and Caps Lock: dropping its keys in
    /// the tap leaves them held for every keyboard, as macOS combines them,
    /// so while it's held back they're mapped to a key no one uses (F18),
    /// whose presses the tap drops. Its mapping as it was is kept in the
    /// defaults, and given back, at the next launch too after a crash.
    private func holdBackBuiltIn(_ holdBack: Bool) {
        let before = UserDefaults.standard.dictionary(forKey: Self.builtInMappingKey) as? [String: [String: UInt64]] ?? [:]
        var saved = before
        for service in builtIn {
            let key = service.identity.key
            if holdBack {
                if saved[key] == nil {
                    saved[key] = Dictionary(uniqueKeysWithValues: KeyMapping.current(service).map { (String($0.key), $0.value) })
                }
                let own = Dictionary(uniqueKeysWithValues: (saved[key] ?? [:]).compactMap { k, v in UInt64(k).map { ($0, v) } })
                KeyMapping.set(own.merging(KeyMapping.mutedModifiers) { _, muted in muted }, on: service)
            } else if let own = saved.removeValue(forKey: key) {
                KeyMapping.set(Dictionary(uniqueKeysWithValues: own.compactMap { k, v in UInt64(k).map { ($0, v) } }), on: service)
            }
        }
        guard saved != before else { return }
        if saved.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.builtInMappingKey)
        } else {
            UserDefaults.standard.set(saved, forKey: Self.builtInMappingKey)
        }
    }
    private static let builtInMappingKey = "keyboardBuiltInMapping"

    /// Every changed keyboard back to macOS's mapping, on quit. Turned off,
    /// the tool does the same through `applyMappings`.
    func stop() {
        for service in mapped.values {
            let system = KeyMapping.system(vendor: service.identity.vendorID, product: service.identity.productID)
            KeyMapping.set(system, on: service)
            KeyMapping.setRepeat(interval: nil, delay: nil, on: service)
            changed.remove(service.identity.key)
        }
        mapped = [:]
        active.value = [:]
        heldBack.value = []
        holdBackBuiltIn(false)
        Self.windowsCtrlDown.value = false
        // Back to the input source the other keyboards type in. What the
        // toolkit put in the input menu stays while a keyboard uses it: macOS
        // asks the user each time a layout from outside Apple is turned on,
        // so taking it out on quit asked again at every launch and update. It
        // goes when no keyboard uses it, or the tool is turned off.
        let state = layouts.value
        if let home = state.home, let current = state.current, current != home,
           Set(state.bySender.values).contains(current) {
            selectHome(home)
        }
        layouts.update { $0.bySender = [:] }
        tap?.stop()
        tap = nil
        focus.stop()
    }

    // MARK: - The tap

    /// Whether the tap came or went.
    @discardableResult
    private func updateTap() -> Bool {
        let had = tap != nil
        let profiles = active.value
        let wanted = config.enabled && !profiles.isEmpty
        if wanted, tap == nil, AXIsProcessTrusted() {
            // No tap thread yet: the translator starts from nothing held.
            tapState.translator.reset()
            tapState.lastSender = nil
            tap = EventTap(name: "keyboard", events: [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown],
                           location: .cghidEventTap) { [weak self] type, event in
                guard let self else { return Unmanaged.passUnretained(event) }
                return self.handle(type, event)
            }
            Log.keyboard.notice("keyboard tap started: \(self.tap != nil)")
            if tapFailed == (tap != nil) { tapFailed = tap == nil }
        } else if !wanted, let tap {
            tap.stop()
            self.tap = nil
        }
        let needsFocus = wanted && profiles.values.contains { $0.navigation || $0.finderKeys }
        if needsFocus { focus.start() } else { focus.stop() }
        return had != (tap != nil)
    }

    /// On the tap's thread.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            tapState.translator.reset()
            Self.windowsCtrlDown.value = false
            // Password fields (Secure Input) disable the tap with UserInput and
            // switch away from custom layouts; treat changes around then as macOS's.
            if type == .tapDisabledByUserInput {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.quietUntil = max(self.quietUntil, ProcessInfo.processInfo.systemUptime + 2)
                }
            }
            return pass
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            tapState.translator.interrupted()
            return pass
        default: break
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.marker else { return pass }
        // A shortcut is being typed into the settings: as pressed, as the other tools' taps let it be.
        if ShortcutRecording.active { return pass }
        if type == .flagsChanged, !event.flags.contains(.maskCommand) { Self.windowsCtrlDown.value = false }
        guard let sender = KeySender.id(of: event) else { return pass }
        if heldBack.value.contains(sender) { return nil }
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if let profile = active.value[sender] {
            // Ctrl's own keys (⌘'s by the key mapping), down while their side's ⌘ is.
            if type == .flagsChanged, profile.windows {
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                if code == Int64(kVK_Command) || code == Int64(kVK_RightCommand) {
                    Self.windowsCtrlDown.value = event.flags.rawValue & (code == Int64(kVK_Command) ? 0x08 : 0x10) != 0
                }
            }
            let id = FrontApp.bundleID ?? ""
            let app: KeyApp = rawApps.value.contains(id) ? .raw : id == "com.apple.finder" ? .finder : terminals.value.contains(id) ? .terminal : .other
            // The letters of the layout this key will be typed in: the keyboard's
            // own when a switch to it is coming, so the first shortcut after one is right.
            let state = layouts.value
            let letters = (state.bySender[sender] ?? state.home).flatMap { state.letters[$0] } ?? KeyCharacters.letters.value
            let context = KeyTranslator.Context(profile: profile, app: app, textFocus: focus.isText.value, targets: targetsLocked.value,
                                                letters: letters)
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let out = tapState.translator.translate(type, code: code, flags: event.flags, isRepeat: isRepeat,
                                                    now: ProcessInfo.processInfo.systemUptime, context)
            switch out {
            case .pass:
                break
            case .passThen(let action):
                DispatchQueue.main.async { [weak self] in self?.perform(action) }
            case .action(let action):
                if type == .keyDown, !isRepeat { DispatchQueue.main.async { [weak self] in self?.perform(action) } }
                return nil
            case .rewrite(let newCode, let flags):
                event.setIntegerValueField(.keyboardEventKeycode, value: newCode)
                event.flags = flags
                if type != .flagsChanged { KeyCharacters.set(on: event, code: newCode, flags: flags) }
            }
        } else if type == .keyDown {
            // A key on another keyboard: Alt or Win alone no longer is.
            tapState.translator.interrupted()
        }
        return typed(type, event, sender: sender, isRepeat: isRepeat)
    }

    /// The input source for the keyboard typing: a key from one that types in
    /// another than macOS has now is held, and the ones behind it, until the
    /// main thread has switched; then they're sent again, in order.
    private func typed(_ type: CGEventType, _ event: CGEvent, sender: UInt64, isRepeat: Bool) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        let state = layouts.value
        guard !state.bySender.isEmpty else { return pass }
        let now = ProcessInfo.processInfo.systemUptime
        var lateBatch: Int?
        if held.update({ held -> Bool in
            guard held.pending else { return false }
            // Never more than a moment: a switch that hasn't come lets what was
            // held go, in order, and this key after it. Once only: a batch being
            // sent takes what arrives meanwhile.
            if !held.sending, now - held.since >= 1 {
                held.sending = true
                lateBatch = held.generation
                return false
            }
            guard let copy = event.copy() else { return false }
            held.events.append(copy)
            return true
        }) { return nil }
        if let lateBatch {
            flushHeld(lateBatch, then: event.copy(), claimed: true)
            return nil
        }
        guard type == .keyDown, !isRepeat else { return pass }
        if tapState.lastSender != sender {
            tapState.lastSender = sender
            layouts.update { $0.lastSender = sender; if $0.manual != sender { $0.manual = nil } }
        }
        // The user picked another input source while typing on this keyboard: theirs, until another is typed on.
        if state.manual == sender { return pass }
        guard let wanted = state.bySender[sender] ?? state.home, wanted != state.current,
              !state.refused.contains(wanted), now >= (state.retryAfter[wanted] ?? 0),
              let copy = event.copy() else { return pass }
        let batch = held.update { held -> Int in
            held = HeldKeys(pending: true, since: now, events: [copy], generation: held.generation + 1)
            return held.generation
        }
        DispatchQueue.main.async { [weak self] in self?.switchLayout(to: wanted, batch: batch) }
        return nil
    }

    // MARK: - Typing layouts

    /// Which input source each connected keyboard types in, from the profiles in use.
    private func updateLayouts(_ profiles: [UInt64: KeyboardProfile]) {
        var bySender: [UInt64: String] = [:]
        for (sender, profile) in profiles {
            guard let choice = profile.layout else { continue }
            if resolved[choice] == nil, !unresolved.contains(choice) {
                if let source = TypingLayouts.resolve(choice) {
                    resolved[choice] = TypingLayouts.string(source, kTISPropertyInputSourceID)
                } else {
                    unresolved.insert(choice)
                }
            }
            if let id = resolved[choice] { bySender[sender] = id }
        }
        if layouts.value.bySender != bySender {
            let targets = Set(bySender.values)
            // A layout one of them types in isn't the one to go back to (the
            // toolkit restarted with it selected): the first other in the input menu is.
            // The user's own stays, even if a keyboard types in it too; only one
            // the toolkit brought or put in the menu is no place to go back to.
            let home = layouts.value.home.flatMap { TypingLayouts.isToolkits($0) ? nil : $0 } ?? TypingLayouts.menuSources()
                .compactMap { TypingLayouts.string($0, kTISPropertyInputSourceID) }
                .first { !targets.contains($0) && !TypingLayouts.isToolkits($0) }
            let was = layouts.value
            var letters: [String: KeyLetters] = [:]
            for id in targets.union(home.map { [$0] } ?? []) {
                if let source = TypingLayouts.source(id: id) { letters[id] = KeyCharacters.letters(of: source) }
            }
            layouts.update { $0.bySender = bySender; $0.home = home; $0.letters = letters }
            // No keyboard types in the one selected any more (the tool went off, or the
            // layout was changed): back to the user's own, rather than left in it.
            if let current = was.current, Set(was.bySender.values).contains(current), !targets.contains(current), let home {
                selectHome(home)
            }
        }
        let inUse = config.enabled ? Set(config.profiles.values.compactMap(\.layout)) : []
        if inUse != tidiedFor {
            tidiedFor = inUse
            // Left in one of the toolkit's (it crashed with it selected, and the
            // tool is off now): back to the user's own first, so it can go.
            let state = layouts.value
            if let current = state.current, TypingLayouts.isToolkits(current), !Set(state.bySender.values).contains(current),
               let home = state.home {
                selectHome(home)
            }
            TypingLayouts.tidy(keeping: inUse)
        }
    }
    private var tidiedFor: Set<String>?

    /// Back to the user's own input source. Not taken for theirs when it
    /// doesn't happen, so a later pick of it by them still counts.
    private func selectHome(_ home: String) {
        guard TypingLayouts.currentID != home else { return }
        selecting = (home, ProcessInfo.processInfo.systemUptime + 1)
        // Only if it's still in the input menu: put back, it would be taken for the toolkit's.
        TypingLayouts.select(home, enable: false)
        if TypingLayouts.currentID != home { selecting = nil }
    }

    private func switchLayout(to id: String, batch: Int) {
        // The tool went off, or the keyboard's layout changed, since: only the keys go.
        let state = layouts.value
        guard held.value.pending, held.value.generation == batch,
              Set(state.bySender.values).contains(id) || state.home == id else {
            return flushHeld(batch)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if TypingLayouts.currentID != id {
            selecting = (id, now + 1)
            TypingLayouts.select(id)
        }
        KeyCharacters.refresh()
        let current = TypingLayouts.currentID
        if current != id { selecting = nil }
        let refused = layouts.update { $0.switched(to: id, current: current, now: now, secureInput: IsSecureEventInputEnabled()) }
        if refused {
            refusedLayouts.insert(id)
            Log.keyboard.notice("input source \(id, privacy: .public) wasn't switched to")
        } else if current != id {
            Log.keyboard.notice("input source \(id, privacy: .public) didn't switch now, will retry")
        }
        // A moment for the app in front to take the change before the keys.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in self?.flushHeld(batch) }
    }

    /// The held keys sent again, in order, and holding stopped: from the main
    /// thread once the input source has switched, or the tap's when it hasn't
    /// in time. Only the batch it's for. Taken out of the queue while it's
    /// still holding, so a key arriving meanwhile joins it rather than getting
    /// ahead, and posted outside the lock, which the tap mustn't wait on.
    /// `claimed`: the caller already marked the batch as being sent, as the tap does when it's late.
    private func flushHeld(_ batch: Int, then extra: CGEvent? = nil, claimed: Bool = false) {
        var first = true
        while true {
            let events = held.update { held -> [CGEvent]? in
                guard held.pending, held.generation == batch, !first || claimed || !held.sending else { return nil }
                held.sending = true
                var events = held.events
                if first, let extra { events.append(extra) }
                held.events = []
                // Nothing came while the last ones went: holding ends here.
                if events.isEmpty { held.pending = false }
                return events
            }
            first = false
            guard let events, !events.isEmpty else { return }
            for event in events {
                event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
                if event.type == .keyDown || event.type == .keyUp {
                    // In the layout now in use, an accent key's own way.
                    KeyCharacters.set(on: event, code: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags, deadKeys: true)
                }
                event.post(tap: .cghidEventTap)
            }
        }
    }

    /// The input source changed: by the toolkit, or by the user, whose pick
    /// is the one to go back to when typed on the Mac's own keyboard, or
    /// holds on a keyboard with its own until another is typed on.
    private func sourceChanged() {
        let id = TypingLayouts.currentID
        let state = layouts.value
        layouts.update { $0.current = id }
        let now = ProcessInfo.processInfo.systemUptime
        if let selecting {
            self.selecting = nil
            if now < selecting.until, selecting.id == id { return }
        }
        guard let id else { return }
        let byMacOS = screenLocked || IsSecureEventInputEnabled() || now < quietUntil
        layouts.update { $0.changed(to: id, byMacOS: byMacOS) }
        if state.refused.contains(id) { refusedLayouts.remove(id) }
        if !byMacOS, let last = state.lastSender, let wanted = state.bySender[last], id != wanted {
            Log.keyboard.notice("input source \(id, privacy: .public) picked by hand on a keyboard with its own")
        }
    }

    /// The screen locked or unlocked, or the Mac woke: macOS switches input
    /// sources by itself around these, so for a moment after, a change isn't
    /// taken for the user's, and what went stale meanwhile is let go.
    private func watchSleepAndLock() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        sleepObservers = [
            distributed.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                self?.screenLocked = true
            },
            distributed.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                self?.screenLocked = false
                self?.resumed()
            },
            workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.quietUntil = max(self.quietUntil, ProcessInfo.processInfo.systemUptime + 10)
            },
            workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.quietUntil = max(self.quietUntil, ProcessInfo.processInfo.systemUptime + 5)
            },
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.resumed() },
            workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.resumed() },
            workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.resumed() },
            // With "Automatically switch to a document's input source" on, macOS
            // switches as apps come to the front: that's macOS's too.
            workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.quietUntil = max(self.quietUntil, ProcessInfo.processInfo.systemUptime + 1)
            },
        ]
    }

    private func resumed() {
        selecting = nil
        quietUntil = ProcessInfo.processInfo.systemUptime + 5
        layouts.update { $0.resumed(current: TypingLayouts.currentID) }
        if !refusedLayouts.isEmpty { refusedLayouts = [] }
        Log.keyboard.notice("resumed: layouts switch again as each keyboard is typed on")
    }

    // MARK: - Actions

    private func perform(_ action: KeyAction) {
        switch action {
        case .showDesktop: ShowDesktop.toggle()
        case .missionControl: ShowDesktop.missionControl()
        case .finderWindow:
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
        case .closeWindow: closeWindow()
        case .back, .forward:
            guard let app = NSWorkspace.shared.frontmostApplication else { return }
            AppNavigation.go(back: action == .back, method: AppNavigation.method(for: app.bundleIdentifier ?? ""), pid: app.processIdentifier)
        case .spotlight:
            // Read now, so a shortcut changed in System Settings counts at once.
            guard let spotlight = Self.spotlightShortcut() else { return }
            Self.post(code: spotlight.keyCode, flags: KeyTranslator.cgFlags(spotlight.flags))
        case .menuBar:
            // macOS's "Move focus to the menu bar".
            Self.post(code: kVK_F2, flags: .maskControl)
        case .contextMenu: showContextMenu()
        }
    }

    /// The menu key: the right-click menu of what has the focus, through
    /// Accessibility's own action for it, or a right-click at the pointer
    /// where there's nothing to ask.
    private func showContextMenu() {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        let pointer = CGEvent(source: nil)?.location
        DispatchQueue.global(qos: .userInitiated).async {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            var focused: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
               let focused, CFGetTypeID(focused) == AXUIElementGetTypeID(),
               AXUIElementPerformAction(focused as! AXUIElement, kAXShowMenuAction as CFString) == .success {
                return
            }
            guard let pointer else { return }
            for type in [CGEventType.rightMouseDown, .rightMouseUp] {
                let click = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: pointer, mouseButton: .right)
                click?.setIntegerValueField(.eventSourceUserData, value: Self.marker)
                click?.post(tap: .cghidEventTap)
            }
        }
    }

    /// Alt+F4: the window closes, and the app quits with its last one, as on
    /// Windows. Finder stays.
    private func closeWindow() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        let isFinder = app.bundleIdentifier == "com.apple.finder"
        DispatchQueue.global(qos: .userInitiated).async {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 0.3)
            var value: CFTypeRef?
            // Not known (the app didn't answer in time): close, never quit.
            let windows = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success
                ? (value as? [AXUIElement])?.count : nil
            // Accessibility lists the windows in this Space only: one here and
            // more elsewhere, or in full screen, is no last window.
            let everywhere = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
                .filter { (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) > 40 }
                .count
            let quit = windows.map { $0 <= 1 } == true && everywhere <= 1 && !isFinder
            let letters = KeyCharacters.letters.value
            Self.post(code: quit ? letters.code("q") ?? kVK_ANSI_Q : letters.code("w") ?? kVK_ANSI_W, flags: .maskCommand)
        }
    }

    static func post(code: Int, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            // With the Fn mark macOS gives its key (⌃F2 is a shortcut only with it).
            event.flags = KeyTranslator.keyFlags(flags, from: -1, to: code)
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            event.post(tap: .cghidEventTap)
        }
    }

    /// macOS's Spotlight shortcut, as System Settings has it: ⌘Space when it
    /// was never changed, nil when it's turned off.
    static func spotlightShortcut() -> Shortcut? {
        let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString) as? [String: Any]
        guard let entry = all?["64"] as? [String: Any] else { return Shortcut(keyCode: kVK_Space, flags: [.command]) }
        if (entry["enabled"] as? Bool) == false { return nil }
        guard let value = entry["value"] as? [String: Any],
              let parameters = value["parameters"] as? [Int], parameters.count == 3
        else { return Shortcut(keyCode: kVK_Space, flags: [.command]) }
        return Shortcut(keyCode: parameters[1], flags: NSEvent.ModifierFlags(rawValue: UInt(parameters[2])))
    }

    // MARK: - Settings

    func profile(for device: KeyboardDevice) -> KeyboardProfile {
        config.profiles[device.id] ?? newProfile(for: device)
    }

    func setProfile(_ profile: KeyboardProfile, for device: KeyboardDevice) {
        var profile = profile
        // Turned into a Windows keyboard for the first time: it types in the
        // Windows version of the layout in use, where there's one.
        if profile.windows, config.profiles[device.id]?.windows != true, profile.typingLayout == nil {
            // From the user's own layout, not one another keyboard switched to.
            let own = layouts.value.home ?? TypingLayouts.currentID
            profile.typingLayout = own.flatMap(TypingLayouts.windowsVersion)
                ?? TypingLayouts.currentID.flatMap(TypingLayouts.bundledToken) ?? ""
        }
        config.profiles[device.id] = profile
    }

    private func newProfile(for device: KeyboardDevice) -> KeyboardProfile {
        var profile = KeyboardProfile(name: services.first { $0.identity.key == device.id }?.name ?? device.name)
        profile.transport = device.transport
        profile.shortUnit = device.shortUnit
        return profile
    }

    /// The keyboard's typing layout, if macOS hasn't let the toolkit switch to it.
    func refusedLayout(for device: KeyboardDevice) -> String? {
        guard let choice = config.profiles[device.id]?.layout, let id = resolved[choice], refusedLayouts.contains(id) else { return nil }
        return id
    }

    /// The name a typing layout choice shows: a bundled one's, an input
    /// source's on this Mac, or that it isn't on this Mac.
    static func layoutName(_ choice: String) -> String {
        if let bundled = BundledLayout.from(token: choice) { return bundled.name }
        if let source = TypingLayouts.source(id: choice), let name = TypingLayouts.string(source, kTISPropertyLocalizedName) { return name }
        let short = choice.split(separator: ".").last.map(String.init) ?? choice
        return String(localized: "\(short) (not on this Mac)")
    }

    func reset(_ device: KeyboardDevice) {
        config.profiles[device.id]?.resetToMacOS()
    }

    /// Back to macOS and nothing kept. A connected one stays in the list.
    func forget(_ device: KeyboardDevice) {
        // Its mapping goes back to macOS's as it leaves the profiles.
        config.profiles[device.id] = nil
    }

    func rename(_ device: KeyboardDevice, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var profile = profile(for: device)
        profile.label = trimmed.isEmpty || trimmed == profile.name ? nil : trimmed
        config.profiles[device.id] = profile
    }

    func systemName(of device: KeyboardDevice) -> String {
        config.profiles[device.id]?.name ?? device.name
    }

    func label(for device: KeyboardDevice) -> String {
        var label = device.name
        if devices.contains(where: { $0.name == device.name && $0.id != device.id }), let unit = device.shortUnit {
            label += " (\(unit))"
        }
        return label
    }

    func battery(for device: KeyboardDevice) -> Int? {
        guard device.connected else { return nil }
        return device.batteryIDs.lazy.compactMap { self.batteries[$0] }.first
    }

    var permissionNeeds: [PermissionNeed] {
        [.required(.accessibility, String(localized: "To tell keyboards apart and turn their keys into the Mac's."))]
    }

    func requestAccessibility() {
        Permissions.shared.request(.accessibility)
    }

    #if TOOLKIT_DEV
    /// `--list-keyboards`: the keyboards the tool sees, what each is saved
    /// under, its mapping now and the one macOS keeps for it.
    static func dumpKeyboards() {
        for service in KeyboardService.all() {
            let id = service.identity
            let system = KeyMapping.system(vendor: id.vendorID, product: id.productID)
            print("\(service.name) [\(id.transport)] keyboard=\(service.looksLikeKeyboard) lights=\(service.hasLights) builtIn=\(service.builtIn) key=\(id.key) registry=\(service.registryID) mapping=\(KeyMapping.current(service)) macOS=\(system)")
        }
        print("sender IDs readable: \(KeySender.available)")
        let choices = TypingLayouts.choices()
        print("typing layouts suggested: " + choices.suggested.map { "\($0.name) [\($0.id)]" }.joined(separator: ", "))
        print("then all \(choices.all.count): " + choices.all.prefix(12).map(\.name).joined(separator: ", ") + ", …")
        // The picker tells its rows apart by ID: one twice shows or picks the wrong row.
        let ids = (choices.suggested + choices.all).map(\.id)
        let listed = Dictionary(grouping: TypingLayouts.sources(enabledOnly: false).compactMap { TypingLayouts.string($0, kTISPropertyInputSourceID) }, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        print("IDs in the picker twice: \(ids.count - Set(ids).count); listed twice by macOS: \(listed.joined(separator: ", "))")
        for source in TypingLayouts.sources(enabledOnly: true) {
            print("  enabled: \(TypingLayouts.string(source, kTISPropertyInputSourceID) ?? "?") type=\(TypingLayouts.string(source, kTISPropertyInputSourceType) ?? "?") selectable=\(TypingLayouts.bool(source, kTISPropertyInputSourceIsSelectCapable))")
        }
        print("spotlight: \(spotlightShortcut().map { "\($0.key) \($0.modifiers)" } ?? "off")")
        print("saved: " + KeyboardConfig.load().profiles.keys.sorted().joined(separator: ", "))
        // What the 5-second tick reads for each keyboard, writing nothing; and a full rescan.
        let services = KeyboardService.all()
        var start = DispatchTime.now().uptimeNanoseconds
        let rounds = 200
        for _ in 0..<rounds {
            for service in services where !service.builtIn {
                _ = KeyMapping.system(vendor: service.identity.vendorID, product: service.identity.productID)
                _ = KeyMapping.current(service)
                _ = IOHIDServiceClientCopyProperty(service.client, "HIDKeyRepeat" as CFString)
                _ = IOHIDServiceClientCopyProperty(service.client, "HIDInitialKeyRepeat" as CFString)
            }
        }
        let tick = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(rounds) / 1000
        start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<20 { _ = KeyboardService.all() }
        let rescan = Double(DispatchTime.now().uptimeNanoseconds - start) / 20 / 1000
        start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<5 { _ = TypingLayouts.choices() }
        let menu = Double(DispatchTime.now().uptimeNanoseconds - start) / 5 / 1000
        print(String(format: "a tick's reads: %.0f µs for %d keyboards; a rescan: %.0f µs; the layout menu: %.0f ms",
                     tick, services.filter { !$0.builtIn }.count, rescan, menu / 1000))
    }
    #endif
}

/// The tap thread's own: never touched from the main thread.
private final class TapState {
    var translator = KeyTranslator()
    var lastSender: UInt64?
}

/// Which input source each keyboard types in, kept by the main thread for the tap's.
struct LayoutState {
    var bySender: [UInt64: String] = [:]
    /// What the other keyboards type in: the user's own pick.
    var home: String?
    var current: String?
    var lastSender: UInt64?
    /// A keyboard the user picked another input source on, by hand.
    var manual: UInt64?
    var refused: Set<String> = []
    /// Input sources that have been active before, so a later failed switch is
    /// transient (wake, a dialog) rather than macOS waiting for approval.
    var allowed: Set<String> = []
    /// Brief backoff after a transient switch failure, by input source ID (uptime).
    var retryAfter: [String: TimeInterval] = [:]
    /// Which key types which letter, in each of those input sources.
    var letters: [String: KeyLetters] = [:]

    /// The input source changed, not by the toolkit. `byMacOS`: while the
    /// screen is locked, in a password field, or just after a sleep, wake or
    /// unlock, when macOS switches by itself; only the user's own pick says
    /// anything about which they want.
    mutating func changed(to id: String, byMacOS: Bool) {
        current = id
        allowed.insert(id)
        retryAfter[id] = nil
        // Allowed after all, and in use: carry on with it.
        if refused.remove(id) != nil { return }
        guard !byMacOS else { return }
        if let lastSender, let wanted = bySender[lastSender] {
            manual = id == wanted ? nil : lastSender
        } else if !Set(bySender.values).contains(id) {
            home = id
        }
    }

    /// The toolkit tried to switch to `id`; returns whether macOS refused an
    /// input source that has never been active yet.
    @discardableResult
    mutating func switched(to id: String, current: String?, now: TimeInterval, secureInput: Bool) -> Bool {
        self.current = current
        if let current { allowed.insert(current) }
        if current == id {
            retryAfter[id] = nil
            return false
        }
        if allowed.contains(id) || secureInput {
            retryAfter[id] = now + 2
            return false
        }
        refused.insert(id)
        return true
    }

    /// After a wake, unlock or settings change: a pick by hand, a switch macOS
    /// turned down, and what was current are all from before, and kept, they'd
    /// leave a keyboard in the wrong layout until a restart.
    mutating func resumed(current id: String?) {
        manual = nil
        refused = []
        retryAfter = [:]
        current = id
        if let id { allowed.insert(id) }
    }
}

private struct HeldKeys {
    var pending = false
    var since: TimeInterval = 0
    var events: [CGEvent] = []
    /// Which hold this is, so a late send belongs to its own.
    var generation = 0
    /// Being sent, by the main thread or the tap's: the other leaves it.
    var sending = false
}

/// Whether what has the keyboard focus in the front app takes text, for Home
/// and End. Followed through Accessibility on the main thread, kept for the
/// tap's: asking there would hold up every key on a slow app.
final class TextFocus {
    let isText = Locked(false)
    private var appObserver: NSObjectProtocol?
    private var observer: AXObserver?
    private var app: AXUIElement?

    func start() {
        guard appObserver == nil else { return }
        follow(NSWorkspace.shared.frontmostApplication)
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            self?.follow(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
    }

    func stop() {
        if let appObserver { NSWorkspace.shared.notificationCenter.removeObserver(appObserver) }
        appObserver = nil
        unobserve()
        isText.value = false
    }

    private func unobserve() {
        if let observer, let app {
            AXObserverRemoveNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        app = nil
    }

    private func follow(_ running: NSRunningApplication?) {
        unobserve()
        guard let running else { return isText.value = false }
        let element = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.2)
        app = element
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<TextFocus>.fromOpaque(refcon).takeUnretainedValue().read()
        }
        if AXObserverCreate(running.processIdentifier, callback, &created) == .success, let created {
            AXObserverAddNotification(created, element, kAXFocusedUIElementChangedNotification as CFString,
                                      Unmanaged.passUnretained(self).toOpaque())
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
            observer = created
        }
        read()
    }

    private func read() {
        guard let app else { return isText.value = false }
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return isText.value = false }
        let element = focused as! AXUIElement
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        let text: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
        isText.value = (role as? String).map(text.contains) ?? false
    }
}
