import CoreGraphics
import Foundation
import IOKit
import IOKit.hid

/// Which keyboard a key event came from. A key event carries the HID event it
/// was made from, and that one's sender is the registry ID of the keyboard's
/// HID service: exact, with no guessing from which device was busy last.
/// Private, through `dlsym`, so a macOS without them only loses the tool.
enum KeySender {
    private typealias CopyHIDEvent = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias GetSenderID = @convention(c) (CFTypeRef) -> UInt64

    private static let functions: (copy: CopyHIDEvent, sender: GetSenderID)? = {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let ioKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        guard let copy = dlsym(skyLight, "SLEventCopyIOHIDEvent") ?? dlsym(skyLight, "CGEventCopyIOHIDEvent"),
              let sender = dlsym(ioKit, "IOHIDEventGetSenderID")
        else { return nil }
        return (unsafeBitCast(copy, to: CopyHIDEvent.self), unsafeBitCast(sender, to: GetSenderID.self))
    }()

    static var available: Bool { functions != nil }

    /// The registry ID of the service that sent it; nil for a posted event,
    /// which has no HID event behind it.
    static func id(of event: CGEvent) -> UInt64? {
        guard let functions, let hidEvent = functions.copy(event)?.takeRetainedValue() else { return nil }
        let id = functions.sender(hidEvent)
        return id == 0 ? nil : id
    }
}

/// One keyboard's HID service, where its key mapping lives.
struct KeyboardService {
    let client: IOHIDServiceClient
    let registryID: UInt64
    let identity: MouseIdentity
    let name: String
    let builtIn: Bool
    /// A keyboard someone types on: not the Mac's own, not a mouse that also
    /// reports keys (for its extra buttons), and not a security key typing its codes.
    let looksLikeKeyboard: Bool

    #if TOOLKIT_DEV
    /// Whether its descriptor has Caps Lock's light and the others, for `--list-keyboards`.
    var hasLights: Bool {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID))
        defer { IOObjectRelease(entry) }
        return Self.hasLights(Self.descriptor(above: entry))
    }
    #endif

    // The client must outlive the services copied from it.
    private static var client: IOHIDEventSystemClient?

    /// A value macOS sets for every keyboard, as the event system has it.
    static func systemValue(_ key: String) -> NSNumber? {
        let client = client ?? IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        self.client = client
        return IOHIDEventSystemClientCopyProperty(client, key as CFString) as? NSNumber
    }

    static func all() -> [KeyboardService] {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        self.client = client
        let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
        let securityKeys = fidoLocations()
        return services.compactMap { service in
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)) != 0 else { return nil }
            func prop(_ key: String) -> Any? { IOHIDServiceClientCopyProperty(service, key as CFString) }
            let registryID = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value ?? 0
            let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID))
            defer { IOObjectRelease(entry) }
            guard let identity = MouseIdentity(prop, entry: entry) else { return nil }
            let name = prop(kIOHIDProductKey) as? String ?? String(localized: "Keyboard")
            let builtIn = (prop(kIOHIDBuiltInKey) as? NSNumber)?.boolValue ?? false
            let location = (prop(kIOHIDLocationIDKey) as? NSNumber).map { UInt32(truncatingIfNeeded: $0.int64Value) }
            let securityKey = location.map(securityKeys.contains) ?? false
            // Many mice report a keyboard too, and some keyboards a mouse, all
            // in the same few collections. What only a keyboard has is lights
            // for Caps Lock and the rest: the mice's keyboards declare none.
            let pointing = IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0
                || IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Pointer)) != 0
            let keyboard = !pointing || HID.nameLooksLikeKeyboard(name) || hasLights(descriptor(above: entry))
            return KeyboardService(client: service, registryID: registryID, identity: identity, name: name, builtIn: builtIn,
                                   looksLikeKeyboard: !builtIn && !securityKey && keyboard)
        }
    }

    /// Where the security keys are: one also offers FIDO, which no keyboard
    /// does, and types its one-time codes as a keyboard.
    private static func fidoLocations() -> Set<UInt32> {
        guard let matching = IOServiceMatching(kIOHIDDeviceKey) as NSMutableDictionary? else { return [] }
        matching[kIOHIDPrimaryUsagePageKey] = 0xF1D0
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var locations: Set<UInt32> = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            if let id = IORegistryEntryCreateCFProperty(entry, kIOHIDLocationIDKey as CFString, nil, 0)?.takeRetainedValue() as? NSNumber {
                locations.insert(UInt32(truncatingIfNeeded: id.int64Value))
            }
            IOObjectRelease(entry)
        }
        return locations
    }

    /// The report descriptor of the HID device a service belongs to.
    static func descriptor(above entry: io_registry_entry_t) -> Data? {
        guard entry != 0 else { return nil }
        var current = entry
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }
        for _ in 0..<4 {
            if let data = IORegistryEntryCreateCFProperty(current, kIOHIDReportDescriptorKey as CFString, nil, 0)?.takeRetainedValue() as? Data {
                return data
            }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
            IOObjectRelease(current)
            current = parent
        }
        return nil
    }

    /// Whether a report descriptor has an output on the LED page: the lights
    /// for Caps Lock, Num Lock and the others.
    static func hasLights(_ descriptor: Data?) -> Bool {
        guard let bytes = descriptor.map(Array.init) else { return false }
        var page: UInt32 = 0
        var i = 0
        while i < bytes.count {
            let prefix = bytes[i]
            // A long item: its size is in the next byte.
            if prefix == 0xFE {
                guard i + 1 < bytes.count else { break }
                i += 3 + Int(bytes[i + 1])
                continue
            }
            let size = [0, 1, 2, 4][Int(prefix & 0x03)]
            guard i + size < bytes.count else { break }
            var value: UInt32 = 0
            for k in 0..<size { value |= UInt32(bytes[i + 1 + k]) << (8 * k) }
            switch prefix & 0xFC {
            case 0x04: page = value                   // Usage Page
            case 0x90: if page == 0x08 { return true } // Output, on the LED page
            default: break
            }
            i += 1 + size
        }
        return false
    }
}

