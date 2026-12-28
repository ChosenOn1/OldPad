import Carbon.HIToolbox
import SwiftUI

/// Store the physical key and the Carbon modifier bits used for registration.
/// The low byte is free in all four supported modifier masks.
struct LauncherChord: Equatable {
    static let fallback = LauncherChord(code: kVK_Space, modifiers: optionKey)!
    static let alternate = LauncherChord(code: kVK_Space, modifiers: controlKey | optionKey)!
    static let mask = cmdKey | optionKey | controlKey | shiftKey
    let code: Int
    let modifiers: Int
    var id: UInt32 { UInt32(code | modifiers) }

    private static let special: [Int: String] = [
        kVK_Space: "空格", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Return: "↩",
        kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down"
    ]
    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    init?(code: Int, modifiers: Int) {
        guard (0..<128).contains(code), modifiers & ~Self.mask == 0 else { return nil }
        if !Self.functionKeys.contains(code) {
            guard modifiers & (cmdKey | optionKey | controlKey) != 0,
                  Self.special[code] != nil || Self.character(code) != nil else { return nil }
        }
        // Never take over basic editing, window management or OldPad's own commands.
        if modifiers == cmdKey, [kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_M, kVK_ANSI_Comma,
                                 kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_A, kVK_ANSI_Z, kVK_ANSI_L,
                                 kVK_LeftArrow, kVK_RightArrow].contains(code) { return nil }
        self.code = code
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        var flags = 0
        if event.modifierFlags.contains(.command) { flags |= cmdKey }
        if event.modifierFlags.contains(.option) { flags |= optionKey }
        if event.modifierFlags.contains(.control) { flags |= controlKey }
        if event.modifierFlags.contains(.shift) { flags |= shiftKey }
        self.init(code: Int(event.keyCode), modifiers: flags)
    }

    var label: String {
        var prefix = ""
        if modifiers & controlKey != 0 { prefix += "⌃" }
        if modifiers & optionKey != 0 { prefix += "⌥" }
        if modifiers & shiftKey != 0 { prefix += "⇧" }
        if modifiers & cmdKey != 0 { prefix += "⌘" }
        let function = Self.functionKeys.firstIndex(of: code).map { "F\($0 + 1)" }
        let key = function ?? Self.special[code] ?? Self.character(code) ?? "?"
        return prefix.isEmpty ? key : prefix + " " + key
    }

    // Ignore Option-generated symbols and active input method composition.
    private static func character(_ code: Int) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        var dead: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self),
            UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
        guard status == noErr, length > 0 else { return nil }
        let text = String(decoding: chars.prefix(length), as: UTF16.self)
        guard text.count == 1, text.first?.isWhitespace == false,
              text.unicodeScalars.allSatisfy({ !$0.properties.isDefaultIgnorableCodePoint &&
                  $0.properties.generalCategory != .control && $0.properties.generalCategory != .privateUse })
        else { return nil }
        return text.uppercased()
    }
}

/// One short press and release on each tap. The second release commits the gesture.
struct OptionDoubleTap {
    private enum Phase {
        case idle, blocked
        case held(side: Int, since: TimeInterval, activity: UInt32, second: Bool)
        case waiting(side: Int, released: TimeInterval, activity: UInt32)
    }
    private var phase = Phase.idle
    private var quietUntil: TimeInterval = 0

    mutating func update(code: Int, flags: NSEvent.ModifierFlags, time: TimeInterval,
                         activity: UInt32, mouseDown: Bool = false) -> Bool {
        let down = flags.contains(.option)
        guard code == kVK_Option || code == kVK_RightOption,
              flags.isDisjoint(with: [.shift, .command, .control, .function]),
              !mouseDown, time >= quietUntil else {
            phase = down ? .blocked : .idle
            return false
        }
        if down {
            let second: Bool
            switch phase {
            case .blocked, .held:
                // Left and right Option can overlap while the aggregate flag stays on.
                phase = .blocked
                return false
            case .waiting(let side, let released, let start):
                second = code == side && time > released && time <= released + 0.30 && activity == start
            case .idle:
                second = false
            }
            phase = .held(side: code, since: time, activity: activity, second: second)
            return false
        }
        let previous = phase
        phase = .idle
        guard case .held(let side, let since, let start, let second) = previous,
              code == side, time > since, time <= since + 0.22, activity == start else { return false }
        guard second else {
            phase = .waiting(side: code, released: time, activity: activity)
            return false
        }
        quietUntil = time + 0.30
        return true
    }
}

