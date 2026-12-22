import Foundation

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
    let appID: AppID
    private(set) var iconID: IconID
    var layoutID: String { appID.rawValue }
    fileprivate let keys: [SearchKey]
    fileprivate var alias: Alias?

    init(url: URL, name: String, bundleID: String, version: String? = nil,
         layoutID: String? = nil, aliases: [String] = []) {
        self.url = url
        self.originalName = name
        self.bundleID = bundleID
        self.version = version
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
        private let source: Data?
        private let fromLegacy: Bool
        private let writable: Bool

        init(_ defaults: UserDefaults) {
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

        func persist(_ updated: History, to defaults: UserDefaults) {
            // Copy a valid legacy map even when this scan found no changes.
            guard writable, updated != records || (fromLegacy && source != nil),
                  let data = try? JSONEncoder().encode(updated) else { return }
            // The scan may have taken long enough for another writer to modify
            // either the migration source or the destination.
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

    private struct Candidate {
        let url: URL
        let bundleID: String
        let name: String
        let aliases: [String]
        let installation: Installation

        func entry(layoutID: String, distinguish: Bool) -> AppEntry {
            var title = name
            var searchNames = aliases
            if let version = installation.version {
                if distinguish && !name.hasSuffix(" " + version) { title += " " + version }
                searchNames += [version, name] + ([name] + aliases).map { $0 + " " + version }
            }
            return AppEntry(url: url, name: title, bundleID: bundleID, version: installation.version,
                            layoutID: layoutID, aliases: searchNames)
        }
    }

    /// Called from the app's serial scanning queue. Only the production caller
    /// supplies standard defaults. Probes and QA scans leave user data alone.
    static func scan(defaults: UserDefaults? = nil, persistHistory: Bool = true) -> [AppEntry] {
        // Safari is a hidden symlink on recent macOS versions. Finder lives outside the roots.
        scan(roots: roots, additional: [
            URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)
        ], defaults: defaults, persistHistory: persistHistory)
    }

    static func scan(roots: [URL], additional: [URL] = [], defaults: UserDefaults? = nil,
                     persistHistory: Bool = true) -> [AppEntry] {
        let snapshot = defaults.map(HistorySnapshot.init)
        let manager = FileManager.default
        var byPath = [String: Candidate]()
        var paths = [String]()
        let preferences = Locale.preferredLanguages.map(Locale.Language.init(identifier:))
        func add(_ url: URL) {
            guard let app = autoreleasepool(invoking: { entry(url, preferences: preferences) }) else { return }
            let path = app.installation.path
            // Prefer a real .app over an alias pointing to the same installation.
            if byPath[path] == nil { paths.append(path) }
            else if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return }
            byPath[path] = app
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
            candidates.forEach(add)
        }
        additional.forEach(add)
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
        if persistHistory, let defaults { snapshot?.persist(history, to: defaults) }
        return apps.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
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

    private static func entry(_ url: URL, preferences: [Locale.Language]) -> Candidate? {
        // Read current metadata even when Foundation has cached a bundle at this URL.
        guard let bundle = Bundle(url: url),
              let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any],
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path)
        else { return nil }
        let id = (info["CFBundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = id.lowercased()
        if identifier == "com.apple.apps.launcher" || identifier == "local.lightpad.launcher"
            || (!id.isEmpty && identifier == Bundle.main.bundleIdentifier?.lowercased()) { return nil }
        // LSUIElement can identify a standalone menu bar app, so keep those launchable.
        for key in ["LSBackgroundOnly", "LSApplicationLaunchProhibited"] {
            if let flag = info[key] as? NSNumber, flag.boolValue { return nil }
            if let flag = info[key] as? NSString, flag.boolValue { return nil }
        }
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
        return Candidate(url: url, bundleID: id, name: name, aliases: aliases, installation: installation)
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
