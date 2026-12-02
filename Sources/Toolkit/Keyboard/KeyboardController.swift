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
            terminals.value = Set(config.terminals.keys)
            refresh()
        }
    }

    @Published private(set) var devices: [KeyboardDevice] = []
    /// The keyboard whose page is open in the settings window; nil for the list.
    @Published var openID: String?
    @Published private(set) var batteries: [String: Int] = [:]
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
    private let targetsLocked = Locked(KeyTargets())

    /// Marks the keys we post, which the tap lets through as they are.
    static let marker: Int64 = 0x4B45_5953  // "KEYS"

    private(set) var isPreview = false
    static var previewOpen = false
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
        KeyCharacters.start()
        targetsLocked.value = targets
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
        ticks += 1
        if ticks % 6 == 0 {
            let levels = MouseController.batteryLevels()
            if levels != batteries { batteries = levels }
        }
        // Granted since, or the tap turned down while it wasn't.
        guard config.enabled else { return }
        applyMappings()
        // The Windows swap waits for the tap that puts right what it gets
        // wrong (Ctrl+Tab would be ⌘Tab), so it's set again once the tap is up.
        if updateTap() { applyMappings() }
    }

    func refresh() {
        guard !isPreview else { return }
        services = KeyboardService.all().filter { !$0.builtIn }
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
        applyMappings()
        // The Windows swap waits for the tap that puts right what it gets
        // wrong (Ctrl+Tab would be ⌘Tab), so it's set again once the tap is up.
        if updateTap() { applyMappings() }
    }

    /// Each keyboard's mapping: ours on top of macOS's while its profile wants
    /// one, macOS's alone otherwise.
    private func applyMappings() {
        var profiles: [UInt64: KeyboardProfile] = [:]
        var present: Set<UInt64> = []
        for service in services {
            present.insert(service.registryID)
            let identity = service.identity
            let system = KeyMapping.system(vendor: identity.vendorID, product: identity.productID)
            // A device saved before it was known not to be a keyboard (a security key) is given back too.
            guard config.enabled, listed.contains(identity.key), let profile = config.profiles[identity.key], !profile.isAllMacOS else {
                // Only a keyboard we've changed is given back: the others are macOS's to keep.
                if mapped.removeValue(forKey: service.registryID) != nil || config.profiles[identity.key] != nil {
                    if KeyMapping.set(system, on: service) {
                        Log.keyboard.notice("mapping given back to macOS for \(identity.key, privacy: .public)")
                    }
                }
                continue
            }
            let swap = !profile.needsTap || tap != nil
            let wanted = system.merging(KeyMapping.pairs(for: profile, swap: swap)) { _, ours in ours }
            if KeyMapping.set(wanted, on: service) {
                Log.keyboard.notice("mapping set for \(identity.key, privacy: .public): \(wanted.count) keys")
            }
            mapped[service.registryID] = service
            if profile.needsTap { profiles[service.registryID] = profile }
        }
        // Gone with the keyboard: its next connection starts from macOS's.
        for id in mapped.keys where !present.contains(id) { mapped[id] = nil }
        active.value = profiles
    }

    /// Every changed keyboard back to macOS's mapping: on quit, and when the tool goes off.
    func stop() {
        for service in mapped.values {
            let system = KeyMapping.system(vendor: service.identity.vendorID, product: service.identity.productID)
            KeyMapping.set(system, on: service)
        }
        mapped = [:]
        active.value = [:]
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
            return pass
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            tapState.translator.interrupted()
            return pass
        default: break
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.marker else { return pass }
        // A shortcut is being typed into the settings: as pressed, as the other tools' taps let it be.
        if ShortcutRecording.active { return pass }
        guard let sender = KeySender.id(of: event), let profile = active.value[sender] else {
            // A key on another keyboard: Alt or Win alone no longer is.
            if type == .keyDown { tapState.translator.interrupted() }
            return pass
        }
        let id = FrontApp.bundleID ?? ""
        let app: KeyApp = id == "com.apple.finder" ? .finder : terminals.value.contains(id) ? .terminal : .other
        let context = KeyTranslator.Context(profile: profile, app: app, textFocus: focus.isText.value, targets: targetsLocked.value)
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let out = tapState.translator.translate(type, code: code, flags: event.flags, isRepeat: isRepeat,
                                                now: ProcessInfo.processInfo.systemUptime, context)
        switch out {
        case .pass:
            return pass
        case .passThen(let action):
            DispatchQueue.main.async { [weak self] in self?.perform(action) }
            return pass
        case .action(let action):
            if type == .keyDown, !isRepeat { DispatchQueue.main.async { [weak self] in self?.perform(action) } }
            return nil
        case .rewrite(let newCode, let flags):
            event.setIntegerValueField(.keyboardEventKeycode, value: newCode)
            event.flags = flags
            if type != .flagsChanged { KeyCharacters.set(on: event, code: newCode, flags: flags) }
            return pass
        }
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
            let quit = windows.map { $0 <= 1 } == true && !isFinder
            Self.post(code: quit ? kVK_ANSI_Q : kVK_ANSI_W, flags: .maskCommand)
        }
    }

    static func post(code: Int, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            event.flags = flags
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
        config.profiles[device.id] = profile
    }

    private func newProfile(for device: KeyboardDevice) -> KeyboardProfile {
        var profile = KeyboardProfile(name: services.first { $0.identity.key == device.id }?.name ?? device.name)
        profile.transport = device.transport
        profile.shortUnit = device.shortUnit
        return profile
    }

    func reset(_ device: KeyboardDevice) {
        config.profiles[device.id]?.resetToMacOS()
    }

    /// Back to macOS and nothing kept. A connected one stays in the list.
    func forget(_ device: KeyboardDevice) {
        guard config.profiles[device.id] != nil else { return }
        config.profiles[device.id]?.resetToMacOS()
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
        print("spotlight: \(spotlightShortcut().map { "\($0.key) \($0.modifiers)" } ?? "off")")
        print("saved: " + KeyboardConfig.load().profiles.keys.sorted().joined(separator: ", "))
    }
    #endif
}

/// The tap thread's own: never touched from the main thread.
private final class TapState {
    var translator = KeyTranslator()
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
