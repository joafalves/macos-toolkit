import Foundation
import IOKit.hid

/// A mouse's vendor channel for HID++ 2.0, the protocol some makers use for
/// what the mouse does by itself: buttons macOS never sees (a DPI switch), and
/// the reprogrammable controls that can be told to report to us instead.
/// Over Bluetooth LE the channel is a collection of its own on the mouse (vendor
/// page 0xFF43); through a receiver it is page 0xFF00, and the mouse is one of
/// the receiver's numbered devices.
final class HIDPPChannel {
    let transport: HIDPPTransport
    /// 0xFF for a mouse connected directly; 1...6 for one behind a receiver.
    private(set) var index: UInt8 = 0xFF
    private var replies: [[UInt8]] = []
    /// What the mouse sends of its own accord (software ID 0): a diverted
    /// control pressed or let go, on the channel's run loop.
    var onNotification: (([UInt8]) -> Void)?
    /// Where the device copies each input report. Its only owner is this
    /// channel, and it is let go of after `deinit`'s body, once `close` has
    /// unregistered the callback and unscheduled the device, so nothing can
    /// still write into it.
    private let buffer = ReportBuffer(capacity: 64)
    private let runLoop: CFRunLoop
    /// What setting up got through, so closing undoes only that, and once.
    private var opened = false, registered = false, scheduled = false
    /// A request is waiting for its reply on this thread, running the loop:
    /// what else the loop runs meanwhile must not start another (`HIDPPButtons.later`).
    static var waiting = 0
    private static let software: UInt8 = 0x0A
    private static let longReport: UInt8 = 0x11

    static let matching: [[String: Any]] = [
        [kIOHIDDeviceUsagePageKey: 0xFF43, kIOHIDDeviceUsageKey: 0x0202],
        [kIOHIDDeviceUsagePageKey: 0xFF00, kIOHIDDeviceUsageKey: 0x0002],
    ]

    private init(_ transport: HIDPPTransport, runLoop: CFRunLoop) {
        self.transport = transport
        self.runLoop = runLoop
    }

    /// Opens the device and listens to it on the current thread's run loop.
    /// A refusal is macOS's answer as it is: `kIOReturnNotReady` while the
    /// device is still coming up (as on a wake), which is worth trying again.
    static func open(_ transport: HIDPPTransport) -> Result<HIDPPChannel, OpenError> {
        let channel = HIDPPChannel(transport, runLoop: CFRunLoopGetCurrent())
        let status = transport.open()
        guard status == kIOReturnSuccess else { return .failure(OpenError(status: status)) }
        channel.opened = true
        transport.registerInputReportCallback(channel.buffer.pointer, channel.buffer.capacity, { context, _, _, _, reportID, report, length in
            guard let context else { return }
            var bytes = Array(UnsafeBufferPointer(start: report, count: length))
            // Some transports hand the report without its ID, some with it.
            if bytes.first != UInt8(truncatingIfNeeded: reportID) { bytes.insert(UInt8(truncatingIfNeeded: reportID), at: 0) }
            let channel = Unmanaged<HIDPPChannel>.fromOpaque(context).takeUnretainedValue()
            if bytes.count >= 4, bytes[2] != 0xFF, bytes[3] & 0x0F == 0 { channel.onNotification?(bytes) } else { channel.replies.append(bytes) }
        }, Unmanaged.passUnretained(channel).toOpaque())
        channel.registered = true
        transport.schedule(with: channel.runLoop)
        channel.scheduled = true
        return .success(channel)
    }

    /// Stops listening and closes the device, undoing only what `open` did,
    /// in reverse: the callback first, so no report reaches a channel or a
    /// buffer on its way out. Safe to call again, and from `deinit`. On the
    /// channel's own thread, where the callback runs.
    ///
    /// IOKit keeps a device's report callbacks in a set and takes one out by
    /// its context alone, so it's unregistered with the same context. Its
    /// low-level copy into the buffer isn't undone by anything but releasing
    /// the device: a device is opened again only after an open that failed,
    /// never after one that registered (`HIDPPButtons` keeps the channel).
    func close() {
        if registered { transport.registerInputReportCallback(buffer.pointer, buffer.capacity, nil, Unmanaged.passUnretained(self).toOpaque()); registered = false }
        if scheduled { transport.unschedule(from: runLoop); scheduled = false }
        if opened { transport.close(); opened = false }
        onNotification = nil
    }

    var isOpen: Bool { opened }

    deinit { close() }

    enum Failure: Error { case send(IOReturn), refused(UInt8), timeout }
    struct OpenError: Error { let status: IOReturn }

