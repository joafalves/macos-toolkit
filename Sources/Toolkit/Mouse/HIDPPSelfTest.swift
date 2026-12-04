#if TOOLKIT_DEV
import Foundation
import IOKit.hid

/// `--test-hidpp`: the HID++ channel and the buttons taken through it, on a
/// made-up mouse in place of IOKit's device, so it needs no mouse and touches
/// none. Its open can be made to fail as macOS's did on a wake
/// (`kIOReturnNotReady`), which freed the report buffer twice before 0.29.3.
/// Checks that a failed open undoes nothing it didn't do, that every close is
/// balanced and happens once, that the buttons come back by themselves once
/// the device is ready, and that arrivals and removals in any order leave
/// nothing open and no buffer behind.
enum HIDPPSelfTest {
    static func run() {
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print("\(ok ? "ok  " : "FAIL") \(what)")
            if !ok { failures += 1 }
        }
        func wait(_ seconds: TimeInterval, until done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return done()
        }
        let buffers = ReportBuffer.live.value

        // The channel alone, on this thread.
        print("channel")
        do {
            let mouse = FakeMouse()
            mouse.openResults = [kIOReturnNotReady]
            let result = HIDPPChannel.open(mouse)
            if case .failure(let e) = result { check(e.status == kIOReturnNotReady, "a refused open says why (0x\(String(UInt32(bitPattern: e.status), radix: 16)))") }
            else { check(false, "a refused open fails") }
        }
        do {
            let mouse = FakeMouse()
            mouse.openResults = [kIOReturnNotReady]
            _ = HIDPPChannel.open(mouse)
            check(mouse.calls == ["open"], "a refused open undoes nothing it didn't do: \(mouse.calls)")
            check(ReportBuffer.live.value == buffers, "and its buffer is freed once")
        }
        do {
            let mouse = FakeMouse()
            guard case .success(let channel) = HIDPPChannel.open(mouse) else { return check(false, "an open that's let through works") }
            check(channel.findIndex(), "the made-up mouse answers")
            check(channel.controls()?.count == 2, "its controls are read")
            channel.close()
            channel.close()
            check(mouse.teardown == ["unregister", "unschedule", "close"], "close undoes each step once, callback first: \(mouse.teardown)")
            if case .failure(.send(kIOReturnNotOpen)) = channel.request(feature: 0, function: 1) { check(true, "a closed channel sends nothing") }
            else { check(false, "a closed channel sends nothing") }
            let handed = mouse.handed
            mouse.notify([0x00FD])
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            check(mouse.dropped == 1 && mouse.handed == handed, "a report after close is dropped, not handed to the channel (\(mouse.dropped) dropped)")
            check(mouse.problems.isEmpty, "the device was used only while open: \(mouse.problems)")
        }
        do {
            let mouse = FakeMouse()
            _ = HIDPPChannel.open(mouse)   // let go at once: deinit alone closes it
            check(mouse.teardown == ["unregister", "unschedule", "close"], "a channel let go of closes itself: \(mouse.teardown)")
        }
        check(ReportBuffer.live.value == buffers, "every channel's buffer is freed")

        // The buttons, on their own thread.
        print("buttons")
        let buttons = HIDPPButtons()
        buttons.retryBase = 0.05
        buttons.retryLimit = 0.2
        let controls = Locked([String: [HIDPPChannel.Control]]())
        let presses = Locked([(UInt16, Bool)]())
        buttons.onControls = { controls.value = $0 }
        buttons.onPress = { _, cid, down in presses.value.append((cid, down)) }
        buttons.start(watching: false)
        let key = "test-mouse"
        buttons.set([key: [0x00FD]])
        func id(_ mouse: FakeMouse) -> HIDPPButtons.DeviceID { Unmanaged.passUnretained(mouse).toOpaque() }

