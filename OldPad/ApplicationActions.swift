import AppKit

@MainActor
enum ApplicationActions {
    static func launchConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        // Allow reuse of this installation, never substitute a different version.
        configuration.allowsRunningApplicationSubstitution = false
        return configuration
    }

    static func reveal(_ app: AppEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([app.url])
    }

    private static func displayName(_ app: AppEntry) -> String {
        app.name == app.originalName ? app.name : "\(app.name)（\(app.originalName)）"
    }

    // The catalog can also contain system applications, links and stale paths.
    // Never derive the deletion target from a name, an alias or a bundle ID.
    private static let installRoots = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    ]

    private struct Target: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ app: AppEntry, roots: [URL]) {
            let url = app.url
            guard !app.isCustom, url.isFileURL, url.pathExtension.lowercased() == "app",
                  url.path == url.standardizedFileURL.path,
                  let root = roots.first(where: { url.path.hasPrefix($0.path + "/") }),
                  url.resolvingSymlinksInPath().path == url.path,
                  url.path != Bundle.main.bundleURL.path,
                  app.bundleID.lowercased() != (Bundle.main.bundleIdentifier ?? "local.lightpad.launcher").lowercased()
            else { return nil }
            let relative = url.pathComponents.dropFirst(root.pathComponents.count)
            guard (1...3).contains(relative.count),
                  !relative.dropLast().contains(where: { $0.lowercased().hasSuffix(".app") }) else { return nil }
            var file = stat()
            guard lstat(url.path, &file) == 0, file.st_mode & S_IFMT == S_IFDIR,
                  file.st_flags & UInt32(SF_RESTRICTED | SF_IMMUTABLE | UF_IMMUTABLE) == 0,
                  let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any],
                  info["CFBundleExecutable"] is String,
                  (info["CFBundleIdentifier"] as? String ?? "") == app.bundleID else { return nil }
            device = file.st_dev
            inode = file.st_ino
        }
    }

    static func canUninstall(_ app: AppEntry) -> Bool {
        Target(app, roots: installRoots) != nil
    }

    typealias Confirmation = (_ title: String, _ detail: String, _ reply: @escaping (Bool) -> Void) -> Void
    enum Blocked { case changed, running }

    @MainActor struct Removal {
        let appID: AppID
        let url: URL
        let name: String
        fileprivate let check: () -> Blocked?

        func problem() -> String? {
            check().map { ApplicationActions.message($0, name: name) }
        }
    }

    private static func message(_ reason: Blocked, name: String) -> String {
        switch reason {
        case .running: return "请先退出“\(name)”，再尝试卸载。"
        case .changed: return "“\(name)”已发生变化或受系统保护，请重新扫描应用。"
        }
    }

    static func requestUninstall(_ app: AppEntry, roots: [URL], running: @escaping () -> Bool,
                                 confirm: Confirmation, onBlocked: @escaping (Blocked) -> Void,
                                 onApproved: @escaping (Removal) -> Void) {
        guard let original = Target(app, roots: roots) else { return onBlocked(.changed) }
        guard !running() else { return onBlocked(.running) }
        // Keep the original identity across both the panel and macOS authorization.
        let removal = Removal(appID: app.appID, url: app.url, name: displayName(app)) {
            guard Target(app, roots: roots) == original else { return .changed }
            return running() ? .running : nil
        }
        // Consume even a cancellation. A late button action must never reuse
        // a dismissed prompt or a decision made for an earlier installation.
        var answered = false
        confirm("确定要卸载“\(removal.name)”吗？", "将通过访达把应用移到废纸篓，保留相关数据和设置。首次使用可能需要允许控制访达。") { accepted in
            guard !answered else { return }
            answered = true
            guard accepted else { return }
            if let reason = removal.check() { return onBlocked(reason) }
            onApproved(removal)
        }
    }

    #if OLDPAD_QA
    static var testRunning: Bool?
    #endif

    static func uninstall(_ app: AppEntry, confirm: Confirmation,
                          onFailure: @escaping (String) -> Void, onApproved: @escaping (Removal) -> Void) {
        let name = displayName(app)
        requestUninstall(app, roots: installRoots, running: {
            #if OLDPAD_QA
            if let testRunning { return testRunning }
            #endif
            return NSWorkspace.shared.runningApplications.contains { process in
                guard !process.isTerminated else { return false }
                return process.bundleURL?.path == app.url.path ||
                    (!app.bundleID.isEmpty && process.bundleIdentifier == app.bundleID)
            }
        }, confirm: confirm, onBlocked: { reason in
            onFailure(message(reason, name: name))
        }, onApproved: onApproved)
    }
}