@MainActor
final class LauncherHotKey: ObservableObject {
    enum Shortcut: Equatable {
        case doubleOption
        case chord(LauncherChord)

        var label: String {
            switch self {
            case .doubleOption: return "双击 ⌥ Option"
            case .chord(let chord): return chord.label
            }
        }
    }
    typealias Register = (LauncherChord) -> (() -> Void)?
    typealias Observe = (@escaping (NSEvent) -> Void) -> (() -> Void)?
    nonisolated static let signature: OSType = 0x4F506164
    private static let preference = "OldPad.LauncherHotKey"
    private let defaults: UserDefaults
    private let register: Register
    private let observe: Observe
    private var releaseKey: (() -> Void)?
    private var taps = OptionDoubleTap()
    private var revision = 0
    @Published private(set) var active: Shortcut?
    @Published private(set) var available = true
    @Published private(set) var recording = false
    @Published private var bindingNotice: String?
    @Published private var recordingError: String?
    var message: String? { recording ? recordingError : bindingNotice }
    var didChange: (() -> Void)?
    var onDoubleOption: (() -> Void)?

    init(defaults: UserDefaults, observe: Observe? = nil, register: Register? = nil) {
        self.defaults = defaults
        self.observe = observe ?? Self.observeModifiers
        self.register = register ?? Self.bind
    }

