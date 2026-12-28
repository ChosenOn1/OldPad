import AppKit

/// Both the search results and the two grids use the same application actions.
/// Changes to a position target an icon. Rename, hide and uninstall target the installation.
@MainActor
final class AppMenu: NSObject, NSTextFieldDelegate {
    private unowned let surface: Surface
    private var store: CollectionStore { surface.collections }
    private var catalog: [AppEntry] { surface.catalog ?? [] }
    private(set) var editor: NSTextField?
    private weak var editingTile: Tile?
    private var editingIcons = Set<IconID>()

    init(surface: Surface) {
        self.surface = surface
    }

    func open(_ tile: Tile, event: NSEvent) {
        guard !surface.organizer.dragging, surface.confirmation == nil, let present = surface.onContextMenu else { return }
        surface.folderPanel?.finishEditing(commit: true)
        let point = surface.convert(event.locationInWindow, from: nil)
        let menu = menu(for: tile)
        // A large folder's plate and its members are siblings.
        if tile.large != nil {
            GridMotion.menuPress(tile, scale: 0.975)
        } else {
            GridMotion.menuPress(tile.iconView, scale: 0.94)
        }
        present(menu, point)
    }

    private typealias Command = () -> Void

    @objc private func performCommand(_ sender: NSMenuItem) {
        guard sender.isEnabled, let command = sender.representedObject as? Command else { return }
        sender.representedObject = nil
        command()
    }

    private func isCurrent(_ app: AppEntry, icons: Set<IconID>) -> Bool {
        guard store.containsIcon(app), Set(store.iconIDs(for: app)) == icons,
              let entry = catalog.first(where: { $0.appID == app.appID && $0.url == app.url }),
              let current = store.decorated([entry]).first else { return false }
        return current.name == app.name && current.isHidden == app.isHidden
    }

