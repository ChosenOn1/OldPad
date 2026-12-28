import AppKit
import Carbon.HIToolbox

@main @MainActor
struct LauncherHotKeyTest {
    static func checkDoubleOption() {
        let left = kVK_Option, right = kVK_RightOption
        var taps = OptionDoubleTap()
        func tap(_ code: Int, _ time: TimeInterval, hold: TimeInterval = 0.06,
                 activity: UInt32 = 0, endActivity: UInt32? = nil, mouseDown: Bool = false) -> Bool {
            precondition(!taps.update(code: code, flags: .option, time: time,
                                      activity: activity, mouseDown: mouseDown))
            return taps.update(code: code, flags: [], time: time + hold,
                               activity: endActivity ?? activity)
        }

        precondition(!tap(left, 1) && tap(left, 1.17) && !tap(left, 1.31), "only fire on second release")
        precondition(!tap(right, 2) && tap(right, 2.35), "right Option and a 290 ms gap")
        precondition(!tap(left, 3) && !tap(right, 3.16), "cannot mix sides")
        precondition(!tap(left, 4) && !tap(left, 4.37), "310 ms gap")
        precondition(!tap(left, 5, hold: 0.25) && !tap(left, 5.35), "held first press")
        precondition(!tap(left, 6) && !tap(left, 6.16, hold: 0.25), "held second press")
        precondition(!tap(left, 7, endActivity: 1) && !tap(left, 7.16, activity: 1), "first chord")
        precondition(!tap(left, 8) && !tap(left, 8.16, activity: 1), "input between taps")
        precondition(!tap(left, 9) && !tap(left, 9.16, endActivity: 1), "second chord")
        precondition(!tap(left, 10) && !tap(left, 10.16, mouseDown: true), "drag in progress")
        precondition(!tap(left, 11))
        precondition(!taps.update(code: kVK_Shift, flags: .shift, time: 11.08, activity: 0))
        precondition(!taps.update(code: kVK_Shift, flags: [], time: 11.11, activity: 0))
        precondition(!tap(left, 11.18), "other modifiers interrupt a pair")
        precondition(!tap(left, 12))
        precondition(!taps.update(code: left, flags: [.option, .command], time: 12.16, activity: 0))
        precondition(!taps.update(code: left, flags: .command, time: 12.21, activity: 0))
        precondition(!taps.update(code: left, flags: .option, time: 13, activity: 0))
        precondition(!taps.update(code: right, flags: .option, time: 13.03, activity: 0))
        precondition(!taps.update(code: left, flags: .option, time: 13.06, activity: 0))
        precondition(!taps.update(code: right, flags: [], time: 13.1, activity: 0))
        precondition(!tap(right, 13.23), "holding both Option keys does not count as a tap")
    }

    static func main() {
        checkDoubleOption()
        let name = "OldPad.HotKeyTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        func key(_ code: Int, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: repeatKey, keyCode: UInt16(code))!
        }
        let custom = key(kVK_ANSI_K, [.control, .shift, .option])
        let chord = LauncherChord(event: custom)!
        precondition(chord.modifiers == controlKey | shiftKey | optionKey && !chord.label.contains("?"))
        precondition(LauncherChord(event: key(kVK_F4))?.label == "F4")
        precondition(LauncherChord(event: key(kVK_Space, [.option, .capsLock])) == .fallback)
        precondition(LauncherChord(event: key(kVK_ANSI_Q, .command)) == nil)
        precondition(LauncherChord(event: key(kVK_ANSI_L, .command)) == nil)
        precondition(LauncherChord(event: key(kVK_Space, .shift)) == nil)
        precondition(LauncherChord(code: -1, modifiers: cmdKey) == nil)
        precondition(LauncherChord(code: kVK_F1, modifiers: -1) == nil)

        var busy = Set<UInt32>()
        var bound = Set<UInt32>()
        var canObserve = true
        var observer: ((NSEvent) -> Void)?
        var changes = 0
        func create() -> LauncherHotKey {
            let model = LauncherHotKey(defaults: defaults, observe: { handler in
                guard canObserve else { return nil }
                precondition(observer == nil)
                observer = handler
                return { precondition(observer != nil); observer = nil }
            }, register: { candidate in
                guard !busy.contains(candidate.id) else { return nil }
                precondition(bound.insert(candidate.id).inserted)
                return { precondition(bound.remove(candidate.id) != nil) }
            })
            model.didChange = { changes += 1 }
            return model
        }

