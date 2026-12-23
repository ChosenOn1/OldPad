import AppKit
import Carbon.HIToolbox

enum LaunchPolicy {
    // Only the initial launch consumes process arguments. Later requests to open
    // the running app have their own Apple event, even after a silent restart.
    static func shouldShowPanel(onLaunch notification: Notification, arguments: [String],
                                event: NSAppleEventDescriptor?) -> Bool {
        let silent = ["--background", "--after-update", "--recovery"]
        guard !arguments.contains(where: silent.contains),
              notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool != false
        else { return false }
        return !isBackgroundEvent(event)
    }

    static func isBackgroundEvent(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == kCoreEventClass,
              event.eventID == kAEOpenApplication || event.eventID == kAEReopenApplication
        else { return false }

        let reason = event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        return reason == keyAELaunchedAsLogInItem || reason == keyAELaunchedAsServiceItem ||
            event.paramDescriptor(forKeyword: keyAERestoreAppState)?.enumCodeValue == kAEYes
    }
}

// Sparkle reopens the bundle through NSWorkspace without launch arguments.
// Record only on termination for a confirmed install-and-relaunch request.
enum UpdateRelaunch {
    private static let key = "OldPad.updateRelaunch"

    static func record(build: String, defaults: UserDefaults = .standard,
                       path: String = Bundle.main.bundlePath, now: Date = Date()) {
        defaults.set(["build": build, "path": path, "date": now], forKey: key)
    }

    static func consume(defaults: UserDefaults = .standard,
                        build: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                        path: String = Bundle.main.bundlePath, now: Date = Date()) -> Bool {
        // Even a failed update or a different copy must retire the request.
        guard let value = defaults.object(forKey: key) else { return false }
        defaults.removeObject(forKey: key)
        guard defaults.object(forKey: key) == nil, let request = value as? [String: Any],
              let build, let number = Int(build), number > 0,
              request["build"] as? String == build, request["path"] as? String == path,
              let date = request["date"] as? Date else { return false }
        return (0..<30).contains(now.timeIntervalSince(date))
    }
}

// Shown before the launcher or its input monitors exist. A reopen request
// brings back this same panel, never a second window or a usable launcher.
@MainActor
final class LaunchBlockWindow: NSPanel {
    private var onExit: (() -> Void)?

    convenience init(title: String, message: String, onExit: @escaping () -> Void) {
        self.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        self.onExit = onExit
        self.title = title
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]

        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        let heading = NSTextField(wrappingLabelWithString: title)
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: message)
        for label in [heading, detail] {
            label.alignment = .center
            label.preferredMaxLayoutWidth = 320
            label.widthAnchor.constraint(equalToConstant: 320).isActive = true
        }
        let quit = NSButton(title: "退出 OldPad", target: self, action: #selector(performClose(_:)))
        quit.bezelStyle = .rounded
        quit.controlSize = .large
        quit.keyEquivalent = "\r"
        let stack = NSStackView(views: [icon, heading, detail, quit])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(20, after: detail)
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 24, bottom: 22, right: 24)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),
            quit.widthAnchor.constraint(equalTo: detail.widthAnchor)
        ])
        setContentSize(stack.fittingSize)
        contentView = stack
        defaultButtonCell = quit.cell as? NSButtonCell
    }

    func show() {
        guard onExit != nil else { return }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            setFrameOrigin(NSPoint(x: round(area.midX - frame.width / 2), y: round(area.midY - frame.height / 2)))
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           ["q", "w"].contains(event.charactersIgnoringModifiers ?? "") {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func close() {
        guard let exit = onExit else { return }
        onExit = nil
        super.close()
        exit()
    }
}
