// swiftc OldPad/AppCatalog.swift OldPad/Collections.swift OldPad/LayoutStorage.swift Tests/CatalogTest.swift -o /tmp/CatalogTest && /tmp/CatalogTest
import Foundation

private final class MemoryDefaults: UserDefaults {
    var values = [String: Data]()
    var writes = 0
    var wrongTypeKey: String?
    var afterRead: ((String) -> Void)?
    override func object(forKey key: String) -> Any? {
        defer { afterRead?(key) }
        if key == wrongTypeKey { return "unrecognized storage" }
        return values[key]
    }
    override func data(forKey key: String) -> Data? { values[key] }
    override func set(_ value: Any?, forKey key: String) {
        writes += 1
        values[key] = value as? Data
    }
}

@main
struct CatalogTest {
    private static let current = "OldPad.Installations.v1"
    private static let legacy = "LightPad.Installations.v1"

    private static func checkHistory(_ saved: Data, roots: [URL], original: URL, extra: URL) throws {
        func scan(_ defaults: MemoryDefaults, persist: Bool = true) -> [URL] {
            AppCatalog.scan(roots: roots, defaults: defaults, persistHistory: persist).map(\.url)
        }

        // Without the original installation history the earlier duplicate wins.
        let migrated = MemoryDefaults()
        migrated.values[legacy] = saved
        precondition(scan(migrated, persist: false) == [original] && migrated.writes == 0)
        precondition(scan(migrated) == [original] && migrated.writes == 1)
        precondition(migrated.values[legacy] == saved && migrated.values[current] != nil)
        migrated.values[legacy] = Data("{}".utf8)
        precondition(scan(migrated) == [original] && migrated.writes == 1)
        _ = AppCatalog.scan(roots: [extra], defaults: migrated, persistHistory: false)
        precondition(migrated.writes == 1)
        _ = AppCatalog.scan(roots: [extra], defaults: migrated)
        precondition(migrated.writes == 2 && migrated.values[legacy] == Data("{}".utf8))

        // Both corrupt input and additional fields must survive a scan that
        // discovers new apps. A valid older copy can still identify the primary.
        let future = try JSONSerialization.data(withJSONObject: [
            "sample.editor": [["path": original.path, "version": "16.2", "future": "keep"]]
        ])
        let invalid: [Data?] = [
            nil, Data([0xff]), Data("[]".utf8), future,
            Data(#"{"sample.editor":[{"path":""}]}"#.utf8),
            Data(#"{"sample.editor":[{"path":"/A.app"},{"path":"/A.app"}]}"#.utf8)
        ]
        for key in [legacy, current] {
            for value in invalid {
                let defaults = MemoryDefaults()
                if key == current { defaults.values[legacy] = saved }
                if let value { defaults.values[key] = value } else { defaults.wrongTypeKey = key }
                let snapshot = defaults.values
                let urls = scan(defaults)
                precondition(key != current || urls == [original])
                _ = AppCatalog.scan(roots: [extra], defaults: defaults)
                precondition(defaults.writes == 0 && defaults.values == snapshot)
            }
        }

        // Simulate a change immediately after the source snapshot was read.
        for (source, changed) in [(legacy, legacy), (legacy, current), (current, current)] {
            let defaults = MemoryDefaults()
            defaults.values[source] = saved
            defaults.afterRead = { [unowned defaults] key in
                guard key == source else { return }
                defaults.afterRead = nil
                defaults.values[changed] = future
            }
            _ = AppCatalog.scan(roots: [extra], defaults: defaults)
            precondition(defaults.values[changed] == future && defaults.writes == 0)
        }
        print("Isolated history migration, read-only fallback and concurrent change checks passed")
    }

    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }

        // Only create test bundles under the temporary root. Never execute them.
        func fixture(_ path: String, name: String, id: String, flags: [String: Any] = [:]) throws {
            let contents = root.appendingPathComponent(path + ".app/Contents", isDirectory: true)
            let bin = contents.appendingPathComponent("MacOS", isDirectory: true)
            try files.createDirectory(at: bin, withIntermediateDirectories: true)
            let info = flags.merging([
                "CFBundleDisplayName": name, "CFBundleIdentifier": id,
                "CFBundleExecutable": "test", "CFBundlePackageType": "APPL"
            ]) { a, _ in a }
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            let test = bin.appendingPathComponent("test")
            try Data().write(to: test)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: test.path)
        }