    func menu(for tile: Tile) -> NSMenu {
        let searching = surface.folderPanel == nil && !surface.query.isEmpty
        if searching { surface.deck.select(tile.number) }
        let icons = tile.item.app.map { Set(store.iconIDs(for: $0)) } ?? []
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, to parent: NSMenu = menu, enabled: Bool = true, _ command: @escaping Command) {
            let item = parent.addItem(withTitle: title, action: #selector(performCommand(_:)), keyEquivalent: "")
            item.isEnabled = enabled
            guard enabled else { return }
            item.target = self
            // A rescan or dismissal while a menu is open can invalidate its target.
            item.representedObject = { [weak tile, weak surface] in
                guard let tile, let surface, !tile.isHiddenOrHasHiddenAncestor, let window = tile.window,
                      window.isVisible, !window.ignoresMouseEvents,
                      window.contentView === surface, surface.confirmation == nil,
                      !surface.organizer.dragging, surface.appMenu.editor == nil else { return }
                if let app = tile.item.app, !surface.appMenu.isCurrent(app, icons: icons) { return }
                command()
            } as Command
        }
        func submenu(_ title: String, _ children: NSMenu) {
            let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            children.autoenablesItems = false
            if !children.items.isEmpty { item.submenu = children }
            item.isEnabled = children.items.contains(where: \.isEnabled)
        }
        guard let app = tile.item.app else {
            if let folder = tile.item.folder {
                add("全部启动") { [weak tile, weak surface] in
                    if let tile { surface?.onLaunchGroup?(tile) }
                }
                menu.addItem(.separator())
                add(folder.isLarge ? "改为小分组" : "改为大分组") { [self] in
                    if let error = store.resize(folder.id, large: !folder.isLarge) {
                        surface.onFailure?(error.rawValue)
                    } else {
                        surface.organizer.reloadLayout()
                    }
                }
                add("重命名") { [self, weak tile] in
                    if folder.isLarge, let tile { editName(of: tile) }
                    else { surface.organizer.renameGroup(folder) }
                }
                add("解散分组") { [self] in
                    store.dissolve(folder.id)
                    surface.organizer.reloadLayout()
                }
            }
            return menu
        }

        let multiple = icons.count > 1
        if searching {
            if multiple {
                let places = NSMenu()
                for location in surface.organizer.locations(for: app) {
                    add(location.title, to: places) { [weak surface] in
                        surface?.organizer.locate(app, iconID: location.id)
                    }
                }
                submenu("在启动台中定位", places)
            } else {
                add("在启动台中定位") { [weak surface] in surface?.organizer.locate(app) }
            }
        }
        add("在访达中显示") { ApplicationActions.reveal(app) }
        add("重命名") { [self] in editName(of: tile) }
        if app.name != app.originalName {
            add("恢复原名") { [self] in
                rename(app, on: tile, to: app.originalName, allowConfirmation: true)
            }
        }

        menu.addItem(.separator())
        let groups = store.grid(catalog).compactMap(\.folder)
        let current = store.folderID(containing: app)
        let visibleSource = groups.first { $0.id == current }?.id
        let destinations = store.destinations(for: app)
        let titleCounts = groups.reduce(into: [String: Int]()) { $0[$1.title, default: 0] += 1 }
        let specific = !searching || !multiple
        let move = NSMenu(), create = NSMenu()
        var seen = [String: Int]()
        for folder in groups {
            let id = folder.id
            var title = folder.title
            if titleCounts[title, default: 0] > 1 {
                title += "（\(folder.apps.prefix(2).map(\.name).joined(separator: "、"))）"
            }
            seen[title, default: 0] += 1
            if let number = seen[title], number > 1 { title += " \(number)" }
            let enabled = destinations.contains(id)
            if specific && id != current {
                add(title, to: move, enabled: enabled) { [self] in
                    let moved: Bool
                    if app.isHidden {
                        moved = store.placeHidden(app, to: .folder(id), catalog: catalog)
                    } else if let visibleSource {
                        moved = store.moveOut(app, from: visibleSource, to: .folder(id), catalog: catalog)
                    } else {
                        moved = store.add(app, to: id)
                    }
                    if moved { surface.organizer.reloadLayout() }
                    else { surface.onFailure?(CollectionStore.ResizeFailure.missing.rawValue) }
                }
            }
            if !app.isHidden {
                add(title, to: create, enabled: enabled) { [self] in
                    if store.createShortcut(app, in: id) { surface.organizer.reloadLayout() }
                    else { surface.onFailure?(CollectionStore.ResizeFailure.missing.rawValue) }
                }
            }
        }
        if specific { submenu("移入分组", move) }
        if !app.isHidden { submenu("创建分身到", create) }
        if specific, let current {
            add("移出分组") { [self] in
                store.remove(app, from: current)
                surface.organizer.reloadLayout()
            }
        }
        if specific && multiple {
            add("移除此入口") { [self] in
                if store.removeShortcut(app) { surface.organizer.reloadLayout() }
            }
        }
        add(app.isHidden ? "取消隐藏" : "隐藏应用") { [self] in
            if multiple {
                confirm(app, on: tile, title: "确定要隐藏“\(app.name)”吗？",
                        detail: "将移除另外 \(icons.count - 1) 个分身，不保留原位置。取消隐藏后，只在末页恢复一个图标。",
                        action: "隐藏应用", destructive: true) { [weak self] accepted in
                    guard accepted, let self else { return }
                    store.setHidden(true, for: app)
                    surface.organizer.reloadLayout()
                }
            } else {
                store.setHidden(!app.isHidden, for: app)
                surface.organizer.reloadLayout()
            }
        }
        if ApplicationActions.canUninstall(app) {
            menu.addItem(.separator())
            add("卸载…") { [self, weak tile] in
                guard let tile, let uninstall = surface.onUninstall, let report = surface.onFailure else { return }
                ApplicationActions.uninstall(app, confirm: { title, detail, reply in
                    let impact = multiple ? "另 \(icons.count - 1) 个分身也会从启动台移除。" : ""
                    confirm(app, on: tile, title: title, detail: detail + impact, context: app.url.path,
                            action: "卸载", destructive: true, reply: reply)
                }, onFailure: report, onApproved: uninstall)
            }
        }
        return menu
    }

    private func confirm(_ app: AppEntry, on tile: Tile, title: String, detail: String, context: String? = nil,
                         action: String, destructive: Bool, reply: @escaping (Bool) -> Void) {
        let icons = Set(store.iconIDs(for: app))
        let icon = tile.iconView.bitmap.map { NSImage(cgImage: $0, size: NSSize(width: 80, height: 80)) }
            ?? NSWorkspace.shared.icon(forFile: app.url.path)
        surface.confirm(icon: icon, title: title, detail: detail, context: context,
                        action: action, destructive: destructive) { [weak surface, weak tile] accepted in
            // Never extend an earlier approval to newly added shortcuts or a different installation.
            guard accepted, let surface, let tile, let window = surface.window, window.isKeyWindow,
                  tile.window === window, !tile.isHiddenOrHasHiddenAncestor,
                  surface.appMenu.isCurrent(app, icons: icons) else { return reply(false) }
            reply(true)
        }
    }

    private func rename(_ app: AppEntry, on tile: Tile, to name: String, allowConfirmation: Bool) {
        let target = name.isEmpty ? app.originalName : name
        guard target != app.name, store.containsIcon(app) else { return }
        let count = store.iconIDs(for: app).count
        if count == 1 {
            store.setAlias(target, for: app)
            surface.organizer.reloadLayout()
        } else if allowConfirmation && count > 1 {
            confirm(app, on: tile, title: "确定要将“\(app.name)”重命名为“\(target)”吗？",
                    detail: "另有 \(count - 1) 个分身会同步修改名称。", action: "重命名",
                    destructive: false) { [weak self] accepted in
                guard accepted, let self else { return }
                store.setAlias(target, for: app)
                surface.organizer.reloadLayout()
            }
        }
    }