    /// One request and its reply's parameters, waiting on this run loop.
    func request(feature: UInt8, function: UInt8, _ params: [UInt8] = [], timeout: TimeInterval = 1) -> Result<[UInt8], Failure> {
        var message = [UInt8](repeating: 0, count: 20)
        message[0] = Self.longReport; message[1] = index; message[2] = feature; message[3] = (function << 4) | Self.software
        for (i, p) in params.prefix(16).enumerated() { message[4 + i] = p }
        replies.removeAll()
        guard opened else { return .failure(.send(kIOReturnNotOpen)) }
        let sent = transport.send(message)
        guard sent == kIOReturnSuccess else { return .failure(.send(sent)) }
        let end = Date().addingTimeInterval(timeout)
        Self.waiting += 1
        defer { Self.waiting -= 1 }
        while Date() < end {
            CFRunLoopRunInMode(.defaultMode, 0.01, true)
            for r in replies where r.count >= 6 && r[1] == index {
                if r[2] == feature && r[3] == message[3] { return .success(Array(r[4...])) }
                if r[2] == 0xFF && r[3] == feature && r[4] == message[3] { return .failure(.refused(r[5])) }
            }
        }
        return .failure(.timeout)
    }

    /// Finds which device index answers: the mouse itself, or its slot on a receiver.
    func findIndex() -> Bool {
        for i: UInt8 in [0xFF, 1, 2, 3, 4, 5, 6] {
            index = i
            if case .success = request(feature: 0, function: 1, timeout: 0.4) { return true }
        }
        return false
    }

    /// Where a feature sits on this mouse, from the root feature; nil if it has none.
    func featureIndex(_ id: UInt16) -> UInt8? {
        guard case .success(let p) = request(feature: 0, function: 0, [UInt8(id >> 8), UInt8(id & 0xFF)]), p[0] != 0 else { return nil }
        return p[0]
    }

    /// A reprogrammable control (REPROG_CONTROLS_V4, 0x1B04).
    struct Control: Equatable {
        let cid: UInt16
        let task: UInt16
        let flags: UInt8
        let position: UInt8
        let group: UInt8
        /// How it reports now: bit 0 diverted, bit 2 diverted persistently.
        var reporting: UInt8?
        var divertable: Bool { flags & 0x20 != 0 }
        var mouseButton: Bool { flags & 0x01 != 0 }
        /// No button of its own: one the mouse makes up, for gestures.
        var virtual: Bool { flags & 0x80 != 0 }
        /// The buttons macOS sees anyway, by number: taken there, not here.
        var seenByMacOS: Bool { [0x0050, 0x0051, 0x0052, 0x0053, 0x0056].contains(cid) }
        /// A real button the mouse keeps to itself and lets us have.
        var offered: Bool { divertable && !virtual && !seenByMacOS }
        var diverted: Bool { (reporting ?? 0) & 0x01 != 0 }
    }

    static let reprogControls: UInt16 = 0x1B04

    func controls() -> [Control]? {
        guard let feature = featureIndex(Self.reprogControls),
              case .success(let count) = request(feature: feature, function: 0) else { return nil }
        return (0..<count[0]).compactMap { i in
            guard case .success(let p) = request(feature: feature, function: 1, [i]) else { return nil }
            var c = Control(cid: UInt16(p[0]) << 8 | UInt16(p[1]), task: UInt16(p[2]) << 8 | UInt16(p[3]), flags: p[4], position: p[5], group: p[6])
            if case .success(let r) = request(feature: feature, function: 2, [p[0], p[1]]) { c.reporting = r[2] }
            return c
        }
    }

    /// Reports the control to us (`divert`) or lets the mouse do its own thing
    /// with it again. Not persistent: the mouse forgets it when it disconnects.
    @discardableResult
    func setDiverted(_ cid: UInt16, _ divert: Bool, feature: UInt8) -> Bool {
        // Bit 0 divert, bit 1 "divert is valid": the other settings stay as they are.
        if case .success = request(feature: feature, function: 3, [UInt8(cid >> 8), UInt8(cid & 0xFF), divert ? 0x03 : 0x02]) { return true }
        return false
    }

    /// Names for the control IDs this protocol has made common, for a readable list.
    static let controlNames: [UInt16: String] = [
        0x0050: "left button", 0x0051: "right button", 0x0052: "middle button", 0x0053: "back", 0x0056: "forward",
        0x00C3: "gesture button", 0x00C4: "smart shift", 0x00D7: "virtual gesture", 0x00FD: "DPI switch",
    ]
}

/// A report buffer with one owner: allocated with it and freed once, by ARC,
/// when it goes. Never freed by hand.
final class ReportBuffer {
    let pointer: UnsafeMutablePointer<UInt8>
    let capacity: Int
    #if TOOLKIT_DEV
    /// How many exist, for `--test-hidpp`.
    static let live = Locked(0)
    #endif

