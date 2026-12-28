import AppKit
import QuartzCore

// A deferred window never orders on screen, registers a shortcut, or exports
// a drag to the system. Use real icon views, local events and the main queue.
private final class TestWindow: NSWindow {
    override var isVisible: Bool { true }
    override var isKeyWindow: Bool { true }
    override var screen: NSScreen? { nil }
}

private final class GridTestDefaults: UserDefaults {
    var data = [String: Data]()
    override func data(forKey key: String) -> Data? { data[key] }
    override func set(_ value: Any?, forKey key: String) { data[key] = value as? Data }
}

private final class FlagTestDefaults: UserDefaults {
    var flags = [String: Bool]()
    override func object(forKey key: String) -> Any? { flags[key] }
    override func bool(forKey key: String) -> Bool { flags[key] ?? false }
    override func set(_ value: Bool, forKey key: String) { flags[key] = value }
}

@main
@MainActor
struct PageInteractionTest {
    static func main() async {
        switch Array(CommandLine.arguments.dropFirst()) {
        case ["--egg-isolation"]:
            checkEggIsolation()
            return
        case ["--launcher-controls"]:
            checkLauncherControls()
            return
        case ["--feedback-only"]:
            checkGestureBanner()
            return
        case ["--grid-insertion"]:
            await checkGridDwell()
            await checkPreviewTargets()
            return
        case ["--folder-transit"]:
            await checkFolderTransit()
            return
        case ["--large-groups"]:
            await checkLargeGroups()
            return
        case ["--shortcuts"]:
            await checkShortcuts()
            return
        case ["--all"]:
            break
        default:
            fputs("Choose one of --egg-isolation, --launcher-controls, --feedback-only, --grid-insertion, --folder-transit, --large-groups, --shortcuts or --all.\n", stderr)
            exit(64)
        }
        checkIconPreferences()
        checkPinchPreferences()
        checkEggIsolation()
        checkLauncherControls()
        checkGestureBanner()
        checkFixedPages()
        await checkGridDwell()
        await checkPreviewTargets()
        await checkFolderTransit()
        await checkLargeGroups()
        await checkShortcuts()
        let geo = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        let image = Wallpaper.dusk()
        let surface = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: image, dim: false)
        let window = TestWindow(contentRect: surface.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = surface
        defer { window.contentView = nil }
        let root = surface.deck
        let apps = (0..<(2 * geo.capacity + 4)).map { i in
            AppEntry(url: URL(fileURLWithPath: "/tmp/PageFixture\(i).app"),
                     name: "PageFixture\(i)", bundleID: "test.page.\(i)")
        }
        root.onPress = { _ in preconditionFailure("unexpected launch") }
        surface.refresh(apps)
        precondition(root.pageCount == 3)
        func delay(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func search(_ name: String) {
            surface.field.stringValue = name
            surface.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: surface.field))
        }
        let title = "在启动台中定位"
        func locate(_ i: Int) {
            search(apps[i].name)
            let result = root.tile(at: 0)!
            precondition(result.item.url == apps[i].url)
            let menu = surface.appMenu.menu(for: result)
            let number = menu.indexOfItem(withTitle: title)
            precondition(number >= 0)
            menu.performActionForItem(at: number)
            precondition(surface.query.isEmpty && surface.field.stringValue.isEmpty)
        }
        func glowing(_ grid: PageDeck, _ i: Int) -> Bool {
            grid.tile(at: i)?.located == true && grid.tile(at: i)?.layer?.borderWidth == 2
        }
        precondition(surface.appMenu.menu(for: root.tile(at: 0)!).indexOfItem(withTitle: title) == -1)
        locate(geo.capacity + 2)
        precondition(root.page == 1 && glowing(root, geo.capacity + 2))
        print("Search-only menu locates a standalone app on another page")
        root.go(0)
        let dots = CGPoint(x: surface.pageDotsFrame.midX, y: geo.dotY)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        func drag(_ point: CGPoint) {
            precondition(surface.organizer.route(event(.leftMouseDragged, point)))
        }
        func lift(_ slot: Int = 0) {
            let tile = root.tile(at: root.currentRange.lowerBound + slot)!
            tile.iconView.bitmap = image
            surface.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
            let point = geo.center(slot)
            root.mouseDown(with: event(.leftMouseDown, point))
            drag(point)
            precondition(surface.organizer.dragging)
        }
        func release(_ point: CGPoint) {
            surface.activeDragContact = { nil }
            precondition(surface.organizer.route(event(.leftMouseUp, point)))
            precondition(!surface.organizer.dragging)
        }
        func strip() -> PageThumbnails? {
            surface.subviews.compactMap { $0 as? PageThumbnails }.first
        }
        func card(_ page: Int) -> CGPoint {
            let bar = strip()!
            let point = (Int(bar.frame.minX)..<Int(bar.frame.maxX)).lazy.map {
                CGPoint(x: CGFloat($0), y: bar.frame.midY)
            }.first { bar.page(at: $0) == page }!
            return CGPoint(x: point.x + 24, y: point.y)
        }
        // On a full destination page the penultimate app takes the last
        // cell. The hidden tail must no longer receive a hover there.
        lift()
        drag(dots)
        await delay(390)
        drag(card(1))
        await delay(650)
        precondition(root.page == 1 && !root.turningForDrag)
        drag(CGPoint(x: geo.center(0).x - geo.icon * 0.60, y: geo.center(0).y))
        await delay(350)
        let tail = root.currentRange.upperBound - 1
        precondition(root.tile(at: tail)?.isHidden == true)
        drag(geo.center(geo.capacity - 1))
        await delay(850)
        precondition(surface.folderPanel?.folder?.apps.map(\.url) == [apps[tail - 1].url])
        surface.organizer.cancel()
        await delay(310)
        precondition(root.page == 0 && surface.folderPanel == nil && root.layout.items.map(\.url) == apps.map(\.url))
        print("Full-page hover targets the shifted app and cancellation restores the original page")
        lift()
        drag(dots)
        await delay(120)
        precondition(strip() == nil)
        drag(geo.center(0))
        await delay(340)
        precondition(strip() == nil)
        drag(dots)
        await delay(380)
        let second = card(1), last = card(2)
        drag(second)
        await delay(100)
        drag(last)
        await delay(225)
        precondition(root.page == 0)
        await delay(150)
        precondition(root.page == 2 && surface.lastPage == 0 && strip() != nil)
        drag(geo.center(1))
        await delay(80)
        precondition(strip() != nil)
        drag(last)
        await delay(240)
        precondition(strip() != nil)
        drag(CGPoint(x: dots.x, y: dots.y + 18))
        precondition(strip() == nil && surface.organizer.dragging)
        surface.organizer.cancel()
        precondition(root.page == 0 && root.entry(at: 0)?.url == apps[0].url)
        print("Separate dwell timers, rapid crossings, grace period, downward exit and cancellation passed")
        await delay(300)
        lift()
        drag(dots)
        await delay(390)
        let lastCard = card(2)
        drag(lastCard)
        release(lastCard)
        precondition(strip() == nil && root.page == 2 && root.currentRange.count == 5)
        precondition(root.entry(at: root.count - 1)?.url == apps[0].url)
        precondition(root.layout.ranges[0].count == geo.capacity - 1)
        print("Direct thumbnail drop before the hover deadline appends to the requested page")
        await delay(320)
        locate(geo.capacity)
        precondition(root.page == 1 && root.currentRange.lowerBound == geo.capacity - 1)
        precondition(glowing(root, geo.capacity - 1))
        let oldTail = root.entry(at: root.currentRange.upperBound - 1)?.url
        root.go(2)
        lift()
        drag(dots)
        await delay(380)
        let full = card(1)
        drag(full)
        release(full)
        precondition(root.page == 1 && root.currentRange.count == geo.capacity)
        precondition(root.entry(at: root.currentRange.upperBound - 1)?.url == apps[2 * geo.capacity].url)
        precondition(root.entry(at: root.currentRange.upperBound)?.url == oldTail)
        print("Full-page thumbnail drop shifts only the old tail forward")
        await delay(320)
        lift()
        drag(dots)
        await delay(380)
        drag(card(0))
        await delay(390)
        precondition(root.page == 0 && surface.lastPage == 1)
        let gap = CGPoint(x: (geo.center(0).x + geo.center(1).x) / 2, y: geo.center(0).y)
        drag(gap)
        await delay(275)
        precondition(strip() == nil)
        release(gap)
        precondition(root.page == 0 && root.entry(at: 1)?.url == apps[geo.capacity].url)
        precondition(root.currentRange.count == geo.capacity && root.layout.ranges[1].count == geo.capacity - 1)
        print("Hovering turns the page, then the chosen grid gap controls placement")
        await delay(310)
        let left = CGPoint(x: 5, y: surface.bounds.midY)
        let right = CGPoint(x: surface.bounds.maxX - 5, y: surface.bounds.midY)
        lift(2)
        drag(left)
        await delay(550)
        precondition(root.page == -1 && root.currentRange.isEmpty && surface.lastPage == 0)
        await delay(510)
        precondition(root.page == -1 && root.pageCount == 3)
        let firstApp = apps[2]
        release(gap)
        precondition(root.page == 0 && root.currentRange.count == 1 && root.entry(at: 0)?.url == firstApp.url)
        precondition(root.pageCount == 4)
        await delay(330)
        root.go(3)
        let prior = root.layout.items.map(\.url)
        lift()
        drag(right)
        await delay(550)
        precondition(root.onTemporaryPage && root.currentRange.isEmpty && root.page == 4)
        surface.organizer.cancel()
        precondition(root.page == 3 && root.pageCount == 4 && root.layout.items.map(\.url) == prior)
        await delay(310)
        lift()
        drag(right)
        await delay(550)
        release(gap)
        precondition(root.page == 4 && root.pageCount == 5 && root.currentRange.count == 1)
        print("One temporary page at either end commits on release and disappears on cancellation")
        await delay(330)
        root.go(1)
        lift()
        drag(dots)
        await delay(385)
        drag(card(2))
        surface.refresh(apps)
        await delay(400)
        precondition(strip() == nil && root.page == 1 && !surface.organizer.dragging)
        lift()
        drag(dots)
        surface.organizer.cancel()
        await delay(400)
        precondition(strip() == nil && !surface.organizer.dragging)
        print("Rescan and cancellation invalidate delayed thumbnail and page callbacks")
        // Exercise a member on page two and an app in the hidden panel.
        let store = surface.collections
        let group = store.combine(apps[11], with: apps[10])!
        for i in 12...48 { precondition(store.add(apps[i], to: group)) }
        surface.refresh(apps)
        locate(48)
        let groupIndex = root.layout.items.firstIndex { $0.folder?.id == group }!
        precondition(glowing(root, groupIndex) && surface.folderPanel == nil)
        search(apps[56].name)
        await delay(555)
        precondition(surface.folderPanel == nil && surface.query == apps[56].name)
        locate(48)
        await delay(555)
        let sheet = surface.folderPanel!
        precondition(sheet.folder?.id == group)
        precondition(sheet.deck.page == 1, "group page \(sheet.deck.page), range \(sheet.deck.currentRange)")
        precondition(glowing(sheet.deck, 38), "member highlight: \(String(describing: sheet.deck.tile(at: 38)?.located)) / \(String(describing: sheet.deck.tile(at: 38)?.layer?.borderWidth))")
        precondition(sheet.deck.entry(at: 38)?.url == apps[48].url)
        precondition(surface.appMenu.menu(for: sheet.deck.tile(at: 38)!).indexOfItem(withTitle: title) == -1)
        await delay(1400)
        precondition(!glowing(sheet.deck, 38))
        sheet.onClose?()
        store.setHidden(true, for: apps[48])
        surface.refresh(apps)
        locate(48)
        let hidden = surface.folderPanel!
        precondition(hidden.showsHiddenApps && hidden.deck.entry(at: 0)?.url == apps[48].url)
        precondition(glowing(hidden.deck, 0) && store.folderID(containing: apps[48]) == group)
        hidden.onClose?()
        locate(47)
        surface.organizer.reset()
        await delay(550)
        precondition(surface.folderPanel == nil)
        print("Grouped, hidden and interrupted search locations passed without launching or unhiding")
        locate(47)
        var replies = [Bool]()
        func prompt() {
            surface.confirm(icon: NSImage(cgImage: image, size: NSSize(width: 80, height: 80)),
                            title: "Test", detail: "Fixture", action: "Test", destructive: true) {
                replies.append($0)
            }
        }
        prompt()
        let firstPrompt = surface.confirmation!
        prompt()
        precondition(surface.confirmation === firstPrompt && replies == [false])
        await delay(550)
        precondition(surface.folderPanel == nil && surface.confirmation === firstPrompt)
        precondition(root.tile(at: root.currentRange.lowerBound)?.accessibilityPerformPress() == false)
        firstPrompt.cancel()
        firstPrompt.cancel()
        precondition(replies == [false, false] && surface.confirmation == nil)
        prompt()
        let stale = surface.confirmation!
        surface.refresh(apps)
        stale.cancel()
        precondition(replies == [false, false, false] && surface.confirmation == nil)
        print("Confirmation cancels pending location, guards underlying tiles and retires old replies")
        root.go(1)
        lift()
        drag(dots)
        await delay(395)
        precondition(strip() != nil)
        precondition(root.tile(at: root.currentRange.lowerBound)?.accessibilityPerformPress() == false)
        surface.organizer.reset()
        root.clear()
        window.contentView = nil
        await delay(390)
        precondition(strip() == nil && !surface.organizer.dragging && root.count == 0)
        print("Removing the surface retires the open preview without a late turn")
    }

    private static func checkShortcuts() async {
        let geo = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        let image = Wallpaper.dusk()
        let surface = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: image, dim: false)
        let window = TestWindow(contentRect: surface.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = surface
        defer { surface.organizer.reset(); window.contentView = nil }
        let store = surface.collections, root = surface.deck
        let apps = (0..<9).map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/Shortcut\($0).app"), name: "Shortcut\($0)", bundleID: "shortcut.\($0)")
        }
        root.onPress = { _ in preconditionFailure("Unexpected launch while managing shortcuts") }
        surface.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
        surface.refresh(apps)
        let small = store.combine(apps[2], with: apps[1])!
        let large = store.combine(apps[4], with: apps[3])!
        store.rename(small, to: "办公")
        store.rename(large, to: "开发")
        precondition(store.resize(large, large: true) == nil)
        surface.refresh(apps)

        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        func center(_ tile: Tile) -> CGPoint {
            let box = tile.iconView.convert(tile.iconView.bounds, to: surface)
            return CGPoint(x: box.midX, y: box.midY)
        }
        func group(_ id: UUID) -> Tile {
            root.tile(at: root.layout.items.firstIndex { $0.folder?.id == id }!)!
        }
        func menu(_ tile: Tile) -> NSMenu { surface.appMenu.menu(for: tile) }
        func perform(_ menu: NSMenu, _ title: String) {
            let i = menu.indexOfItem(withTitle: title)
            precondition(i >= 0 && menu.items[i].isEnabled, "Missing or disabled action \(title)")
            menu.performActionForItem(at: i)
        }
        func search() -> NSMenu {
            surface.field.stringValue = apps[0].name
            surface.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: surface.field))
            precondition(root.count == 1 && root.entry(at: 0)?.app?.appID == apps[0].appID)
            return menu(root.tile(at: 0)!)
        }
        let create = "创建分身到", locate = "在启动台中定位", remove = "移除此入口"
        let source = root.tile(at: 0)!
        store.rename(large, to: "办公")
        let names = menu(source).item(withTitle: create)!.submenu!.items.map(\.title)
        precondition(Set(names) == ["办公（Shortcut1、Shortcut2）", "办公（Shortcut3、Shortcut4）"])
        store.rename(large, to: "开发")
        let initial = source.item.app!.iconID
        var clicked: NSMenu?
        surface.onContextMenu = { menu, _ in clicked = menu }
        root.rightMouseDown(with: event(.rightMouseDown, center(source)))
        surface.onContextMenu = nil
        precondition(clicked!.item(withTitle: remove) == nil)
        let destinations = clicked!.item(withTitle: create)!.submenu!
        precondition(Set(destinations.items.map(\.title)) == ["办公", "开发"])
        perform(destinations, "办公")
        let office = group(small).item.folder!.apps.last!.iconID
        perform(destinations, "开发")
        precondition(store.iconIDs(for: apps[0]).count == 2, "A retired submenu cannot create another shortcut")
        let remaining = search().item(withTitle: create)!.submenu!
        precondition(remaining.item(withTitle: "办公")?.isEnabled == false)
        perform(remaining, "开发")
        precondition(surface.query == apps[0].name)
        let result = search()
        precondition(result.item(withTitle: create)?.isEnabled == false)
        for name in ["移入分组", "移出分组", remove] { precondition(result.item(withTitle: name) == nil) }
        let locations = result.item(withTitle: locate)!.submenu!
        precondition(locations.items.count == 3)
        print("Shortcut creation through root and search menus preserves one result and rejects duplicate groups")

        // Attempt a vertical placement from the unique search result. A Dock-only
        // drag may lift the image but must not take an arbitrary icon off the grid.
        let resultTile = root.tile(at: 0)!
        resultTile.iconView.bitmap = image
        root.mouseDown(with: event(.leftMouseDown, center(resultTile)))
        let drop = geo.center(geo.columns * 2)
        let motion = event(.leftMouseDragged, drop), up = event(.leftMouseUp, drop)
        if !surface.organizer.route(motion) { root.mouseDragged(with: motion) }
        if !surface.organizer.route(up) { root.mouseUp(with: up) }
        precondition(!surface.organizer.dragging && surface.query == apps[0].name)
        func locateIn(_ name: String) {
            let choices = search().item(withTitle: locate)!.submenu!
            perform(choices, choices.items.first { $0.title.contains(name) }!.title)
            precondition(surface.query.isEmpty)
        }
        locateIn("行")
        precondition(root.tile(at: 0)?.located == true && root.entry(at: 0)?.app?.iconID == initial)
        locateIn("开发")
        let developer = group(large).members.last!.item.app!.iconID
        precondition(Set([initial, office, developer]).count == 3)
        precondition(group(large).members.last!.located && root.entry(at: 0)?.app?.iconID == initial)
        locateIn("办公")
        try? await Task.sleep(nanoseconds: 560_000_000)
        let member = surface.folderPanel!.deck.tile(at: 2)!
        precondition(member.located && member.item.app?.iconID == office)
        print("Ambiguous search drag leaves all icons intact and location choices highlight distinct members")

        func rename() {
            perform(menu(surface.folderPanel!.deck.tile(at: 2)!), "重命名")
            let input = surface.appMenu.editor!
            if let editor = input.currentEditor() { editor.string = "新名称" }
            else { input.stringValue = "新名称" }
            precondition(surface.appMenu.routeEditing(event(.leftMouseDown, .zero)))
            precondition(surface.confirmation != nil && surface.appMenu.editor == nil)
        }
        rename()
        let cancelled = surface.confirmation!
        cancelled.cancelButton.performClick(nil)
        precondition(surface.confirmation == nil && member.item.name == apps[0].name)
        rename()
        cancelled.confirmButton.performClick(nil)
        precondition(surface.confirmation != nil && store.decorated(apps)[0].name == apps[0].name)
        surface.confirmation!.confirmButton.performClick(nil)
        precondition(surface.folderPanel!.deck.entry(at: 2)?.name == "新名称")
        surface.folderPanel!.onClose?()
        precondition(group(large).members.last!.item.name == "新名称" && root.entry(at: 0)?.name == "新名称")
        perform(menu(group(large).members.last!), "恢复原名")
        surface.confirmation!.confirmButton.performClick(nil)
        precondition(root.entry(at: 0)?.name == apps[0].name)
        print("Shared rename and restore require confirmation and ignore obsolete buttons")

        // The source, another folder, and the root icon all have the same URL.
        // A quick drop must land in the new, closed group using the moving ID.
        func dragMember(to destination: Tile) {
            let tile = group(large).members.last!
            tile.iconView.bitmap = image
            let down = event(.leftMouseDown, center(tile))
            precondition(!surface.organizer.route(down))
            root.mouseDown(with: down)
            precondition(surface.organizer.route(event(.leftMouseDragged, center(tile))))
            precondition(surface.organizer.route(event(.leftMouseUp, center(destination))))
            _ = surface.organizer.route(event(.leftMouseDown, .zero))
            precondition(!surface.organizer.dragging)
        }
        dragMember(to: group(small))
        precondition(group(large).members.last!.item.app?.iconID == developer)
        let target = root.layout.items.firstIndex { $0.app?.appID == apps[5].appID }!
        dragMember(to: root.tile(at: target)!)
        precondition(surface.folderPanel == nil && !surface.content.isHidden)
        let pair = root.entry(at: target)!.folder!
        precondition(pair.apps.first?.appID == apps[5].appID && pair.apps.last?.iconID == developer)
        precondition(group(small).item.folder!.apps.last?.iconID == office)
        precondition(root.entry(at: 0)?.app?.iconID == initial)
        perform(menu(root.tile(at: 0)!), remove)
        surface.refresh(apps)
        precondition(Set(store.iconIDs(for: apps[0])) == [office, developer])
        precondition(!root.layout.items.contains { $0.app?.appID == apps[0].appID })
        print("Independent drag, duplicate rejection and removing the initial icon survive rescan")

        store.rename(pair.id, to: "办公")
        surface.refresh(apps)
        let duplicateNames = search().item(withTitle: locate)!.submenu!.items.map(\.title)
        precondition(duplicateNames.count == 2 && Set(duplicateNames).count == 2)
        precondition(duplicateNames.allSatisfy { $0.contains("办公") && $0.contains("行") && $0.contains("列") })
        perform(search(), "隐藏应用")
        let interrupted = surface.confirmation!
        surface.refresh(apps)
        interrupted.confirmButton.performClick(nil)
        precondition(surface.confirmation == nil && store.hiddenApps(in: apps).isEmpty)
        perform(search(), "隐藏应用")
        surface.confirmation!.confirmButton.performClick(nil)
        precondition(store.hiddenApps(in: apps).map(\.appID) == [apps[0].appID])
        let hidden = search()
        precondition(hidden.item(withTitle: create) == nil && hidden.item(withTitle: remove) == nil)
        perform(hidden, "取消隐藏")
        surface.field.stringValue = ""
        surface.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: surface.field))
        precondition(root.layout.items.last?.app?.appID == apps[0].appID)
        precondition(store.iconIDs(for: apps[0]).count == 1 && menu(root.tile(at: root.count - 1)!).item(withTitle: remove) == nil)
        precondition(!root.layout.items.contains { $0.folder?.id == pair.id })
        precondition(root.layout.items.contains { $0.app?.appID == apps[5].appID })
        print("Hide discards all positions only after confirmation and restores one icon at the end")
    }

    private static func checkIconPreferences() {
        let defaults = FlagTestDefaults()
        let model = SettingsWindow(defaults: defaults)
        model.applyIcon = { _, _ in true }
        model.restoreIcons()
        precondition(model.visibleIcons == [.dock] && defaults.flags.isEmpty)
        model.setIcon(.menuBar, visible: true)
        precondition(model.visibleIcons == [.dock, .menuBar])
        model.setIcon(.dock, visible: false)
        precondition(defaults.flags == ["ShowInDock": false, "ShowInMenuBar": true])
        let reopened = SettingsWindow(defaults: defaults)
        reopened.applyIcon = { _, _ in true }
        reopened.restoreIcons()
        precondition(reopened.visibleIcons == [.menuBar])
        reopened.applyIcon = { _, _ in false }
        reopened.setIcon(.dock, visible: true)
        precondition(reopened.failedIcons == [.dock] && reopened.visibleIcons == [.menuBar])
        precondition(defaults.flags["ShowInDock"] == false)
        reopened.applyIcon = { _, _ in true }
        reopened.setIcon(.dock, visible: true)
        precondition(reopened.failedIcons.isEmpty && reopened.visibleIcons == [.dock, .menuBar])
        reopened.setIcon(.dock, visible: false)
        reopened.setIcon(.menuBar, visible: false)
        model.restoreIcons()
        precondition(model.visibleIcons.isEmpty)
        print("Dock and menu bar defaults, independent persistence, failure and retry passed")
    }

    private static func checkPinchPreferences() {
        let defaults = FlagTestDefaults()
        precondition(PinchGesture.enabled(in: defaults) == [.four, .five])
        defaults.flags["DisablePinch"] = true
        precondition(PinchGesture.enabled(in: defaults) == [.five])
        PinchGesture.five.setEnabled(false, in: defaults)
        precondition(PinchGesture.enabled(in: defaults).isEmpty)
        PinchGesture.four.setEnabled(true, in: defaults)
        precondition(PinchGesture.enabled(in: defaults) == [.four])
        PinchGesture.five.setEnabled(true, in: defaults)
        precondition(PinchGesture.enabled(in: defaults) == [.four, .five])
        print("OK independent pinch preferences and existing four-finger choice")
    }

    private static func checkEggIsolation() {
        let suite = "OldPad.EggIsolation.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let oldLock = Date(timeIntervalSince1970: 1_798_156_800)
        defaults.set(["date": oldLock, "id": UUID().uuidString], forKey: "OldPad.festivalClock")
        let settings = SettingsWindow(defaults: defaults)

        // A matching fixture makes Return observable without launching an actual app.
        let command = "#oldpad-time"
        let geo = GridGeometry(size: CGSize(width: 1024, height: 640), safeTop: 38)
        let ui = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: Wallpaper.dusk(), dim: false)
        let window = TestWindow(contentRect: ui.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = ui
        defer { window.contentView = nil }
        let fixture = AppEntry(url: URL(fileURLWithPath: "/tmp/EggFixture.app"), name: command, bundleID: "test.egg")
        ui.refresh([fixture])
        var launches = 0
        ui.deck.onPress = { _ in launches += 1 }
        #if DEBUG || OLDPAD_QA
        var debugRequests = 0
        ui.onEggDebug = { debugRequests += 1 }
        #endif
        ui.field.stringValue = command
        ui.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: ui.field))
        precondition(ui.deck.selection?.url == fixture.url)
        for key: UInt16 in [36, 76] {
            let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                         isARepeat: false, keyCode: key)!
            precondition(ui.handle(enter))
        }
        #if DEBUG || OLDPAD_QA
        precondition(debugRequests == 2 && launches == 0)
        #if !OLDPAD_QA
        precondition(settings.eggDefaults !== defaults && settings.lockedDate != oldLock)
        #endif
        print("PASS developer clock shortcut")
        #else
        precondition(launches == 2 && settings.eggDefaults === defaults)
        precondition(SettingsWindow.Page(rawValue: "彩蛋调试") == nil)
        print("PASS Release treats the command as normal search and omits the clock page")
        #endif
        precondition(defaults.dictionary(forKey: "OldPad.festivalClock")?["date"] as? Date == oldLock)
    }

    private static func checkLauncherControls() {
        let geo = GridGeometry(size: CGSize(width: 1024, height: 640), safeTop: 38, dockHeight: 78)
        let ui = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: Wallpaper.dusk(), dim: false)
        let window = TestWindow(contentRect: ui.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = ui
        defer { ui.organizer.reset(); window.contentView = nil }
        let apps = (0...geo.capacity * 2).map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/Controls\($0).app"), name: "Item\($0)", bundleID: "ui.\($0)")
        }
        ui.refresh(apps)
        let field = ui.field, pill = field.superview!
        let more = pill.subviews.compactMap { $0 as? NSButton }.first!
        let dots = ui.content.subviews.compactMap { $0 as? PageDots }.first!
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            precondition(field.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance)
            precondition(pill.convert(pill.bounds, to: ui) == geo.search)
            let point = more.convert(CGPoint(x: more.bounds.midX, y: more.bounds.midY), to: ui)
            precondition(ui.content.hitTest(point) === more)
            precondition(ui.content.hitTest(CGPoint(x: geo.search.midX, y: geo.search.midY)) === field)
        }
        func click(_ dots: PageDots, x: CGFloat) {
            let point = CGPoint(x: x, y: dots.frame.midY)
            let parent = dots.superview!
            let hit = parent.hitTest(parent.convert(point, to: parent.superview))
            precondition(hit === dots, "Dot at \(point) in \(parent.frame) hit \(String(describing: hit))")
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: parent.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            dots.mouseDown(with: event)
        }
        precondition(dots.frame.midX == ui.bounds.midX && dots.frame.height == 32 &&
                     abs(dots.frame.midY - geo.dotY) <= 0.5)
        for page in [1, 2, 0] {
            click(dots, x: ui.bounds.midX + CGFloat(page - 1) * 16)
            precondition(ui.deck.page == page && ui.lastPage == page)
        }
        func search(_ query: String) {
            field.stringValue = query
            ui.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            window.layoutIfNeeded()
        }
        search("Item70")
        precondition(dots.isHidden && ui.deck.count == 1)
        precondition(ui.content.hitTest(CGPoint(x: dots.frame.midX, y: dots.frame.midY)) !== dots)
        search("")
        precondition(!dots.isHidden && ui.deck.pageCount == 3)
        let group = AppFolder(id: UUID(), title: "Group", apps: Array(apps.prefix(36)))
        ui.deck.onOpenFolder?(group)
        let folder = ui.folderPanel!
        let inner = folder.deck.superview!.subviews.compactMap { $0 as? PageDots }.first!
        click(inner, x: inner.frame.midX + 8)
        precondition(folder.deck.page == 1 && ui.deck.page == 0)
        print("Search controls in both appearances, single-page hiding and main/folder page targets passed")
    }

    private static func checkGestureBanner() {
        for visible in [true, false] {
            let normal = PanelNotice.transition(visible: visible, reduceMotion: false)
            let reduced = PanelNotice.transition(visible: visible, reduceMotion: true)
            precondition(normal.duration == (visible ? 0.2 : 0.15) && reduced.duration == normal.duration)
            precondition(normal.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath } == ["opacity", "position.y"])
            precondition(reduced.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath } == ["opacity"])
        }
        for (w, h, dock) in [(640, 480, 0), (800, 600, 78), (960, 640, 0), (1024, 768, 78),
                             (1280, 720, 78), (1512, 982, 0), (1920, 1080, 80), (2560, 1440, 0)] {
            let size = CGSize(width: w, height: h)
            let geo = GridGeometry(size: size, safeTop: 38, dockHeight: CGFloat(dock))
            let area = geo.feedbackArea
            precondition(area.width >= GestureBanner.minimumWidth)
            let banner = GestureBanner(area: area)
            precondition(area.contains(banner.frame) && banner.frame.midY == geo.search.midY)
            precondition(banner.frame.minX == geo.search.maxX + 32 && area.maxX == size.width - 16)
            if area.width >= 400 {
                precondition(banner.frame.height == 36 && banner.frame.width < area.width)
            }
            let buttons = [banner.guideButton, banner.dismissButton]
            precondition(banner.subviews.compactMap { $0 as? NSButton }.count == buttons.count)
            for button in buttons {
                precondition(banner.bounds.contains(button.frame))
                precondition(buttons.allSatisfy { $0 === button || !$0.frame.intersects(button.frame) })
            }
            let label = banner.subviews.compactMap { $0 as? NSTextField }.first!
            precondition(label.frame.width >= label.fittingSize.width)
            precondition(buttons.allSatisfy { !$0.frame.intersects(label.frame) })
            let short = "短提示"
            let noSpace = CollectionStore.ResizeFailure.noSpace.rawValue
            var shortWidth: CGFloat = 0
            let examples: [(String, NoticeKind)] = [(short, .success), (noSpace, .warning),
                                                     (String(repeating: "长错误消息", count: 60), .error)]
            for (text, kind) in examples {
                let notice = PanelNotice(text, kind: kind)
                notice.place(in: area, avoiding: nil)
                precondition(area.contains(notice.frame) && notice.frame.midY == geo.search.midY)
                let original = notice.frame
                precondition(original.minX == banner.frame.minX && original.maxX <= size.width - 16)
                if text == short {
                    shortWidth = original.width
                    precondition(original.height == 36 && shortWidth < area.width)
                } else if text == noSpace {
                    precondition(original.width > shortWidth)
                    if area.width >= 400 { precondition(original.height == 36 && original.width < area.width) }
                } else {
                    precondition(original.maxX == area.maxX && original.height > 36)
                }
                precondition(notice.hitTest(CGPoint(x: notice.frame.midX, y: notice.frame.midY)) == nil)
                precondition(notice.message == text && notice.kind == kind)
                let title = CGRect(x: size.width / 2 - 220, y: geo.search.minY, width: 440, height: 36)
                notice.place(in: area, avoiding: title)
                precondition(area.contains(notice.frame) && !title.intersects(notice.frame))
                notice.place(in: area, avoiding: nil)
                precondition(notice.frame == original)
            }
        }
        let geo = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        let surface = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: Wallpaper.dusk(), dim: false)
        precondition(surface.gestureBanner == nil)
        surface.setGestureBanner(visible: true)
        let window = TestWindow(contentRect: surface.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = surface
        defer { window.contentView = nil }
        var settings = 0, guides = 0
        var dismissals = 0
        surface.onSettings = { settings += 1 }
        surface.onGestureGuide = { guides += 1 }
        surface.onDismissGestureBanner = { dismissals += 1 }
        let command = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
                                       windowNumber: 0, context: nil, characters: ",", charactersIgnoringModifiers: ",",
                                       isARepeat: false, keyCode: 43)!
        let first = surface.gestureBanner!
        first.guideButton.performClick(nil)
        precondition(surface.handle(command) && settings == 1 && guides == 1)
        surface.confirm(icon: NSImage(size: NSSize(width: 24, height: 24)), title: "Test", detail: "Fixture",
                        action: "Test", destructive: false) { _ in }
        precondition(surface.confirmation != nil)
        first.guideButton.performClick(nil)
        first.dismissButton.performClick(nil)
        _ = surface.handle(command)
        precondition(guides == 1 && settings == 1 && dismissals == 0)
        surface.confirmation?.cancel()
        surface.setDragQuery("query")
        first.dismissButton.performClick(nil)
        precondition(first.isHidden && dismissals == 0)
        surface.setDragQuery("")
        precondition(!first.isHidden)
        first.dismissButton.performClick(nil)
        precondition(surface.gestureBanner == nil && dismissals == 1)
        surface.setGestureBanner(visible: true)
        first.guideButton.performClick(nil)
        first.dismissButton.performClick(nil)
        precondition(guides == 1 && dismissals == 1)
        surface.gestureBanner!.dismissButton.performClick(nil)
        precondition(surface.gestureBanner == nil && dismissals == 2)
        print("Notices share the search row, avoid grid and folder titles, and guard pending actions")
    }

    static func checkFixedPages() {
        let apps = (0..<70).map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/GridTest\($0).app"), name: "GridTest\($0)",
                     bundleID: "test.grid.\($0)")
        }
        let prefs = GridTestDefaults()
        let store = CollectionStore(defaults: prefs)
        let sizes = [(1512,982), (1204,753), (1024,640), (800,600), (2560,1440), (1512,982)]
        let screens = sizes.map { w,h in
            GridGeometry(size: CGSize(width: w, height: h), safeTop: 38, dockHeight: 78)
        }
        func pages(_ store: CollectionStore, _ geo: GridGeometry) -> GridPages {
            store.pages(apps, capacity: geo.capacity, columns: geo.columns)
        }
        for geo in screens {
            let p = pages(store, geo)
            precondition(p.ranges == [0..<35, 35..<70] && p.items.map(\.url) == apps.map(\.url))
        }
        let group = store.combine(apps[1], with: apps[0])!
        precondition(store.add(apps[2], to: group) && store.add(apps[3], to: group))
        precondition(store.resize(group, large: true) == nil)
        precondition(store.moveApp(apps[69], to: 67, catalog: apps, page: 2))
        let initial = pages(store, screens[0])
        precondition(initial.ranges.map(\.count) == [32, 34, 1])
        let before = prefs.data
        for geo in screens {
            let p = pages(store, geo)
            precondition(p.ranges == initial.ranges && p.slots == initial.slots)
            precondition(p.items.map(\.url) == initial.items.map(\.url))
            precondition(p.items.first?.folder?.id == group && p.items.first?.isLarge == true)
        }
        precondition(prefs.data == before)
        let compact = screens[2]
        _ = pages(store, compact)
        store.setAlias("测试", for: apps[36])
        let reopened = pages(CollectionStore(defaults: prefs), screens[0])
        precondition(reopened.ranges == initial.ranges && reopened.slots == initial.slots)
        precondition(reopened.items.map(\.url) == initial.items.map(\.url))
        print("Fixed 5x7 pages keep 70 apps, mixed groups and manual page breaks across displays and relaunch")

        let icons = IconBank()
        let groupApps = Array(apps.prefix(36))
        let small = AppFolder(id: UUID(), title: "分组", apps: groupApps)
        for geo in screens[1...3] {
            for content in [FolderPanel.Content.folder(small), .hiddenApps(groupApps)] {
                let panel = FolderPanel(content: content, root: geo, icons: icons, page: 0, reusing: [:])
                let deck = panel.deck
                precondition(panel.titleFrame.minY >= 38 && panel.cardFrame.maxY <= geo.size.height - 78)
                precondition(deck.pageCount == 2 && deck.currentRange == 0..<35)
                let last = deck.tile(at: 34)!
                precondition(last.bounds.contains(last.label!.frame))
                precondition(last.frame.maxY <= deck.geo.dotY - 16)
                precondition(deck.entry(at: 35)?.url == apps[35].url)
                deck.clear()
            }
            let tile = Tile(.folder(AppFolder(id: group, title: "大分组", apps: Array(apps.prefix(9)), isLarge: true)),
                            number: 0, slot: 26, geo: geo, icons: icons, priority: true,
                            showHiddenBadge: false, reusing: [:])
            let metrics = tile.large!
            precondition(tile.bounds.contains(tile.label!.frame))
            for i in 0..<9 {
                let box = metrics.frame(i)
                precondition(metrics.plate.contains(box))
                precondition(metrics.hit(CGPoint(x: box.midX, y: box.midY), count: 9) == i)
            }
        }
        icons.stop(clear: true)
        print("Compact screen folder titles, hidden apps, page dots, labels and nine member targets passed")
    }

    private static func checkGridDwell() async {
        let geo = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        let image = Wallpaper.dusk()
        let surface = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: image, dim: false)
        let window = TestWindow(contentRect: surface.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = surface
        defer { surface.organizer.reset(); window.contentView = nil }
        let root = surface.deck
        let apps = (0..<14).map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/Gap\($0).app"), name: "Gap\($0)", bundleID: "gap.\($0)")
        }
        surface.refresh(apps)
        surface.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
        func wait(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
        func gap(_ i: Int) -> CGPoint {
            let a = geo.center(i - 1), b = geo.center(i)
            return CGPoint(x: (a.x + b.x) / 2, y: b.y)
        }
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            let event = NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            if !surface.organizer.route(event) {
                precondition(type == .leftMouseDown)
                root.mouseDown(with: event)
            }
        }
        func lift(_ index: Int) {
            root.tile(at: index)!.iconView.bitmap = image
            send(.leftMouseDown, geo.center(index))
            send(.leftMouseDragged, geo.center(index))
            precondition(surface.organizer.dragging)
        }

        // Drag #7 diagonally across the row break to #8, passing several
        // insertion points. The target must remain hittable at its old center.
        lift(6)
        send(.leftMouseDragged, gap(5))
        send(.leftMouseDragged, gap(10))
        await wait(100)
        precondition(root.tile(at: 7)?.frame == geo.tile(7))
        send(.leftMouseDragged, geo.center(7))
        await wait(350)
        precondition(root.tile(at: 7)?.frame == geo.tile(7))
        send(.leftMouseUp, geo.center(7))
        precondition(surface.folderPanel == nil && !surface.content.isHidden)
        precondition(root.entry(at: 6)?.folder?.apps.map(\.url) == [apps[7].url, apps[6].url])
        print("Crossing from #7 to #8 creates the intended folder without opening it")
        surface.organizer.reset()
        surface.refresh(apps)

        lift(4)
        send(.leftMouseDragged, gap(1))
        await wait(150)
        send(.leftMouseDragged, gap(2))
        await wait(130)
        precondition(root.tile(at: 1)?.frame == geo.tile(1) && root.tile(at: 2)?.frame == geo.tile(2))
        // Jitter within the same gap should not postpone the preview.
        for i in 0..<12 where root.tile(at: 2)?.frame == geo.tile(2) {
            send(.leftMouseDragged, CGPoint(x: gap(2).x + (i.isMultiple(of: 2) ? 2 : -2), y: gap(2).y))
            await wait(25)
        }
        precondition(root.tile(at: 2)?.frame == geo.tile(3) && root.tile(at: 1)?.frame == geo.tile(1))
        send(.leftMouseDragged, gap(1))
        send(.leftMouseDragged, geo.center(2))
        await wait(350)
        precondition(root.tile(at: 2)?.frame == geo.tile(3) && root.tile(at: 1)?.frame == geo.tile(1))
        send(.leftMouseDragged, gap(1))
        precondition(root.tile(at: 1)?.frame == geo.tile(1))
        send(.leftMouseUp, gap(1))
        precondition(root.entry(at: 1)?.url == apps[4].url && root.entry(at: 2)?.url == apps[1].url)
        print("Switching gaps restarts the dwell, jitter preserves it and quick release uses the latest gap")

        lift(3)
        send(.leftMouseDragged, gap(1))
        surface.organizer.cancel()
        await wait(350)
        precondition(!surface.organizer.dragging && root.tile(at: 1)?.frame == geo.tile(1))
        precondition(root.entry(at: 1)?.url == apps[4].url)
        print("Cancellation retires a pending insertion")

        // An app dropped just outside the merge center inserts on the chosen side.
        let target = geo.center(2)
        for (source, side, destination) in [(0, -1, 1), (4, 1, 3)] {
            let app = root.entry(at: source)!.app!
            let edge = CGPoint(x: target.x + CGFloat(side) * geo.icon * 0.4, y: target.y)
            lift(source)
            send(.leftMouseDragged, edge)
            send(.leftMouseUp, edge)
            precondition(root.entry(at: destination)?.url == app.url)
        }
        print("Left and right icon edges insert the dragged app before and after the target")
    }

    static func checkPreviewTargets() async {
        let geo = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        let image = Wallpaper.dusk()
        let apps = (0..<12).map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/Preview\($0).app"), name: "Preview\($0)", bundleID: "preview.\($0)")
        }
        // Exercise both a visible thumbnail and a drop beyond the first nine members.
        for count in [1, 2, 4, 9] {
            let surface = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: image, dim: false)
            let window = TestWindow(contentRect: surface.bounds, styleMask: .borderless, backing: .buffered, defer: true)
            window.contentView = surface
            defer { surface.organizer.reset(); window.contentView = nil }
            let root = surface.deck, store = surface.collections
            surface.refresh(apps)
            let large = count == 4
            if count > 1 {
                let id = store.combine(apps[1], with: apps[0])!
                for i in 2..<count { precondition(store.add(apps[i], to: id)) }
                if large { precondition(store.resize(id, large: true) == nil) }
                surface.refresh(apps)
            }
            surface.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
            func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            }
            func move(_ point: CGPoint) {
                precondition(surface.organizer.route(event(.leftMouseDragged, point)))
            }
            func startDrag(after index: Int) {
                let next = root.tile(at: index + 1)!
                next.iconView.bitmap = image
                let start = geo.center(root.layout.slots[next.number])
                root.mouseDown(with: event(.leftMouseDown, start))
                move(start)
            }
            func before(_ index: Int) async -> Tile {
                startDrag(after: index)
                let old = geo.center(index)
                move(CGPoint(x: old.x - geo.icon * 0.60, y: old.y))
                let target = root.tile(at: index)!
                precondition(target.frame.origin == geo.tile(index, large: large).origin)
                try? await Task.sleep(nanoseconds: 350_000_000)
                precondition(target.frame.origin == geo.tile(index + 1, large: large).origin)
                return target
            }

            if large {
                // A brief pass over the original anchor must not snap the group back.
                let label = root.tile(at: 0)!.label!
                let grab = label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: surface)
                root.mouseDown(with: event(.leftMouseDown, grab))
                move(CGPoint(x: grab.x + geo.dx, y: grab.y))
                precondition(root.tile(at: 1)?.frame == geo.tile(2))
                try? await Task.sleep(nanoseconds: 350_000_000)
                precondition(root.tile(at: 1)?.frame == geo.tile(0))
                move(grab)
                precondition(root.tile(at: 1)?.frame == geo.tile(0))
                try? await Task.sleep(nanoseconds: 350_000_000)
                precondition(root.tile(at: 1)?.frame == geo.tile(2))
                surface.organizer.cancel()
                _ = surface.organizer.route(event(.leftMouseDown, .zero))

                startDrag(after: 0)
                let corner = geo.center(geo.columns)
                let x = corner.x - geo.icon * 0.60
                move(CGPoint(x: x, y: corner.y))
                try? await Task.sleep(nanoseconds: 350_000_000)
                for dx in [0.0, 1, -1, 0] {
                    move(CGPoint(x: x + dx, y: corner.y))
                    precondition(root.tile(at: 0)?.frame.origin == geo.tile(1, large: true).origin)
                }
                surface.organizer.cancel()
                _ = surface.organizer.route(event(.leftMouseDown, .zero))
            }

            // B moves before A. Moving across both halves of the vacant
            // slot and releasing there must not restore A or merge with it.
            let a = await before(0)
            let old = geo.center(0)
            let inside = CGPoint(x: old.x + 8, y: old.y)
            move(old)
            move(inside)
            precondition(a.frame.origin == geo.tile(1, large: large).origin)
            precondition(surface.organizer.route(event(.leftMouseUp, inside)))
            precondition(root.entry(at: 0)?.url == apps[count].url && root.layout.slots[1] == 1)
            precondition(store.folderID(containing: apps[count]) == nil && surface.folderPanel == nil)
            _ = surface.organizer.route(event(.leftMouseDown, .zero))

            // C moves before A, then directly onto A's new location.
            // Use the bottom right of the large plate, outside its old cells.
            let shifted = await before(1)
            var destination = geo.center(2)
            if let metrics = shifted.large {
                let last = metrics.frame(8)
                destination = shifted.convert(CGPoint(x: last.midX, y: last.midY), to: surface)
            } else {
                move(CGPoint(x: destination.x - geo.icon * 0.45, y: destination.y))
            }
            let views = surface.subviews.count
            let iconFrame = shifted.iconView.frame
            let layer = shifted.iconView.layer!
            let originalShadow = layer.shadowOpacity
            let originalTransform = layer.transform
            func hasOriginalAppearance() -> Bool {
                layer.shadowOpacity == originalShadow && CATransform3DEqualToTransform(layer.transform, originalTransform)
            }
            move(destination)
            precondition(shifted.frame.origin == geo.tile(2, large: large).origin)
            precondition(shifted.iconView.frame == iconFrame)
            if count > 1 && !large {
                precondition(surface.subviews.count == views && layer.shadowOpacity > 0)
                let scale = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1.0 : 1.10
                precondition(layer.transform.m11 == scale && layer.transform.m22 == scale)
            } else {
                precondition(hasOriginalAppearance())
                if count == 1 { precondition(surface.subviews.count == views + 1) }
            }
            let lifted = surface.subviews.last!
            precondition(surface.organizer.route(event(.leftMouseUp, destination)))
            precondition(hasOriginalAppearance())
            let expected = Array(apps.prefix(count)) + [apps[count + 1]]
            precondition(root.entry(at: 1)?.folder?.apps.map(\.url) == expected.map(\.url))
            if !large {
                precondition(surface.folderPanel == nil && !surface.content.isHidden)
                precondition(root.tile(at: 1)?.alphaValue == 1)
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    let layer = lifted.layer!
                    precondition(layer.animation(forKey: "transform") != nil && layer.transform.m11 < 0.3)
                    precondition(lifted.alphaValue == (count == 9 ? 0 : 1))
                }
                try? await Task.sleep(nanoseconds: 820_000_000)
                precondition(surface.folderPanel == nil && !surface.organizer.dragging)
                precondition(lifted.superview == nil && root.tile(at: 1)?.iconReady == true)
                precondition(store.grid(apps)[1].folder?.apps.map(\.iconID) == expected.map(\.iconID))
                print("Quick drop of member \(count + 1) keeps the folder closed past the hover deadline")
            }
        }
        print("Shifted apps, small groups and large groups release old cells and accept drops at their new locations")
    }

    private static func checkFolderTransit() async {
        let geo = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        let image = Wallpaper.dusk()
        let surface = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: image, dim: false)
        let window = TestWindow(contentRect: surface.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = surface
        defer { surface.organizer.reset(); window.contentView = nil }
        let root = surface.deck, store = surface.collections
        let apps = (0..<6).map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/Transit\($0).app"), name: "Transit\($0)", bundleID: "transit.\($0)")
        }
        surface.refresh(apps)
        let id = store.combine(apps[1], with: apps[0])!
        store.rename(id, to: "Pair")
        surface.refresh(apps)
        surface.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
        let outside = CGPoint(x: geo.search.midX, y: geo.search.midY)
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            let event = NSEvent.mouseEvent(with: type, location: surface.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            if type == .leftMouseDown { (surface.folderPanel?.deck ?? root).mouseDown(with: event) }
            else { precondition(surface.organizer.route(event)) }
        }
        func pause(_ ms: UInt64) async {
            try? await Task.sleep(nanoseconds: ms * 1_000_000)
        }
        let pastExitDelay: UInt64 = 850
        @discardableResult
        func beginExit() -> CFTimeInterval {
            let grid = surface.folderPanel!.deck
            for i in 0...1 { grid.tile(at: i)!.iconView.bitmap = image }
            send(.leftMouseDown, grid.convert(grid.geo.center(0), to: surface))
            let crossing = CACurrentMediaTime()
            send(.leftMouseDragged, outside)
            precondition(surface.organizer.dragging && surface.folderPanel?.deck === grid)
            return crossing
        }
        func checkExtraction() {
            precondition(surface.folderPanel == nil && root.entry(at: 0)?.url == apps[1].url)
            precondition(root.tile(at: 0)?.iconReady == true && store.folderID(containing: apps[0]) == id)
        }
        let touch = ThreeFingerSource.ViewContact()
        touch.update(three: true)
        let start = touch.began
        touch.cancel()
        precondition(!touch.touching && start != nil && touch.began == start,
                     "AppKit takeover stops new pickups without signalling physical release")
        touch.update(three: false)
        precondition(touch.began == nil, "Ending the touch invalidates the current dwell")
        // Re-touch on the same target both before and after the original deadline.
        // No further movement is needed after the first drag event on re-touch.
        func resumeOverFirstSlot(after gap: UInt64) async {
            var fingers: ThreeFingerContact? = ThreeFingerContact(device: 1, began: ProcessInfo.processInfo.systemUptime)
            surface.activeDragContact = { fingers }
            root.tile(at: 1)!.iconView.bitmap = image
            send(.leftMouseDown, geo.center(1))
            send(.leftMouseDragged, geo.center(0))
            await pause(200)
            fingers = nil
            await pause(gap)
            precondition(surface.folderPanel == nil && surface.organizer.dragging)
            fingers = ThreeFingerContact(device: 1, began: ProcessInfo.processInfo.systemUptime)
            send(.leftMouseDragged, geo.center(0))
            await pause(480)
            precondition(surface.folderPanel == nil)
            await pause(370)
        }
        for gap in [UInt64(220), 750] {
            await resumeOverFirstSlot(after: gap)
            precondition(surface.folderPanel?.folder?.id == id && store.folderID(containing: apps[2]) == nil)
            surface.organizer.cancel()
            await pause(300)
            precondition(surface.folderPanel == nil && !surface.organizer.dragging)
        }
        print("Re-touch over the same folder starts a fresh dwell on either side of the original deadline")
        surface.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
        root.onOpenFolder?(root.entry(at: 0)!.folder!)
        let original = surface.folderPanel!
        precondition(original.motionView.frame == original.titleFrame.union(original.cardFrame))
        precondition(original.titleFrame.midX == geo.size.width / 2 &&
                     original.cardFrame.minY - original.titleFrame.minY == GridGeometry.folderTitleOffset)
        let besideTitle = CGPoint(x: original.cardFrame.minX + 5, y: original.titleFrame.midY)
        precondition(original.hitTest(besideTitle) === original)
        let inside = original.deck.convert(original.deck.geo.center(0), to: surface)
        precondition(original.cardFrame.contains(inside) && original.hitTest(inside) === original.deck)
        beginExit()
        await pause(500)
        precondition(surface.folderPanel === original)
        send(.leftMouseDragged, inside)
        await pause(pastExitDelay)
        precondition(surface.folderPanel === original && surface.organizer.dragging)
        send(.leftMouseDragged, outside)
        surface.organizer.cancel()
        await pause(pastExitDelay)
        precondition(surface.folderPanel === original && !surface.organizer.dragging)
        print("Returning inside or cancelling the drag invalidates the pending folder exit")

        let crossing = beginExit()
        // A continuous stream of drag events must not restart the delay.
        for i in 1...52 where surface.folderPanel != nil {
            await pause(25)
            if surface.folderPanel != nil {
                send(.leftMouseDragged, CGPoint(x: outside.x + CGFloat(i), y: outside.y))
            }
        }
        checkExtraction()
        let elapsed = CACurrentMediaTime() - crossing
        precondition(elapsed >= 0.72, "The folder closed before the 0.72 second delay")
        print("Moving outside closed the folder after \(Int(elapsed * 1_000)) ms")
        send(.leftMouseDragged, geo.center(0))
        for _ in 0..<80 where surface.folderPanel == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        precondition(surface.folderPanel?.folder?.title == "Pair" && surface.folderPanel?.folder?.apps.count == 1)
        send(.leftMouseDragged, outside)
        await pause(pastExitDelay)
        precondition(surface.folderPanel?.folder?.id == id)
        // A release in the gap must not append to the preview or the underlying grid.
        send(.leftMouseUp, outside)
        precondition(surface.folderPanel?.folder?.apps.map(\.url) == [apps[0].url, apps[1].url])
        precondition(root.entry(at: 0)?.folder?.id == id && !surface.organizer.dragging)
        beginExit()
        await pause(pastExitDelay)
        checkExtraction()
        send(.leftMouseDragged, geo.center(0))
        for _ in 0..<80 where surface.folderPanel == nil { await pause(20) }
        let preview = surface.folderPanel!
        let center = preview.deck.convert(preview.deck.geo.center(0), to: surface)
        send(.leftMouseDragged, center)
        send(.leftMouseDragged, outside)
        await pause(500)
        precondition(surface.folderPanel === preview)
        send(.leftMouseDragged, center)
        await pause(pastExitDelay)
        precondition(surface.folderPanel === preview)
        send(.leftMouseDragged, outside)
        await pause(pastExitDelay)
        checkExtraction()
        send(.leftMouseUp, geo.center(0))
        let restored = store.grid(apps).first!.folder!
        precondition(restored.id == id && restored.title == "Pair" && restored.apps.map(\.url) == [apps[1].url, apps[0].url])
        precondition(surface.folderPanel == nil)
        print("Stationary and moving exits, preview entry, re-entry and rejoining the original folder passed")

        root.onOpenFolder?(restored)
        beginExit()
        let gap = CGPoint(x: (geo.center(0).x + geo.center(1).x) / 2, y: geo.center(0).y)
        send(.leftMouseUp, gap)
        precondition(!surface.organizer.dragging && surface.folderPanel == nil)
        await pause(pastExitDelay)
        precondition(root.entry(at: 0)?.url == apps[0].url && root.entry(at: 1)?.url == apps[1].url)
        precondition(store.folderID(containing: apps[1]) == nil)
        print("A release during the delay commits the actual grid gap once")

        // The first two slots are standalone again. Re-touch, wait for the
        // one-app preview, then release to commit and keep the new group open.
        await resumeOverFirstSlot(after: 220)
        precondition(surface.folderPanel?.folder?.apps.map(\.url) == [apps[0].url])
        precondition(store.folderID(containing: apps[1]) == nil)
        surface.activeDragContact = { nil }
        send(.leftMouseUp, geo.center(0))
        precondition(surface.folderPanel?.folder?.apps.map(\.url) == [apps[0].url, apps[1].url])
        precondition(surface.folderPanel?.folder?.id == store.folderID(containing: apps[1]))
        print("Re-touch over an app restarts the dwell and releasing after preview keeps the new group open")
    }

    static func checkLargeGroups() async {
        let geo = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        let image = Wallpaper.dusk()
        let surface = Surface(geo: geo, icons: IconBank(), page: 0, backdrop: image, dim: false)
        let window = TestWindow(contentRect: surface.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = surface
        defer { surface.organizer.reset(); window.contentView = nil }
        let store = surface.collections, root = surface.deck
        let apps = (0..<(2 * geo.capacity + 6)).map {
            AppEntry(url: URL(fileURLWithPath: "/tmp/Inline\($0).app"), name: "Inline\($0)", bundleID: "inline.\($0)")
        }
        var launches = [URL]()
        var notices = [String]()
        root.onPress = { launches.append($0.url) }
        surface.onFailure = { notices.append($0) }
        surface.refresh(apps)
        let id = store.combine(apps[6], with: apps[5])!
        func group() -> Tile {
            let index = root.layout.items.firstIndex { $0.folder?.id == id }!
            return root.tile(at: index)!
        }
        func action(_ tile: Tile, _ name: String) {
            let menu = surface.appMenu.menu(for: tile)
            let i = menu.indexOfItem(withTitle: name)
            precondition(i >= 0)
            menu.performActionForItem(at: i)
        }
        func event(_ type: NSEvent.EventType, _ p: CGPoint, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: surface.convert(p, to: nil), modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        }
        // Drive the grid's real mouse handlers, intercepting only the native popup.
        func checkMenu(_ point: CGPoint, _ title: String, control: Bool = false) {
            var presented = false
            surface.onContextMenu = { menu, anchor in
                precondition(!presented && anchor == point, "Expected one popup at the click in surface coordinates")
                precondition(menu.item(withTitle: title) != nil, "Missing context action: \(title)")
                presented = true
            }
            defer { surface.onContextMenu = nil }
            let click = control ? event(.leftMouseDown, point, flags: .control) : event(.rightMouseDown, point)
            precondition(!surface.organizer.route(click))
            if control { root.mouseDown(with: click) } else { root.rightMouseDown(with: click) }
            precondition(presented && !surface.organizer.dragging)
        }
        func center(_ tile: Tile) -> CGPoint {
            let rect = tile.iconView.convert(tile.iconView.bounds, to: surface)
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        func cell(_ index: Int, offset: CGFloat = 0) -> CGPoint {
            let tile = group()
            let box = tile.large!.frame(index)
            return tile.convert(CGPoint(x: box.midX + offset * box.width, y: box.midY), to: surface)
        }
        func move(_ point: CGPoint) {
            precondition(surface.organizer.route(event(.leftMouseDragged, point)))
        }
        func lift(_ tile: Tile, at point: CGPoint? = nil) {
            surface.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
            if !tile.item.isLarge { tile.iconView.bitmap = image }
            let p = point ?? center(tile)
            precondition(root.tile(near: p) === tile)
            root.mouseDown(with: event(.leftMouseDown, p))
            move(p)
            surface.activeDragContact = { nil }
            precondition(surface.organizer.dragging)
        }
        func release(_ p: CGPoint) {
            precondition(surface.organizer.route(event(.leftMouseUp, p)))
            precondition(!surface.organizer.dragging)
        }
        func settle() {
            _ = surface.organizer.route(event(.leftMouseDown, .zero))
        }
        surface.refresh(apps)
        checkMenu(center(root.tile(at: 0)!), "在访达中显示")
        checkMenu(center(group()), "改为大分组", control: true)
        action(group(), "改为大分组")
        precondition(notices == [CollectionStore.ResizeFailure.noSpace.rawValue] && !group().item.isLarge)
        for i in 7...12 { precondition(store.add(apps[i], to: id)) }
        surface.refresh(apps)
        let retired = surface.appMenu.menu(for: group())
        action(group(), "改为大分组")
        retired.performActionForItem(at: retired.indexOfItem(withTitle: "解散分组"))
        precondition(group().members.count == 8 && group().frame == geo.tile(5).union(geo.tile(13)))
        checkMenu(cell(8), "改为小分组")
        checkMenu(cell(1, offset: 0.25), "移出分组", control: true)
        precondition(launches.isEmpty)
        for i in 0..<8 {
            let member = group().members[i]
            precondition(member.item.url == apps[i + 5].url && member.label == nil)
            precondition(member.accessibilityLabel() == apps[i + 5].name)
            precondition(root.tile(near: cell(i)) === member)
            root.mouseDown(with: event(.leftMouseDown, cell(i)))
            root.mouseUp(with: event(.leftMouseUp, cell(i)))
        }
        root.mouseDown(with: event(.leftMouseDown, cell(8)))
        root.mouseUp(with: event(.leftMouseUp, cell(8)))
        precondition(launches == apps[5...12].map(\.url) && surface.folderPanel == nil)
        action(group(), "重命名")
        precondition(surface.appMenu.editor != nil && surface.folderPanel == nil)
        surface.appMenu.finishEditing(commit: false)
        precondition(group().label?.isHidden == false)
        action(group().members[0], "重命名")
        precondition(surface.appMenu.editor?.stringValue == apps[5].name && group().label?.isHidden == true)
        surface.appMenu.finishEditing(commit: false)
        precondition(group().label?.isHidden == false)
        let first = root.tile(at: 0)!
        let metrics = group().large!
        let leading = CGPoint(x: metrics.frame(0).midX - metrics.stride.width * 0.525, y: metrics.frame(0).midY)
        for source: Int? in [nil, 1] {
            let order = GridReorder(source: source, gap: 0)
            precondition(metrics.insertion(at: leading, count: 8) == 0)
            precondition(metrics.insertion(at: leading, count: 8, preview: order) == 0)
        }
        lift(first)
        move(cell(1))
        try? await Task.sleep(nanoseconds: 800_000_000)
        precondition(surface.folderPanel == nil)
        release(cell(1))
        settle()
        precondition(group().members.count == 8 && first.alphaValue == 1)
        lift(first)
        move(cell(2, offset: -0.39))
        precondition(group().members[7].frame == group().large!.frame(8))
        move(cell(8))
        release(cell(8))
        settle()
        precondition(group().members.count == 8 && store.folderID(containing: apps[0]) == nil,
                     "The last member now occupies the former empty cell, so its center cancels insertion")
        lift(root.tile(at: 0)!)
        move(cell(2, offset: -0.39))
        move(cell(2))
        precondition(group().members[2].frame == group().large!.frame(3))
        release(cell(2))
        settle()
        precondition(group().members.count == 9 && group().members[2].item.url == apps[0].url)
        precondition(surface.folderPanel == nil)
        lift(root.tile(at: 0)!)
        release(cell(3, offset: 0.39))
        settle()
        precondition(notices.last == CollectionStore.ResizeFailure.tooMany.rawValue && group().members.count == 9)
        lift(group().members[2])
        move(cell(5, offset: 0.39))
        move(cell(5))
        release(cell(5))
        settle()
        precondition(group().members[5].item.url == apps[0].url && surface.folderPanel == nil)
        lift(group().members[5])
        move(CGPoint(x: geo.center(0).x - 66, y: geo.center(0).y))
        surface.organizer.cancel()
        settle()
        precondition(group().members[5].alphaValue == 1 && surface.folderPanel == nil)
        lift(group().members[5])
        release(CGPoint(x: geo.center(0).x - 66, y: geo.center(0).y))
        settle()
        precondition(root.entry(at: 0)?.url == apps[0].url && group().members.count == 8)
        let label = group().label!
        let title = label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: surface)
        lift(group(), at: title)
        move(geo.center(0))
        release(geo.center(0))
        settle()
        precondition(group().number == 0 && group().members.count == 8 && group().frame.minX == geo.tile(0).minX)
        precondition(root.tile(near: geo.center(2)) === root.tile(at: 1))
        precondition(surface.folderPanel == nil)
        surface.field.stringValue = "Inline10"
        surface.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: surface.field))
        precondition(root.count == 1 && root.entry(at: 0)?.url == apps[10].url)
        checkMenu(center(root.tile(at: 0)!), "在启动台中定位")
        print("Right-click and Control-click route app, group, member and search menus to the pointer")
        action(root.tile(at: 0)!, "在启动台中定位")
        try? await Task.sleep(nanoseconds: 515_000_000)
        precondition(surface.folderPanel == nil && group().members[5].located)
        action(group().members[5], "隐藏应用")
        precondition(group().members.count == 7 && store.folderID(containing: apps[10]) == nil)
        surface.organizer.showHiddenApps()
        action(surface.folderPanel!.deck.tile(at: 0)!, "取消隐藏")
        precondition(surface.folderPanel == nil && group().members.count == 8)
        root.select(0)
        root.moveSelection(1)
        root.openSelected()
        precondition(launches.last == apps[6].url && surface.folderPanel == nil)
        func namePoint() -> CGPoint {
            let label = group().label!
            return label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: surface)
        }
        func liftName() { lift(group(), at: namePoint()) }
        func translate(_ point: CGPoint, x: CGFloat, y: CGFloat, to slot: Int) {
            lift(group(), at: point)
            let end = CGPoint(x: point.x + x * geo.dx, y: point.y + y * geo.dy)
            move(end)
            release(end)
            settle()
            precondition(root.layout.slots[group().number] == slot)
        }

        // A title grab is below the plate. Only the displacement should
        // determine the anchor. Verify preview and final packing agree.
        let start = namePoint()
        liftName()
        move(CGPoint(x: start.x + geo.dx * 0.49, y: start.y))
        precondition(root.tile(at: 1)?.frame == geo.tile(2))
        let end = CGPoint(x: start.x + geo.dx * 0.51, y: start.y)
        move(end)
        try? await Task.sleep(nanoseconds: 350_000_000)
        precondition(root.tile(at: 1)?.frame == geo.tile(0))
        release(end)
        settle()
        precondition(root.layout.slots[group().number] == 1 && root.tile(at: 0)?.frame == geo.tile(0))
        translate(namePoint(), x: -1, y: 0, to: 0)
        for right in [false, true] {
            for bottom in [false, true] {
                let box = group().iconView.convert(group().iconView.bounds, to: surface)
                let corner = CGPoint(x: right ? box.maxX - 5 : box.minX + 5,
                                     y: bottom ? box.maxY - 5 : box.minY + 5)
                translate(corner, x: 1, y: 0, to: 1)
                translate(namePoint(), x: -1, y: 0, to: 0)
            }
        }
        translate(namePoint(), x: 0, y: 1, to: geo.columns)
        translate(namePoint(), x: 0, y: -1, to: 0)
        translate(namePoint(), x: 5, y: 0, to: 5)
        translate(namePoint(), x: -5, y: 0, to: 0)
        let count = group().members.count
        let dots = CGPoint(x: surface.pageDotsFrame.midX, y: geo.dotY)
        func liftToThumbnail(_ page: Int) async -> CGPoint {
            liftName()
            move(dots)
            try? await Task.sleep(nanoseconds: 390_000_000)
            let bar = surface.subviews.compactMap { $0 as? PageThumbnails }.first!
            let point = (Int(bar.frame.minX)..<Int(bar.frame.maxX)).lazy.map {
                CGPoint(x: CGFloat($0), y: bar.frame.midY)
            }.first { bar.page(at: $0) == page }!
            return CGPoint(x: point.x + 12, y: point.y)
        }
        func dropOnThumbnail(_ page: Int) async {
            let target = await liftToThumbnail(page)
            move(target)
            release(target)
            settle()
        }
        // The last page contains only regular apps. Hover to enter it,
        // then position the group with the same title offset as on page one.
        let pickup = namePoint()
        let lastCard = await liftToThumbnail(2)
        move(lastCard)
        try? await Task.sleep(nanoseconds: 600_000_000)
        precondition(root.page == 2)
        let secondSlot = CGPoint(x: pickup.x + geo.dx, y: pickup.y)
        move(secondSlot)
        release(secondSlot)
        settle()
        precondition(root.page == 2 && root.layout.slots[group().number] == 1)
        // A rejected direct drop must not apply another page's indices
        // while restoring this short page.
        let beforeRejection = root.layout.items.map(\.url)
        let noticeCount = notices.count
        await dropOnThumbnail(1)
        precondition(notices.count == noticeCount + 1 && notices.last == CollectionStore.ResizeFailure.noSpace.rawValue)
        precondition(root.page == 2 && root.layout.items.map(\.url) == beforeRejection)
        precondition(root.layout.slots[group().number] == 1 && group().alphaValue == 1)
        await dropOnThumbnail(0)
        precondition(root.page == 0 && group().members.count == count)
        await dropOnThumbnail(2)
        precondition(root.page == 2 && group().members.count == count && root.currentRange.count == 7)
        await dropOnThumbnail(0)
        precondition(root.page == 0 && group().members.count == count)
        print("Large group label, corners, half-cell preview, cross-page anchor and full-page rejection passed")
        let old = group().members.map(\.item.url)
        let last = group().members.last!
        let launched = launches.count
        surface.confirm(icon: NSImage(cgImage: image, size: NSSize(width: 80, height: 80)),
                        title: "Test", detail: "Fixture", action: "Test", destructive: false) { accepted in precondition(!accepted) }
        precondition(!last.accessibilityPerformPress() && launches.count == launched)
        surface.confirmation?.cancel()
        lift(last)
        move(cell(0, offset: -0.4))
        surface.refresh(apps)
        precondition(!surface.organizer.dragging && group().members.map(\.item.url) == old)
        liftName()
        move(geo.center(0))
        release(geo.center(0))
        settle()
        action(group(), "改为小分组")
        precondition(!group().item.isLarge && group().members.isEmpty && group().frame == geo.tile(0))
        print("Inline app clicks, context actions, inert centers, insertion, sorting, extraction, cancellation and location passed")
        for app in group().item.folder!.apps.dropFirst(2) { store.remove(app, from: id) }
        // Free three more cells on the first page, without a layout reset.
        let extra = store.combine(apps[1], with: apps[0])!
        precondition(store.add(apps[2], to: extra) && store.add(apps[3], to: extra))
        surface.refresh(apps)
        action(group(), "改为大分组")
        precondition(group().members.count == 2)
        let away = CGPoint(x: geo.center(3).x - geo.icon * 0.60, y: geo.center(3).y)
        lift(group().members[0])
        move(away)
        try? await Task.sleep(nanoseconds: 350_000_000)
        precondition(group().isHidden)
        surface.organizer.cancel()
        settle()
        precondition(!group().isHidden && group().members.count == 2)
        let moved = group().members[0].item.app!
        lift(group().members[0])
        release(away)
        settle()
        precondition(store.folderID(containing: moved) == nil && root.layout.items.contains { $0.url == moved.url })
        precondition(!root.layout.items.contains { $0.folder?.id == id })
        print("Whole large group drag, thumbnail drops, keyboard access, prompt guard, rescan and survivor preview passed")
    }
}