        let sameVersion = ["CFBundleShortVersionString": "4.0"]
        try fixture("Satellite", name: "卫星", id: "sample.satellite", flags: sameVersion)
        try fixture("Vendor/Suite/气象卫星", name: "气象卫星", id: "sample.work")
        try fixture("Old/Satellite", name: "重复项", id: "sample.Satellite", flags: sameVersion)
        try fixture("Satellite.app/Contents/Helpers/Helper", name: "内部组件", id: "sample.helper")
        try fixture("Agent", name: "菜单栏", id: "sample.agent", flags: ["LSUIElement": true])
        try fixture("TrayClock", name: "TrayClock", id: "sample.server", flags: ["LSUIElement": "YES"])
        try fixture("Daemon", name: "后台", id: "sample.daemon", flags: ["LSBackgroundOnly": "YES"])
        try fixture("Prohibited", name: "禁止", id: "sample.blocked", flags: ["LSApplicationLaunchProhibited": true])
        try fixture("Nested/Too/Deep/Agent", name: "过深", id: "sample.deep")
        try fixture("Apps", name: "App", id: "com.apple.apps.launcher")
        try fixture("OldPad", name: "OldPad", id: "local.lightpad.launcher")
        try fixture("Broken", name: "无效", id: "sample.broken")
        try files.removeItem(at: root.appendingPathComponent("Broken.app/Contents/MacOS/test"))
        try fixture(".Hidden", name: "隐藏", id: "sample.hidden")
        try fixture("Visual Studio Code", name: "Visual Studio Code", id: "sample.code")
        let entries = AppCatalog.scan(roots: [root])
        precondition(entries.count == 5)
        func names(_ term: String) -> [String] { AppCatalog.search(term, in: entries).map(\.name) }
        precondition(names("   ") == entries.map(\.name))
        precondition(names("TrayClock") == ["TrayClock"] && names("菜单栏") == ["菜单栏"])
        for query in ["卫星", "wx", "Ｗｘ", "wei xing", "wèixīng"] {
            precondition(names(query) == ["卫星", "气象卫星"], query)
        }
        precondition(names("satellite") == ["卫星"])
        precondition(names("qxwx") == ["气象卫星"])
        precondition(names("qixiangw") == ["气象卫星"])
        precondition(names("vsc") == ["Visual Studio Code"])
        precondition(names("StudioC") == ["Visual Studio Code"])
        precondition(names("不存在").isEmpty)

        let satellite = entries.first { $0.name == "卫星" }!
        let custom = satellite.decorated(alias: .init("工作聊天"), isHidden: true)
        for query in ["卫星", "Satellite", "wx", "工作聊天", "聊天", "gongzuo", "gzlt"] {
            let found = AppCatalog.search(query, in: [custom])
            precondition(found.first?.name == "工作聊天" && found.first?.isHidden == true)
            precondition(found.first?.originalName == "卫星" && found.first?.url == satellite.url)
        }
        let renamed = custom.decorated(alias: .init("私聊"), isHidden: false)
        precondition(AppCatalog.search("gzlt", in: [renamed]).isEmpty)
        precondition(AppCatalog.search("sl", in: [renamed]).first?.name == "私聊")
        let reset = renamed.decorated(alias: nil, isHidden: false)
        precondition(AppCatalog.search("私聊", in: [reset]).isEmpty)
        precondition(AppCatalog.search("wx", in: [reset]).first?.name == "卫星")
        let special = root.appendingPathComponent("Special")
        try fixture("Special/AI", name: "Siri", id: "com.apple.campo")
        precondition(AppCatalog.scan(roots: [special]).map(\.bundleID) == ["com.apple.campo"])
        try fixture("Special/Siri", name: "Siri", id: "com.apple.siri.launcher")
        precondition(AppCatalog.scan(roots: [special]).map(\.bundleID) == ["com.apple.siri.launcher"])
        try fixture("Special/A", name: "No version", id: "sample.unknown")
        try fixture("Special/B", name: "No version", id: "sample.unknown")
        try fixture("Special/C", name: "No ID", id: "", flags: sameVersion)
        try fixture("Special/D", name: "No ID", id: "", flags: sameVersion)
        try files.createSymbolicLink(at: special.appendingPathComponent("0.app"),
                                     withDestinationURL: special.appendingPathComponent("C.app"))
        let unknown = AppCatalog.scan(roots: [special])
        precondition(unknown.count == 5 && Set(unknown.map(\.layoutID)).count == 5)
        precondition(!unknown.contains { $0.url.lastPathComponent == "0.app" })
        precondition(unknown.filter { $0.bundleID.isEmpty }.allSatisfy {
            $0.layoutID == $0.url.resolvingSymlinksInPath().path
        })
        print("Menu tools, exclusions, Siri fallback, symlinks and missing metadata passed")