    // PageDeck handles hit testing for all its children. Put the single active
    // text field above it so the native field editor can receive clicks and IME.
    private func editName(of tile: Tile) {
        guard tile.window != nil, editor == nil, let label = (tile.container ?? tile).label else { return }
        let box = label.convert(label.bounds, to: surface)
        let width = min(260, surface.bounds.width - 16)
        let x = min(surface.bounds.width - width - 8, max(8, box.midX - width / 2))
        let input = NSTextField(frame: CGRect(x: x, y: box.minY - 3, width: width, height: 25))
        input.stringValue = tile.item.name
        input.font = label.font
        input.alignment = .center
        input.bezelStyle = .roundedBezel
        input.cell?.usesSingleLineMode = true
        input.isAutomaticTextCompletionEnabled = false
        input.setAccessibilityLabel(tile.item.isLarge ? "分组名称" : "应用显示名称")
        if !tile.item.isLarge { input.toolTip = "仅在 OldPad 中更名，清空可恢复原名" }
        input.delegate = self
        editingTile = tile
        if let app = tile.item.app { editingIcons = Set(store.iconIDs(for: app)) }
        editor = input
        label.isHidden = true
        surface.addSubview(input)
        input.selectText(nil)
    }

    // Only an explicit user commit may open a prompt. Refresh, dismissal and
    // focus loss also end editing, but must never commit a shared rename.
    func finishEditing(commit: Bool, allowConfirmation: Bool = false) {
        guard let input = editor else { return }
        let tile = editingTile
        let icons = editingIcons
        let name = (input.currentEditor()?.string ?? input.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        editor = nil
        editingTile = nil
        editingIcons.removeAll()
        input.delegate = nil
        (tile?.container ?? tile)?.label?.isHidden = false
        surface.window?.makeFirstResponder(surface.folderPanel as NSResponder? ?? surface.field)
        input.removeFromSuperview()
        guard commit, let tile, name != tile.item.name else { return }
        switch tile.item {
        case .folder(let folder):
            store.rename(folder.id, to: name)
            surface.organizer.reloadLayout()
        case .app(let app):
            guard isCurrent(app, icons: icons) else { return }
            rename(app, on: tile, to: name, allowConfirmation: allowConfirmation && surface.window?.isKeyWindow == true)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let input = obj.object as? NSTextField, input === editor else { return }
        finishEditing(commit: true)
    }

    func routeEditing(_ event: NSEvent) -> Bool {
        guard let input = editor else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown:
            guard !input.frame.contains(surface.convert(event.locationInWindow, from: nil)) else { return false }
            finishEditing(commit: true, allowConfirmation: true)
            return true
        case .scrollWheel:
            return true
        case .keyDown:
            guard let text = input.currentEditor() as? NSTextView, !text.hasMarkedText() else { return false }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if flags == .command {
                switch event.keyCode {
                case 0: text.selectAll(nil)
                case 6: text.undoManager?.undo()
                case 7: text.cut(nil)
                case 8: text.copy(nil)
                case 9: text.pasteAsPlainText(nil)
                default: return false
                }
                return true
            }
            guard flags.isEmpty, [36, 76, 53].contains(event.keyCode) else { return false }
            finishEditing(commit: event.keyCode != 53, allowConfirmation: true)
            return true
        default: return false
        }
    }
}

/// AppKit can order a nonactivating panel's menus on the app's desktop, or
/// under the panel even when both windows report the same active Space.
@MainActor
final class PanelMenuHost: NSObject, NSMenuDelegate {
    private let panel: NSWindow
    private let existing: Set<ObjectIdentifier>
    private var attached: [NSWindow] = []

    init?(panel: NSWindow) {
        guard panel.styleMask.contains(.nonactivatingPanel) else { return nil }
        self.panel = panel
        existing = Set(NSApp.windows.filter { $0.isVisible && $0.level == .popUpMenu }.map(ObjectIdentifier.init))
    }

    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items { item.submenu?.delegate = self }
        // AppKit creates the window after this callback, while tracking the menu.
        RunLoop.main.perform(inModes: [.eventTracking, .default]) { [weak self] in
            MainActor.assumeIsolated { self?.attachPopups() }
        }
    }

    private func attachPopups() {
        guard panel.isVisible, panel.isOnActiveSpace else { return }
        for window in NSApp.windows where window.level == .popUpMenu && window.isVisible &&
            window.parent == nil && !window.ignoresMouseEvents &&
            !existing.contains(ObjectIdentifier(window)) && window.frame.intersects(panel.frame) {
            panel.addChildWindow(window, ordered: .above)
            attached.append(window)
        }
    }

    func detach() {
        for window in attached where window.parent === panel { panel.removeChildWindow(window) }
    }
}
