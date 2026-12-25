import Foundation

/// Keep explicit apps and folders independent, even when a scan finds the same
/// installation through both. No layout mutation is needed to remove a source.
struct AppSources {
    private static let key = "OldPad.CustomSources.v1"
    private let defaults: UserDefaults?
    private(set) var items: [CustomAppSource] = []
    private(set) var error: String?
    private var writable = true

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let value = defaults?.object(forKey: Self.key) else { return }
        guard let data = value as? Data,
              let saved = try? JSONDecoder().decode([CustomAppSource].self, from: data),
              saved.allSatisfy({ $0.url.isFileURL && $0.url.path.hasPrefix("/") }) else {
            writable = false
            error = "无法读取自定义应用列表，已保留原记录。"
            return
        }
        items = Self.unique(saved)
    }

    private static func unique(_ values: [CustomAppSource]) -> [CustomAppSource] {
        var paths = Set(AppCatalog.roots.map(\.path))
        return values.filter { paths.insert($0.id).inserted }
    }

    mutating func update(_ proposed: [CustomAppSource]) -> Bool {
        guard writable else { return false }
        let next = Self.unique(proposed)
        guard next != items else { return false }
        if let defaults {
            guard let data = try? JSONEncoder().encode(next) else {
                error = "无法保存自定义应用列表。"
                return false
            }
            defaults.set(data, forKey: Self.key)
            guard defaults.data(forKey: Self.key) == data else {
                error = "无法保存自定义应用列表。"
                return false
            }
        }
        items = next
        error = nil
        return true
    }

    func includes(_ app: AppEntry) -> Bool {
        guard app.isCustom else { return true }
        let path = app.url.path
        let parent = app.url.deletingLastPathComponent().path
        return items.contains { $0.id == ($0.kind == .app ? path : parent) }
    }
}

/// Created on the scan queue before enumeration, so changes during a scan
/// schedule a follow-up. Reopening descriptors also follows atomic replacements.
final class AppSourceMonitor {
    private var watches = [DispatchSourceFileSystemObject]()
    private var paths = Set<String>()
    private let changed: @MainActor () -> Void
    private(set) var pendingInstallations = Set<String>()

    init(sources: [CustomAppSource], changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        for root in AppCatalog.roots { watch(root.path) }
        for source in sources { watch(source.id, watchParentIfMissing: true) }
    }

    // A root directory does not report writes inside an existing package.
    // Observe only unfinished installs, including a final chmod on the binary.
    // The next accepted scan releases these watches once the app is ready.
    func watchInstallation(_ package: URL, executable: URL?) {
        // Track the stage as well as the package. The executable can appear
        // after Info.plist, and gain execute permission in a later operation.
        guard pendingInstallations.insert(executable?.path ?? package.path).inserted else { return }
        // Monitors overlap during a scan. Leave at least half the process's
        // descriptors for other work even with many permanently broken bundles.
        guard watches.count + 5 <= Int(getdtablesize()) / 4 else { return }
        let contents = package.appendingPathComponent("Contents", isDirectory: true)
        watch(package.path)
        watch(contents.path)
        watch(contents.appendingPathComponent("Info.plist").path, directory: false)
        watch(contents.appendingPathComponent("MacOS").path)
        if let executable { watch(executable.path, directory: false) }
    }

    private func watch(_ path: String, directory: Bool = true, watchParentIfMissing: Bool = false) {
        guard !paths.contains(path) else { return }
        let fd = open(path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else {
            // A missing custom source cannot publish its own return.
            if watchParentIfMissing && errno == ENOENT {
                let parent = (path as NSString).deletingLastPathComponent
                if parent != "/" { watch(parent) }
            }
            return
        }
        paths.insert(path)
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke, .attrib], queue: .main)
        watcher.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.changed() }
        }
        watcher.setCancelHandler { close(fd) }
        watcher.resume()
        watches.append(watcher)
    }

    deinit { watches.forEach { $0.cancel() } }
}