/// A keyboard's own key mapping (`UserKeyMapping` on its HID service), where
/// macOS's Modifier Keys setting goes too: below every app and every tap, so
/// it holds in a password field, costs nothing, and is the keyboard's alone.
/// It lasts until the keyboard reconnects, so it's set again each time.
enum KeyMapping {
    static let property = "UserKeyMapping" as CFString
    private static let srcKey = "HIDKeyboardModifierMappingSrc"
    private static let dstKey = "HIDKeyboardModifierMappingDst"

    // Keyboard usages, as the mapping names keys.
    private static func usage(_ code: UInt64) -> UInt64 { 0x7_0000_0000 | code }
    static let leftControl = usage(0xE0), leftShift = usage(0xE1), leftAlt = usage(0xE2), leftGUI = usage(0xE3)
    static let rightControl = usage(0xE4), rightAlt = usage(0xE6), rightGUI = usage(0xE7)
    static let capsLock = usage(0x39), escape = usage(0x29)

    /// Every modifier and Caps Lock to F18, which no one uses: for the Mac's
    /// own keyboard while it's turned off.
    /// Fn (Globe) too, which would switch the input source or open the emoji.
    /// Not the other keys: muted here, they'd stay muted if the toolkit
    /// crashed, until the Mac restarts; the tap drops those, and stops with it.
    static let mutedModifiers: [UInt64: UInt64] = Dictionary(uniqueKeysWithValues:
        [leftControl, leftShift, leftAlt, leftGUI, rightControl, usage(0xE5), rightAlt, rightGUI, capsLock, 0xFF_0000_0003]
            .map { ($0, usage(0x6D)) })

    /// What the profile maps, key to key. `swap`: the Windows keyboard's Ctrl
    /// and Windows key too, which waits for the tap when the profile needs it.
    static func pairs(for profile: KeyboardProfile, swap: Bool = true) -> [UInt64: UInt64] {
        var pairs: [UInt64: UInt64] = [:]
        if profile.windows, swap {
            // Ctrl where ⌘ is for shortcuts, the Windows key ⌃; Alt stays ⌥.
            pairs[leftControl] = leftGUI
            pairs[rightControl] = rightGUI
            // Both to the left ⌃: the right one is kept for Caps Lock as ⌃,
            // which pressed alone isn't the Windows key.
            pairs[leftGUI] = leftControl
            pairs[rightGUI] = leftControl
        }
        if profile.swapOptionCommand, !profile.windows {
            pairs[leftAlt] = leftGUI
            pairs[leftGUI] = leftAlt
            pairs[rightAlt] = rightGUI
            pairs[rightGUI] = rightAlt
        }
        switch profile.capsLock {
        case .capsLock: break
        // The right ⌃, so pressing it alone isn't taken for the Windows key.
        case .control: pairs[capsLock] = rightControl
        case .escape: pairs[capsLock] = escape
        case .option: pairs[capsLock] = leftAlt
        case .command: pairs[capsLock] = leftGUI
        }
        return pairs
    }

