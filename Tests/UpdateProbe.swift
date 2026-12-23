// Standalone app for Tests/test-update.py. Only the disposable bundle may run it.
import AppKit
import Sparkle

@main
@MainActor
final class UpdateProbe: NSObject, NSApplicationDelegate {
    private let updates = AppUpdater()
    private let directory = Bundle.main.bundleURL.deletingLastPathComponent()
    private let fixture = "OldPad.Collections.v2"
    private var scenario: String { directory.deletingLastPathComponent().lastPathComponent }

    static func main() {
        guard Bundle.main.bundleIdentifier?.hasPrefix("local.oldpad.updatetest.") == true,
              let url = Bundle.main.infoDictionary?["SUFeedURL"] as? String,
              URL(string: url)?.host == "127.0.0.1" else { exit(2) }
        let delegate = UpdateProbe()
        NSApp = NSApplication.shared
        NSApp.delegate = delegate
        withExtendedLifetime(delegate) { NSApp.run() }
    }

    private func record(_ text: String) {
        try! text.write(to: directory.appendingPathComponent("status"), atomically: true, encoding: .utf8)
    }

    private func fail(_ reason: String) -> Never {
        record("FAIL: \(reason), phase \(updates.phase)")
        exit(1)
    }

    private func wait(_ name: String, for predicate: () -> Bool) async {
        for _ in 0..<300 {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        fail(name)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let restarted = UpdateRelaunch.consume()
        let defaults = UserDefaults.standard
        if Bundle.main.infoDictionary?["CFBundleVersion"] as? String == "13" {
            guard restarted == (scenario != "quit"), !UpdateRelaunch.consume(),
                  defaults.data(forKey: fixture) == Data([1, 2, 3]) else {
                fail("relaunch or isolated preferences")
            }
            defaults.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
            record("PASS")
            NSApp.terminate(nil)
            return
        }
        guard !restarted else { fail("unexpected relaunch") }
        defaults.set(Data([1, 2, 3]), forKey: fixture)
        if scenario == "manual" {
            defaults.set(false, forKey: "SUEnableAutomaticChecks")
            defaults.set(false, forKey: "SUAutomaticallyUpdate")
        }
        updates.onInstallerLaunch = { [weak self] in
            if self?.updates.preparingAutomatically == true { self?.fail("background installer stole focus") }
        }
        updates.start()
        Task { await run() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updates.applicationShouldTerminate(sender)
    }

    func applicationWillTerminate(_ notification: Notification) {
        updates.applicationWillTerminate()
        if scenario == "disable-quit" { record("PASS") }
    }

    private func check(_ mode: String) async {
        await wait("check available") { updates.canCheck }
        record(mode)
        updates.check()
        updates.check()
        await wait("response for \(mode)") { updates.phase != .checking }
    }

    private func offer(_ mode: String) async {
        await check(mode)
        guard case .available("0.1.2", let notes) = updates.phase, !notes.isEmpty else { fail(mode) }
    }

    private func run() async {
        guard updates.isConfigured, updates.automatic == (scenario != "manual") else { fail("start") }
        if scenario != "manual" {
            await checkAutomatic()
            return
        }
        await wait("scheduled check") { updates.backgroundVersion == "0.1.2" && updates.canCheck }
        guard updates.phase == .idle && !updates.preparingAutomatically else { fail("passive check") }
        updates.setAutomatic(true)
        guard !updates.automatic else { fail("inactive toggle") }
        updates.canChangeAutomatic = { true }
        updates.setAutomatic(true)
        guard updates.automatic else { fail("enable downloads") }
        updates.setAutomatic(false)
        guard !updates.automatic, updates.backgroundVersion == "0.1.2",
              UserDefaults.standard.bool(forKey: "SUEnableAutomaticChecks") else { fail("keep checking") }
        updates.canInteract = { true }
        await wait("manual check") { updates.canCheck }
        updates.check()
        updates.leaveAbout()
        guard updates.phase == .idle else { fail("close during check") }
        await check("current")
        guard case .result = updates.phase else { fail("current") }
        await check("no-release")
        guard case .failure(let reason) = updates.phase, reason.contains("更新清单") else { fail("missing release") }
        await check("invalid-feed")
        guard case .failure = updates.phase else { fail("invalid feed") }
        await offer("dismiss")
        let stale = updates.actionID
        updates.choose(.dismiss, id: stale)
        await offer("skip")
        updates.choose(.install, id: stale)
        guard case .available = updates.phase else { fail("stale action") }
        updates.choose(.skip, id: updates.actionID)
        await offer("invalid-package")
        updates.choose(.install, id: updates.actionID)
        await wait("reject modified ZIP") {
            if case .failure = updates.phase { return true }
            return false
        }
        await offer("cancel-ready")
        updates.choose(.install, id: updates.actionID)
        await wait("ready to cancel") { updates.phase == .ready }
        let oldReady = updates.actionID
        updates.leaveAbout()
        updates.choose(.install, id: oldReady)
        guard updates.phase == .idle else { fail("close ready") }
        await offer("install")
        updates.choose(.install, id: updates.actionID)
        await wait("extract") { updates.phase == .ready }
        await install()
    }

    private func checkAutomatic() async {
        updates.canChangeAutomatic = { true }
        if scenario == "invalid-automatic" {
            await wait("automatic signature rejection") {
                updates.backgroundVersion == "0.1.2" && updates.canCheck && !updates.preparingAutomatically
            }
            guard updates.phase == .idle else { fail("automatic failure was not silent") }
        } else if scenario == "disable-downloading" {
            await wait("background download") { updates.phase == .downloading }
            updates.setAutomatic(false)
        } else {
            await wait("prepared automatic update") { updates.phase == .ready }
            guard updates.preparingAutomatically && updates.backgroundVersion == "0.1.2"
                    && !updates.launchingInstaller else { fail("silent preparation") }
            updates.leaveAbout()
            guard updates.phase == .ready else { fail("switching pages canceled automatic update") }
            switch scenario {
            case "quit":
                record("quit")
                NSApp.terminate(nil)
                return
            case "restart":
                await install()
                return
            case "disable-ready":
                let stale = updates.actionID
                updates.setAutomatic(false)
                updates.canInteract = { true }
                updates.choose(.install, id: stale)
            case "disable-quit":
                updates.setAutomatic(false)
                UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
                record("quit after disabling")
                NSApp.terminate(nil)
                await wait("quit canceled") { false }
                return
            case "skip-ready":
                updates.canInteract = { true }
                updates.choose(.skip, id: updates.actionID)
            default: fail("unknown test case")
            }
        }
        await wait("automatic installation canceled") { updates.canCheck && !updates.preparingAutomatically }
        guard updates.automatic == (scenario == "skip-ready" || scenario == "invalid-automatic"),
              updates.backgroundVersion == (scenario == "skip-ready" ? nil : "0.1.2") else { fail("badge after cancel") }
        updates.canInteract = { true }
        await offer("manual after cancel")
        updates.choose(.dismiss, id: updates.actionID)
        await wait("finish check") { updates.canCheck }
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        record("PASS")
        NSApp.terminate(nil)
    }

    private func install() async {
        let id = updates.actionID
        updates.canInteract = { false }
        updates.choose(.install, id: id)
        guard updates.phase == .ready else { fail("install while inactive") }
        updates.canInteract = { true }
        record("relaunch")
        updates.choose(.install, id: id)
        updates.choose(.install, id: id)
        await wait("terminate") { false }
    }
}
