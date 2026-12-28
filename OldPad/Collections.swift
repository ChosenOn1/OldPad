import Foundation

struct AppFolder {
    let id: UUID
    let title: String
    let apps: [AppEntry]
    var isLarge = false
    static let largeLimit = 9
}

enum GridItem {
    case app(AppEntry)
    case folder(AppFolder)

    var app: AppEntry? {
        if case .app(let entry) = self { return entry }
        return nil
    }

    var folder: AppFolder? {
        if case .folder(let group) = self { return group }
        return nil
    }

    var name: String {
        switch self {
        case .app(let entry): return entry.name
        case .folder(let group): return group.title
        }
    }

    var url: URL? { app?.url }
    var isLarge: Bool { folder?.isLarge == true }
}

// The saved order counts items, while hit testing and drawing use physical cells.
// Reserve the large rectangles first, then fill remaining cells in reading order.
struct PageShape {
    let capacity: Int
    let columns: Int
    var rows: Int { capacity / columns }
    var largeLimit: Int { (columns / 2) * (rows / 2) }

    init(capacity: Int, columns: Int) {
        self.capacity = max(1, capacity)
        self.columns = min(self.capacity, max(1, columns))
    }

    func fits(items: Int, large: Int) -> Bool {
        items >= 0 && items <= capacity && large >= 0 && large <= items
            && large <= largeLimit && large <= (capacity - items) / 3
    }

    func cells(_ start: Int) -> [Int] {
        guard start >= 0, start % columns < columns - 1, start / columns < rows - 1 else { return [] }
        return [start, start + 1, start + columns, start + columns + 1]
    }

    // Each boundary may emit one page. Carry overflow forward without
    // borrowing from later pages. Invisible entries keep their saved slots.
    func pages(count: Int, sizes: [Int], visible: (Int) -> Bool?) -> [Range<Int>] {
        var result = [Range<Int>]()
        var start = 0, end = 0
        func split(at limit: Int) {
            var items = 0, large = 0, split = limit
            for index in start..<limit {
                guard let big = visible(index) else { continue }
                items += 1
                if big && largeLimit > 0 { large += 1 }
                if !fits(items: items, large: large) { split = index; break }
            }
            // Even a grid too small for a 2x2 group can display a compact tile.
            let next = max(start + 1, split)
            result.append(start..<next)
            start = next
        }
        for size in sizes {
            guard size > 0, size <= count - end else { break }
            end += size
            split(at: end)
        }
        while start < count { split(at: count) }
        return result
    }

    // Near a right/bottom edge, prefer expanding left/up over jumping to the
    // next row. If earlier choices fragment the grid, retry on disjoint pairs.
    // An empty result for a nonempty page asks the caller for compact tiles.
    func slots(for flags: [Bool]) -> [Int] {
        guard flags.count <= capacity else { return [] }
        guard flags.contains(true) else { return Array(flags.indices) }
        let blocks = flags.indices.filter { flags[$0] }
        guard fits(items: flags.count, large: blocks.count) else { return [] }
        let candidates = (0..<capacity).filter { $0 % columns + 1 < columns && $0 / columns + 1 < rows }
        attempt: for aligned in [false, true] {
            var free = Array(0..<capacity)
            var result = [Int](repeating: -1, count: flags.count)
            for (rank, index) in blocks.enumerated() {
                guard free.indices.contains(index - rank) else { continue attempt }
                let desired = free[index - rank]
                func distance(_ slot: Int) -> Int {
                    let x = slot % columns - desired % columns, y = slot / columns - desired / columns
                    return x*x + y*y
                }
                let possible = candidates.filter { slot in
                    (!aligned || (slot % columns).isMultiple(of: 2) && (slot / columns).isMultiple(of: 2))
                        && cells(slot).allSatisfy(free.contains)
                }
                guard let anchor = possible.min(by: { distance($0) < distance($1) }) else { continue attempt }
                result[index] = anchor
                let occupied = cells(anchor)
                free.removeAll(where: occupied.contains)
            }
            var remaining = free.makeIterator()
            for index in flags.indices where !flags[index] {
                guard let slot = remaining.next() else { continue attempt }
                result[index] = slot
            }
            return result
        }
        return []
    }
}

// Tile numbers are dense. Only page boundaries change when an earlier page
// has space. Search results, folders and hidden apps still use uniform pages.
struct GridPages {
    let items: [GridItem]
    let ranges: [Range<Int>]
    let slots: [Int]
    let shape: PageShape

    init(_ items: [GridItem], capacity: Int, ranges: [Range<Int>]? = nil, columns: Int? = nil) {
        let shape = PageShape(capacity: capacity, columns: columns ?? capacity)
        self.shape = shape
        // Only trust a contiguous prefix. Repack the remainder without
        // slicing the item array at unchecked or stale page boundaries.
        var end = 0, sizes = [Int]()
        for range in ranges ?? [] {
            guard range.lowerBound == end, range.upperBound <= items.count, !range.isEmpty else { break }
            sizes.append(range.count)
            end = range.upperBound
        }
        let pages = shape.pages(count: items.count, sizes: sizes) { items[$0].isLarge }
        var displayed = items
        var positions = [Int]()
        positions.reserveCapacity(items.count)
        for page in pages {
            let packed = shape.slots(for: items[page].map(\.isLarge))
            if packed.count == page.count {
                positions.append(contentsOf: packed)
            } else {
                // A compact fallback must also update drawing and hit testing,
                // without changing the saved preference for a large group.
                for index in page {
                    guard var group = items[index].folder, group.isLarge else { continue }
                    group.isLarge = false
                    displayed[index] = .folder(group)
                }
                positions.append(contentsOf: 0..<page.count)
            }
        }
        self.items = displayed
        self.ranges = pages
        self.slots = positions
    }