        let first = create()
        first.start()
        precondition(first.active == .doubleOption && observer != nil && !first.capture(custom))
        first.begin()
        precondition(first.capture(key(kVK_ANSI_K)) && first.recording && first.message != nil)
        precondition(first.capture(key(kVK_F4, repeatKey: true)) && first.recording)
        busy = [chord.id]
        precondition(first.capture(custom) && first.recording && first.message != nil)
        precondition(bound.isEmpty && observer != nil && changes == 1)
        precondition(first.capture(key(kVK_Escape)) && !first.recording && first.active == .doubleOption)
        busy = []
        first.begin()
        precondition(first.capture(custom) && !first.recording && first.active == .chord(chord))
        precondition(bound == [chord.id] && changes == 2 && observer == nil)
        first.begin()
        precondition(first.capture(custom) && changes == 2)
        canObserve = false
        busy = [LauncherChord.fallback.id, LauncherChord.alternate.id]
        first.reset()
        precondition(first.active == .chord(chord) && first.message != nil)
        first.stop()
        precondition(bound.isEmpty)

        canObserve = true
        busy = [chord.id]
        let conflict = create()
        conflict.start()
        precondition(conflict.active == .doubleOption && conflict.message != nil)
        conflict.stop()
        precondition(observer == nil)

        canObserve = false
        let second = create()
        busy = [chord.id, LauncherChord.fallback.id]
        second.start()
        precondition(second.active == .chord(.alternate) && second.message != nil)
        let fallback = second.message
        second.begin()
        precondition(second.capture(key(kVK_ANSI_K)) && second.message != fallback)
        second.cancel()
        precondition(second.message == fallback)
        second.stop()
        busy = []
        canObserve = true
        let third = create()
        third.start()
        precondition(third.active == .chord(chord) && observer == nil, "keep saved preference across conflicts")
        third.reset()
        precondition(third.active == .doubleOption && observer != nil && bound.isEmpty)
        third.stop()

        canObserve = false
        let unavailable = create()
        unavailable.start()
        precondition(unavailable.active == .chord(.fallback) && unavailable.message != nil)
        unavailable.stop()
        let fourth = create()
        busy = [LauncherChord.fallback.id, LauncherChord.alternate.id]
        fourth.start()
        precondition(fourth.active == nil && fourth.message != nil)
        fourth.begin()
        precondition(fourth.capture(custom) && fourth.active == .chord(chord))
        fourth.stop()

        // Older releases stored a recorded Option-Space exactly like any custom chord.
        canObserve = true
        busy = []
        defaults.set(Int(LauncherChord.fallback.id), forKey: "OldPad.LauncherHotKey")
        let legacy = create()
        legacy.start()
        precondition(legacy.active == .chord(.fallback) && observer == nil)
        legacy.reset()
        legacy.stop()
        precondition(defaults.object(forKey: "OldPad.LauncherHotKey") == nil)
        let blocked = create()
        blocked.start(handlerAvailable: false)
        blocked.begin()
        blocked.reset()
        precondition(!blocked.recording && !blocked.available && blocked.active == .doubleOption && bound.isEmpty)
        blocked.stop()
        precondition(observer == nil)

        // Drive the installed handler directly, without posting events to other apps.
        let live = create()
        var triggered = 0
        live.onDoubleOption = { triggered += 1 }
        live.start()
        func flags(_ code: Int, _ flags: NSEvent.ModifierFlags, age: TimeInterval) {
            let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime - age, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
            observer?(event)
        }
        func pair(age: TimeInterval = 0) {
            flags(kVK_Option, .option, age: age + 0.12)
            flags(kVK_Option, [], age: age + 0.09)
            flags(kVK_Option, .option, age: age + 0.04)
            flags(kVK_Option, [], age: age)
        }
        func settle() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08)) }
        pair(age: 1)
        settle()
        precondition(triggered == 0, "stale transitions are ignored")
        pair()
        flags(kVK_Command, .command, age: 0)
        settle()
        precondition(triggered == 0, "a new modifier cancels pending activation")
        live.begin()
        pair()
        settle()
        precondition(!live.recording && triggered == 0, "active gesture cancels recording")
        pair()
        settle()
        precondition(triggered == 1)
        live.reset()
        pair()
        live.stop()
        settle()
        precondition(triggered == 1 && observer == nil, "stop invalidates pending activation")
        print("Double Option, shortcut recording, conflicts, migration, reset, restart and cleanup passed")
    }
}
