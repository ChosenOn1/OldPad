import Foundation

// No preferences, installed applications or running launcher are touched.
private final class LayoutDefaults: UserDefaults {
    var values = [String: Any]()
    var deny: String?
    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func set(_ value: Int, forKey key: String) { set(value as Any, forKey: key) }
    override func set(_ value: Any?, forKey key: String) {
        if key != deny { values[key] = value }
    }
}

@main
struct LayoutStorageTest {
    typealias Keys = LayoutStorage

    static func main() throws {
        let prefs = LayoutDefaults()
        let apps = ["a", "b", "c", "d"].map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/\($0).app"), name: $0, bundleID: $0)
        }
        let original = ["d", "c", "b", "a"]
        func bytes(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
        func pages(_ store: CollectionStore) -> GridPages { store.pages(apps, capacity: 35, columns: 7) }
        let legacy = try bytes(["order": original, "records": [], "pageSizes": [2,2]])
        let future = try bytes(["schemaVersion": Keys.schema + 1, "records": [], "order": original])
        prefs.values[Keys.legacy] = legacy
        precondition(Keys.admit(prefs, build: 2) == nil && prefs.values[Keys.highestBuild] as? Int == 2)
        let first = CollectionStore(defaults: prefs)
        precondition(first.recovery == nil && pages(first).ranges == [0..<2,2..<4])
        precondition(pages(first).items.map(\.name) == original)
        precondition(prefs.data(forKey: Keys.legacy) == legacy && prefs.data(forKey: Keys.migration) == legacy)
        let primary = prefs.data(forKey: Keys.key)!
        let json = try JSONSerialization.jsonObject(with: primary) as! [String: Any]
        precondition(json["schemaVersion"] as? Int == Keys.schema)
        prefs.values[Keys.legacy] = Data([0])
        precondition(pages(CollectionStore(defaults: prefs)).items.map(\.name) == original)
        precondition(Keys.admit(prefs, build: 2) == nil && Keys.admit(prefs, build: 1) != nil)
        precondition(prefs.values[Keys.highestBuild] as? Int == 2)
        prefs.values[Keys.key] = future
        precondition(Keys.admit(prefs, build: 4) != nil && prefs.values[Keys.highestBuild] as? Int == 2)
        let blocked = CollectionStore(defaults: prefs)
        _ = pages(blocked)
        precondition(!blocked.confirmRecovery() && prefs.data(forKey: Keys.key) == future)
        let unknown = LayoutDefaults()
        unknown.values[Keys.legacy] = future
        precondition(Keys.admit(unknown, build: 2) != nil && unknown.values[Keys.highestBuild] == nil)
        unknown.values[Keys.highestBuild] = true
        unknown.values[Keys.legacy] = nil
        precondition(Keys.admit(unknown, build: 2) != nil)
        print("Build and schema gates, migration, original bytes and isolation passed")

        let broken = Data([0xff])
        prefs.values[Keys.key] = broken
        prefs.values[Keys.previous] = primary
        let rescued = CollectionStore(defaults: prefs)
        precondition(rescued.recovery == .backup && pages(rescued).items.map(\.name) == original)
        rescued.setHidden(true, for: apps[0])
        precondition(prefs.data(forKey: Keys.key) == broken && prefs.data(forKey: Keys.previous) == primary)
        precondition(rescued.confirmRecovery() && !rescued.confirmRecovery())
        precondition(prefs.data(forKey: Keys.damaged) == broken && prefs.data(forKey: Keys.previous) == primary)
        let restored = CollectionStore(defaults: prefs)
        precondition(restored.recovery == nil && restored.hiddenApps(in: apps).map(\.name) == ["a"])
        let beforeChange = prefs.data(forKey: Keys.key)
        restored.setAlias("C", for: apps[2])
        precondition(prefs.data(forKey: Keys.previous) == beforeChange)
        prefs.values[Keys.key] = broken
        prefs.values[Keys.previous] = future
        precondition(pages(CollectionStore(defaults: prefs)).items.map(\.name) == original)
        print("Temporary backup preview, explicit recovery, repeat protection and rolling copy passed")

        let id = UUID()
        let record: [String: Any] = ["id": id.uuidString, "title": "常用", "anchor": "a", "members": ["a","b"]]
        let partial: [String: Any] = ["schemaVersion": Keys.schema, "records": [record, "invalid"],
            "order": ["a","b","c","d"], "pageSizes": [Int.max,1], "hidden": ["d", 1],
            "aliases": ["c": "编辑", "a": false], "futureFlag": true]
        let partialBytes = try bytes(partial)
        let bad = LayoutDefaults()
        bad.values[Keys.key] = partialBytes
        let repair = CollectionStore(defaults: bad)
        precondition(repair.recovery == .partial)
        precondition(pages(repair).items.map(\.name) == ["常用","编辑"])
        precondition(repair.hiddenApps(in: apps).map(\.name) == ["d"])
        precondition(repair.folderID(containing: apps[1]) == id)
        precondition(bad.data(forKey: Keys.key) == partialBytes)
        bad.values[Keys.key] = primary
        precondition(!repair.confirmRecovery() && bad.data(forKey: Keys.key) == primary)
        for invalid: Any in [broken, "wrong type", try bytes(["unknown": true]), try bytes(["schemaVersion": "bad"])] {
            let empty = LayoutDefaults()
            empty.values[Keys.key] = invalid
            let store = CollectionStore(defaults: empty)
            precondition(store.recovery == .empty && pages(store).items.count == apps.count)
            store.setAlias("new", for: apps[0])
            precondition((empty.values[Keys.key] as? NSObject) == (invalid as? NSObject))
            empty.deny = Keys.damaged
            precondition(!store.confirmRecovery() && (empty.values[Keys.key] as? NSObject) == (invalid as? NSObject))
        }
        let denied = LayoutDefaults()
        denied.values[Keys.legacy] = legacy
        denied.deny = Keys.migration
        let protected = CollectionStore(defaults: denied)
        precondition(protected.recovery == .conflict && pages(protected).items.map(\.name) == original)
        precondition(denied.values[Keys.key] == nil && denied.data(forKey: Keys.legacy) == legacy)
        let stale = LayoutDefaults()
        precondition(Keys.admit(stale, build: 2) == nil)
        let old = CollectionStore(defaults: stale)
        _ = pages(old)
        let unchanged = stale.data(forKey: Keys.key)
        precondition(Keys.admit(stale, build: 3) == nil)
        old.setHidden(true, for: apps[1])
        precondition(old.recovery == .conflict && stale.data(forKey: Keys.key) == unchanged)
        print("Partial repair, unusable layout, denied backup and stale process protection passed")
    }
}