    /// The mapping macOS's Modifier Keys setting keeps for the model, which
    /// ours goes on top of and gives back.
    static func system(vendor: Int, product: Int) -> [UInt64: UInt64] {
        let key = "com.apple.keyboard.modifiermapping.\(vendor)-\(product)-0" as CFString
        let value = CFPreferencesCopyValue(key, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        return decode(value)
    }

    static func decode(_ value: Any?) -> [UInt64: UInt64] {
        guard let list = value as? [[String: Any]] else { return [:] }
        var pairs: [UInt64: UInt64] = [:]
        for entry in list {
            if let src = (entry[srcKey] as? NSNumber)?.uint64Value, let dst = (entry[dstKey] as? NSNumber)?.uint64Value {
                pairs[src] = dst
            }
        }
        return pairs
    }

    static func current(_ service: KeyboardService) -> [UInt64: UInt64] {
        decode(IOHIDServiceClientCopyProperty(service.client, property))
    }

    /// Key repeat, which each keyboard's service keeps (in nanoseconds), so one
    /// keyboard can repeat apart from the others. nil puts back macOS's, which
    /// the event system holds for every keyboard.
    static func setRepeat(interval: Int?, delay: Int?, on service: KeyboardService) {
        for (key, ms) in [("HIDKeyRepeat", interval), ("HIDInitialKeyRepeat", delay)] {
            let wanted = ms.map { NSNumber(value: Int64($0) * 1_000_000) } ?? KeyboardService.systemValue(key)
            guard let wanted, (IOHIDServiceClientCopyProperty(service.client, key as CFString) as? NSNumber) != wanted else { continue }
            IOHIDServiceClientSetProperty(service.client, key as CFString, wanted)
        }
    }

    /// Sets it, if it isn't already.
    @discardableResult
    static func set(_ pairs: [UInt64: UInt64], on service: KeyboardService) -> Bool {
        guard current(service) != pairs else { return false }
        let list = pairs.sorted { $0.key < $1.key }.map { [srcKey: NSNumber(value: $0.key), dstKey: NSNumber(value: $0.value)] }
        IOHIDServiceClientSetProperty(service.client, property, list as CFArray)
        return true
    }
}

#if TOOLKIT_DEV
extension KeySender {
    /// `--log-keys <file> [seconds]`: every key event, at the HID tap and at
    /// the session's, with the keyboard it came from. Key codes only, never
    /// characters.
    static func log(into path: String, seconds: Double) {
        var lines = ["functions found: \(available)"]
        let services = KeyboardService.all()
        for service in services {
            let mapping = IOHIDServiceClientCopyProperty(service.client, KeyMapping.property)
            lines.append("service \(service.registryID) \(service.name) key=\(service.identity.key) builtIn=\(service.builtIn) mapping=\(mapping.map { "\($0)" } ?? "none")")
        }
        let names = Dictionary(services.map { ($0.registryID, $0.name) }, uniquingKeysWith: { a, _ in a })
        let start = ProcessInfo.processInfo.systemUptime
        let seen = Locked<[String]>([])
        func describe(_ place: String, _ type: CGEventType, _ event: CGEvent) -> String {
            let kind = type == .keyDown ? "down " : type == .keyUp ? "up   " : "flags"
            let sender = id(of: event)
            return String(format: "%7.3f %@ %@ code=%3lld flags=%08llx kbType=%3lld sender=%@ %@",
                          ProcessInfo.processInfo.systemUptime - start, place, kind,
                          event.getIntegerValueField(.keyboardEventKeycode), event.flags.rawValue,
                          event.getIntegerValueField(.keyboardEventKeyboardType),
                          sender.map { String($0) } ?? "none", sender.flatMap { names[$0] } ?? "")
        }
        let events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let hid = EventTap(name: "log-keys-hid", events: events, location: .cghidEventTap, listenOnly: true) { type, event in
            seen.update { $0.append(describe("hid    ", type, event)) }
            return Unmanaged.passUnretained(event)
        }
        let session = EventTap(name: "log-keys-session", events: events, listenOnly: true) { type, event in
            seen.update { $0.append(describe("session", type, event)) }
            return Unmanaged.passUnretained(event)
        }
        lines.append("hid tap: \(hid != nil), session tap: \(session != nil)")
        Thread.sleep(forTimeInterval: seconds)
        hid?.stop()
        session?.stop()
        try? (lines + seen.value).joined(separator: "\n").appending("\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
#endif