    func owner(of slot: Int, on page: Int) -> Int? {
        range(on: page).first { i in
            slots[i] == slot || (items[i].isLarge && shape.largeLimit > 0 && shape.cells(slots[i]).contains(slot))
        }
    }

    func canAddLarge(on page: Int) -> Bool {
        let entries = items[range(on: page)]
        return shape.fits(items: entries.count + 1, large: entries.filter(\.isLarge).count + 1)
    }

    func page(of index: Int) -> Int? {
        ranges.firstIndex { $0.contains(index) }
    }

    func range(on page: Int) -> Range<Int> {
        guard ranges.indices.contains(page) else {
            return page < 0 ? 0..<0 : items.count..<items.count
        }
        return ranges[page]
    }
}

final class CollectionStore {
    enum ExtractionTarget {
        case position(Int)
        case app(AppEntry)
        case folder(UUID, at: Int? = nil)
    }

    private struct Record: Encodable {
        let id: UUID
        var title: String
        // Keep the original target's position even after reordering the preview.
        var anchor: IconID
        var members: [IconID]
        var large: Bool?
        var isLarge: Bool { large == true }
        var hasRoom: Bool { !isLarge || members.count < AppFolder.largeLimit }

        func canAdd(_ app: AppID) -> Bool {
            hasRoom && !members.contains { $0.appID == app }
        }
    }

    private struct Layout: Encodable {
        let schemaVersion = LayoutStorage.schema
        let records: [Record]
        let order: [IconID]
        let iconOwners: [String: String]?
        let restoreAtEnd: Set<AppID>?
        // Optional so the original records/order layout still decodes.
        let aliases: [String: String]?
        let hidden: Set<String>?
        let hiddenOrder: [String]?
        // Counts in the unfiltered order, including offline and hidden keys.
        let pageSizes: [Int]?
        let hiddenOrigins: [String: UUID]?
    }

    private let storage: LayoutStorage?
    var recovery: LayoutStorage.Recovery? { storage?.recovery }
    var onStorageFailure: ((String) -> Void)? {
        get { storage?.onFailure }
        set { storage?.onFailure = newValue }
    }

    private var records: [Record] = []
    private var order: [IconID] = []
    private var restoreAtEnd = Set<AppID>()
    private var pageSizes: [Int]?
    private var pageShape: PageShape?
    private var hiddenOrigins = [AppID: UUID]()
    private var aliases: [AppID: AppEntry.Alias] = [:]
    private var hidden: Set<AppID> = []
    // Nil keeps the catalog order until the user first rearranges hidden apps.
    private var hiddenOrder: [AppID]?
    private var lastCatalog: [AppEntry] = []
    private var available: Set<AppID>?

    init(defaults: UserDefaults? = .standard) {
        storage = defaults.map(LayoutStorage.init)
        guard let storage else { return }
        let original = storage.original
        if let data = original as? Data {
            // The launch gate also checks this before any service starts.
            guard !LayoutStorage.isNewer(data) else { storage.recovery = .conflict; return }
            if let decoded = Self.read(data, legacy: storage.migrating) {
                apply(decoded.layout)
                if decoded.repaired {
                    storage.recovery = .partial
                } else if storage.migrating {
                    persist()
                }
                return
            }
        }
        let backups = storage.backups
        guard original != nil || !backups.isEmpty else { return } // first install
        for data in backups {
            guard let decoded = Self.read(data, legacy: true), !decoded.repaired else { continue }
            apply(decoded.layout)
            storage.recovery = .backup
            return
        }
        storage.recovery = .empty
    }

    // A single bad optional field must not discard the rest of a layout.
    // Treat a lossy repair as a preview until the user explicitly accepts it.
    private static func read(_ data: Data, legacy: Bool) -> (layout: Layout, repaired: Bool)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var repaired = false
        let root: [String: Any]
        if legacy, let groups = json as? [Any] {
            root = ["records": groups, "order": [String]()]
        } else if let dict = json as? [String: Any] {
            if let raw = dict["schemaVersion"] {
                guard let version = LayoutStorage.integer(raw),
                      version == LayoutStorage.schema || version == 2 || (legacy && version == 1) else { return nil }
            } else if !legacy { return nil }
            guard dict["order"] is [Any] || dict["records"] is [Any] else { return nil }
            root = dict
        } else { return nil }

