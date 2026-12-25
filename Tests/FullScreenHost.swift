import AppKit

// A separate foreground app covers the center of the desktop or creates a full-screen Space.
@MainActor
final class FullScreenHost: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    private let desktop = CommandLine.arguments.contains("--desktop")
    private var window: NSWindow!
    private var entered = false
    private var ready = false
    private var refocused = false
    private var stopping = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let id = CGDirectDisplayID(CommandLine.arguments[2]),
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
              }) else { exit(2) }

        let frame = screen.visibleFrame.insetBy(dx: screen.visibleFrame.width / 4, dy: screen.visibleFrame.height / 4)
        window = NSWindow(contentRect: .init(origin: .zero, size: frame.size),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false, screen: screen)
        window.setFrame(frame, display: false)
        window.title = desktop ? "OldPad 桌面窗口测试" : "OldPad 全屏测试"
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !desktop { DispatchQueue.main.async { self.window.toggleFullScreen(nil) } }
        Timer.scheduledTimer(timeInterval: 0.1, target: self, selector: #selector(checkState), userInfo: nil, repeats: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 50) { NSApp.terminate(nil) }
    }

    func windowDidEnterFullScreen(_ notification: Notification) { entered = true }
    func windowDidExitFullScreen(_ notification: Notification) { NSApp.terminate(nil) }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { NSApp.terminate(nil) }

    @objc private func checkState() {
        guard !stopping else { return }
        if getppid() == 1 || FileManager.default.fileExists(atPath: folder.appendingPathComponent("stop").path) {
            stopping = true
            if entered { window.toggleFullScreen(nil) } else { NSApp.terminate(nil) }
            return
        }
        if desktop, ready, !refocused, FileManager.default.fileExists(atPath: folder.appendingPathComponent("refocus").path) {
            refocused = true
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        guard !ready, NSApp.isActive, window.isKeyWindow, window.isOnActiveSpace,
              desktop || (entered && window.styleMask.contains(.fullScreen)) else { return }
        let info = "\(getpid()) \(window.windowNumber)"
        do {
            try info.write(to: folder.appendingPathComponent("ready"), atomically: true, encoding: .utf8)
            ready = true
        } catch {
            NSApp.terminate(nil)
        }
    }
}

MainActor.assumeIsolated {
    guard (3...4).contains(CommandLine.arguments.count) else { exit(2) }
    let app = NSApplication.shared
    let host = FullScreenHost()
    app.setActivationPolicy(.regular)
    app.delegate = host
    withExtendedLifetime(host) { app.run() }
}