    init(capacity: Int) {
        self.capacity = capacity
        pointer = .allocate(capacity: capacity)
        pointer.initialize(repeating: 0, count: capacity)
        #if TOOLKIT_DEV
        Self.live.value += 1
        #endif
    }

    deinit {
        pointer.deallocate()
        #if TOOLKIT_DEV
        Self.live.value -= 1
        #endif
    }
}

/// What a channel needs of a device: IOKit's calls, behind a protocol so
/// `--test-hidpp` can stand a made-up mouse in for a real one.
protocol HIDPPTransport: AnyObject {
    func open() -> IOReturn
    func close()
    /// A nil callback unregisters the one registered with that context.
    func registerInputReportCallback(_ buffer: UnsafeMutablePointer<UInt8>, _ length: Int, _ callback: IOHIDReportCallback?, _ context: UnsafeMutableRawPointer?)
    func schedule(with runLoop: CFRunLoop)
    func unschedule(from runLoop: CFRunLoop)
    /// A long HID++ report, its ID first.
    func send(_ report: [UInt8]) -> IOReturn
}

final class IOHIDDeviceTransport: HIDPPTransport {
    let device: IOHIDDevice
    init(_ device: IOHIDDevice) { self.device = device }

    func open() -> IOReturn { IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
    func close() { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
    func registerInputReportCallback(_ buffer: UnsafeMutablePointer<UInt8>, _ length: Int, _ callback: IOHIDReportCallback?, _ context: UnsafeMutableRawPointer?) {
        IOHIDDeviceRegisterInputReportCallback(device, buffer, length, callback, context)
    }
    func schedule(with runLoop: CFRunLoop) { IOHIDDeviceScheduleWithRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue) }
    func unschedule(from runLoop: CFRunLoop) { IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue) }
    func send(_ report: [UInt8]) -> IOReturn {
        IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(report[0]), report, report.count)
    }
}

#if TOOLKIT_DEV
extension HIDPPChannel {
    /// `--list-mouse-controls [file]`: every mouse's HID++ features and controls,
    /// asked without changing anything. Run the app bundle with `open -n`, so
    /// macOS lets it open the mouse.
    static func dumpControls(to path: String?) {
        var out = ""
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        if devices.isEmpty { out += "no HID++ channel on any connected device\n" }
        for device in devices {
            let name = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "?"
            let transport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String ?? "?"
            out += "\(name) [\(transport)]\n"
            let channel: HIDPPChannel
            switch HIDPPChannel.open(IOHIDDeviceTransport(device)) {
            case .success(let c): channel = c
            case .failure(let e): out += String(format: "  could not open it: 0x%08X (Input Monitoring, which comes with Accessibility?)\n", UInt32(bitPattern: e.status)); continue
            }
            guard channel.findIndex() else { out += "  no HID++ 2.0 reply\n"; continue }
            out += String(format: "  device index 0x%02X\n", channel.index)
            if let fs = channel.featureIndex(0x0001), case .success(let n) = channel.request(feature: fs, function: 0) {
                let ids = (1...max(1, Int(n[0]))).compactMap { i -> String? in
                    guard case .success(let p) = channel.request(feature: fs, function: 1, [UInt8(i)]) else { return nil }
                    return String(format: "%02X%02X", p[0], p[1])
                }
                out += "  features: \(ids.joined(separator: " "))\n"
            }
            if let dpi = channel.featureIndex(0x2201), case .success(let p) = channel.request(feature: dpi, function: 2, [0]) {
                out += "  DPI now \(Int(p[1]) << 8 | Int(p[2])), default \(Int(p[3]) << 8 | Int(p[4]))\n"
            }
            guard let controls = channel.controls() else { out += "  no reprogrammable controls (0x1B04)\n"; continue }
            for c in controls {
                var flags: [String] = []
                for (bit, label) in [(0x01, "mouse"), (0x02, "fkey"), (0x04, "hotkey"), (0x08, "fntoggle"), (0x10, "reprogrammable"), (0x20, "divertable"), (0x40, "persistently-divertable"), (0x80, "virtual")] where Int(c.flags) & bit != 0 { flags.append(label) }
                let reporting = c.reporting.map { String(format: "reporting 0x%02X", $0) } ?? "reporting ?"
                out += String(format: "  cid 0x%04X task 0x%04X pos %d group %d  %@ [%@] %@\n", c.cid, c.task, c.position, c.group, controlNames[c.cid] ?? "", flags.joined(separator: " "), reporting)
            }
        }
        if let path { try? out.write(toFile: path, atomically: true, encoding: .utf8) }
        print(out, terminator: "")
    }
}
#endif
