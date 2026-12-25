import Foundation

/// Keep an explicit application and its containing folder as independent sources.
/// Only their scan results are merged.
struct CustomAppSource: Identifiable, Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case app, folder }
    let url: URL
    let kind: Kind
    var id: String { url.path }

    init(url: URL, kind: Kind) {
        self.url = url.standardized
        self.kind = kind
    }
}

/// One installation slot. Two installed versions can share a bundle identifier.
struct AppID: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: String
}

/// Stable even when the original icon is removed. Legacy keys retain their
/// spelling. The layout stores the owner of each generated key exactly once.
struct IconID: Hashable, Encodable, Sendable {
    let appID: AppID
    let rawValue: String

    init(_ appID: AppID, token: UUID? = nil) {
        self.appID = appID
        self.rawValue = token?.uuidString ?? appID.rawValue
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct AppEntry: Sendable {
    struct Alias: Sendable {
        let name: String
        fileprivate let key: SearchKey

        init(_ name: String) {
            self.name = name
            key = SearchKey(name)
        }
    }

    let url: URL
    let originalName: String
    var name: String { alias?.name ?? originalName }
    private(set) var isHidden = false
    let bundleID: String
    let version: String?
    let isCustom: Bool
    let appID: AppID
    private(set) var iconID: IconID
    var layoutID: String { appID.rawValue }
    fileprivate let keys: [SearchKey]
    fileprivate var alias: Alias?

    init(url: URL, name: String, bundleID: String, version: String? = nil,
         layoutID: String? = nil, aliases: [String] = [], isCustom: Bool = false) {
        self.url = url
        self.originalName = name
        self.bundleID = bundleID
        self.version = version
        self.isCustom = isCustom
        let key = layoutID ?? (bundleID.isEmpty ? url.resolvingSymlinksInPath().path : bundleID.lowercased())
        appID = AppID(rawValue: key)
        iconID = IconID(appID)
        var seen = Set<String>()
        let stem = url.deletingPathExtension().lastPathComponent
        self.keys = ([name, stem] + aliases).compactMap { value in
            guard !value.isEmpty, seen.insert(value).inserted else { return nil }
            return SearchKey(value)
        }
    }

    func placed(at id: IconID) -> AppEntry {
        precondition(id.appID == appID)
        var entry = self
        entry.iconID = id
        return entry
    }

    // Search always keeps the application's real names. Only the current
    // OldPad label gets an additional search key, even after a refresh.
    func decorated(alias: Alias?, isHidden: Bool) -> AppEntry {
        var entry = self
        entry.isHidden = isHidden
        entry.alias = alias
        return entry
    }
}

/// Transliteration runs once when the catalog is built, never on a keystroke.
fileprivate struct SearchKey: Sendable {
    let title: String
    let pinyin: String
    let initials: String

    init(_ name: String) {
        title = Self.normalized(name)
        let hasHan = name.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
        let latin = hasHan ? name.applyingTransform(.mandarinToLatin, reverse: false) ?? name : name
        let parts = Self.fold(latin).split { !$0.isLetter && !$0.isNumber }
        pinyin = hasHan ? parts.joined() : ""
        initials = parts.count > 1 ? String(parts.compactMap(\.first)) : ""
    }

    private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    static func normalized(_ value: String) -> String {
        let folded = fold(value)
        let key = folded.filter { $0.isLetter || $0.isNumber }
        return key.isEmpty ? folded : key
    }

    func rank(_ query: String) -> Int {
        if title == query { return 6 }
        if pinyin == query || initials == query { return 5 }
        if title.hasPrefix(query) { return 4 }
        if pinyin.hasPrefix(query) || initials.hasPrefix(query) { return 3 }
        if title.contains(query) { return 2 }
        return pinyin.contains(query) || initials.contains(query) ? 1 : 0
    }
}

enum AppCatalog {
    static let roots = [
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
    ]

    // The index in each bundle's array is permanent, even when a scan misses
    // an installation. Slot zero keeps the layout key used by older releases.
    private struct Installation: Encodable, Equatable {
        let path: String
        let version: String?
    }
    private typealias History = [String: [Installation]]
    private static let historyKey = "OldPad.Installations.v1"
    private static let legacyHistoryKey = "LightPad.Installations.v1"

    // The new app owns its slot map. Older builds can still use their original
    // copy without changing which installation the new layout refers to.
    private struct HistorySnapshot {
        let records: History
        private let defaults: UserDefaults
        private let source: Data?
        private let fromLegacy: Bool
        private let writable: Bool

        init(_ defaults: UserDefaults) {
            self.defaults = defaults
            let current = defaults.object(forKey: historyKey)
            let value = current ?? defaults.object(forKey: legacyHistoryKey)
            fromLegacy = current == nil
            source = value as? Data
            let decoded = source.flatMap(Self.decode)
            writable = value == nil || decoded != nil
            if let decoded {
                records = decoded
            } else if current != nil, let legacy = defaults.object(forKey: legacyHistoryKey) as? Data {
                // A damaged or newer record must never be replaced by the fallback.
                records = Self.decode(legacy) ?? [:]
            } else {
                records = [:]
            }
        }

        // Synthesized Decodable silently skips unknown fields. Check the complete
        // v1 shape before allowing a scan to rewrite any of the saved slots.
        private static func decode(_ data: Data) -> History? {
            guard let groups = try? JSONSerialization.jsonObject(with: data) as? [String: [[String: String]]]
            else { return nil }
            var history = History()
            for (id, items) in groups {
                guard !id.isEmpty, id == id.lowercased(), !items.isEmpty else { return nil }
                var paths = Set<String>()
                for item in items {
                    guard item.keys.allSatisfy({ $0 == "path" || $0 == "version" }),
                          let path = item["path"], path.hasPrefix("/"), paths.insert(path).inserted,
                          item["version"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true
                    else { return nil }
                    history[id, default: []].append(Installation(path: path, version: item["version"]))
                }
            }
            return history
        }

        func prepareWrite(_ updated: History) -> () -> Void {
            // Copy a valid legacy map even when this scan found no changes.
            guard writable, updated != records || (fromLegacy && source != nil),
                  let data = try? JSONEncoder().encode(updated) else { return {} }
            // Encode on the scanning queue. Recheck the migration source and
            // destination when the app accepts this result.
            return { [defaults, fromLegacy, source] in
                let value = defaults.object(forKey: fromLegacy ? legacyHistoryKey : historyKey)
                if let source {
                    guard value as? Data == source else { return }
                } else if value != nil {
                    return
                }
                if fromLegacy && defaults.object(forKey: historyKey) != nil { return }
                defaults.set(data, forKey: historyKey)
            }
        }
    }

    private struct Candidate {
        let url: URL
        let bundleID: String
        let name: String
        let aliases: [String]
        let installation: Installation
        let isCustom: Bool

        func entry(layoutID: String, distinguish: Bool) -> AppEntry {
            var title = name
            var searchNames = aliases
            if let version = installation.version {
                if distinguish && !name.hasSuffix(" " + version) { title += " " + version }
                searchNames += [version, name] + ([name] + aliases).map { $0 + " " + version }
            }
            return AppEntry(url: url, name: title, bundleID: bundleID, version: installation.version,
                            layoutID: layoutID, aliases: searchNames, isCustom: isCustom)
        }
    }

    // Safari is a hidden symlink on recent macOS versions. Finder lives outside the roots.
    private static let supplemental = [
        URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true),
        URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)
    ]

    static func scan(defaults: UserDefaults? = nil, persistHistory: Bool = true) -> [AppEntry] {
        scan(roots: roots, additional: supplemental, defaults: defaults, persistHistory: persistHistory)
    }

    static func scan(roots: [URL], additional: [URL] = [], defaults: UserDefaults? = nil,
                     persistHistory: Bool = true) -> [AppEntry] {
        let result = discover(roots: roots, additional: additional, sources: [], defaults: defaults)
        if persistHistory { result.persistHistory() }
        return result.apps
    }

    struct ScanResult {
        let apps: [AppEntry]
        let issues: [String: String]
        // The source list can change while scanning. Only the accepted result
        // may update the stable installation slots used by the layout.
        let persistHistory: () -> Void
    }

    typealias WatchInstallation = (_ package: URL, _ executable: URL?) -> Void

    static func discover(sources: [CustomAppSource], defaults: UserDefaults?,
                         watchInstallation: WatchInstallation? = nil) -> ScanResult {
        discover(roots: roots, additional: supplemental, sources: sources, defaults: defaults,
                 watchInstallation: watchInstallation)
    }

    static func discover(roots: [URL], additional: [URL] = [], sources: [CustomAppSource],
                         defaults: UserDefaults? = nil, watchInstallation: WatchInstallation? = nil) -> ScanResult {
        let snapshot = defaults.map(HistorySnapshot.init)
        let manager = FileManager.default
        var byPath = [String: Candidate]()
        var paths = [String]()
        var issues = [String: String]()
        let preferences = Locale.preferredLanguages.map(Locale.Language.init(identifier:))
        func add(_ app: Candidate) {
            let path = app.installation.path
            // A custom source cannot take over an existing built-in entry.
            if byPath[path] == nil { paths.append(path) }
            else if app.isCustom || (try? app.url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return }
            byPath[path] = app
        }
        func inspect(_ url: URL, custom: Bool) -> Candidate? {
            autoreleasepool {
                entry(url, preferences: preferences, isCustom: custom) { executable in
                    watchInstallation?(url, executable)
                }
            }
        }
        func addDefault(_ url: URL) {
            if let app = inspect(url, custom: false) { add(app) }
        }
        for root in roots {
            guard let entries = manager.enumerator(at: root, includingPropertiesForKeys: [],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var candidates: [URL] = []
            for case let url as URL in entries {
                if url.pathExtension.lowercased() == "app" {
                    entries.skipDescendants()
                    candidates.append(url)
                } else if entries.level >= 3 {
                    // Avoid scanning deep SDK, cache and third-party support trees.
                    entries.skipDescendants()
                }
            }
            // Resolve duplicate bundle IDs consistently, preferring top-level installations.
            candidates.sort {
                let a = $0.pathComponents.count, b = $1.pathComponents.count
                return a == b ? $0.path < $1.path : a < b
            }
            candidates.forEach(addDefault)
        }
        additional.forEach(addDefault)
        for source in sources {
            issues[source.id] = scanCustom(source, inspect: { inspect($0, custom: true) }, add: add)
        }
        var history = snapshot?.records ?? [:]
        var apps = [AppEntry]()
        let groups = Dictionary(grouping: paths.compactMap { byPath[$0] }) { $0.bundleID.lowercased() }
        for (id, group) in groups {
            if id.isEmpty {
                apps += group.map { $0.entry(layoutID: $0.installation.path, distinguish: false) }
                continue
            }
            if id == "com.apple.campo" && groups["com.apple.siri.launcher"] != nil { continue }
            apps += resolve(group, id: id, slots: &history[id, default: []])
        }
        apps.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
        return ScanResult(apps: apps, issues: issues, persistHistory: snapshot?.prepareWrite(history) ?? {})
    }

    private static func scanCustom(_ source: CustomAppSource, inspect: (URL) -> Candidate?,
                                   add: (Candidate) -> Void) -> String? {
        let isApp = source.kind == .app
        let missing = isApp ? "找不到应用" : "找不到文件夹"
        var url = source.url
        // A source can outlive several removals and remounts.
        url.removeAllCachedResourceValues()
        guard url.isFileURL, !url.pathComponents.dropLast().contains(where: { $0.lowercased().hasSuffix(".app") })
        else { return "请选择独立的应用或文件夹" }
        do {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey, .isPackageKey])
            guard values.isDirectory == true else { return missing }
            guard values.isReadable != false else { return "没有访问权限" }
            if isApp {
                guard let app = inspect(url) else { return "应用不可用" }
                add(app)
            } else {
                guard values.isPackage != true, url.pathExtension.lowercased() != "app",
                      url.resolvingSymlinksInPath().path == url.standardizedFileURL.path
                else { return "文件夹不可用" }
                // Do not descend into subdirectories or other packages.
                let items = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [],
                                                                       options: .skipsHiddenFiles)
                let apps = items.filter { $0.pathExtension.lowercased() == "app" }
                for child in apps.sorted(by: { $0.path < $1.path }) {
                    if let app = inspect(child) { add(app) }
                }
            }
            return nil
        } catch let error as CocoaError {
            switch error.code {
            case .fileReadNoSuchFile, .fileNoSuchFile: return missing
            case .fileReadNoPermission: return "没有访问权限"
            default: return isApp ? "无法读取应用" : "无法读取文件夹"
            }
        } catch {
            return isApp ? "无法读取应用" : "无法读取文件夹"
        }
    }

    private static func validCustomURL(_ url: URL) -> URL? {
        // The picker saves resolved paths. Never follow a replacement link or
        // an unselected link inside a custom folder to another installation.
        guard url.pathExtension.lowercased() == "app", !url.lastPathComponent.hasPrefix("."),
              url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
              let values = try? url.resourceValues(forKeys: [.isHiddenKey, .isDirectoryKey]),
              values.isDirectory == true, values.isHidden != true else { return nil }
        // A directory listing can return /private/var where the picker
        // returned /var. Keep one URL when either source is later removed.
        return url.standardizedFileURL
    }

    static func isCurrentCustomApp(_ app: AppEntry) -> Bool {
        var url = app.url
        url.removeAllCachedResourceValues()
        guard app.isCustom, let current = entry(url, preferences: [], isCustom: true) else { return false }
        return current.bundleID == app.bundleID && current.installation.version == app.version
    }

    private static func resolve(_ group: [Candidate], id: String, slots: inout [Installation]) -> [AppEntry] {
        // Candidates arrive in root/depth order. An already selected copy wins
        // over a newly installed duplicate, including across launcher restarts.
        func preference(_ item: Installation) -> Int {
            if slots.contains(item) { return 2 }
            return slots.contains { $0.path == item.path } ? 1 : 0
        }
        var selected = [Candidate]()
        for app in group {
            if let version = app.installation.version,
               let i = selected.firstIndex(where: { $0.installation.version == version }) {
                if preference(app.installation) > preference(selected[i].installation) { selected[i] = app }
            } else {
                // Without version metadata each real path is a distinct copy.
                selected.append(app)
            }
        }

        // Reserve all path matches before matching moved copies by version.
        // Otherwise a new copy of yesterday's version could steal an upgrade's layout.
        var remaining = Array(slots.indices)
        var assigned = [Int: Int]()
        func match(_ same: (Installation, Installation) -> Bool) {
            for i in selected.indices where assigned[i] == nil {
                if let index = remaining.firstIndex(where: { same(slots[$0], selected[i].installation) }) {
                    assigned[i] = remaining.remove(at: index)
                }
            }
        }
        match { $0.path == $1.path }
        match { $0.version != nil && $0.version == $1.version }
        // A single installation may move and upgrade in the same update.
        if slots.count == 1 && selected.count == 1 && selected[0].installation.version != nil {
            assigned[0] = 0
        }
        return selected.enumerated().map { i, app in
            let slot = assigned[i] ?? slots.count
            if slot == slots.count { slots.append(app.installation) }
            else { slots[slot] = app.installation }
            let key = slot == 0 ? id : "\(id)#\(slot)"
            let distinguish = selected.indices.contains { $0 != i && selected[$0].name == app.name }
            return app.entry(layoutID: key, distinguish: distinguish)
        }
    }

    private static func entry(_ source: URL, preferences: [Locale.Language], isCustom: Bool,
                              incomplete: (URL?) -> Void = { _ in }) -> Candidate? {
        guard let url = isCustom ? validCustomURL(source) : source else { return nil }
        // Bundle can retain an empty or obsolete executableURL for the lifetime of
        // the launcher if Finder was still copying the package on the first scan.
        guard let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any], !info.isEmpty
        else { incomplete(nil); return nil }
        let id = (info["CFBundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = id.lowercased()
        if identifier == "com.apple.apps.launcher" || identifier == "local.lightpad.launcher"
            || (!id.isEmpty && identifier == Bundle.main.bundleIdentifier?.lowercased()) { return nil }
        // LSUIElement can identify a standalone menu bar app, so keep those launchable.
        for key in ["LSBackgroundOnly", "LSApplicationLaunchProhibited"] {
            if let flag = info[key] as? NSNumber, flag.boolValue { return nil }
            if let flag = info[key] as? NSString, flag.boolValue { return nil }
        }
        let executable: URL
        if let name = info["CFBundleExecutable"] as? String, !name.isEmpty {
            guard name != ".", name != "..", !name.contains("/"), !name.contains("\0") else { return nil }
            let declared = url.appendingPathComponent("Contents/MacOS", isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
            if FileManager.default.fileExists(atPath: declared.path) {
                executable = declared
            } else if let alternate = Bundle(url: url)?.executableURL, alternate.lastPathComponent == name {
                // Some wrapped applications keep their binary outside Contents/MacOS.
                executable = alternate
            } else { incomplete(declared); return nil }
        } else if let inferred = Bundle(url: url)?.executableURL {
            executable = inferred
        } else { incomplete(nil); return nil }
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              (try? executable.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false,
              let bundle = Bundle(url: url)
        else { incomplete(executable); return nil }
        let names = ["CFBundleDisplayName", "CFBundleName"]
        let raw = names.compactMap { info[$0] as? String }
        // CLI tools and minimal app bundles can default to English even on a Chinese Mac.
        let localized = names.compactMap { key -> String? in
            if #available(macOS 15.4, *) {
                let value = bundle.localizedString(forKey: key, value: nil, table: "InfoPlist",
                                                   localizations: preferences)
                return value == key ? nil : value
            }
            return bundle.localizedInfoDictionary?[key] as? String
        }
        let stem = url.deletingPathExtension().lastPathComponent
        let name = (localized + raw + [stem]).first { !$0.isEmpty && !$0.hasPrefix("$(") } ?? stem
        var aliases = raw + [executable.lastPathComponent]
        // In mainland builds, neither the executable nor the plist contains the English brand.
        if id == "com.tencent.WeWorkMac" { aliases += ["WeCom", "WeWork"] }
        let version = ["CFBundleShortVersionString", "CFBundleVersion"].compactMap { key -> String? in
            let value = (info[key] as? String ?? (info[key] as? NSNumber)?.stringValue)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value, !value.isEmpty, !value.hasPrefix("$(") else { return nil }
            return value
        }.first
        let installation = Installation(path: url.resolvingSymlinksInPath().path, version: version)
        return Candidate(url: url, bundleID: id, name: name, aliases: aliases, installation: installation, isCustom: isCustom)
    }

    static func search(_ query: String, in apps: [AppEntry]) -> [AppEntry] {
        let key = SearchKey.normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !key.isEmpty else { return apps }
        var byRank = Array(repeating: [AppEntry](), count: 7)
        for app in apps {
            let score = app.keys.reduce(app.alias?.key.rank(key) ?? 0) { max($0, $1.rank(key)) }
            if score > 0 { byRank[score].append(app) }
        }
        return byRank.reversed().flatMap { $0 }
    }
}
