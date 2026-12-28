import Foundation

// Exercise the real encoder and decoder without touching the user's defaults.
private final class TestDefaults: UserDefaults {
    var values = [String: Data]()
    var writes = 0
    override func data(forKey key: String) -> Data? { values[key] }
    override func set(_ value: Any?, forKey key: String) {
        if key == LayoutStorage.key { writes += 1 }
        values[key] = value as? Data
    }
}

@main
struct CollectionsTest {
    static func main() throws {
        func app(_ name: String, _ id: String) -> AppEntry {
            AppEntry(url: URL(fileURLWithPath: "/Applications/\(name).app"), name: name, bundleID: id)
        }
        let a = app("卫星", "Test.Satellite"), b = app("B", ""), c = app("C", "test.C")
        let d = app("D", "test.D"), e = app("E", "test.E"), f = app("F", "test.F")
        let catalog = [a, b, c, d, e, f]
        let defaults = TestDefaults()
        let store = CollectionStore(defaults: defaults)
        precondition(a.layoutID == "test.satellite" && b.layoutID == b.url.resolvingSymlinksInPath().path)
        precondition(store.grid(catalog).compactMap(\.app).map(\.url) == catalog.map(\.url))
        precondition(store.combine(a, with: a) == nil)
        let id = store.combine(a, with: c)!
        precondition(defaults.values[LayoutStorage.key] != nil, "Use the guarded layout key")
        let grid = store.grid(catalog)
        precondition(grid.map(\.name) == ["B", "未命名", "D", "E", "F"])
        precondition(grid[1].folder?.id == id && grid[1].url == nil)
        precondition(grid[1].folder?.apps.map(\.name) == ["C", "卫星"])
        precondition(!store.add(a, to: id) && store.combine(a, with: d) == nil)
        precondition(!store.add(d, to: UUID()))
        precondition(store.add(b, to: id))
        store.rename(id, to: "  通讯  ")
        store.rename(id, to: "  ")
        store.move(c, in: id, to: 2)
        let second = store.combine(d, with: f)!
        precondition(!store.add(d, to: id))
        precondition(AppCatalog.search("wx", in: catalog).first?.url == a.url)

        let restored = CollectionStore(defaults: defaults)
        let full = restored.grid(catalog)
        precondition(full.map(\.name) == ["通讯", "E", "未命名"])
        precondition(full[0].folder?.apps.map(\.name) == ["卫星", "B", "C"])
        precondition(full[2].folder?.id == second)
        let snapshot = defaults.values
        precondition(restored.grid([]).isEmpty)
        precondition(restored.grid([a, e]).map(\.url) == [a.url, e.url])
        precondition(defaults.values == snapshot)
        let updated = app("Satellite", "TEST.SATELLITE")
        let partial = restored.grid([updated, b, e])
        precondition(partial[0].folder?.id == id)
        precondition(partial[0].folder?.apps.first?.url == updated.url)
        precondition(defaults.values == snapshot)
        restored.move(updated, in: id, to: 1)
        precondition(restored.grid(catalog)[0].folder?.apps.map(\.name) == ["B", "卫星", "C"])
        restored.remove(c, from: id)
        precondition(restored.grid(catalog).map(\.name) == ["通讯", "C", "E", "未命名"])
        restored.remove(a, from: id)
        precondition(restored.grid(catalog).map(\.name) == ["B", "卫星", "C", "E", "未命名"])
        restored.dissolve(second)
        let expanded = CollectionStore(defaults: defaults).grid(catalog)
        precondition(expanded.map(\.name) == ["B", "卫星", "C", "E", "F", "D"])

        let isolated = CollectionStore(defaults: nil)
        let old = isolated.combine(f, with: b)!
        isolated.add(c, to: old)
        isolated.move(b, in: old, to: 2)
        precondition(isolated.grid(catalog).map(\.name) == ["卫星", "未命名", "D", "E"])
        precondition(isolated.grid([a, b, d]).map(\.name) == ["卫星", "B", "D"])
        let new = isolated.combine(b, with: d)!
        let regrouped = isolated.grid(catalog)
        precondition(regrouped.compactMap(\.folder).first(where: { $0.id == new })?.apps.map(\.name) == ["D", "B"])
        precondition(regrouped.compactMap(\.folder).first(where: { $0.id == old })?.apps.map(\.name) == ["F", "C"])

        let key = LayoutStorage.legacy
        let oldLayout = TestDefaults()
        oldLayout.values[key] = try JSONSerialization.data(withJSONObject: [
            "records": [["id": id.uuidString, "title": "Old", "anchor": c.layoutID, "members": [c.layoutID, b.layoutID]]],
            "order": [c.layoutID, a.layoutID, b.layoutID]
        ])
        let upgraded = CollectionStore(defaults: oldLayout)
        precondition(upgraded.grid(catalog).map(\.name) == ["Old", "卫星", "D", "E", "F"])
        upgraded.setAlias("  工作聊天  ", for: a)
        upgraded.setHidden(true, for: b)
        let afterUpgrade = CollectionStore(defaults: oldLayout)
        let decorated = afterUpgrade.decorated(catalog)
        precondition(decorated.map(\.url) == catalog.map(\.url))
        precondition(afterUpgrade.grid(catalog).map(\.name) == ["C", "工作聊天", "D", "E", "F"])
        precondition(afterUpgrade.folderID(containing: b) == id)
        precondition(AppCatalog.search("b", in: decorated).first?.isHidden == true)
        precondition(AppCatalog.search("gzlt", in: decorated).first?.originalName == "卫星")
        precondition(afterUpgrade.decorated([updated]).first?.name == "工作聊天")
        let noChanges = oldLayout.writes
        afterUpgrade.setAlias("工作聊天", for: decorated[0])
        afterUpgrade.setHidden(true, for: decorated[1])
        precondition(oldLayout.writes == noChanges)
        afterUpgrade.setAlias("  ", for: decorated[0])
        afterUpgrade.setHidden(false, for: decorated[1])
        precondition(afterUpgrade.decorated(decorated).map(\.name) == catalog.map(\.name))
        precondition(!afterUpgrade.decorated(decorated).contains(where: \.isHidden))
        precondition(afterUpgrade.grid(decorated).first?.folder?.apps.map(\.name) == ["C", "B"])
        let damaged = TestDefaults()
        damaged.values[key] = Data([0xff])
        precondition(CollectionStore(defaults: damaged).grid(catalog).map(\.name) == catalog.map(\.name))
        let badRecords: [[String: Any]] = [
            ["id": id.uuidString, "title": "", "members": [a.layoutID, b.layoutID, a.layoutID], "anchor": "stale"],
            ["id": second.uuidString, "title": "duplicate", "members": [a.layoutID, c.layoutID], "anchor": c.layoutID]
        ]
        damaged.values[key] = try JSONSerialization.data(withJSONObject: badRecords)
        let safe = CollectionStore(defaults: damaged).grid(catalog)
        precondition(safe.first?.folder?.id == id)
        let flattened = safe.flatMap { $0.folder?.apps ?? [$0.app!] }
        precondition(flattened.map(\.layoutID) == catalog.map(\.layoutID))

        // Move the folder across apps and another folder. Both gaps next
        // to the source leave it in place without making the order manual.
        for gap in 0...4 {
            let saved = TestDefaults()
            let source = CollectionStore(defaults: saved)
            let group = source.combine(a, with: c)!
            source.rename(group, to: "常用")
            source.move(c, in: group, to: 1)
            let other = source.combine(d, with: f)!
            let writes = saved.writes
            let changed = gap != 1 && gap != 2
            precondition(source.moveFolder(group, to: gap, catalog: catalog) == changed)
            precondition(saved.writes == writes + (changed ? 1 : 0))
            let target = gap > 1 ? gap - 1 : gap
            var names = ["B", "E", "未命名"]
            names.insert("常用", at: target)
            let reload = CollectionStore(defaults: saved).grid(catalog)
            precondition(reload.map(\.name) == names)
            precondition(reload[target].folder?.id == group)
            precondition(reload[target].folder?.apps.map(\.name) == ["卫星", "C"])
            precondition(reload.first(where: { $0.folder?.id == other })?.folder?.apps.map(\.name) == ["F", "D"])
        }

        // With three slots per page, move B to the first slot on page two
        // and back to the last slot on page one. Hidden members don't count.
        let appLayout = TestDefaults()
        let moving = CollectionStore(defaults: appLayout)
        let groupID = moving.combine(a, with: c)!
        let initialWrites = appLayout.writes
        for gap in [-1, 0, 1, 6] {
            precondition(!moving.moveApp(b, to: gap, catalog: catalog))
        }
        precondition(!moving.moveApp(c, to: 0, catalog: catalog))
        precondition(!moving.moveApp(b, to: 2, catalog: [a, c, d, e, f]))
        precondition(appLayout.writes == initialWrites)
        precondition(moving.moveApp(b, to: 4, catalog: catalog))
        let resumed = CollectionStore(defaults: appLayout)
        precondition(resumed.grid(catalog).map(\.name) == ["未命名", "D", "E", "B", "F"])
        precondition(resumed.moveApp(b, to: 2, catalog: catalog))
        let reordered = CollectionStore(defaults: appLayout)
        precondition(reordered.grid([a, b, c, d, f]).map(\.name) == ["未命名", "D", "B", "F"])
        let complete = reordered.grid([f, e, d, c, b, updated])
        precondition(complete.map(\.name) == ["未命名", "D", "B", "E", "F"])
        precondition(complete.first?.folder?.id == groupID && appLayout.writes == initialWrites + 2)

        // A partial scan may hide the original anchor and an unrelated app.
        let layout = TestDefaults()
        let folders = CollectionStore(defaults: layout)
        let folder = folders.combine(a, with: c)!
        folders.add(f, to: folder)
        let writes = layout.writes
        precondition(!folders.moveFolder(folder, to: -1, catalog: catalog))
        precondition(!folders.moveFolder(folder, to: 5, catalog: catalog))
        precondition(!folders.moveFolder(UUID(), to: 0, catalog: catalog))
        precondition(!folders.moveFolder(folder, to: 0, catalog: [a, b, d, e]))
        precondition(layout.writes == writes)
        precondition(folders.moveFolder(folder, to: 0, catalog: catalog))
        let subset = [a, b, e, f]
        precondition(folders.moveFolder(folder, to: 2, catalog: subset))
        precondition(folders.grid(subset).map(\.name) == ["B", "未命名", "E"])
        let rescanned = CollectionStore(defaults: layout).grid(catalog)
        precondition(rescanned.map(\.name) == ["B", "D", "未命名", "E"])
        precondition(rescanned[2].folder?.apps.map(\.name) == ["C", "卫星", "F"])

        // Every gap, including both ends and immediately before the source.
        // Removing the anchor keeps the folder (or sole survivor) in its slot.
        for gap in 0...4 {
            let saved = TestDefaults()
            let source = CollectionStore(defaults: saved)
            let group = source.combine(a, with: f)!
            source.add(b, to: group)
            source.rename(group, to: "常用")
            precondition(source.moveOut(f, from: group, to: .position(gap), catalog: catalog))
            var names = ["C", "D", "E", "常用"]
            names.insert("F", at: gap)
            let reload = CollectionStore(defaults: saved)
            precondition(reload.grid(catalog).map(\.name) == names)
            precondition(reload.grid([a, b, c, d, e]).map(\.name) == ["C", "D", "E", "常用"])
            let extra = app("New", "Test.New")
            precondition(reload.grid([extra] + catalog).map(\.name) == names + ["New"])
            precondition(reload.moveOut(a, from: group, to: .position(0), catalog: catalog))
            names[names.firstIndex(of: "常用")!] = "B"
            names.insert("Satellite", at: 0)
            let rescanned = [updated, b, c, d, e, f]
            precondition(CollectionStore(defaults: saved).grid(rescanned).map(\.name) == names)
        }

        // A deliberate drop at the current alphabetical position also sticks.
        let manual = CollectionStore(defaults: nil)
        let last = manual.combine(f, with: c)!
        precondition(manual.moveOut(f, from: last, to: .position(5), catalog: catalog))
        precondition(manual.grid([f, a, b, c, d, e]).map(\.name) == catalog.map(\.name))

        let saved = TestDefaults()
        let transfers = CollectionStore(defaults: saved)
        let from = transfers.combine(d, with: b)!
        let to = transfers.combine(a, with: f)!
        let before = saved.writes
        let invalid: [CollectionStore.ExtractionTarget] = [
            .position(-1), .position(5), .app(d), .app(a), .folder(from), .folder(UUID())
        ]
        for target in invalid {
            precondition(!transfers.moveOut(b, from: from, to: target, catalog: catalog))
        }
        precondition(!transfers.moveOut(c, from: from, to: .app(e), catalog: catalog))
        precondition(!transfers.moveOut(b, from: from, to: .folder(to), catalog: [a, b, d]))
        precondition(!transfers.moveOut(b, from: from, to: .app(c), catalog: [a, b, c]))
        precondition(saved.writes == before)
        precondition(transfers.grid(catalog).first?.folder?.apps.map(\.name) == ["B", "D"])
        precondition(transfers.moveOut(b, from: from, to: .app(c), catalog: catalog))
        let created = transfers.grid(catalog)
        precondition(created.map(\.name) == ["D", "未命名", "E", "未命名"])
        let middle = created[1].folder!
        precondition(middle.apps.map(\.name) == ["C", "B"])
        precondition(transfers.moveOut(b, from: middle.id, to: .folder(to), catalog: catalog))
        precondition(saved.writes == before + 2)
        let final = CollectionStore(defaults: saved).grid(catalog)
        precondition(final.map(\.name) == ["D", "C", "E", "未命名"])
        precondition(final.last?.folder?.apps.map(\.name) == ["F", "卫星", "B"])

        // Moved folder with a manually reordered preview expands exactly
        // where it was, preserving the relative order of every other icon.
        let ordered = TestDefaults()
        let arranging = CollectionStore(defaults: ordered)
        let moved = arranging.combine(a, with: f)!
        arranging.add(c, to: moved)
        arranging.move(c, in: moved, to: 0)
        precondition(arranging.moveFolder(moved, to: 1, catalog: catalog))
        precondition(arranging.grid(catalog).map(\.name) == ["B", "未命名", "D", "E"])
        arranging.dissolve(moved)
        precondition(CollectionStore(defaults: ordered).grid(catalog).map(\.name) == ["B", "C", "F", "卫星", "D", "E"])

        let prefs = TestDefaults()
        let hidden = CollectionStore(defaults: prefs)
        let home = hidden.combine(f, with: c)!
        hidden.add(a, to: home)
        let destination = hidden.combine(d, with: e)!
        let rootNames = ["B", "未命名", "未命名"]
        precondition(hidden.grid(catalog).map(\.name) == rootNames)
        precondition(!hidden.hasHiddenApps(in: catalog))
        hidden.setHidden(true, for: c)
        precondition(hidden.hasHiddenApps(in: catalog))
        precondition(!hidden.hasHiddenApps(in: [a, b, d, e, f]))
        precondition(hidden.hasHiddenApps(in: [app("C renamed", "TEST.C")]))
        precondition(hidden.grid(catalog)[1].folder?.apps.map(\.name) == ["F", "卫星"])
        hidden.setHidden(true, for: f)
        precondition(hidden.grid(catalog).map(\.name) == ["B", "卫星", "未命名"])
        precondition(hidden.folderID(containing: c) == home)
        hidden.setHidden(false, for: c)
        precondition(hidden.grid(catalog)[1].folder?.apps.map(\.name) == ["C", "卫星"])
        let writesBeforeDrop = prefs.writes
        let invalidHidden: [CollectionStore.ExtractionTarget] = [
            .position(-1), .position(4), .app(c), .app(f), .folder(UUID())
        ]
        for target in invalidHidden {
            precondition(!hidden.placeHidden(f, to: target, catalog: catalog))
        }
        precondition(!hidden.placeHidden(f, to: .position(1), catalog: [a, b, c, d, e]))
        precondition(!hidden.placeHidden(a, to: .position(1), catalog: catalog))
        precondition(prefs.writes == writesBeforeDrop && hidden.folderID(containing: f) == home)
        precondition(hidden.decorated([f])[0].isHidden)
        precondition(hidden.placeHidden(f, to: .folder(destination), catalog: catalog))
        precondition(prefs.writes == writesBeforeDrop + 1)
        let dropped = CollectionStore(defaults: prefs)
        precondition(!dropped.hasHiddenApps(in: catalog))
        precondition(dropped.grid(catalog)[2].folder?.apps.map(\.name) == ["E", "D", "F"])
        precondition(dropped.grid(catalog)[1].folder?.apps.map(\.name) == ["C", "卫星"])
        precondition(!dropped.decorated([f])[0].isHidden)
        dropped.setHidden(true, for: d)
        precondition(dropped.placeHidden(d, to: .folder(destination), catalog: catalog))
        precondition(dropped.grid(catalog)[2].folder?.apps.map(\.name) == ["E", "F", "D"])
        dropped.setHidden(true, for: a)
        precondition(dropped.placeHidden(a, to: .position(0), catalog: catalog))
        precondition(dropped.grid(catalog).map(\.name) == ["卫星", "B", "C", "未命名"])
        dropped.setHidden(true, for: b)
        precondition(dropped.placeHidden(b, to: .app(c), catalog: catalog))
        precondition(dropped.grid(catalog)[1].folder?.apps.map(\.name) == ["C", "B"])

        // Dropping on the last visible sibling must not orphan the rest.
        dropped.rename(destination, to: "测试组")
        dropped.setHidden(true, for: d)
        dropped.setHidden(true, for: e)
        precondition(dropped.grid(catalog).last?.name == "F")
        precondition(dropped.placeHidden(e, to: .app(f), catalog: catalog))
        precondition(dropped.grid(catalog).last?.name == "测试组")
        precondition(dropped.folderID(containing: d) == destination)
        dropped.dissolve(destination)
        precondition(dropped.grid(catalog).suffix(2).map(\.name) == ["F", "E"])
        dropped.setHidden(false, for: d)
        precondition(dropped.grid(catalog).suffix(3).map(\.name) == ["F", "D", "E"])

        // Older layouts have hidden IDs but no manual hidden order. Their
        // first view follows the catalog, independent of root and group order.
        let hiddenPrefs = TestDefaults()
        let original = CollectionStore(defaults: hiddenPrefs)
        let team = original.combine(a, with: c)!
        original.add(f, to: team)
        precondition(original.moveApp(e, to: 0, catalog: catalog))
        original.setAlias("聊天", for: a)
        for item in [d, b, a] { original.setHidden(true, for: item) }
        let sorting = CollectionStore(defaults: hiddenPrefs)
        let items = sorting.hiddenApps(in: catalog)
        precondition(items.map(\.name) == ["聊天", "B", "D"] && items.allSatisfy(\.isHidden))
        let prior = hiddenPrefs.writes
        for index in [-1, 1, 3] {
            precondition(!sorting.moveHidden(b, to: index, catalog: catalog))
        }
        precondition(!sorting.moveHidden(c, to: 0, catalog: catalog))
        precondition(!sorting.moveHidden(b, to: 0, catalog: [a, d]))
        precondition(hiddenPrefs.writes == prior)
        precondition(sorting.moveHidden(items[2], to: 0, catalog: catalog))
        precondition(hiddenPrefs.writes == prior + 1)
        let sorted = CollectionStore(defaults: hiddenPrefs)
        let current = sorted.hiddenApps(in: [f, e, d, c, b, updated])
        precondition(current.map(\.name) == ["D", "聊天", "B"] && current[1].url == updated.url)
        precondition(sorted.grid(catalog).map(\.name) == ["E", "未命名"])
        precondition(sorted.grid(catalog).last?.folder?.apps.map(\.name) == ["C", "F"])
        precondition(sorted.decorated(catalog).map(\.url) == catalog.map(\.url))
        precondition(sorted.hiddenApps(in: [b, d]).map(\.name) == ["D", "B"])
        precondition(hiddenPrefs.writes == prior + 1)

        // A temporarily missing app keeps its slot. Explicitly restored apps
        // leave the order, then append if the user hides them again.
        precondition(sorted.moveHidden(d, to: 1, catalog: [b, d]))
        let again = CollectionStore(defaults: hiddenPrefs)
        precondition(again.hiddenApps(in: catalog).map(\.name) == ["B", "聊天", "D"])
        again.setHidden(false, for: a)
        precondition(again.grid(catalog).last?.folder?.id == team)
        precondition(again.grid(catalog).last?.folder?.apps.map(\.name) == ["C", "聊天", "F"])
        again.setHidden(true, for: a)
        again.setHidden(true, for: c)
        precondition(again.hiddenApps(in: catalog).map(\.name) == ["B", "D", "聊天", "C"])
        precondition(!again.placeHidden(b, to: .position(-1), catalog: catalog))
        precondition(again.hiddenApps(in: catalog).first?.url == b.url)
        precondition(again.placeHidden(a, to: .app(f), catalog: catalog))
        precondition(again.placeHidden(b, to: .position(0), catalog: catalog))
        again.setHidden(true, for: a)
        again.setHidden(true, for: b)
        precondition(CollectionStore(defaults: hiddenPrefs).hiddenApps(in: catalog).map(\.name) == ["D", "C", "聊天", "B"])
        // Preserve gaps between pages, even if two different drops have
        // exactly the same absolute index in the flattened array.
        let pagedPrefs = TestDefaults()
        let paged = CollectionStore(defaults: pagedPrefs)
        func names(_ layout: GridPages) -> [[String]] {
            layout.ranges.map { layout.items[$0].map(\.name) }
        }
        func pages(_ entries: [AppEntry] = catalog) -> [[String]] {
            names(paged.pages(entries, capacity: 3))
        }
        precondition(pages() == [["卫星", "B", "C"], ["D", "E", "F"]])
        let baseline = pagedPrefs.writes
        precondition(pages([b, c, d, f]) == [["B", "C"], ["D", "F"]])
        precondition(pagedPrefs.writes == baseline)
        paged.setHidden(true, for: b)
        precondition(pages() == [["卫星", "C"], ["D", "E", "F"]])
        paged.setHidden(false, for: b)
        precondition(pages()[0] == ["卫星", "B", "C"])
        precondition(paged.moveApp(c, to: 3, catalog: catalog, page: 1))
        precondition(pages() == [["卫星", "B"], ["C", "D", "E"], ["F"]])
        precondition(paged.moveApp(c, to: 2, catalog: catalog, page: 0))
        precondition(pages() == [["卫星", "B", "C"], ["D", "E"], ["F"]])
        precondition(paged.moveApp(d, to: 0, catalog: catalog, page: -1))
        precondition(pages() == [["D"], ["卫星", "B", "C"], ["E"], ["F"]])
        precondition(paged.moveApp(b, to: 6, catalog: catalog, page: 4))
        precondition(pages() == [["D"], ["卫星", "C"], ["E"], ["F"], ["B"]])
        let savedPages = pagedPrefs.values
        precondition(!paged.moveApp(c, to: 1, catalog: catalog, page: 4))
        precondition(!paged.moveApp(a, to: 2, catalog: catalog, page: 1))
        precondition(pagedPrefs.values == savedPages)
        let newer = app("G", "test.g")
        let plus = [newer] + catalog
        // A new app goes on the last visible page even when the following
        // page is temporarily offline. Its preview must match the saved order.
        let offline = CollectionStore(defaults: nil)
        _ = offline.pages(catalog, capacity: 3)
        precondition(names(offline.pages([a, b, newer], capacity: 3)) == [["卫星", "B", "G"]])
        precondition(names(offline.pages(plus, capacity: 3)) == [["卫星", "B", "C"], ["G", "D", "E"], ["F"]])
        precondition(pages(plus) == [["D"], ["卫星", "C"], ["E"], ["F"], ["B", "G"]])
        let reopened = CollectionStore(defaults: pagedPrefs)
        precondition(names(reopened.pages(plus, capacity: 3)) == pages(plus))
        precondition(reopened.moveApp(c, to: 1, catalog: plus, page: 0))
        precondition(names(reopened.pages(plus, capacity: 3)) == [["D", "C"], ["卫星"], ["E"], ["F"], ["B", "G"]])
        let teamID = reopened.combine(a, with: c)!
        precondition(names(reopened.pages(plus, capacity: 3)) == [["D", "未命名"], ["E"], ["F"], ["B", "G"]])
        precondition(reopened.moveFolder(teamID, to: 3, catalog: plus, page: 1))
        precondition(names(reopened.pages(plus, capacity: 3)) == [["D"], ["E", "未命名"], ["F"], ["B", "G"]])
        precondition(reopened.moveOut(c, from: teamID, to: .position(4), catalog: plus, page: 2))
        precondition(names(reopened.pages(plus, capacity: 3)) == [["D"], ["E", "卫星"], ["F", "C"], ["B", "G"]])
        reopened.setHidden(true, for: e)
        precondition(reopened.placeHidden(e, to: .position(0), catalog: plus, page: -1))
        precondition(names(reopened.pages(plus, capacity: 3)) == [["E"], ["D"], ["卫星"], ["F", "C"], ["B", "G"]])
        let migrated = CollectionStore(defaults: oldLayout)
        let oldNames = migrated.grid(catalog).map(\.name)
        let previous = migrated.pages(catalog, capacity: 2)
        precondition(previous.ranges == [0..<2, 2..<4, 4..<5] && previous.items.map(\.name) == oldNames)
        let overflow = CollectionStore(defaults: nil)
        _ = overflow.pages(catalog, capacity: 2)
        precondition(overflow.moveApp(f, to: 0, catalog: catalog, page: 0))
        precondition(names(overflow.pages(catalog, capacity: 2)) == [["F", "卫星"], ["B", "C"], ["D", "E"]])
        let gID = overflow.combine(c, with: a)!
        overflow.setHidden(true, for: a)
        precondition(names(overflow.pages(catalog, capacity: 2)) == [["F", "C"], ["B"], ["D", "E"]])
        overflow.setHidden(false, for: a)
        overflow.dissolve(gID)
        precondition(names(overflow.pages(catalog, capacity: 2)) == [["F", "卫星"], ["C", "B"], ["D", "E"]])
        pageRecovery(catalog)
        try largeGroups()
        print("Independent page migration, appends, overflow, blank pages and group transfers passed")
        print("Collection creation, reordering, extraction, storage, rescanning and recovery tests passed")
    }