    private static func observeModifiers(_ receive: @escaping (NSEvent) -> Void) -> (() -> Void)? {
        // AppKit sends our own events only to the local monitor. Observe no text or
        // regular key events outside OldPad, and always return local events intact.
        guard let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: receive)
        else { return nil }
        guard let local = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown,
            .rightMouseDown, .otherMouseDown, .scrollWheel], handler: { event in
            receive(event)
            return event
        }) else {
            NSEvent.removeMonitor(global)
            return nil
        }
        return { NSEvent.removeMonitor(global); NSEvent.removeMonitor(local) }
    }

    // A change in any counter invalidates a tap. No per-key state, mouse position
    // or key contents are needed. Read only at Option transitions and once at commit.
    private static func activity() -> UInt32 {
        func count(_ type: CGEventType) -> UInt32 {
            CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
        }
        return count(.keyDown) &+ count(.keyUp) &+ count(.leftMouseDown) &+ count(.rightMouseDown)
            &+ count(.otherMouseDown) &+ count(.scrollWheel)
    }

    func cancelTap() {
        revision &+= 1
        taps = OptionDoubleTap()
    }

    private func observeOption(_ event: NSEvent) {
        guard active == .doubleOption else { return }
        // A backed-up main queue can otherwise replay old presses with one
        // current activity count, making earlier combinations look like taps.
        guard event.type == .flagsChanged,
              ProcessInfo.processInfo.systemUptime - event.timestamp < 0.15 else { cancelTap(); return }
        let code = Int(event.keyCode)
        let isOption = code == kVK_Option || code == kVK_RightOption
        if !isOption { revision &+= 1 }
        let activity = isOption ? Self.activity() : 0
        guard taps.update(code: code, flags: event.modifierFlags, time: event.timestamp,
                          activity: activity, mouseDown: NSEvent.pressedMouseButtons != 0) else { return }
        // A combo's key counter can arrive just after its modifier release.
        let current = revision, released = event.timestamp
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
            guard let self, revision == current, active == .doubleOption,
                  ProcessInfo.processInfo.systemUptime - released < 0.25,
                  NSEvent.modifierFlags.isDisjoint(with: [.control, .command, .shift, .function]),
                  Self.activity() == activity, NSEvent.pressedMouseButtons == 0 else { return }
            if recording { cancel() } else { onDoubleOption?() }
        }
    }

    private static func bind(_ chord: LauncherChord) -> (() -> Void)? {
        var keys: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&keys) == noErr,
           let items = keys?.takeRetainedValue() as? [[String: Any]],
           items.contains(where: {
               $0[kHISymbolicHotKeyEnabled as String] as? Bool == true &&
               $0[kHISymbolicHotKeyCode as String] as? Int == chord.code &&
               $0[kHISymbolicHotKeyModifiers as String] as? Int == chord.modifiers
           }) { return nil }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: chord.id)
        guard RegisterEventHotKey(UInt32(chord.code), UInt32(chord.modifiers), id,
                                  GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref) == noErr,
              let ref else { return nil }
        return { UnregisterEventHotKey(ref) }
    }

    func start(handlerAvailable: Bool = true) {
        available = handlerAvailable
        let raw = defaults.integer(forKey: Self.preference)
        let preferred = LauncherChord(code: raw & 255, modifiers: raw & ~255)
        if let preferred, replace(with: .chord(preferred)) { return }
        // A temporary conflict at login must not overwrite the saved choice.
        useDefault()
        if let preferred {
            bindingNotice = "\(preferred.label) 当前不可用。" + (active.map { "暂用 \($0.label)。" } ?? "请重新录制。")
        }
    }

    func stop() {
        recording = false
        cancelTap()
        releaseKey?()
        releaseKey = nil
        active = nil
    }

    @discardableResult
    private func replace(with shortcut: Shortcut) -> Bool {
        if shortcut == active { return true }
        // Register first so failure cannot leave the launcher without its original binding.
        let release: (() -> Void)?
        switch shortcut {
        case .doubleOption:
            release = observe { [weak self] event in self?.observeOption(event) }
        case .chord(let chord):
            guard available else { return false }
            release = register(chord)
        }
        guard let release else { return false }
        cancelTap()
        releaseKey?()
        releaseKey = release
        active = shortcut
        didChange?()
        return true
    }

    @discardableResult
    private func useDefault() -> Bool {
        if replace(with: .doubleOption) {
            bindingNotice = nil
        } else if replace(with: .chord(.fallback)) || replace(with: .chord(.alternate)) {
            bindingNotice = "无法监听双击 Option，暂用 \(active?.label ?? "")。"
        } else {
            bindingNotice = available ? "默认快捷键不可用，请录制其他组合。" : "无法监听快捷键，请重新启动 OldPad。"
            return false
        }
        return true
    }

    func reset() {
        cancel()
        if useDefault() { defaults.removeObject(forKey: Self.preference) }
    }

    func begin() {
        guard available else { return }
        cancelTap()
        recordingError = nil
        recording = true
    }

    func cancel() {
        cancelTap()
        guard recording else { return }
        recording = false
    }

    func capture(_ event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return false }
        if event.isARepeat { return true }
        if event.keyCode == kVK_Escape { cancel(); return true }
        guard let chord = LauncherChord(event: event) else {
            recordingError = "这个按键不能单独使用或已保留，请换一个组合。"
            return true
        }
        guard replace(with: .chord(chord)) else {
            recordingError = "\(chord.label) 已被占用或无法注册，请换一个组合。"
            return true
        }
        defaults.set(Int(chord.id), forKey: Self.preference)
        bindingNotice = nil
        cancel()
        return true
    }
}

struct LauncherHotKeyRow: View {
    @ObservedObject var model: LauncherHotKey

    var body: some View {
        HStack(spacing: 10) {
            Text("打开或收起启动台")
            Spacer()
            Button {
                if model.recording { model.cancel() } else { model.begin() }
            } label: {
                Label(model.recording ? "请按快捷键…" : model.active?.label ?? "录制快捷键",
                      systemImage: "keyboard").frame(minWidth: 92)
            }
            .tint(model.recording ? Color.accentColor : nil)
            .help(model.recording ? "按 Esc 取消录制" : "点按后按下新的快捷键")
            Button(model.recording ? "取消" : "恢复默认") {
                if model.recording { model.cancel() } else { model.reset() }
            }
        }.frame(minHeight: 44).disabled(!model.available)
        if let message = model.message {
            Text(message).font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
        }
        if model.recording {
            Text("按住 ⌘、⌥ 或 ⌃ 再按一个键，也可使用 F1–F20。按 Esc 取消。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
        }
    }
}
