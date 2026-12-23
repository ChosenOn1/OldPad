import AppKit

/// The layout owns the order of icons. A launch reservation belongs to one
/// installation, including its shortcuts in any other group.
@MainActor
final class GroupLauncher {
    struct Plan {
        var apps = [AppEntry]()
        var running = 0
        var pending = 0
        var missing = 0

        var requiresConfirmation: Bool { apps.count >= 5 }
        var detail: String {
            var notes = [String]()
            if running > 0 { notes.append("另有 \(running) 个应用已在运行，将自动跳过。") }
            if pending > 0 { notes.append("\(pending) 个应用正在启动，将自动跳过。") }
            return notes.joined()
        }
    }

    private final class Batch {
        let apps: [AppEntry]
        let completion: ([AppEntry]) -> Void
        var activated = false
        var remaining: Int
        var failed = Set<AppID>()

        init(_ apps: [AppEntry], completion: @escaping ([AppEntry]) -> Void) {
            self.apps = apps
            self.completion = completion
            remaining = apps.count
        }
    }

    private var reservations = [AppID: Batch]()
    var isCurrent: (AppEntry) -> Bool = { _ in true }
    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
    }

    #if OLDPAD_QA
    var runningURLs: () -> Set<URL> = { [] }
    var available: (AppEntry) -> Bool = { _ in true }
    var open: (AppEntry, Bool, @escaping (Bool) -> Void) -> Void = { _, _, reply in reply(false) }
    #else
    private func runningURLs() -> Set<URL> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.isTerminated ? nil : $0.bundleURL })
    }

    private func available(_ app: AppEntry) -> Bool {
        FileManager.default.fileExists(atPath: app.url.path)
    }

    private func open(_ app: AppEntry, _ activate: Bool, _ reply: @escaping (Bool) -> Void) {
        // A different bundle may have replaced the selected app at the same path.
        guard let info = CFBundleCopyInfoDictionaryForURL(app.url as CFURL) as? [String: Any],
              (info["CFBundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == app.bundleID
        else { return reply(false) }
        let configuration = ApplicationActions.launchConfiguration()
        configuration.activates = activate
        NSWorkspace.shared.openApplication(at: app.url, configuration: configuration) { launched, error in
            let success = launched != nil && error == nil
            DispatchQueue.main.async { reply(success) }
        }
    }
    #endif

    private func runningPaths() -> Set<String> {
        Set(runningURLs().map { $0.resolvingSymlinksInPath().path })
    }

    func plan(_ apps: [AppEntry]) -> Plan {
        let running = runningPaths()
        var seen = Set<AppID>(), paths = Set<String>()
        var plan = Plan()
        for app in apps where !app.isHidden && seen.insert(app.appID).inserted {
            let path = app.isCustom ? app.url.path : app.url.resolvingSymlinksInPath().path
            guard paths.insert(path).inserted else { continue }
            if running.contains(path) { plan.running += 1 }
            else if reservations[app.appID] != nil { plan.pending += 1 }
            else if !available(app) { plan.missing += 1 }
            else { plan.apps.append(app) }
        }
        return plan
    }

    func start(_ plan: Plan, completion: @escaping ([AppEntry]) -> Void) {
        let apps = plan.apps.filter { reservations[$0.appID] == nil }
        guard !apps.isEmpty else { return completion([]) }
        let batch = Batch(apps, completion: completion)
        for app in apps { reservations[app.appID] = batch }
        send(batch, at: 0)
    }

    /// Space out requests, not completions. A slow app cannot delay the next one.
    private func send(_ batch: Batch, at index: Int) {
        let app = batch.apps[index]
        guard reservations[app.appID] === batch else { return }
        if index + 1 < batch.apps.count {
            schedule(0.3) { [weak self, weak batch] in
                if let batch { self?.send(batch, at: index + 1) }
            }
        }
        let finish: (Bool) -> Void = { [weak self, weak batch] success in
            // A late callback (including a timeout) cannot claim a newer request.
            guard let self, let batch, reservations[app.appID] === batch else { return }
            reservations[app.appID] = nil
            if !success { batch.failed.insert(app.appID) }
            batch.remaining -= 1
            if batch.remaining == 0 {
                batch.completion(batch.apps.filter { batch.failed.contains($0.appID) })
            }
        }
        // The panel can reopen and an icon can be hidden or removed between ticks.
        guard isCurrent(app) else { return finish(true) }
        let path = app.isCustom ? app.url.path : app.url.resolvingSymlinksInPath().path
        if runningPaths().contains(path) { return finish(true) }
        guard available(app) else { return finish(false) }
        let activate = !batch.activated
        batch.activated = true
        schedule(30) { finish(false) }
        if app.isCustom {
            Task { [weak self, weak batch] in
                let valid = await Task.detached { AppCatalog.isCurrentCustomApp(app) }.value
                guard let self, let batch, reservations[app.appID] === batch else { return }
                guard isCurrent(app) else { return finish(true) }
                guard valid else { return finish(false) }
                open(app, activate, finish)
            }
            return
        }
        open(app, activate, finish)
    }

    func cancelAll() {
        reservations.removeAll()
    }
}