        let first = FakeMouse()
        first.openResults = [kIOReturnNotReady, kIOReturnNotReady, kIOReturnNotReady]
        buttons.testAttach(id(first), key: key, first)
        check(wait(5) { first.diverted == [0x00FD] }, "not ready three times, then the button is taken by itself (\(first.opens) opens)")
        check(first.opens == 4 && first.closes == 0, "the refused opens closed nothing (\(first.opens) opens, \(first.closes) closes)")
        check(wait(2) { controls.value[key]?.count == 1 }, "its controls are published")
        first.notify([0x00FD]); first.notify([])
        check(wait(2) { presses.value.count == 2 }, "a press and a release come through")
        check(presses.value.first.map { $0 == (0x00FD, true) } ?? false && presses.value.last.map { $0 == (0x00FD, false) } ?? false, "as down, then up")

        buttons.testDetach(id(first))
        check(wait(2) { !first.isOpen && controls.value[key] == nil }, "removed: closed, and gone from the list")
        check(first.teardown == ["unregister", "unschedule", "close"], "closed once, callback first: \(first.teardown)")

        let again = FakeMouse()
        again.openResults = [kIOReturnNotReady]
        buttons.testAttach(id(again), key: key, again)
        check(wait(5) { again.diverted == [0x00FD] }, "reconnected: the button is taken again")
        buttons.testDetach(id(again))
        check(wait(2) { !again.isOpen }, "and let go of")

        let silent = FakeMouse()
        silent.silentPings = 1
        buttons.testAttach(id(silent), key: key, silent)
        check(wait(8) { silent.diverted == [0x00FD] }, "a mouse that doesn't answer at first is asked again")
        check(silent.opens == 1 && silent.closes == 0, "on the channel it has open, not opened again (\(silent.opens) opens, \(silent.closes) closes)")
        check(silent.problems.isEmpty, "registered once: \(silent.problems)")
        buttons.testDetach(id(silent))
        check(wait(2) { !silent.isOpen }, "and let go of")

        // Arrivals and removals in every order: removed while waiting to be
        // tried again, removed before it's set up, and left to come up.
        var rounds: [FakeMouse] = []
        for round in 0..<30 {
            let mouse = FakeMouse()
            rounds.append(mouse)
            switch round % 3 {
            case 0: mouse.openResults = Array(repeating: kIOReturnNotReady, count: 1000)
            case 1: break
            default: mouse.openResults = [kIOReturnNotReady, kIOReturnBusy]
            }
            buttons.testAttach(id(mouse), key: key, mouse)
            if round % 3 == 2 { _ = wait(5) { mouse.diverted == [0x00FD] } }
            if round % 3 == 0 { _ = wait(1) { mouse.opens >= 2 } }
            buttons.testDetach(id(mouse))
        }
        let settled = wait(5) { rounds.allSatisfy { !$0.isOpen } }
        let waitingOpens = rounds.enumerated().filter { $0.offset % 3 == 0 }.map(\.element.opens)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let laterOpens = rounds.enumerated().filter { $0.offset % 3 == 0 }.map(\.element.opens)
        check(settled, "30 arrivals and removals: every device closed")
        check(waitingOpens == laterOpens, "a device removed while waiting isn't tried again")
        check(rounds.allSatisfy { $0.opens - $0.failedOpens == $0.closes }, "every open that worked was closed once")
        check(rounds.allSatisfy { $0.problems.isEmpty }, "no device used while closed: \(rounds.flatMap(\.problems).prefix(3))")
        check(rounds.enumerated().filter { $0.offset % 3 == 2 }.allSatisfy { $0.element.wasDiverted }, "each one left to come up had its button taken")

