import AppKit
import Carbon.HIToolbox

@main @MainActor
struct LauncherHotKeyTest {
    static func main() {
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
        precondition(LauncherChord(event: key(kVK_Space, [.option, .capsLock])) == .primary)
        precondition(LauncherChord(event: key(kVK_ANSI_Q, .command)) == nil)
        precondition(LauncherChord(event: key(kVK_ANSI_L, .command)) == nil)
        precondition(LauncherChord(event: key(kVK_Space, .shift)) == nil)
        precondition(LauncherChord(code: -1, modifiers: cmdKey) == nil)
        precondition(LauncherChord(code: kVK_F1, modifiers: -1) == nil)

        var busy = Set<UInt32>()
        var bound = Set<UInt32>()
        var changes = 0
        func create() -> LauncherHotKey {
            let model = LauncherHotKey(defaults: defaults) { candidate in
                guard !busy.contains(candidate.id) else { return nil }
                precondition(bound.insert(candidate.id).inserted)
                return { precondition(bound.remove(candidate.id) != nil) }
            }
            model.didChange = { changes += 1 }
            return model
        }

        let first = create()
        first.start()
        precondition(first.active == .primary && !first.capture(custom))
        first.begin()
        precondition(first.capture(key(kVK_ANSI_K)) && first.recording && first.message != nil)
        precondition(first.capture(key(kVK_F4, repeatKey: true)) && first.recording)
        busy = [chord.id]
        precondition(first.capture(custom) && first.recording && first.message != nil)
        precondition(bound == [LauncherChord.primary.id] && changes == 1)
        precondition(first.capture(key(kVK_Escape)) && !first.recording && first.active == .primary)
        busy = []
        first.begin()
        precondition(first.capture(custom) && !first.recording && first.active == chord)
        precondition(bound == [chord.id] && changes == 2)
        first.begin()
        precondition(first.capture(custom) && changes == 2)
        busy = [LauncherChord.primary.id, LauncherChord.secondary.id]
        first.reset()
        precondition(first.active == chord && first.message != nil)
        first.stop()
        precondition(bound.isEmpty)

        let second = create()
        busy = [chord.id, LauncherChord.primary.id]
        second.start()
        precondition(second.active == .secondary && second.message != nil)
        let fallback = second.message
        second.begin()
        precondition(second.capture(key(kVK_ANSI_K)) && second.message != fallback)
        second.cancel()
        precondition(second.message == fallback)
        second.stop()
        busy = []
        let third = create()
        third.start()
        precondition(third.active == chord, "temporary conflict must preserve the preference")
        third.reset()
        precondition(third.active == .primary && bound == [LauncherChord.primary.id])
        third.stop()
        let fourth = create()
        busy = [LauncherChord.primary.id, LauncherChord.secondary.id]
        fourth.start()
        precondition(fourth.active == nil && fourth.message != nil)
        fourth.begin()
        precondition(fourth.capture(custom) && fourth.active == chord)
        fourth.stop()
        let blocked = create()
        blocked.start(handlerAvailable: false)
        blocked.begin()
        blocked.reset()
        precondition(!blocked.recording && !blocked.available && bound.isEmpty)
        print("Launcher shortcut recording, conflicts, reset, restart and cleanup passed")
    }
}