    private static func pageRecovery(_ apps: [AppEntry]) {
        precondition(CollectionStore.validPageSizes([], count: 0))
        precondition(CollectionStore.validPageSizes([2, 3], count: 5))
        for sizes in [[-1, 6], [0, 5], [4], [Int.max, 1], [3, 3]] {
            precondition(!CollectionStore.validPageSizes(sizes, count: 5))
        }

        let folder = AppFolder(id: UUID(), title: "工具", apps: Array(apps.prefix(2)), isLarge: true)
        let items: [GridItem] = [.folder(folder)] + apps.dropFirst(2).map(GridItem.app)
        let shape = PageShape(capacity: 6, columns: 3)
        precondition(!shape.fits(items: Int.max, large: Int.max))
        precondition(shape.slots(for: [true, true]).isEmpty)
        precondition(shape.slots(for: [false, false, false, true]).isEmpty)
        precondition(shape.cells(Int.max).isEmpty && shape.cells(-1).isEmpty)
        // Keep valid boundaries and split overflow. Invalid suffixes and gaps
        // must not leave a tile missing, duplicated, or without a physical cell.
        for ranges in [[0..<4, 4..<5], [-1..<2], [0..<Int.max], [0..<2, 1..<4], [0..<1, 2..<5], [0..<0], []] {
            let layout = GridPages(items, capacity: 6, ranges: ranges, columns: 3)
            precondition(layout.ranges.flatMap { $0 } == Array(items.indices))
            precondition(layout.slots.count == items.count && layout.items[0].isLarge)
            for (page, range) in layout.ranges.enumerated() {
                for index in range {
                    let slot = layout.slots[index]
                    let cells = items[index].isLarge ? shape.cells(slot) : [slot]
                    precondition(!cells.isEmpty && cells.allSatisfy {
                        (0..<6).contains($0) && layout.owner(of: $0, on: page) == index
                    })
                }
            }
        }
        let overflow = GridPages(items, capacity: 6, ranges: [0..<4, 4..<5], columns: 3)
        precondition(overflow.ranges == [0..<3, 3..<5])
        let compact = GridPages(items, capacity: 0, columns: 0)
        precondition(compact.ranges.count == items.count && compact.slots.allSatisfy { $0 == 0 })
        precondition(compact.items[0].folder?.id == folder.id && !compact.items[0].isLarge)
        precondition(compact.items[0].folder?.apps.map(\.url) == folder.apps.map(\.url))

        let store = CollectionStore(defaults: nil)
        let original = Array(apps.dropLast())
        _ = store.pages(original, capacity: 9, columns: 3)
        let id = store.combine(apps[1], with: apps[0])!
        precondition(store.resize(id, large: true) == nil)
        precondition(!store.pages(original, capacity: 1, columns: 1).items[0].isLarge)
        precondition(store.pages(original, capacity: 9, columns: 3).items[0].isLarge)
        // A drag can receive a new catalog before the page model is rebuilt.
        precondition(!store.moveApp(apps[5], to: 0, catalog: apps))
        store.dissolve(id)
        let expanded = store.pages(apps, capacity: 3)
        precondition(expanded.items.map(\.url) == apps.map(\.url))
        precondition(expanded.ranges == [0..<3, 3..<6])
        print("Invalid boundaries, overflow, compact fallback and stale drag recovery passed")
    }