        let last = FakeMouse()
        buttons.testAttach(id(last), key: key, last)
        check(wait(5) { last.diverted == [0x00FD] }, "one more, attached")
        let pending = FakeMouse()
        pending.openResults = Array(repeating: kIOReturnNotReady, count: 1000)
        buttons.testAttach(id(pending), key: "other-mouse", pending)
        _ = wait(1) { pending.opens >= 2 }
        buttons.stop()
        check(last.diverted.isEmpty && !last.isOpen, "stopping gives the button back and closes it")
        let pendingOpens = pending.opens
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        check(pending.opens == pendingOpens, "and nothing waiting is tried after")
        check(ReportBuffer.live.value == buffers, "every buffer freed (\(ReportBuffer.live.value - buffers) left)")

        print(failures == 0 ? "all passed" : "\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}

/// A HID++ 2.0 mouse connected directly, with REPROG_CONTROLS_V4 at feature
/// index 5: a DPI switch it lets us have, and a middle button macOS sees.
/// Records how it's used; called on the channel's thread, read on the test's.
private final class FakeMouse: HIDPPTransport {
    private let lock = NSLock()
    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// What each open answers, in turn; success once they run out.
    var openResults: [IOReturn] { get { locked { _openResults } } set { locked { _openResults = newValue } } }
    private var _openResults: [IOReturn] = []
    /// Rounds of pings it ignores, as a mouse still waking.
    var silentPings: Int { get { locked { _silentPings } } set { locked { _silentPings = newValue } } }
    private var _silentPings = 0

    private var _calls: [String] = []
    private var _open = false, _scheduled = false
    /// As IOKit keeps them: a set of callbacks, one per context, taken out by
    /// context alone. Ever registered: IOKit's own copy into the buffer stays
    /// until the device is released, so a device mustn't be registered twice.
    private var registrations: [UnsafeMutableRawPointer: IOHIDReportCallback] = [:]
    private var everRegistered = false
    private var _opens = 0, _failedOpens = 0, _closes = 0, _dropped = 0, _handed = 0
    private var _problems: [String] = []
    private var _diverted: Set<UInt16> = []
    private var _everDiverted = false
    private var buffer: UnsafeMutablePointer<UInt8>?
    private var runLoop: CFRunLoop?

    var calls: [String] { locked { _calls } }
    var teardown: [String] { locked { _calls.filter { ["unregister", "unschedule", "close"].contains($0) } } }
    var isOpen: Bool { locked { _open } }
    var opens: Int { locked { _opens } }
    var failedOpens: Int { locked { _failedOpens } }
    var closes: Int { locked { _closes } }
    var dropped: Int { locked { _dropped } }
    var handed: Int { locked { _handed } }
    var problems: [String] { locked { _problems } }
    var diverted: Set<UInt16> { locked { _diverted } }
    var wasDiverted: Bool { locked { _everDiverted } }

    func open() -> IOReturn {
        locked {
            _calls.append("open"); _opens += 1
            if _open { _problems.append("opened twice") }
            let result = _openResults.isEmpty ? kIOReturnSuccess : _openResults.removeFirst()
            if result == kIOReturnSuccess {
                _open = true
                // A device forgets its diverts when it's opened anew, as on a reconnection.
                _diverted = []
            } else { _failedOpens += 1 }
            return result
        }
    }

    func close() {
        locked {
            _calls.append("close"); _closes += 1
            if !_open { _problems.append("closed while not open") }
            if !registrations.isEmpty { _problems.append("closed with the callback still registered") }
            _open = false
        }
    }

    func registerInputReportCallback(_ buffer: UnsafeMutablePointer<UInt8>, _ length: Int, _ callback: IOHIDReportCallback?, _ context: UnsafeMutableRawPointer?) {
        locked {
            _calls.append(callback == nil ? "unregister" : "register")
            if !_open { _problems.append("callback changed while not open") }
            guard let context else { return _problems.append("no context, which IOKit matches by") }
            if let callback {
                if everRegistered { _problems.append("registered again on the same device") }
                everRegistered = true
                registrations[context] = callback
                self.buffer = buffer
            } else {
                if registrations.removeValue(forKey: context) == nil { _problems.append("unregistered a context never registered: nothing taken out") }
                if self.buffer != buffer { _problems.append("unregistered another buffer") }
            }
        }
    }

    func schedule(with runLoop: CFRunLoop) {
        locked { _calls.append("schedule"); if _scheduled { _problems.append("scheduled twice") }; _scheduled = true; self.runLoop = runLoop }
    }

    func unschedule(from runLoop: CFRunLoop) {
        locked { _calls.append("unschedule"); if !_scheduled { _problems.append("unscheduled while not scheduled") }; _scheduled = false }
    }

    func send(_ report: [UInt8]) -> IOReturn {
        let reply: [UInt8]? = locked {
            _calls.append("send")
            guard _open else { _problems.append("sent to while not open"); return nil }
            guard report.count >= 4, report[1] == 0xFF else { return nil }
            if report[2] == 0, report[3] >> 4 == 1, _silentPings > 0 { _silentPings -= 1; return nil }
            return answer(report)
        }
        if let reply { deliver(reply) }
        return locked { _open } ? kIOReturnSuccess : kIOReturnNotOpen
    }

    /// The diverted-buttons event, with the controls held now.
    func notify(_ held: [UInt16]) {
        var report: [UInt8] = [0x11, 0xFF, 5, 0x00]
        for cid in held.prefix(4) { report += [UInt8(cid >> 8), UInt8(cid & 0xFF)] }
        deliver(report + [UInt8](repeating: 0, count: 20 - report.count))
    }

    private func answer(_ r: [UInt8]) -> [UInt8] {
        let feature = r[2], function = r[3] >> 4
        var params = [UInt8](repeating: 0, count: 16)
        let controls: [(cid: UInt16, flags: UInt8)] = [(0x00FD, 0x30), (0x0052, 0x31)]
        switch (feature, function) {
        case (0, 0): params[0] = (r[4], r[5]) == (0x1B, 0x04) ? 5 : 0
        case (0, 1): params[0] = 4; params[1] = 2
        case (5, 0): params[0] = UInt8(controls.count)
        case (5, 1):
            let c = controls[Int(r[4]) % controls.count]
            params[0] = UInt8(c.cid >> 8); params[1] = UInt8(c.cid & 0xFF); params[2] = params[0]; params[3] = params[1]; params[4] = c.flags
        case (5, 2):
            let cid = UInt16(r[4]) << 8 | UInt16(r[5])
            params[0] = r[4]; params[1] = r[5]; params[2] = _diverted.contains(cid) ? 1 : 0
        case (5, 3):
            let cid = UInt16(r[4]) << 8 | UInt16(r[5])
            if r[6] & 0x02 != 0 {
                if r[6] & 0x01 != 0 { _diverted.insert(cid); _everDiverted = true } else { _diverted.remove(cid) }
            }
            params[0] = r[4]; params[1] = r[5]; params[2] = r[6]
        default:
            return [0x11, 0xFF, 0xFF, feature, r[3], 0x02] + [UInt8](repeating: 0, count: 14)
        }
        return Array(r[0..<4]) + params
    }

    /// As IOKit does: copied into the registered buffer and handed over on the
    /// scheduled run loop, only while the callback is registered.
    private func deliver(_ report: [UInt8]) {
        guard let runLoop = locked({ runLoop }) else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in
            let targets: [(IOHIDReportCallback, UnsafeMutableRawPointer)] = locked {
                guard _scheduled, buffer != nil, !registrations.isEmpty else { _dropped += 1; return [] }
                _handed += 1
                return registrations.map { ($0.value, $0.key) }
            }
            guard let buffer = locked({ buffer }), !targets.isEmpty else { return }
            for (i, b) in report.prefix(64).enumerated() { buffer[i] = b }
            for (callback, context) in targets { callback(context, kIOReturnSuccess, nil, kIOHIDReportTypeInput, 0x11, buffer, report.count) }
        }
        CFRunLoopWakeUp(runLoop)
    }
}
#endif
