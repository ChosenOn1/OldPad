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

    init(sources: [CustomAppSource], changed: @escaping @MainActor () -> Void) {
        var paths = Set<String>()
        func watch(_ path: String, missing: Bool = false) {
            guard !paths.contains(path) else { return }
            let fd = open(path, O_EVTONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else {
                // A missing node cannot publish its own return. Watch only
                // the enclosing directory and never scan its other contents.
                if !missing && errno == ENOENT {
                    let parent = (path as NSString).deletingLastPathComponent
                    if parent != "/" { watch(parent, missing: true) }
                }
                return
            }
            paths.insert(path)
            let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .revoke, .attrib], queue: .main)
            watcher.setEventHandler { [weak self] in
                guard self != nil else { return }
                MainActor.assumeIsolated { changed() }
            }
            watcher.setCancelHandler { close(fd) }
            watcher.resume()
            watches.append(watcher)
        }
        for root in AppCatalog.roots { watch(root.path, missing: true) }
        for source in sources { watch(source.id) }
    }

    deinit { watches.forEach { $0.cancel() } }
}