    static func largeGroups() throws {
        let apps = (0..<48).map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/Large\($0).app"), name: "Large\($0)", bundleID: "large.\($0)")
        }
        // A page with a small folder and only two spare cells must not spill.
        let prefs = TestDefaults()
        let store = CollectionStore(defaults: prefs)
        func pages(_ source: CollectionStore) -> GridPages {
            source.pages(apps, capacity: 35, columns: 7)
        }
        _ = pages(store)
        let group = store.combine(apps[7], with: apps[6])!
        store.rename(group, to: "开发工具")
        precondition(store.add(apps[8], to: group))
        let before = prefs.values
        precondition(store.resize(group, large: true) == .noSpace && prefs.values == before)
        precondition(store.add(apps[9], to: group))
        let secondPage = pages(store).items[pages(store).ranges[1]].map(\.url)
        precondition(store.resize(group, large: true) == nil)
        let packed = pages(store)
        precondition(packed.slots[6] == 5 && packed.ranges[0].count == 32)
        precondition(packed.items[packed.ranges[1]].map(\.url) == secondPage)
        for slot in [5, 6, 12, 13] { precondition(packed.owner(of: slot, on: 0) == 6) }
        for i in 10...14 { precondition(store.add(apps[i], to: group)) }
        let full = prefs.values
        precondition(!store.add(apps[15], to: group) && prefs.values == full)
        let from = store.combine(apps[19], with: apps[20])!
        let beforeTransfer = prefs.values
        precondition(!store.moveOut(apps[19], from: from, to: .folder(group), catalog: apps))
        precondition(prefs.values == beforeTransfer && store.folderID(containing: apps[19]) == from)
        store.setHidden(true, for: apps[6])
        precondition(store.folderID(containing: apps[6]) == nil)
        let reloaded = CollectionStore(defaults: prefs)
        let visible = pages(reloaded)
        precondition(visible.items[6].isLarge && visible.items[6].folder?.apps.count == 8)
        precondition(visible.items[6].name == "开发工具")
        reloaded.setHidden(false, for: apps[6])
        precondition(reloaded.folderID(containing: apps[6]) == group)
        reloaded.setHidden(true, for: apps[12])
        precondition(reloaded.add(apps[15], to: group, at: 2))
        reloaded.setHidden(false, for: apps[12])
        let restored = pages(reloaded)
        precondition(restored.items.last?.url == apps[12].url)
        precondition(restored.items[6].folder?.apps[2].url == apps[15].url)
        precondition(reloaded.resize(group, large: false) == nil)
        precondition(!pages(reloaded).items[6].isLarge)
        precondition(reloaded.add(apps[16], to: group))
        let tooMany = prefs.values
        precondition(reloaded.resize(group, large: true) == .tooMany && prefs.values == tooMany)
        reloaded.setHidden(true, for: apps[16])
        precondition(reloaded.resize(group, large: true) == nil)
        precondition(reloaded.folderID(containing: apps[16]) == nil)
        reloaded.setHidden(false, for: apps[16])
        precondition(pages(reloaded).items.last?.url == apps[16].url)
        let other = CollectionStore(defaults: nil)
        let few = Array(apps.prefix(6))
        func smallPages() -> GridPages { other.pages(few, capacity: 9, columns: 3) }
        _ = smallPages()
        let left = other.combine(few[1], with: few[0])!
        let right = other.combine(few[3], with: few[2])!
        precondition(other.resize(left, large: true) == nil)
        // Enough single cells after combining the remaining two, but two
        // disjoint 2x2 rectangles still cannot fit inside a 3x3 grid.
        _ = other.combine(few[5], with: few[4])
        precondition(other.resize(right, large: true) == .noSpace)
        other.setHidden(true, for: few[0])
        precondition(smallPages().items[0].url == few[1].url && other.folderID(containing: few[1]) == nil)
        other.setHidden(false, for: few[0])
        precondition(smallPages().items.last?.url == few[0].url)
        precondition(other.resize(right, large: true) == nil)
        precondition(other.moveOut(few[3], from: right, to: .position(0), catalog: few))
        precondition(smallPages().items.first?.url == few[3].url && other.folderID(containing: few[2]) == nil)
        print("Large group limits, edge fitting, persistence, hidden origins, fallbacks and dissolution passed")

        for cols in 2...7 {
            for rows in 2...5 {
                let shape = PageShape(capacity: cols * rows, columns: cols)
                for count in 1...shape.largeLimit {
                    let length = shape.capacity - 3 * count
                    for offset in 0..<length {
                        let flags = (0..<length).map { ($0 + offset) % length < count }
                        let positions = shape.slots(for: flags)
                        var occupied = Set<Int>()
                        for (i, slot) in positions.enumerated() {
                            if flags[i] { precondition(slot % cols < cols - 1) }
                            for cell in flags[i] ? shape.cells(slot) : [slot] {
                                precondition((0..<shape.capacity).contains(cell) && occupied.insert(cell).inserted)
                            }
                        }
                        precondition(occupied.count == shape.capacity)
                    }
                }
            }
        }
        print("Mixed 1x1 and 2x2 placement passed on 24 grid sizes")
    }
}
