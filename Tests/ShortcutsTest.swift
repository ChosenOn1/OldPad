import Foundation

// Isolated even when run next to a real installation of OldPad.
private final class ShortcutDefaults: UserDefaults {
    var values = [String: Data]()
    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value as? Data }
}

@main
struct ShortcutsTest {
    static func main() throws {
        let prefs = ShortcutDefaults()
        let apps = (0..<16).map { index in
            AppEntry(url: URL(fileURLWithPath: "/tmp/Shortcut\(index).app"), name: "App\(index)",
                     bundleID: index == 15 ? "sample.0" : "sample.\(index)",
                     layoutID: index == 15 ? "sample.0#1" : nil)
        }
        let a = apps[0], b = apps[1]
        let existing = Array(apps.prefix(10))
        let group = UUID(), second = UUID()
        let legacy = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 2,
            "records": [
                ["title": "One", "id": group.uuidString, "anchor": a.layoutID,
                 "members": [a.layoutID, b.layoutID]],
                ["title": "Two", "id": second.uuidString, "anchor": apps[5].layoutID,
                 "members": [apps[5].layoutID, apps[6].layoutID], "large": true]
            ],
            "order": existing.map(\.layoutID), "pageSizes": [5, 5],
            "aliases": [a.layoutID: "Browser"], "hidden": [apps[8].layoutID],
            "hiddenOrder": [apps[8].layoutID]
        ])
        prefs.values[LayoutStorage.key] = legacy
        var store = CollectionStore(defaults: prefs)
        func pages(_ entries: [AppEntry]) -> GridPages { store.pages(entries, capacity: 9, columns: 3) }
        func member(_ id: UUID, _ app: AppEntry) -> AppEntry {
            store.grid(existing).compactMap(\.folder).first { $0.id == id }!.apps.first { $0.appID == app.appID }!
        }
        func reload() {
            store = CollectionStore(defaults: prefs)
            precondition(store.recovery == nil)
        }
        let before = pages(existing)
        precondition(before.ranges == [0..<4, 4..<7] && before.items[4].isLarge)
        precondition(member(group, a).name == "Browser" && store.hiddenApps(in: existing).count == 1)
        precondition(prefs.values == [LayoutStorage.key: legacy])
        precondition(store.createShortcut(a, in: second))
        let twin = member(second, a)
        precondition(twin.iconID != a.iconID && twin.appID == a.appID && twin.url == a.url)
        precondition(prefs.values[LayoutStorage.previous] == legacy)
        let created = prefs.values
        precondition(!store.createShortcut(a, in: second) && !store.createShortcut(twin, in: group))
        precondition(!store.moveOut(twin, from: second, to: .folder(group), catalog: existing))
        precondition(!store.createShortcut(apps[8], in: group))
        precondition(prefs.values == created)
        reload()
        precondition(pages(existing).ranges == before.ranges && member(second, a).iconID == twin.iconID)
        precondition(pages(existing.filter { $0.appID != a.appID }).items.first?.url == b.url)
        precondition(prefs.values == created && pages(existing).ranges == before.ranges)
        precondition(store.removeShortcut(a))
        precondition(!store.removeShortcut(a) && !store.removeShortcut(twin))
        reload()
        let surviving = pages(existing)
        precondition(surviving.items[0].url == b.url && surviving.ranges == before.ranges)
        precondition(store.decorated(existing).first?.iconID == twin.iconID && !store.containsIcon(a))
        precondition(store.iconIDs(for: a) == [twin.iconID])
        precondition(member(second, a).name == "Browser")
        print("v2 lazy load, backup, partial scan, anchor release and sole generated icon after restart passed")

        // A surviving generated ID is just as movable as a legacy ID.
        precondition(store.moveOut(twin, from: second, to: .position(0), catalog: existing, page: 0))
        precondition(pages(existing).items[0].app?.iconID == twin.iconID)
        let third = store.combine(apps[3], with: apps[2])!
        precondition(store.createShortcut(twin, in: third))
        let clone = member(third, a)
        precondition(store.createShortcut(clone, in: second))
        let last = member(second, a)
        precondition(Set(store.iconIDs(for: a)) == [twin.iconID, clone.iconID, last.iconID])
        store.setAlias("Work", for: last)
        precondition(member(third, a).name == "Work" && member(second, a).name == "Work")
        store.remove(apps[2], from: third)
        store.remove(apps[5], from: second)
        precondition(store.grid(existing).compactMap(\.folder).allSatisfy { $0.apps.count == 2 })
        store.setHidden(true, for: clone)
        reload()
        precondition(pages(existing).items.allSatisfy { $0.folder == nil && $0.app?.appID != a.appID })
        precondition(store.hiddenApps(in: apps).map(\.appID) == [apps[8].appID, a.appID])
        precondition(store.iconIDs(for: a).count == 1)
        _ = pages(apps)
        let hidden = store.hiddenApps(in: apps).last!
        store.setHidden(false, for: hidden)
        reload()
        let restored = pages(apps)
        precondition(restored.items.last?.app?.appID == a.appID && restored.items.last?.name == "Work")
        precondition(restored.items.filter { $0.app?.appID == a.appID }.count == 1)
        precondition(restored.items.filter { $0.app?.bundleID == a.bundleID }.count == 2)
        print("Independent movement, shared aliases, hide across groups and single restore after more installs passed")

        let clean = ShortcutDefaults()
        let removal = CollectionStore(defaults: clean)
        _ = removal.pages(apps, capacity: 35, columns: 7)
        let rootGroup = removal.combine(b, with: a)!
        let filled = removal.combine(apps[3], with: apps[2])!
        precondition(removal.resize(filled, large: true) == nil)
        for i in 4...10 { precondition(removal.add(apps[i], to: filled)) }
        _ = removal.grid(apps.filter { $0.appID != apps[10].appID })
        precondition(removal.destinations(for: a).isEmpty) // already in rootGroup and filled reserves the offline slot
        precondition(removal.destinations(for: apps[12]) == [rootGroup])
        _ = removal.grid(apps)
        let snapshot = clean.values
        precondition(!removal.createShortcut(a, in: filled) && clean.values == snapshot)
        let pair = removal.combine(apps[13], with: apps[12])!
        precondition(removal.createShortcut(a, in: pair))
        removal.remove(apps[12], from: pair)
        precondition(removal.resize(pair, large: true) == nil)
        precondition(removal.createShortcut(apps[15], in: rootGroup))
        removal.setAlias("Temporary", for: a)
        removal.didUninstall(a.appID)
        let after = CollectionStore(defaults: clean)
        let installed = Array(apps.dropFirst())
        let remaining = after.pages(installed, capacity: 35, columns: 7)
        precondition(after.iconIDs(for: a).isEmpty && remaining.items.contains { $0.url == apps[13].url })
        precondition(remaining.items.first?.folder?.apps.map(\.appID) == [b.appID, apps[15].appID])
        precondition(after.iconIDs(for: apps[15]).count == 2)
        let reinstalled = after.pages(apps, capacity: 35, columns: 7)
        precondition(reinstalled.items.last?.url == a.url && reinstalled.items.last?.name == a.name)
        precondition(after.iconIDs(for: a).count == 1)
        print("Full group rejection, verified uninstall, other installation and fresh reinstall passed")

        // Explicitly removing an icon releases the sole non-hidden sibling.
        // An offline sibling, in contrast, still owns a position.
        let secondary = CollectionStore(defaults: nil)
        _ = secondary.pages(existing, capacity: 9, columns: 3)
        let small = secondary.combine(apps[2], with: b)!
        precondition(secondary.createShortcut(a, in: small))
        secondary.setHidden(true, for: b)
        secondary.setHidden(true, for: a)
        precondition(secondary.folderID(containing: apps[2]) == nil)
        secondary.setHidden(false, for: b)
        precondition(secondary.grid(existing).allSatisfy { $0.folder == nil })

        let split = ShortcutDefaults()
        split.values[LayoutStorage.key] = legacy
        let allHidden = CollectionStore(defaults: split)
        _ = allHidden.pages(existing, capacity: 9, columns: 3)
        precondition(allHidden.resize(second, large: false) == nil)
        precondition(allHidden.createShortcut(a, in: second))
        for app in existing { allHidden.setHidden(true, for: app) }
        precondition(allHidden.grid(existing).isEmpty)
        let reopened = CollectionStore(defaults: split)
        for app in existing { reopened.setHidden(false, for: app) }
        let result = reopened.pages(existing, capacity: 9, columns: 3)
        precondition(result.ranges.count == 2 && result.range(on: 0).count == 4)
        precondition(result.items.last?.app?.appID == a.appID && reopened.iconIDs(for: a).count == 1)
        print("Hidden siblings and all-hidden restoration preserve unrelated manual pages")
    }
}