        let fields: Set<String> = ["schemaVersion", "records", "order", "aliases", "hidden",
                                   "hiddenOrder", "pageSizes", "hiddenOrigins", "iconOwners", "restoreAtEnd"]
        if root.keys.contains(where: { !fields.contains($0) }) { repaired = true }
        func strings(_ value: Any?) -> [String] {
            guard let list = value as? [Any] else { repaired = true; return [] }
            var seen = Set<String>()
            let keys = list.compactMap { $0 as? String }.filter { !$0.isEmpty && seen.insert($0).inserted }
            if keys.count != list.count { repaired = true }
            return keys
        }
        func mapping<T>(_ field: String, transform: (String) -> T?) -> [String: T] {
            guard let raw = root[field] else { return [:] }
            guard let map = raw as? [String: Any] else { repaired = true; return [:] }
            let clean = map.compactMapValues { ($0 as? String).flatMap(transform) }
            if clean.count != map.count { repaired = true }
            return clean
        }
        let rawOrder = strings(root["order"])
        let keys = Set(rawOrder)
        let owners = mapping("iconOwners") { $0.isEmpty ? nil : $0 }
        var icons = [String: IconID]()
        for (raw, owner) in owners {
            guard let token = UUID(uuidString: raw), token.uuidString == raw,
                  keys.contains(raw), owners[owner] == nil else { repaired = true; continue }
            icons[raw] = IconID(AppID(rawValue: owner), token: token)
        }
        func icon(_ raw: String) -> IconID {
            icons[raw] ?? IconID(AppID(rawValue: raw))
        }
        let order = rawOrder.map(icon)
        let aliases = mapping("aliases") { $0 }
        let hidden = Set(root["hidden"].map(strings) ?? [])
        let pending = Set(root["restoreAtEnd"].map(strings) ?? [])
        if !pending.isSubset(of: hidden) { repaired = true }
        let restore = Set(pending.intersection(hidden).map(AppID.init(rawValue:)))
        let origins = mapping("hiddenOrigins", transform: UUID.init(uuidString:)).filter { hidden.contains($0.key) }
        var hiddenOrder: [String]?
        if let raw = root["hiddenOrder"] {
            var remaining = hidden
            let sorted = strings(raw).filter { remaining.remove($0) != nil }
            hiddenOrder = sorted + remaining.sorted()
        }
        var sizes: [Int]?
        if let raw = root["pageSizes"] {
            if let items = raw as? [Any], let values = raw as? [Int],
               items.allSatisfy({ LayoutStorage.integer($0) != nil }), validPageSizes(values, count: order.count) {
                sizes = values
            } else { repaired = true }
        }

