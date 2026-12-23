// cat OldPad/PinchMonitor.swift Tests/PinchTest.swift | xcrun swift -swift-version 5 -module-cache-path "$TMPDIR/OldPadModuleCache" -
// Compile as one source file to access private helpers. Never start the device listener.
import AppKit

private func frame(_ radius: Float, center: Float = 0.5, count: Int32 = 4,
                   firstState: Int32 = 4, reversed: Bool = false,
                   changedID: Bool = false) -> PinchFrame? {
    var contacts = [UInt8](repeating: 0, count: 96 * Int(count))
    return contacts.withUnsafeMutableBytes { buffer in
        for i in 0..<Int(count) {
            let j = reversed ? Int(count) - 1 - i : i
            let x = center + (j == 4 ? radius * 1.5 : (j & 1 == 0 ? -radius : radius))
            let y = 0.5 + (j == 4 ? 0 : (j & 2 == 0 ? -radius : radius))
            let id = Int32(j + 1) + (changedID && j == 0 ? 10 : 0)
            let state = j == 0 ? firstState : 4
            buffer.storeBytes(of: id, toByteOffset: 96 * i + 16, as: Int32.self)
            buffer.storeBytes(of: state, toByteOffset: 96 * i + 20, as: Int32.self)
            buffer.storeBytes(of: x, toByteOffset: 96 * i + 32, as: Float.self)
            buffer.storeBytes(of: y, toByteOffset: 96 * i + 36, as: Float.self)
        }
        return PinchFrame(buffer.baseAddress, count: count)
    }
}

private func checkDragContacts() {
    let relay = ContactRelay()
    var bytes = [UInt8](repeating: 0, count: 96 * 5)
    bytes.withUnsafeMutableBytes { raw in
        let device = UnsafeRawPointer(raw.baseAddress!)
        relay.set(device) { _, _ in }
        func send(_ states: [Int32]) {
            for (i, state) in states.enumerated() {
                raw.storeBytes(of: state, toByteOffset: 96 * i + 20, as: Int32.self)
            }
            relay.receive(device, device, Int32(states.count))
        }
        send([3, 4, 4])
        precondition(relay.activeContact == nil, "Ignore contacts with panel hidden")
        relay.setDragDetection(true)
        send([4, 4])
        precondition(relay.activeContact == nil)
        send([3, 4, 4])
        precondition(relay.activeContact?.isRecent == true)
        let first = relay.activeContact!
        send([4, 4, 4])
        precondition(relay.activeContact?.began == first.began, "Movement must not restart the hold")
        send([4, 4, 5])
        precondition(relay.activeContact == nil, "A lifting third finger is not active")
        send([5, 4, 4, 4])
        precondition(relay.activeContact?.isRecent == true)
        precondition(relay.activeContact!.began > first.began, "Re-touch starts a new hold")
        send([])
        precondition(relay.activeContact == nil, "All fingers lifted together")
        send([4, 4, 4, 4])
        precondition(relay.activeContact == nil, "Pinch must not arm icon dragging")
        send([4, 4, 4, 4, 4])
        precondition(relay.activeContact == nil, "Five fingers must not arm icon dragging")
        send([4, 4, 4, 77])
        precondition(relay.activeContact == nil)
        send([4, 3, 4])
        Thread.sleep(forTimeInterval: 0.15)
        precondition(relay.activeContact?.isRecent == false, "A quiet hold can continue but cannot start a new drag")
        send([4, 4, 4])
        relay.setDragDetection(false)
        precondition(relay.activeContact == nil)
        relay.setDragDetection(true)
        send([4, 4, 4])
        relay.set(device, receiver: nil)
        precondition(relay.activeContact == nil, "Forget disconnected devices")
    }
}

private func checkGeometry() {
    precondition(PinchFrame(nil, count: 4) == nil)
    precondition(frame(0.2, count: 3) == nil)
    precondition(frame(0.2, count: 6) == nil)
    precondition(frame(0.2, count: 5, firstState: 5)?.activeCount == 4)
    precondition(frame(0.2, count: 6, firstState: 5)?.activeCount == 5)
    let five = frame(0.2, count: 5, firstState: 3)!
    precondition(five.activeCount == 5 && five.fingers == frame(0.2, count: 5, reversed: true)!.fingers)
    precondition(abs(five.center.x - 0.56) < 1e-6 && abs(five.center.y - 0.325) < 1e-6)
    precondition(abs(five.radius - sqrt(1.498) * 0.2) < 1e-6)
    precondition(frame(.nan) == nil)
    for state: Int32 in [0, 5, 77] {
        precondition(frame(0.2, firstState: state) == nil)
    }
    let initial = frame(0.2, firstState: 3)!
    precondition(initial.fingers == frame(0.2, reversed: true)!.fingers)
    precondition(initial.fingers != frame(0.2, changedID: true)!.fingers)

    var pinch = PinchStroke(initial: initial, wasVisible: false)
    precondition(pinch.advance(frame(0.199)!) == nil)
    precondition(pinch.advance(frame(0.22)!) == nil)
    let early = pinch.advance(frame(0.18)!)!
    precondition(early > 0 && early < 0.36 && !pinch.destination)
    let later = pinch.advance(frame(0.145)!)!
    precondition(later > early && pinch.destination)
    precondition(pinch.advance(frame(0.11)!) == 1 && pinch.destination)
    precondition(pinch.advance(frame(0.202)!) == 0 && !pinch.destination)

    var spread = PinchStroke(initial: frame(0.1)!, wasVisible: true)
    precondition(spread.advance(frame(0.07)!) == nil)
    precondition(spread.advance(frame(0.12)!)! > 0.64 && spread.destination)
    precondition(spread.advance(frame(0.17)!) == 0 && !spread.destination)
    precondition(spread.advance(frame(0.1)!) == 1 && spread.destination)

    var swipe = PinchStroke(initial: initial, wasVisible: false)
    precondition(swipe.advance(frame(0.2, center: 0.55)!) == nil && swipe.rejected)
    precondition(swipe.advance(frame(0.12, center: 0.58)!) == nil)
    for direction: Float in [-1, 1] {
        var desktopSwipe = PinchStroke(initial: initial, wasVisible: true)
        precondition(desktopSwipe.advance(frame(0.2, center: 0.5 + direction * 0.05)!) == nil)
        precondition(desktopSwipe.rejected && desktopSwipe.advance(frame(0.24, center: 0.5 + direction * 0.1)!) == nil)
    }
    var fiveSwipe = PinchStroke(initial: five, wasVisible: false)
    precondition(fiveSwipe.advance(frame(0.2, center: 0.56, count: 5)!) == nil && fiveSwipe.rejected)
}