        let prefs = MemoryDefaults()
        let local = root.appendingPathComponent("Local"), user = root.appendingPathComponent("User")
        func scan() -> [AppEntry] { AppCatalog.scan(roots: [local, user], defaults: prefs) }
        func install(_ path: String, _ version: String, build: String = "12") throws {
            try fixture(path, name: "Editor", id: "sample.Editor",
                        flags: ["CFBundleShortVersionString": version, "CFBundleVersion": build])
        }
        try install("User/Original", "16.2")
        let original = scan()[0]
        precondition(prefs.values[current] != nil && prefs.values[legacy] == nil)
        precondition(original.name == "Editor" && original.layoutID == "sample.editor")
        try install("Local/Copy", "16.2", build: "15")
        let writes = prefs.writes
        precondition(scan().map(\.url) == [original.url] && prefs.writes == writes)
        precondition(AppCatalog.scan(roots: [local, user])[0].url.lastPathComponent == "Copy.app")
        try checkHistory(prefs.values[current]!, roots: [local, user], original: original.url, extra: special)
        try files.removeItem(at: original.url)
        let replacement = scan()[0]
        precondition(replacement.url.lastPathComponent == "Copy.app" && replacement.layoutID == original.layoutID)
        let saved = prefs.values
        precondition(AppCatalog.scan(roots: [], defaults: prefs).isEmpty && prefs.values == saved)

        // Start with a legacy layout. An alphabetically earlier version added
        // later must not replace the existing installation or inherit its alias.
        let oldStore = CollectionStore(defaults: prefs)
        let oldEntry = AppEntry(url: replacement.url, name: "Editor", bundleID: "sample.Editor")
        _ = oldStore.pages([oldEntry, satellite], capacity: 2)
        oldStore.setAlias("主力", for: oldEntry)
        try install("Local/Another", "15.4")
        let both = scan()
        precondition(both.map(\.name) == ["Editor 15.4", "Editor 16.2"])
        let other = both[0], primary = both[1]
        precondition(primary.layoutID == original.layoutID && other.layoutID != primary.layoutID)
        let oldSlots = MemoryDefaults()
        oldSlots.values[legacy] = prefs.values[current]
        let migrated = AppCatalog.scan(roots: [local, user], defaults: oldSlots)
        precondition(migrated.map(\.layoutID) == both.map(\.layoutID))
        precondition(oldSlots.values[legacy] == prefs.values[current] && oldSlots.writes == 1)
        let store = CollectionStore(defaults: prefs)
        let paged = store.pages(both + [satellite], capacity: 2)
        precondition(paged.items.map(\.name) == ["主力", "卫星", "Editor 15.4"])
        precondition(paged.ranges == [0..<2, 2..<3])
        precondition(AppCatalog.search("Editor 16.2", in: store.decorated(both)).map(\.name) == ["主力"])
        store.setAlias("备用", for: other)
        store.setHidden(true, for: other)
        let group = store.combine(satellite, with: primary)!
        precondition(store.hiddenApps(in: both).map(\.name) == ["备用"])
        precondition(AppCatalog.search("15.4", in: store.decorated(both)).first?.isHidden == true)
        try install("Local/Copy", "17.0")
        try install("Local/Another", "15.5")
        let updated = scan()
        let reloaded = CollectionStore(defaults: prefs)
        precondition(updated.map(\.version) == ["15.5", "17.0"])
        precondition(updated.map(\.layoutID) == both.map(\.layoutID))
        precondition(reloaded.hiddenApps(in: updated).map(\.name) == ["备用"])
        precondition(reloaded.folderID(containing: updated[1]) == group)
        precondition(reloaded.grid(updated + [satellite]).first?.folder?.apps.map(\.name) == ["主力", "卫星"])
        precondition(reloaded.grid([updated[0], satellite]).map(\.name) == ["卫星"])
        try files.removeItem(at: updated[1].url)
        let remaining = scan()
        precondition(remaining.count == 1 && remaining[0].name == "Editor" && remaining[0].layoutID == other.layoutID)
        try install("User/Restored", "17.0")
        precondition(scan().map(\.layoutID) == updated.map(\.layoutID))
        try install("Local/Another", "15.6")
        try install("Local/A", "15.5")
        let three = scan()
        precondition(three.count == 3 && Set(three.map(\.layoutID)).count == 3)
        precondition(three[1].layoutID == other.layoutID && three[0].layoutID != other.layoutID)
        try install("Local/Build", "", build: "26")
        precondition(scan().contains { $0.name == "Editor 26" && $0.version == "26" })
        print("Version selection, upgrade, duplicate fallback, layout, search and independent labels passed")
        print("Catalog tests passed")
    }
}