        var records = [Record]()
        var occupied = Set<IconID>(), ids = Set<UUID>()
        let groupFields: Set<String> = ["id", "title", "anchor", "members", "large"]
        if !(root["records"] is [Any]) { repaired = true }
        for item in root["records"] as? [Any] ?? [] {
            guard let group = item as? [String: Any] else { repaired = true; continue }
            if group.keys.contains(where: { !groupFields.contains($0) }) { repaired = true }
            let all = strings(group["members"]).map(icon)
            var installations = Set<AppID>()
            let members = all.filter { !occupied.contains($0) && installations.insert($0.appID).inserted }
            if all.count != members.count { repaired = true }
            guard members.count >= 2 else { repaired = true; continue }
            let id: UUID
            if let saved = (group["id"] as? String).flatMap(UUID.init(uuidString:)), !ids.contains(saved) {
                id = saved
            } else {
                id = UUID()
                repaired = true
            }
            let anchor = icon(group["anchor"] as? String ?? "")
            let title = group["title"] as? String ?? ""
            let unnamed = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let large = (group["large"] as? NSNumber).flatMap {
                CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil
            }
            let oversized = large == true && members.count > AppFolder.largeLimit
            if unnamed || !members.contains(anchor) || oversized || (group["large"] != nil && large == nil) {
                repaired = true
            }
            ids.insert(id)
            occupied.formUnion(members)
            records.append(Record(id: id, title: unnamed ? "未命名" : title,
                                  anchor: members.contains(anchor) ? anchor : members[0],
                                  members: members, large: oversized ? nil : large))
        }
        if repaired && order.isEmpty && records.isEmpty && aliases.isEmpty && hidden.isEmpty { return nil }
        return (Layout(records: records, order: order, iconOwners: owners, restoreAtEnd: restore,
                       aliases: aliases, hidden: hidden,
                       hiddenOrder: hiddenOrder, pageSizes: sizes, hiddenOrigins: origins), repaired)
    }

    private func apply(_ layout: Layout) {
        records = layout.records
        order = layout.order
        pageSizes = layout.pageSizes
        restoreAtEnd = layout.restoreAtEnd ?? []
        aliases = Dictionary(uniqueKeysWithValues: (layout.aliases ?? [:]).map {
            (AppID(rawValue: $0.key), AppEntry.Alias($0.value))
        })
        hidden = Set((layout.hidden ?? []).map(AppID.init(rawValue:)))
        hiddenOrigins = Dictionary(uniqueKeysWithValues: (layout.hiddenOrigins ?? [:]).map {
            (AppID(rawValue: $0.key), $0.value)
        })
        hiddenOrder = layout.hiddenOrder?.map(AppID.init(rawValue:))
    }

    func folderID(containing app: AppEntry) -> UUID? {
        let key = app.iconID
        return records.first { $0.members.contains(key) }?.id
    }

    // Always decorate the complete, original ordering. Search includes hidden
    // entries and a rename never sorts a user-arranged grid alphabetically.
    func decorated(_ catalog: [AppEntry]) -> [AppEntry] {
        // The remaining icon may be a generated one after removal of the first.
        let first = Dictionary(order.map { ($0.appID, $0) }, uniquingKeysWith: { first, _ in first })
        return catalog.map { app in
            let key = app.appID
            return app.placed(at: first[key] ?? IconID(key))
                .decorated(alias: aliases[key], isHidden: hidden.contains(key))
        }
    }

    func setAlias(_ name: String, for app: AppEntry) {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let alias = label.isEmpty || label == app.originalName ? nil : label
        let key = app.appID
        guard aliases[key]?.name != alias else { return }
        aliases[key] = alias.map(AppEntry.Alias.init)
        save()
    }

    func hasHiddenApps(in catalog: [AppEntry]) -> Bool {
        !hidden.isEmpty && catalog.contains { hidden.contains($0.appID) }
    }

    func hiddenApps(in catalog: [AppEntry]) -> [AppEntry] {
        let apps = decorated(catalog).filter(\.isHidden)
        guard let hiddenOrder else { return apps }
        let entries = Dictionary(apps.map { ($0.appID, $0) }, uniquingKeysWith: { first, _ in first })
        return hiddenOrder.compactMap { entries[$0] }
    }

    @discardableResult
    func moveHidden(_ app: AppEntry, to index: Int, catalog: [AppEntry]) -> Bool {
        let keys = catalog.map(\.appID).filter(hidden.contains)
        let installed = Set(keys)
        guard installed.count == keys.count, keys.indices.contains(index) else { return false }
        // Preserve slots for temporarily missing apps, even on the first manual sort.
        let members = hiddenOrder ?? (keys + hidden.subtracting(installed).sorted { $0.rawValue < $1.rawValue })
        guard let result = reordered(members, moving: app.appID, to: index, including: installed.contains) else { return false }
        hiddenOrder = result
        save()
        return true
    }

    private func unhide(_ key: AppID) {
        restoreAtEnd.remove(key)
        hidden.remove(key)
        hiddenOrigins.removeValue(forKey: key)
        hiddenOrder?.removeAll { $0 == key }
    }

    // Order owns the icon identities. A freshly scanned app can be addressed
    // before its first pages() call, but a removed icon cannot be resurrected.
    func iconIDs(for app: AppEntry) -> [IconID] {
        let ids = order.filter { $0.appID == app.appID }
        if !ids.isEmpty { return ids }
        return available?.contains(app.appID) == false ? [] : [IconID(app.appID)]
    }

    func containsIcon(_ app: AppEntry, includingHidden: Bool = true) -> Bool {
        (includingHidden || !hidden.contains(app.appID)) &&
            available?.contains(app.appID) != false && iconIDs(for: app).contains(app.iconID)
    }

    func canAdd(_ app: AppEntry, to id: UUID) -> Bool {
        records.first { $0.id == id }?.canAdd(app.appID) == true
    }

    // The menu needs all destinations at once. Offline members still occupy slots.
    func destinations(for app: AppEntry) -> Set<UUID> {
        Set(records.compactMap { $0.canAdd(app.appID) ? $0.id : nil })
    }

    @discardableResult
    func createShortcut(_ app: AppEntry, in id: UUID) -> Bool {
        guard containsIcon(app), isVisible(app.iconID),
              let i = records.firstIndex(where: { $0.id == id }), records[i].canAdd(app.appID),
              records[i].members.filter(isVisible).count >= 2 else { return false }
        let icon = IconID(app.appID, token: UUID())
        if pageSizes == nil { order = orderedKeys(lastCatalog) }
        guard order.contains(app.iconID) else { return false }
        // A member needs an unfiltered slot for extraction and dissolution.
        // Keep it on the destination page without taking a visible grid cell.
        let anchor = isVisible(records[i].anchor) ? records[i].anchor : records[i].members.first(where: isVisible)
        guard let anchor, let index = order.firstIndex(of: anchor) else { return false }
        if var sizes = pageSizes {
            var end = 0
            guard let page = sizes.firstIndex(where: { size in
                end += size
                return end > index
            }) else { return false }
            sizes[page] += 1
            pageSizes = sizes
        }
        order.insert(icon, at: index + 1)
        records[i].members.append(icon)
        save()
        return true
    }

    @discardableResult
    func removeShortcut(_ app: AppEntry) -> Bool {
        guard containsIcon(app), isVisible(app.iconID), iconIDs(for: app).count > 1 else { return false }
        discard([app.iconID])
        save()
        return true
    }

    // Only a verified Finder move is authoritative. An incomplete scan must
    // leave the stored icons intact, even when it temporarily shows no tiles.
    func didUninstall(_ appID: AppID) {
        let ids = order.filter { $0.appID == appID }
        discard(Set(ids.isEmpty ? [IconID(appID)] : ids))
        lastCatalog.removeAll { $0.appID == appID }
        available?.remove(appID)
        aliases[appID] = nil
        unhide(appID)
        save()
    }

    // Keep the displayed folder (or lone survivor) in place before cutting
    // the deleted slots out of the original, unfiltered page boundaries.
    private func discard(_ ids: Set<IconID>) {
        for group in records where group.members.contains(where: ids.contains) {
            let old = isVisible(group.anchor) ? group.anchor : group.members.first(where: isVisible)
            if let old, ids.contains(old),
               let next = group.members.first(where: { !ids.contains($0) && isVisible($0) }),
               let a = order.firstIndex(of: old), let b = order.firstIndex(of: next) {
                order.swapAt(a, b)
            }
            // A hidden sibling must not rebuild a group after explicit
            // removal. Temporarily offline members still count as present.
            let remaining = group.members.filter { !ids.contains($0) && !hidden.contains($0.appID) }
            if remaining.count < 2 {
                records.removeAll { $0.id == group.id }
            } else {
                for key in group.members where ids.contains(key) { detach(key, from: group.id) }
            }
        }
        if let sizes = pageSizes, Self.validPageSizes(sizes, count: order.count) {
            var offset = 0
            pageSizes = sizes.map { size in
                defer { offset += size }
                return order[offset..<(offset + size)].filter { !ids.contains($0) }.count
            }.filter { $0 > 0 }
        } else { pageSizes = nil }
        order.removeAll(where: ids.contains)
    }

    func setHidden(_ value: Bool, for app: AppEntry) {
        let owner = app.appID
        guard value != hidden.contains(owner) else { return }
        let ids = iconIDs(for: app)
        guard let key = ids.first else { return }
        if value {
            if ids.count > 1 {
                // Forget the placements, keeping just one hidden catalog item.
                discard(Set(ids))
                hiddenOrigins[owner] = nil
                restoreAtEnd.insert(owner)
                order.append(IconID(owner))
                if var sizes = pageSizes {
                    if sizes.isEmpty { sizes = [1] } else { sizes[sizes.count - 1] += 1 }
                    pageSizes = sizes
                }
            }
            hidden.insert(owner)
            hiddenOrder?.append(owner)
            if let group = records.first(where: { $0.isLarge && $0.members.contains(key) }) {
                hiddenOrigins[owner] = group.id
                if group.anchor == key, let next = group.members.first(where: isVisible) {
                    var keys = orderedKeys(lastCatalog)
                    if let a = keys.firstIndex(of: key), let b = keys.firstIndex(of: next) {
                        keys.swapAt(a, b)
                        order = keys
                    }
                }
                detach(key, from: group.id)
                save()
                return
            }
        } else {
            let origin = hiddenOrigins[owner]
            let append = restoreAtEnd.contains(owner)
            unhide(owner)
            if let origin, let i = records.firstIndex(where: { $0.id == origin && $0.hasRoom }) {
                records[i].members.append(key)
            } else if origin != nil || append {
                // Resolve the last visible page now, even after more installs.
                var (placement, root) = resolveGrid(lastCatalog)
                root.removeAll { $0.key == key }
                _ = insert(key, at: root.count, page: nil, in: root, placement: &placement)
                order = placement
            }
        }
        // Preserve the existing single-icon hide/restore behavior.
        if let i = records.firstIndex(where: { $0.members.contains(key) }),
           hidden.contains(records[i].anchor.appID),
           let replacement = records[i].members.first(where: isVisible) {
            var placement = orderedKeys(lastCatalog)
            if let old = placement.firstIndex(of: records[i].anchor),
               let new = placement.firstIndex(of: replacement) {
                placement.swapAt(old, new)
                records[i].anchor = replacement
                order = placement
            }
        }
        save()
    }

    // A scan can be incomplete during an install. Never rewrite saved membership
    // on a scan. Resolve names, URLs and icons against the current catalog.
    func grid(_ catalog: [AppEntry]) -> [GridItem] {
        resolveGrid(catalog).slots.map(\.item)
    }

    private struct Segment {
        let page: Int
        let raw: Range<Int>
        let visible: Range<Int>
    }

    static func validPageSizes(_ sizes: [Int], count: Int) -> Bool {
        var remaining = count
        for size in sizes {
            guard size > 0, size <= remaining else { return false }
            remaining -= size
        }
        return remaining == 0
    }

    // Empty pages disappear from navigation. Retain any invisible keys in
    // their own segment so that unhiding or rescanning restores their page.
    private func segments(_ root: [Slot], using placement: [IconID]? = nil) -> [Segment] {
        let keys = placement ?? order
        guard let sizes = pageSizes, Self.validPageSizes(sizes, count: keys.count) else { return [] }
        var raw = 0, visible = 0
        var result = [Segment]()
        for (page, size) in sizes.enumerated() {
            let start = visible
            for key in keys[raw..<(raw + size)] where visible < root.count && key == root[visible].key {
                visible += 1
            }
            if visible > start {
                result.append(Segment(page: page, raw: raw..<(raw + size), visible: start..<visible))
            }
            raw += size
        }
        return result
    }

    private func balance(_ root: [Slot]) {
        guard let shape = pageShape, let sizes = pageSizes else { return }
        let visible = Dictionary(root.map { ($0.key, $0.item.isLarge) },
                                 uniquingKeysWith: { first, _ in first })
        pageSizes = shape.pages(count: order.count, sizes: sizes) { visible[order[$0]] }.map(\.count)
    }

    func pages(_ catalog: [AppEntry], capacity: Int, columns: Int? = nil) -> GridPages {
        let (keys, visible) = resolveGrid(catalog)
        guard !catalog.isEmpty else { return GridPages([], capacity: capacity) }
        pageShape = PageShape(capacity: capacity, columns: columns ?? capacity)
        let added = keys.count - order.count
        let migrate = pageSizes == nil
        if migrate {
            order = keys
            pageSizes = [keys.count]
        } else if added > 0 {
            if let last = segments(visible).last {
                // Moving the new keys ahead of trailing invisible pages
                // preserves the visible order we already resolved.
                order.insert(contentsOf: keys.suffix(added), at: last.raw.upperBound)
                pageSizes?[last.page] += added
            } else {
                order = keys
                pageSizes?.append(added)
            }
        }
        balance(visible)
        if migrate || added > 0 { persist() }
        return GridPages(visible.map(\.item), capacity: capacity, ranges: segments(visible).map(\.visible), columns: columns)
    }

    // Keep hidden members and temporarily missing apps in the saved order.
    // Newly discovered applications follow the manually arranged ones.
    private func orderedKeys(_ catalog: [AppEntry]) -> [IconID] {
        var known = Set(order.map(\.appID))
        return order + catalog.compactMap { known.insert($0.appID).inserted ? IconID($0.appID) : nil }
    }

    private typealias Slot = (key: IconID, item: GridItem)
    private typealias ResolvedGrid = (keys: [IconID], slots: [Slot])

    private func resolveGrid(_ catalog: [AppEntry]) -> ResolvedGrid {
        lastCatalog = catalog
        available = Set(catalog.map(\.appID))
        let keys = orderedKeys(catalog)
        var entries = [AppID: AppEntry]()
        for app in catalog where !hidden.contains(app.appID) {
            entries[app.appID] = app.decorated(alias: aliases[app.appID], isHidden: false)
        }
        func resolve(_ id: IconID) -> AppEntry? { entries[id.appID]?.placed(at: id) }
        var folders = [IconID: AppFolder]()
        var grouped = Set<IconID>()
        for group in records {
            let members = group.members.compactMap(resolve)
            guard members.count >= 2 else { continue }
            let anchor = entries[group.anchor.appID] == nil ? members[0].iconID : group.anchor
            folders[anchor] = AppFolder(id: group.id, title: group.title, apps: members, isLarge: group.isLarge)
            grouped.formUnion(group.members)
        }
        let slots: [Slot] = keys.compactMap { key in
            if let folder = folders[key] { return (key, .folder(folder)) }
            guard !grouped.contains(key), let app = resolve(key) else { return nil }
            return (key, .app(app))
        }
        return (keys, slots)
    }

    private func isVisible(_ key: IconID) -> Bool {
        !hidden.contains(key.appID) && (available?.contains(key.appID) ?? true)
    }

    private func isStandalone(_ key: IconID) -> Bool {
        guard isVisible(key) else { return false }
        return !records.contains { group in
            group.members.contains(key) && group.members.contains { $0 != key && isVisible($0) }
        }
    }

    // Explicitly regrouping a lone surviving app supersedes its old membership.
    @discardableResult
    private func detach(_ key: IconID, from id: UUID? = nil) -> Bool {
        guard let i = records.firstIndex(where: {
            (id == nil || id == $0.id) && $0.members.contains(key)
        }) else { return false }
        records[i].members.removeAll { $0 == key }
        if records[i].members.count < 2 {
            records.remove(at: i)
        } else if records[i].anchor == key {
            let members = records[i].members
            records[i].anchor = members.first(where: isVisible) ?? members[0]
        }
        return true
    }

    @discardableResult
    func combine(_ source: AppEntry, with target: AppEntry) -> UUID? {
        let from = source.iconID, to = target.iconID
        guard source.appID != target.appID, containsIcon(source), containsIcon(target), isStandalone(from), isStandalone(to) else { return nil }
        detach(from)
        detach(to)
        let id = UUID()
        records.append(Record(id: id, title: "未命名", anchor: to, members: [to, from]))
        save()
        return id
    }

    @discardableResult
    func add(_ app: AppEntry, to id: UUID, at index: Int? = nil) -> Bool {
        let key = app.iconID
        guard containsIcon(app), isStandalone(key), let group = records.first(where: { $0.id == id }),
              group.canAdd(app.appID) else { return false }
        let positions = group.members.indices.filter { isVisible(group.members[$0]) }
        let gap = index ?? positions.count
        guard (0...positions.count).contains(gap) else { return false }
        detach(key)
        guard let i = records.firstIndex(where: { $0.id == id }) else { return false }
        let location = gap == positions.count ? group.members.count : positions[gap]
        records[i].members.insert(key, at: location)
        save()
        return true
    }

    enum ResizeFailure: String {
        case tooMany = "大分组最多容纳 9 个应用，请先移出部分应用。"
        case noSpace = "当前页没有足够的空间放置 2×2 大分组，请先腾出位置。"
        case missing = "分组已发生变化，请重试。"
    }

    // Preflight against this page only. A failed conversion must not alter
    // membership, placement or the next page, even transiently.
    func resize(_ id: UUID, large: Bool) -> ResizeFailure? {
        let root = resolveGrid(lastCatalog).slots
        guard let i = records.firstIndex(where: { $0.id == id }),
              let index = root.firstIndex(where: { $0.item.folder?.id == id }) else { return .missing }
        guard records[i].isLarge != large else { return nil }
        if large {
            let keys = records[i].members.filter { !hidden.contains($0.appID) }
            guard keys.count <= AppFolder.largeLimit else { return .tooMany }
            guard let shape = pageShape, let page = segments(root).first(where: { $0.visible.contains(index) }),
                  shape.fits(items: page.visible.count,
                             large: root[page.visible].filter({ $0.item.isLarge }).count + 1) else { return .noSpace }
            for key in records[i].members where hidden.contains(key.appID) { hiddenOrigins[key.appID] = id }
            records[i].members = keys
            records[i].anchor = root[index].key
        }
        records[i].large = large ? true : nil
        save()
        return nil
    }

    func rename(_ id: UUID, to title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = records.firstIndex(where: { $0.id == id }), records[i].title != name else { return }
        records[i].title = name
        save()
    }

    func remove(_ app: AppEntry, from id: UUID) {
        // The context menu has no explicit drop target, so place the app
        // immediately after the visible group and leave the survivor in situ.
        if isVisible(app.iconID) {
            let grid = resolveGrid(lastCatalog)
            if let index = grid.slots.firstIndex(where: { $0.item.folder?.id == id }) {
                let page = segments(grid.slots).firstIndex { $0.visible.contains(index) }
                _ = place(app, from: id, to: .position(index + 1), grid: grid, page: page)
                return
            }
        }
        if detach(app.iconID, from: id) { save() }
    }

    // A gap at a page boundary belongs either to the end of one page or
    // the start of the next. Keep the explicit page until both edits succeed.
    private func insert(_ key: IconID, at gap: Int, page: Int?, in root: [Slot],
                        placement: inout [IconID]) -> Bool {
        guard (0...root.count).contains(gap) else { return false }
        guard var sizes = pageSizes else {
            placement.removeAll { $0 == key }
            let before = gap < root.count ? placement.firstIndex(of: root[gap].key) : nil
            placement.insert(key, at: before ?? placement.endIndex)
            return true
        }
        guard Self.validPageSizes(sizes, count: placement.count) else { return false }
        let pages = segments(root, using: placement)
        let destination = page ?? pages.firstIndex { $0.visible.contains(gap) } ?? max(0, pages.count - 1)
        guard let origin = placement.firstIndex(of: key) else { return false }
        var offset = 0
        guard let old = sizes.firstIndex(where: { size in
            offset += size
            return offset > origin
        }) else { return false }
        sizes[old] -= 1
        var index: Int
        if pages.indices.contains(destination) {
            let segment = pages[destination]
            guard (segment.visible.lowerBound...segment.visible.upperBound).contains(gap) else { return false }
            if gap == segment.visible.upperBound {
                index = segment.raw.upperBound
            } else {
                guard let before = placement.firstIndex(of: root[gap].key) else { return false }
                index = before
            }
            sizes[segment.page] += 1
        } else if page == nil && pages.isEmpty && gap == 0 {
            // Restoring the first icon while every page is hidden must keep
            // the saved page breaks without manufacturing another page.
            sizes[sizes.count - 1] += 1
            index = placement.count
        } else if destination == -1 && gap == 0 {
            sizes.insert(1, at: 0)
            index = 0
        } else if destination == pages.count && gap == root.count {
            sizes.append(1)
            index = placement.count
        } else { return false }
        placement.remove(at: origin)
        placement.insert(key, at: index - (origin < index ? 1 : 0))
        pageSizes = sizes.filter { $0 > 0 }
        return true
    }

    @discardableResult
    func moveFolder(_ id: UUID, to gap: Int, catalog: [AppEntry], page: Int? = nil) -> Bool {
        moveRoot(to: gap, catalog: catalog, page: page) { $0.folder?.id == id }
    }

    @discardableResult
    func moveApp(_ app: AppEntry, to gap: Int, catalog: [AppEntry], page: Int? = nil) -> Bool {
        let key = app.iconID
        return moveRoot(to: gap, catalog: catalog, page: page) { $0.app?.iconID == key }
    }

    private func moveRoot(to gap: Int, catalog: [AppEntry], page: Int?, matching: (GridItem) -> Bool) -> Bool {
        let grid = resolveGrid(catalog)
        let root = grid.slots
        guard let index = root.firstIndex(where: { matching($0.item) }) else { return false }
        if root[index].item.isLarge, let shape = pageShape {
            let existing = segments(root)
            let target = page ?? existing.firstIndex { $0.visible.contains(gap) } ?? existing.count - 1
            if existing.indices.contains(target), !existing[target].visible.contains(index) {
                let entries = root[existing[target].visible]
                guard shape.fits(items: entries.count + 1,
                                 large: entries.filter({ $0.item.isLarge }).count + 1) else { return false }
            }
        }
        if gap == index || gap == index + 1 {
            guard let page, page != segments(root).firstIndex(where: { $0.visible.contains(index) }) else { return false }
        }
        let key = root[index].key
        var placement = grid.keys
        guard insert(key, at: gap, page: page, in: root, placement: &placement) else { return false }
        // If the old anchor was missing, keep the visible tile's new position
        // when the original app returns on a later scan.
        if let id = root[index].item.folder?.id, let group = records.firstIndex(where: { $0.id == id }) {
            records[group].anchor = key
        }
        order = placement
        save()
        return true
    }

    // Stage both ends of the move so a stale target cannot eject a member.
    @discardableResult
    func moveOut(_ app: AppEntry, from id: UUID, to target: ExtractionTarget, catalog: [AppEntry], page: Int? = nil) -> Bool {
        place(app, from: id, to: target, grid: resolveGrid(catalog), page: page)
    }

    // Hidden results have no source tile. Only reveal one if the drop
    // succeeds, including a transfer out of its previous group.
    @discardableResult
    func placeHidden(_ app: AppEntry, to target: ExtractionTarget, catalog: [AppEntry], page: Int? = nil) -> Bool {
        place(app, from: nil, to: target, grid: resolveGrid(catalog), page: page)
    }

    private func place(_ app: AppEntry, from id: UUID?, to target: ExtractionTarget, grid: ResolvedGrid, page: Int?) -> Bool {
        let key = app.iconID
        var (placement, root) = grid
        let draft = CollectionStore(defaults: nil)
        draft.records = records
        draft.order = order
        draft.available = available
        draft.hidden = hidden
        var saveOrder = false
        if let id {
            guard let index = root.firstIndex(where: { $0.item.folder?.id == id }),
                  let source = root[index].item.folder,
                  source.apps.contains(where: { $0.iconID == key }),
                  draft.detach(key, from: id) else { return false }
            if root[index].key == key {
                // Preserve the tile's position even when only one member survives.
                guard let survivor = source.apps.first(where: { $0.iconID != key }),
                      let start = placement.firstIndex(of: key),
                      let end = placement.firstIndex(of: survivor.iconID) else { return false }
                placement.swapAt(start, end)
                root[index].key = survivor.iconID
                saveOrder = true
            }
        } else {
            guard draft.hidden.remove(key.appID) != nil, draft.isVisible(key) else { return false }
            // A group with one visible member appears as an app. Returning
            // a hidden sibling to it should retain its name and other members.
            if case .app(let other) = target,
               root.contains(where: { $0.item.app?.iconID == other.iconID }),
               let index = records.firstIndex(where: { $0.members.contains(key) && $0.members.contains(other.iconID) }) {
                records[index].members.removeAll { $0 == key }
                records[index].members.append(key)
                records[index].anchor = other.iconID
                unhide(key.appID)
                save()
                return true
            }
            draft.detach(key)
        }
        switch target {
        case .position(let gap):
            guard insert(key, at: gap, page: page, in: root, placement: &placement) else { return false }
            saveOrder = true
        case .app(let other):
            guard root.contains(where: { $0.item.app?.iconID == other.iconID }),
                  draft.combine(app, with: other) != nil else { return false }
        case .folder(let destination, let at):
            guard destination != id, root.contains(where: { $0.item.folder?.id == destination }),
                  draft.add(app, to: destination, at: at) else { return false }
        }
        records = draft.records
        if id == nil { unhide(key.appID) }
        if saveOrder { order = placement }
        save()
        return true
    }

    func dissolve(_ id: UUID) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        let group = records.remove(at: i)
        let members = Set(group.members)
        // Expand at the displayed folder, even when an earlier scan missed
        // its original anchor. Hidden members keep their relative position.
        let anchor = isVisible(group.anchor) ? group.anchor : group.members.first(where: isVisible)
        var placement = orderedKeys(lastCatalog)
        if let anchor, let start = placement.firstIndex(of: anchor) {
            let position = placement[..<start].filter { !members.contains($0) }.count
            if let sizes = pageSizes, Self.validPageSizes(sizes, count: placement.count) {
                var offset = 0
                pageSizes = sizes.map { size in
                    let range = offset..<(offset + size)
                    offset += size
                    return placement[range].filter { !members.contains($0) }.count
                        + (range.contains(start) ? group.members.count : 0)
                }.filter { $0 > 0 }
            } else {
                // Rebuild boundaries from the expanded order on the next render.
                pageSizes = nil
            }
            placement.removeAll { members.contains($0) }
            placement.insert(contentsOf: group.members, at: position)
            order = placement
        }
        save()
    }

    func move(_ app: AppEntry, in id: UUID, to index: Int) {
        guard let i = records.firstIndex(where: { $0.id == id }),
              let result = reordered(records[i].members, moving: app.iconID, to: index, including: isVisible) else { return }
        records[i].members = result
        save()
    }

    private func reordered<Key: Equatable>(_ members: [Key], moving key: Key, to index: Int,
                                            including present: (Key) -> Bool) -> [Key]? {
        let slots = members.indices.filter { present(members[$0]) }
        var visible = slots.map { members[$0] }
        guard let start = visible.firstIndex(of: key) else { return nil }
        let end = min(max(index, 0), visible.count - 1)
        guard start != end else { return nil }
        visible.remove(at: start)
        visible.insert(key, at: end)
        var result = members
        for (slot, member) in zip(slots, visible) { result[slot] = member }
        return result
    }

    private func save() {
        if pageShape != nil { balance(resolveGrid(lastCatalog).slots) }
        persist()
    }

    @discardableResult
    func confirmRecovery() -> Bool {
        guard let recovery, recovery != .conflict else { return false }
        return persist(confirmed: true)
    }

    @discardableResult
    private func persist(confirmed: Bool = false) -> Bool {
        guard let storage, confirmed || storage.recovery == nil else { return false }
        var owners = [String: String]()
        for icon in order where icon.rawValue != icon.appID.rawValue {
            owners[icon.rawValue] = icon.appID.rawValue
        }
        let labels = Dictionary(uniqueKeysWithValues: aliases.map { ($0.key.rawValue, $0.value.name) })
        let origins = Dictionary(uniqueKeysWithValues: hiddenOrigins.map { ($0.key.rawValue, $0.value) })
        let layout = Layout(records: records, order: order, iconOwners: owners.isEmpty ? nil : owners,
                            restoreAtEnd: restoreAtEnd.isEmpty ? nil : restoreAtEnd,
                            aliases: labels, hidden: Set(hidden.map(\.rawValue)),
                            hiddenOrder: hiddenOrder?.map(\.rawValue), pageSizes: pageSizes,
                            hiddenOrigins: origins.isEmpty ? nil : origins)
        guard let data = try? JSONEncoder().encode(layout) else { return false }
        return storage.write(data, confirmed: confirmed)
    }
}
