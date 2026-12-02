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
    /// A keyboard someone types on: not the Mac's own, and not a mouse that
    /// also reports keys (for its extra buttons).
    let looksLikeKeyboard: Bool

    // The client must outlive the services copied from it.
    private static var client: IOHIDEventSystemClient?

    static func all() -> [KeyboardService] {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        self.client = client
        let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] ?? []
        return services.compactMap { service in
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)) != 0 else { return nil }
            func prop(_ key: String) -> Any? { IOHIDServiceClientCopyProperty(service, key as CFString) }
            let registryID = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value ?? 0
            let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(registryID))
            defer { IOObjectRelease(entry) }
            guard let identity = MouseIdentity(prop, entry: entry) else { return nil }
            let name = prop(kIOHIDProductKey) as? String ?? String(localized: "Keyboard")
            let builtIn = (prop(kIOHIDBuiltInKey) as? NSNumber)?.boolValue ?? false
            let pointing = IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0
                || IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Pointer)) != 0
            return KeyboardService(client: service, registryID: registryID, identity: identity, name: name, builtIn: builtIn,
                                   looksLikeKeyboard: !builtIn && (!pointing || HID.nameLooksLikeKeyboard(name)))
        }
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

    /// What the profile maps, key to key.
    static func pairs(for profile: KeyboardProfile) -> [UInt64: UInt64] {
        var pairs: [UInt64: UInt64] = [:]
        if profile.windows {
            // Ctrl where ⌘ is for shortcuts, the Windows key ⌃; Alt stays ⌥.
            pairs[leftControl] = leftGUI
            pairs[rightControl] = rightGUI
            pairs[leftGUI] = leftControl
            pairs[rightGUI] = rightControl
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
            let mapping = IOHIDServiceClientCopyProperty(service.client, "UserKeyMapping" as CFString)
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