private extension PinchMonitor {
    func checkModes() {
        var visible = false
        var ends: [Bool] = []
        var progress: [CGFloat] = []
        isPresented = { visible }
        onProgress = { progress.append($0) }
        onEnd = { visible = $0; ends.append($0) }
        let wide4 = frame(0.2)!
        let narrow4 = frame(0.11)!
        let wide5 = frame(0.2, count: 5)!
        let narrow5 = frame(0.11, count: 5)!
        func gesture(_ frames: PinchFrame...) {
            for sample in frames { consume(1, sample) }
            consume(1, nil)
        }

        consume(1, wide4)
        consume(1, narrow4)
        cancelUntilLift()
        gesture(wide4, narrow4)
        precondition(ends == [false] && progress == [1], "Focus loss cancels once and ignores contacts until lift")
        ends.removeAll()
        progress.removeAll()

        gesture(wide4, wide5, narrow5, narrow4, wide4)
        precondition(ends == [true] && progress == [1], "Five fingers open once despite staggered contact")
        gesture(narrow5, wide5, narrow5)
        precondition(ends.last == true && progress.suffix(2) == [0, 1], "Reversing a five-finger spread cancels")
        gesture(narrow5, wide5)
        precondition(ends == [true, true, false], "Five fingers spread to close by default")
        ends.removeAll()
        progress.removeAll()

        setEnabledFingers(four: true, five: false)
        gesture(wide5, narrow5, wide4, narrow4)
        gesture(wide4, wide5, narrow5, wide4, narrow4)
        precondition(ends.isEmpty && progress.isEmpty, "Disabled five-finger gestures cannot trigger four on lift")
        gesture(wide4, narrow4)
        precondition(ends == [true], "Four remains enabled")
        setEnabledFingers(four: false, five: true)
        gesture(narrow4, wide4)
        precondition(ends == [true] && progress == [1], "Four disabled independently")
        gesture(narrow4, narrow5, wide5, wide4, narrow4)
        precondition(ends == [true, false], "Five can start after four disabled contacts")
        setEnabledFingers(four: false, five: false)
        gesture(wide4, narrow4)
        gesture(wide5, narrow5)
        precondition(ends == [true, false] && progress == [1, 0])

        setEnabledFingers(four: true, five: true)
        consume(1, wide4)
        consume(1, frame(0.18))
        let beforeJoin = progress.last!
        consume(1, wide5)
        consume(1, wide5)
        precondition(progress.last == beforeJoin, "A fifth finger does not jump the animation")
        consume(1, narrow5)
        setEnabledFingers(four: true, five: false)
        gesture(wide4, narrow4)
        precondition(ends == [true, false, false] && progress.last == 1, "Disabling a live gesture rolls back once")
        gesture(wide4, narrow4)
        precondition(ends.last == true, "A new gesture works after lift")
    }

    func checkLifecycle() {
        var visible = false
        var ends: [Bool] = []
        var progress: [CGFloat] = []
        isPresented = { visible }
        onProgress = { progress.append($0) }
        onEnd = { visible = $0; ends.append($0) }
        let wide = frame(0.2)!
        let narrow = frame(0.11)!

        consume(1, wide)
        consume(2, narrow)
        consume(2, nil)
        precondition(ends.isEmpty && progress.isEmpty, "Ignore other devices mid-gesture")
        consume(1, narrow)
        precondition(progress == [1] && ends.isEmpty)
        consume(1, nil)
        consume(1, nil)
        precondition(ends == [true], "Complete once per gesture")

        consume(1, narrow)
        consume(1, wide)
        consume(1, narrow)
        consume(1, nil)
        precondition(ends == [true, true] && progress == [1, 0, 1], "Reverse to cancel")
        consume(1, narrow)
        consume(1, wide)
        consume(1, frame(0.2, changedID: true))
        consume(1, nil)
        precondition(ends == [true, true, true], "Cancel if a finger is replaced")
        consume(1, narrow)
        consume(1, wide)
        consume(1, nil)
        precondition(ends == [true, true, true, false], "Spread closes the grid")

        consume(2, wide)
        consume(2, narrow)
        sleeping(Notification(name: NSWorkspace.willSleepNotification))
        precondition(ends == [true, true, true, false, false], "Cancel on sleep")
        consume(2, wide)
        consume(2, narrow)
        let deadline = Date(timeIntervalSinceNow: 3)
        while ends.count == 5 && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        }
        precondition(ends == [true, true, true, false, false, false], "Recover from missing lift-off")
    }
}

checkDragContacts()
checkGeometry()
MainActor.assumeIsolated {
    let monitor = PinchMonitor()
    withExtendedLifetime(monitor) {
        monitor.checkLifecycle()
        monitor.checkModes()
    }
}
print("Pinch tests passed")
