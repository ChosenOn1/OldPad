import AppKit
import QuartzCore

extension AppFolder {
    var preview: ArraySlice<AppEntry> { apps.prefix(9) }
    fileprivate var previewBeforeAppend: GridIconKey { .folder(id, preview.dropLast().map(\.url)) }
}

/// One bitmap per visible tile, shared by the AppKit grid and its Metal snapshot.
@MainActor
enum FolderArtwork {
    // Top-left coordinates, shared by the preview and the drop animation.
    static func memberFrame(_ index: Int, in bounds: CGRect) -> CGRect {
        let unit = bounds.width / 228
        return CGRect(x: bounds.minX + CGFloat(39 + 52 * (index % 3)) * unit,
                      y: bounds.minY + CGFloat(39 + 52 * (index / 3)) * unit,
                      width: 46 * unit, height: 46 * unit)
    }

    // The artwork includes transparent padding outside the rounded plate.
    static func plate(in bounds: CGRect) -> CGPath {
        let unit = bounds.width / 228
        let rect = bounds.insetBy(dx: 24 * unit, dy: 24 * unit)
        return CGPath(roundedRect: rect, cornerWidth: 42 * unit, cornerHeight: 42 * unit, transform: nil)
    }

    private static func makeCanvas(previous: CGImage?) -> CGContext? {
        guard let canvas = CGContext(data: nil, width: 228, height: 228, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        if let previous {
            canvas.draw(previous, in: bounds)
        } else {
            canvas.addPath(plate(in: bounds))
            canvas.setFillColor(gray: 1, alpha: 0.16)
            canvas.setStrokeColor(gray: 1, alpha: 0.30)
            canvas.setLineWidth(2)
            canvas.drawPath(using: .fillStroke)
        }
        canvas.interpolationQuality = .high
        return canvas
    }

    private static func drawMember(_ image: CGImage, at index: Int, on canvas: CGContext) {
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        var frame = memberFrame(index, in: bounds)
        frame.origin.y = bounds.maxY - frame.maxY
        canvas.draw(image, in: frame)
    }

    // A new pair has no previous folder bitmap. Show only the stationary
    // member until the floating icon reaches the second slot.
    static func beforeAppend(_ folder: AppFolder, reusing artwork: GridArtwork) -> CGImage? {
        if let previous = artwork[folder.previewBeforeAppend] { return previous }
        guard folder.apps.count == 2, let first = artwork[.app(folder.apps[0].url)],
              let canvas = makeCanvas(previous: nil) else { return nil }
        drawMember(first, at: 0, on: canvas)
        return canvas.makeImage()
    }

    static func request(_ folder: AppFolder, icons: IconBank, priority: Bool, reusing artwork: GridArtwork,
                        ready: @escaping (CGImage) -> Void) {
        // The previous composite can outlive the individual icons in the cache.
        let previous = artwork[folder.previewBeforeAppend]
        guard let canvas = makeCanvas(previous: previous) else { return }
        let members = previous == nil ? folder.preview : folder.preview.suffix(1)
        var remaining = members.count
        for index in members.indices {
            let app = members[index]
            let draw: (CGImage) -> Void = { image in
                drawMember(image, at: index, on: canvas)
                remaining -= 1
                if remaining == 0, let result = canvas.makeImage() { ready(result) }
            }
            if let image = artwork[.app(app.url)] { draw(image) }
            else { icons.request(app.url, priority: priority, completion: draw) }
        }
    }
}

private final class DragIcon: TopView {
    let bitmap: CGImage
    init(bitmap: CGImage, frame: CGRect) {
        self.bitmap = bitmap
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.contents = bitmap
        layer?.contentsGravity = .resizeAspect
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class IconDrag {
    let source: Tile
    let startPage: Int
    let originalFolder: UUID?
    // Only a drag started in this panel is confined to it. Hidden apps
    // picked up from search still support placement and Dock handoff.
    let hiddenPanel: FolderPanel?
    let searchQuery: String?
    // A search result with multiple icons identifies an installation only.
    // Keep the results in place until AppKit takes the drag or it is cancelled.
    let dockOnly: Bool
    // A search tile number is relative to the results, not to the launcher.
    // Group members and hidden apps do not have a standalone slot to vacate.
    let rootIndex: Int?
    var moved = false
    let icon: DragIcon
    let grab: CGPoint
    let pickup: CGPoint
    var pointer: CGPoint
    var edge: (direction: Int, work: DispatchWorkItem)?
    var thumbnails: PageThumbnails?
    var sourceArtwork = GridArtwork()
    var exited = false
    // A small folder keeps its root slot even if only one member remains.
    var extraction: (slot: Int, remaining: AppFolder)?
    var enteredPreview = false
    var pendingExit: DispatchWorkItem?
    var onRoot: Bool { hiddenPanel == nil && (originalFolder == nil || exited) }
    var target: Tile?
    let fromLarge: Bool
    var memberGap: Int?
    var memberPreview: GridReorder?
    var survivor: Tile?
    var reorder: GridReorder?
    var pendingInsertion: (order: GridReorder?, work: DispatchWorkItem)?
    // Physical cells after packing, keyed to the original, stable tile numbers.
    enum Cell { case reserved, item(Int) }
    var previewCells = [Int: Cell]()
    var insertionPoint: CGPoint?
    var hover: DispatchWorkItem?
    var hoverFrame = CGRect.zero
    var threeFingerSource: ThreeFingerSource?
    let ring = TopView()

    init(source: Tile, startPage: Int, folder: UUID?, hiddenPanel: FolderPanel?, rootIndex: Int?, search: String?,
         dockOnly: Bool, image: CGImage, box: CGRect, point: CGPoint) {
        self.source = source
        self.startPage = startPage
        pickup = point
        pointer = point
        originalFolder = folder
        self.hiddenPanel = hiddenPanel
        self.rootIndex = rootIndex
        searchQuery = search
        self.dockOnly = dockOnly
        fromLarge = source.container != nil
        exited = fromLarge || (search != nil && folder != nil)
        icon = DragIcon(bitmap: image, frame: box)
        grab = CGPoint(x: point.x - box.minX, y: point.y - box.minY)
        ring.wantsLayer = true
        ring.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.19).cgColor
        ring.layer?.borderWidth = 1.5
        ring.layer?.borderColor = NSColor.white.withAlphaComponent(0.58).cgColor
        ring.layer?.cornerCurve = .continuous
    }

    func stopPaging() {
        edge?.work.cancel()
        edge = nil
    }

    func cancelExit() {
        pendingExit?.cancel()
        pendingExit = nil
    }

    func cancelInsertion() {
        pendingInsertion?.work.cancel()
        pendingInsertion = nil
    }
}

/// The drag icon lives above both grids. Changing the underlying panel never
/// reparents it or alters its position. Only mouse-up changes membership.
@MainActor
final class FolderController: NSObject {
    private unowned let surface: Surface
    private var root: PageDeck { surface.deck }
    private var store: CollectionStore { surface.collections }
    private var catalog: [AppEntry] { surface.catalog ?? [] }
    private var home: GridPages { store.pages(catalog, capacity: root.geo.capacity, columns: root.geo.columns) }
    private var pendingLocation: DispatchWorkItem?
    private weak var highlighted: Tile?
    private var clearHighlight: DispatchWorkItem?
    private(set) var panel: FolderPanel? {
        didSet { surface.layoutNotice() }
    }
    private var outgoing: FolderPanel?
    var hiddenAppsPage: Int? { panel?.showsHiddenApps == true ? panel?.deck.page : nil }
    private var drag: IconDrag?
    private var landing: (icon: DragIcon, tile: Tile, grid: PageDeck)?
    private var renamed = false
    var dragging: Bool { drag != nil }
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(surface: Surface) {
        self.surface = surface
        super.init()
    }

    func connect() {
        wire(root)
        root.onOpenFolder = { [weak self] folder in if !folder.isLarge { self?.show(folder) } }
    }

    func cancelLocation() {
        pendingLocation?.cancel()
        pendingLocation = nil
        clearHighlight?.cancel()
        clearHighlight = nil
        highlighted?.setLocated(false)
        highlighted = nil
    }

    private func highlight(_ tile: Tile) {
        cancelLocation()
        highlighted = tile
        tile.setLocated(true)
        let clear = DispatchWorkItem { [weak self, weak tile] in
            guard let self, let tile, highlighted === tile else { return }
            cancelLocation()
        }
        clearHighlight = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: clear)
    }

    func locations(for app: AppEntry) -> [(id: IconID, title: String)] {
        guard let current = catalog.first(where: { $0.appID == app.appID }) else { return [] }
        if current.isHidden { return [(current.iconID, "隐藏的应用")] }
        let pages = home
        let titles = Dictionary(grouping: pages.items.compactMap(\.folder), by: \.title)
        var result = [(id: IconID, title: String)]()
        for (page, range) in pages.ranges.enumerated() {
            // Manual page breaks and 2x2 tiles make the dense index unsuitable
            // for either the visible page number or the physical row and column.
            for index in range.sorted(by: { pages.slots[$0] < pages.slots[$1] }) {
                let item = pages.items[index]
                guard let icon = item.app ?? item.folder?.apps.first(where: { $0.appID == app.appID }),
                      icon.appID == app.appID else { continue }
                let slot = pages.slots[index], columns = pages.shape.columns
                let cell = "第 \(slot / columns + 1) 行第 \(slot % columns + 1) 列"
                var location = cell
                if let folder = item.folder {
                    location = (titles[folder.title]?.count ?? 0) > 1 ? "\(folder.title)（\(cell)）" : folder.title
                }
                result.append((icon.iconID, "第 \(page + 1) 页 · \(location)"))
            }
        }
        return result
    }

    func locate(_ app: AppEntry, iconID: IconID? = nil) {
        guard !surface.query.isEmpty, !dragging, panel == nil, surface.confirmation == nil,
              let current = catalog.first(where: { $0.appID == app.appID }) else { return }
        let selected = iconID ?? current.iconID
        func matches(_ member: AppEntry) -> Bool {
            member.iconID == selected && member.appID == app.appID
        }
        let pages = home
        let hidden = current.isHidden ? store.hiddenApps(in: catalog) : []
        let hiddenIndex = hidden.firstIndex(where: matches)
        let index = pages.items.firstIndex { item in
            item.app.map(matches) == true || item.folder?.apps.contains(where: matches) == true
        }
        guard hiddenIndex != nil || index != nil else { return }
        reset()
        var artwork = surface.takeReturnArtwork()
        root.collectArtwork(into: &artwork)
        surface.setDragQuery("")
        root.displayPages(pages, at: index.flatMap(pages.page(of:)) ?? surface.lastPage, reusing: artwork)
        surface.updateHint()
        surface.window?.makeFirstResponder(surface.field)
        if let hiddenIndex {
            showHiddenApps(page: hiddenIndex / root.geo.capacity, reusing: artwork)
            if let tile = panel?.deck.tile(at: hiddenIndex) { highlight(tile) }
            return
        }
        guard let index, let tile = root.tile(at: index) else { return }
        if let member = tile.members.first(where: { $0.item.app?.iconID == selected }) {
            highlight(member)
            return
        }
        highlight(tile)
        guard let folder = tile.item.folder,
              let slot = folder.apps.firstIndex(where: matches) else { return }
        // A click, key, new search, scan or dismissal retires this exact tile.
        let reveal = DispatchWorkItem { [weak self, weak tile] in
            guard let self, let tile, highlighted === tile, root.tile(at: index) === tile,
                  root.currentRange.contains(index), surface.query.isEmpty, !dragging,
                  panel == nil, surface.confirmation == nil, surface.appMenu.editor == nil,
                  let window = surface.window, window.isVisible, !window.ignoresMouseEvents,
                  window.isKeyWindow else { return }
            let sheet = show(folder, page: slot / root.geo.capacity, reusing: artwork)
            if let member = sheet.deck.tile(at: slot) { highlight(member) }
        }
        pendingLocation = reveal
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.44, execute: reveal)
    }

    private func wire(_ grid: PageDeck) {
        grid.onContext = { [weak self] tile, event in self?.surface.appMenu.open(tile, event: event) }
        grid.dragContact = { [weak self] in self?.surface.activeDragContact() }
        grid.onLift = { [weak self] tile, point, source in
            self?.lift(tile, at: point, threeFingerSource: source) ?? false
        }
    }

    private func layoutArtwork(_ session: IconDrag? = nil) -> GridArtwork {
        var images = session?.sourceArtwork ?? [:]
        root.collectArtwork(into: &images)
        panel?.deck.collectArtwork(into: &images)
        // A long edge drag can evict the source page before release.
        if let session { session.source.collect(into: &images) }
        return images
    }

    private func folderOrigin(_ sheet: FolderPanel) -> CGRect? {
        guard let id = sheet.folder?.id else { return nil }
        if let index = root.currentRange.first(where: { root.entry(at: $0)?.folder?.id == id }),
           let icon = root.tile(at: index)?.iconView {
            return icon.convert(icon.bounds, to: surface)
        }
        // A preview over an ungrouped app has no saved folder ID yet.
        if let drag, drag.onRoot, !drag.hoverFrame.isEmpty { return drag.hoverFrame }
        return nil
    }

    private func folded(_ sheet: FolderPanel) -> CATransform3D {
        let view = sheet.motionView
        guard let box = sheet.sourceFrame else { return GridMotion.centeredScale(view, 0.94) }
        // All three frames are in launcher coordinates. Aim the card's center
        // at the icon, accounting for the title above it.
        let card = sheet.cardFrame
        let scale = max(0.12, min(0.32, box.width / card.width))
        var transform = GridMotion.centeredScale(view, scale)
        transform.m41 += box.midX - view.frame.midX - (card.midX - view.frame.midX) * scale
        transform.m42 += box.midY - view.frame.midY - (card.midY - view.frame.midY) * scale
        return transform
    }

    // Commit the final grid and folder together, including interrupted transitions.
    private func finishTransition() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let previous = outgoing
        outgoing = nil
        let layer = (previous ?? panel)?.motionView.layer
        layer?.removeAnimation(forKey: "transform")
        layer?.removeAnimation(forKey: "opacity")
        previous?.removeFromSuperview()
        previous?.deck.clear()
        surface.content.isHidden = panel != nil
        surface.refreshEggVisibility()
        CATransaction.commit()
    }

    @discardableResult
    private func show(_ folder: AppFolder, page: Int = 0, animateEntry: Bool = true,
                      reusing artwork: GridArtwork = [:]) -> FolderPanel {
        present(.folder(folder), page: page, animateEntry: animateEntry, reusing: artwork)
    }

    func showHiddenApps(page: Int = 0, animateEntry: Bool = true, reusing artwork: GridArtwork = [:]) {
        guard panel == nil, !dragging, surface.confirmation == nil, surface.appMenu.editor == nil else { return }
        // Always use the complete decorated catalog, even when a search is active.
        let apps = store.hiddenApps(in: catalog)
        guard !apps.isEmpty else { return }
        root.cancelPress()
        present(.hiddenApps(apps), page: page, animateEntry: animateEntry, reusing: artwork)
    }

    @discardableResult
    private func present(_ content: FolderPanel.Content, page: Int, animateEntry: Bool,
                         reusing artwork: GridArtwork) -> FolderPanel {
        cancelLocation()
        finishLanding()
        let returning = outgoing.flatMap { sheet -> (transform: CATransform3D, opacity: Float)? in
            guard case .folder(let folder) = content, sheet.folder?.id == folder.id else { return nil }
            return sheet.visibleMotion
        }
        detachPanel()
        let sheet = FolderPanel(content: content, root: root.geo, icons: surface.icons, page: page, reusing: artwork)
        root.arrange(true, preservingSelection: sheet.showsHiddenApps)
        panel = sheet
        wire(sheet.deck)
        sheet.onClose = { [weak self, weak sheet] in
            guard let self, let sheet, panel === sheet, !dragging, surface.confirmation == nil else { return }
            close()
        }
        if let id = sheet.folder?.id {
            sheet.onRename = { [weak self] title in
                self?.store.rename(id, to: title)
                self?.renamed = true
            }
        }
        sheet.deck.onPress = { [weak self, weak sheet] app in
            guard let self, let sheet, panel === sheet, !dragging, surface.confirmation == nil else { return }
            root.onPress?(app)
        }
        surface.addSubview(sheet, positioned: .above, relativeTo: surface.content)
        surface.window?.makeFirstResponder(sheet)
        sheet.sourceFrame = folderOrigin(sheet)
        // Switch the grid immediately. Only the folder card and title animate.
        surface.content.isHidden = true
        surface.refreshEggVisibility()
        if animateEntry && !reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self, weak sheet] in
                guard let self, let sheet, panel === sheet else { return }
                finishTransition()
            }
            let expands = sheet.sourceFrame != nil
            let start = returning?.transform ?? folded(sheet)
            GridMotion.animate(sheet.motionView, key: "opacity", from: returning?.opacity ?? 0.1, to: 1, duration: 0.16)
            GridMotion.animate(sheet.motionView, key: "transform", from: NSValue(caTransform3D: start),
                    to: NSValue(caTransform3D: CATransform3DIdentity), duration: expands ? 0.28 : 0.20,
                    curve: expands ? GridMotion.settle : GridMotion.easeOut)
            CATransaction.commit()
        }
        return sheet
    }

    private func detachPanel() {
        if let sheet = panel {
            sheet.finishEditing(commit: true)
            panel = nil
            outgoing = sheet
        }
        finishTransition()
    }

    // Only the displayed grid changes during extraction. Keep the stored
    // folder and its page boundaries intact until the drop succeeds.
    private func extractionPreview(_ pages: GridPages, for session: IconDrag) -> GridPages {
        guard let id = session.originalFolder, let app = session.source.item.app,
              let index = pages.items.firstIndex(where: { $0.folder?.id == id }),
              let folder = pages.items[index].folder, !folder.isLarge,
              let member = folder.apps.firstIndex(where: { $0.iconID == app.iconID }),
              folder.apps.count >= 2 else { return pages }
        var remaining = folder.apps
        remaining.remove(at: member)
        var items = pages.items
        let preview = AppFolder(id: id, title: folder.title, apps: remaining)
        items[index] = remaining.count == 1 ? .app(remaining[0]) : .folder(preview)
        session.extraction = (index, preview)
        return GridPages(items, capacity: root.geo.capacity, ranges: pages.ranges, columns: root.geo.columns)
    }

    private func close(extracting session: IconDrag? = nil) {
        cancelLocation()
        finishLanding()
        guard let sheet = panel else { return }
        let live = sheet.visibleMotion
        sheet.finishEditing(commit: true)
        sheet.retire()
        panel = nil
        outgoing = sheet
        surface.content.isHidden = false
        surface.refreshEggVisibility()
        if let session {
            let pages = extractionPreview(renamed ? home : root.layout, for: session)
            root.displayPages(pages, at: root.page, reusing: layoutArtwork(session))
            renamed = false
        } else if renamed {
            root.displayPages(home, at: root.page, reusing: layoutArtwork())
            renamed = false
        } else {
            root.arrange(false)
        }
        surface.window?.makeFirstResponder(surface.field)
        sheet.sourceFrame = folderOrigin(sheet) ?? sheet.sourceFrame
        guard !reduceMotion, sheet.sourceFrame != nil else {
            finishTransition()
            return
        }
        // Keep only the visual layer alive until the flight finishes. A
        // reopen, refresh or dismissal may supersede this exact sheet.
        let start = live?.transform ?? CATransform3DIdentity
        let opacity = live?.opacity ?? 1
        let duration = drag == nil ? 0.22 : 0.16
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak sheet] in
            guard let self, let sheet, outgoing === sheet else { return }
            finishTransition()
        }
        sheet.motionView.alphaValue = 0
        GridMotion.animate(sheet.motionView, key: "opacity", from: opacity, to: 0, duration: duration, curve: GridMotion.retract)
        GridMotion.animate(sheet.motionView, key: "transform", from: NSValue(caTransform3D: start),
                to: NSValue(caTransform3D: folded(sheet)), duration: duration, curve: GridMotion.retract)
        CATransaction.commit()
    }

    private func endDrag() {
        drag?.survivor?.removeFromSuperview()
        drag?.thumbnails?.dismiss()
        drag?.stopPaging()
        if let drag { clearTarget(drag) }
        root.settleDragTurn()
        drag = nil
    }

    // A fresh scan, a search or dismissal invalidates pending tile references.
    func reset() {
        cancelLocation()
        finishLanding()
        if let drag { preview(nil, for: drag, animated: false) }
        drag?.source.alphaValue = 1
        drag?.icon.removeFromSuperview()
        endDrag()
        root.cancelPress()
        let wasOpen = panel != nil
        detachPanel()
        if wasOpen { surface.window?.makeFirstResponder(surface.field) }
        renamed = false
    }

    func cancel() {
        cancelLocation()
        root.cancelPress()
        panel?.deck.cancelPress()
        finishLanding()
        guard let session = drag else { return }
        preview(nil, for: session)
        endDrag()
        if let sheet = session.hiddenPanel {
            land(session, on: session.source, in: sheet.deck)
            return
        }
        if session.dockOnly {
            land(session, on: session.source, in: root)
            root.select(session.source.number)
            return
        }
        if let query = session.searchQuery {
            if panel != nil { close() }
            surface.setDragQuery(query)
            surface.reload(keeping: session.source.item.url, reusing: layoutArtwork(session))
            land(session, on: root.tile(at: session.source.number), in: root)
            root.select(session.source.number)
            return
        }
        if session.extraction != nil || root.page != session.startPage {
            root.displayPages(home, at: session.startPage, reusing: layoutArtwork(session))
        }
        if session.fromLarge {
            if panel != nil { close() }
            let member = largeSource(on: root, for: session)
            land(session, on: member, in: root)
            return
        }
        if session.exited, let id = session.originalFolder {
            // Crossing the edge detached the source deck. Restore the same
            // page with fresh tiles, including any title edit committed at lift.
            guard let folder = store.grid(catalog).first(where: { $0.folder?.id == id })?.folder else {
                session.icon.removeFromSuperview()
                close()
                return
            }
            let slot = session.source.number
            let sheet = show(folder, page: slot / root.geo.capacity, reusing: session.sourceArtwork)
            land(session, on: sheet.deck.tile(at: slot), in: sheet.deck)
            return
        }
        if session.originalFolder == nil, panel != nil { close() }
        let grid = panel?.deck ?? root
        // A long trip can evict and rebuild the original page.
        land(session, on: grid.tile(at: session.source.number), in: grid)
    }

    // Route the remainder of a press even when the pointer crosses the
    // search field, exits a folder or a hover preview replaces the grid.
    func route(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel: cancelLocation()
        default: break
        }
        // Let the first drag delta move the icon before PageDeck can interpret
        // a horizontal motion as paging or cancel the hold on a vertical move.
        if drag == nil, event.type == .leftMouseDragged {
            (panel?.deck ?? root).liftForDrag(event, searching: panel == nil && !surface.query.isEmpty)
        }
        guard let session = drag else {
            switch event.type {
            case .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown: finishLanding()
            default: break
            }
            return false
        }
        switch event.type {
        case .leftMouseDragged, .leftMouseUp:
            let point = surface.convert(event.locationInWindow, from: nil)
            if event.type == .leftMouseDragged {
                session.moved = true
                if session.hiddenPanel == nil, let app = session.source.item.app,
                   let dock = (surface.window as? LauncherPanel)?.dockDrag,
                   dock.contains(point) {
                    let box = CGRect(x: point.x - session.grab.x, y: point.y - session.grab.y,
                                     width: session.icon.bounds.width, height: session.icon.bounds.height)
                    // AppKit owns the rest of this press. No mouseUp is guaranteed
                    // here, and adding a shortcut never commits a launcher move.
                    cancel()
                    finishLanding()
                    dock.begin(app: app, image: session.icon.bitmap, frame: box, event: event, in: surface)
                    return true
                }
            } else {
                if session.searchQuery != nil && !session.moved {
                    cancel()
                    return true
                }
                root.settleDragTurn()
            }
            // A release chooses its actual drop location even during the exit delay.
            move(session, to: point, confirmExit: event.type == .leftMouseUp)
            if event.type == .leftMouseUp { drop(session, at: point) }
            return true
        case .scrollWheel:
            session.thumbnails?.scroll(event)
            return true
        case .rightMouseDown, .rightMouseUp: return true
        case .leftMouseDown: cancel(); return false
        default: return false
        }
    }

    private func lift(_ tile: Tile, at location: CGPoint, threeFingerSource: ThreeFingerSource?) -> Bool {
        let grid = panel?.deck ?? root
        let parent = tile.container ?? tile
        guard drag == nil, grid.tile(at: parent.number) === parent,
              let image = tile.dragImage, tile.window != nil,
              (surface.field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return false }
        panel?.finishEditing(commit: true)
        var box = tile.iconView.convert(tile.iconView.bounds, to: surface)
        // A second three-finger gesture can pick up a moving neighbor.
        for moving in [tile, tile.container].compactMap({ $0 }) {
            let shown = GridMotion.visibleFrame(moving)
            guard !shown.isNull else { return false }
            box = box.offsetBy(dx: shown.minX - moving.frame.minX, dy: shown.minY - moving.frame.minY)
        }
        let query = panel == nil && !surface.query.isEmpty ? surface.query : nil
        var group = tile.container?.item.folder?.id ?? panel?.folder?.id
        var rootIndex: Int? = panel == nil && tile.container == nil ? tile.number : nil
        var searchHome: GridPages?
        var dockOnly = false
        if query != nil, let app = tile.item.app {
            let ids = store.iconIDs(for: app)
            guard ids.contains(app.iconID) else { return false }
            dockOnly = ids.count > 1
            rootIndex = nil
            if !dockOnly {
                let pages = home
                searchHome = pages
                rootIndex = pages.items.firstIndex { $0.app?.iconID == app.iconID }
                group = pages.items.first { $0.folder?.apps.contains { $0.iconID == app.iconID } == true }?.folder?.id
                guard rootIndex != nil || group != nil || app.isHidden else { return false }
            }
        }
        let session = IconDrag(source: tile, startPage: query == nil ? root.page : surface.lastPage,
                               folder: group, hiddenPanel: panel?.showsHiddenApps == true ? panel : nil,
                               rootIndex: rootIndex, search: query, dockOnly: dockOnly,
                               image: image, box: box, point: surface.convert(location, from: nil))
        session.threeFingerSource = threeFingerSource
        drag = session
        if let searchHome {
            session.sourceArtwork = surface.takeReturnArtwork()
            root.collectArtwork(into: &session.sourceArtwork)
            surface.setDragQuery("")
            let pages = extractionPreview(searchHome, for: session)
            root.displayPages(pages, at: session.startPage, reusing: session.sourceArtwork)
            surface.updateHint()
            if let rootIndex { root.tile(at: rootIndex)?.alphaValue = 0 }
            largeSource(on: root, for: session)?.alphaValue = 0
        }
        grid.arrange(true)
        tile.alphaValue = 0
        surface.addSubview(session.icon)
        session.icon.alphaValue = 0.86
        if !reduceMotion {
            let lifted = GridMotion.centeredScale(session.icon, 1.06)
            session.icon.layer?.transform = lifted
            GridMotion.animate(session.icon, key: "transform", from: NSValue(caTransform3D: CATransform3DIdentity),
                               to: NSValue(caTransform3D: lifted), duration: 0.13, curve: GridMotion.settle)
        }
        return true
    }

    private func setFolderHover(_ icon: BitmapView, active: Bool) {
        guard let layer = icon.layer, active || layer.shadowOpacity > 0 else { return }
        let current = layer.presentation() ?? layer
        let start = current.transform
        let brightness = current.shadowOpacity
        let transform = active && !reduceMotion ? GridMotion.centeredScale(icon, 1.10) : CATransform3DIdentity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if active {
            // A zero-blur white shadow sits behind the translucent plate.
            // The baked-in member icons keep their colors and scale with it.
            layer.shadowPath = FolderArtwork.plate(in: icon.bounds)
            layer.shadowOffset = .zero
            layer.shadowRadius = 0
            layer.shadowColor = NSColor.white.cgColor
        }
        layer.shadowOpacity = active ? 0.14 : 0
        layer.transform = transform
        CATransaction.commit()
        GridMotion.animate(icon, key: "shadowOpacity", from: brightness, to: layer.shadowOpacity, duration: 0.12)
        GridMotion.animate(icon, key: "transform", from: NSValue(caTransform3D: start),
                to: NSValue(caTransform3D: transform), duration: 0.12)
    }

    private func hideTargetHighlight(_ session: IconDrag) {
        session.ring.removeFromSuperview()
        if let target = session.target, target.item.folder != nil, target.large == nil {
            setFolderHover(target.iconView, active: false)
        }
    }

    private func clearTarget(_ session: IconDrag) {
        session.cancelInsertion()
        session.cancelExit()
        session.hover?.cancel()
        session.hover = nil
        hideTargetHighlight(session)
        session.hoverFrame = .zero
        session.enteredPreview = false
        if let group = session.target, let metrics = group.large {
            shiftMembers(group, metrics: metrics, order: nil)
        }
        session.memberGap = nil
        session.memberPreview = nil
        session.target = nil
    }

    private func scheduleExit(_ session: IconDrag, from panel: FolderPanel) {
        // Start once per crossing. Moving outside updates the drop point
        // without postponing the exit, and a stationary pointer still exits.
        guard session.pendingExit == nil else { return }
        let work = DispatchWorkItem { [weak self, weak session, weak panel] in
            guard let self, let session, drag === session, let panel, self.panel === panel,
                  !panel.cardFrame.contains(session.pointer) else { return }
            session.pendingExit = nil
            move(session, to: session.pointer, confirmExit: true)
        }
        session.pendingExit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.72, execute: work)
    }

    // Reordering within the source group is valid. Only a different icon
    // for the same installation would create a duplicate in the group.
    private func duplicates(_ app: AppEntry, in item: GridItem) -> Bool {
        func otherIcon(_ member: AppEntry) -> Bool {
            member.appID == app.appID && member.iconID != app.iconID
        }
        return item.app.map(otherIcon) == true || item.folder?.apps.contains(where: otherIcon) == true
    }

    private func move(_ session: IconDrag, to point: CGPoint, confirmExit: Bool = false) {
        // A view touch can arrive before the first device sample.
        if case .view = session.threeFingerSource, let contact = surface.activeDragContact(), contact.isRecent {
            session.threeFingerSource = .device(contact.device)
        }
        session.pointer = point
        session.icon.setFrameOrigin(CGPoint(x: point.x - session.grab.x, y: point.y - session.grab.y))
        guard !session.dockOnly else { return }
        if root.turningForDrag {
            _ = session.thumbnails?.track(point)
            return
        }
        if let panel {
            let outside = !panel.cardFrame.contains(point)
            if !outside { session.cancelExit() }
            if outside && session.hiddenPanel != nil {
                // Keep the lifted icon tracking the pointer. Re-entering the
                // card can pick a fresh target without opening the root grid.
                clearTarget(session)
                preview(nil, for: session)
                return
            }
            if session.onRoot {
                // A centered preview may open far from the pointer. Only a
                // transition from inside to outside counts as dragging out.
                if !outside { session.enteredPreview = true }
                guard outside && session.enteredPreview else { return }
            }
            if outside {
                guard confirmExit else {
                    scheduleExit(session, from: panel)
                    return
                }
                clearTarget(session)
                // Only a drag originating inside the card owns its ordering.
                // A hover card covers a root preview that is still active.
                if session.onRoot {
                    close()
                } else {
                    session.reorder = nil
                    panel.deck.collectArtwork(into: &session.sourceArtwork)
                    root.collectArtwork(into: &session.sourceArtwork)
                    session.exited = true
                    close(extracting: session)
                }
                root.arrange(true)
            }
        }
        let grid = panel?.deck ?? root
        let local = grid.convert(point, from: surface)
        if session.onRoot {
            if session.thumbnails == nil, !root.layout.ranges.isEmpty,
               (root.pageCount > 1 || root.onTemporaryPage), surface.pageDotsFrame.contains(point) {
                let strip = PageThumbnails(surface: surface, icon: session.icon)
                strip.onPage = { [weak self, weak session] page in
                    guard let self, let session, drag === session, panel == nil,
                          root.layout.ranges.indices.contains(page) else { return }
                    turn(session, to: page)
                }
                session.thumbnails = strip
            }
            if session.thumbnails?.track(point) == true {
                clearTarget(session)
                session.stopPaging()
                preview(nil, for: session)
                return
            }
            // Only app drags can hand off to the Dock. Whole folders keep their original margins.
            let dock = session.source.item.app == nil ? nil : (surface.window as? LauncherPanel)?.dockDrag.region
            updatePaging(session, direction: grid.geo.pageDirection(at: local, avoiding: dock))
            guard grid.bounds.contains(local), local.y > grid.geo.search.maxY, local.y < grid.geo.dotY - 16 else {
                clearTarget(session)
                preview(nil, for: session)
                return
            }
            // A whole folder only reorders the grid. Never preview a merge.
            if session.source.item.folder != nil {
                previewInsertion(session, at: local)
                return
            }
        }
        let slot = grid.geo.nearestSlot(to: local)
        let index: Int?
        if session.onRoot, session.reorder != nil {
            // Mouse-up repeats the last move. Repacking a 2x2 group under a
            // stationary pointer must not turn the insertion into a merge.
            if session.insertionPoint == local {
                session.cancelInsertion()
                return
            }
            switch session.previewCells[slot] {
            case .reserved:
                session.insertionPoint = nil
                clearTarget(session)
                return
            case .item(let number): index = number
            case nil: index = nil
            }
        } else {
            index = grid.layout.owner(of: slot, on: grid.page)
        }
        var target = index.flatMap { grid.tile(at: $0) }
        if let survivor = session.survivor, survivor.number == index { target = survivor }
        // Use the destination frame, never a layer partway through animation.
        // Sorting in an open card still uses the original final-index cells.
        let box = session.onRoot ? (target?.frame ?? grid.geo.tile(slot)) : grid.geo.tile(slot)
        let iconBox = target?.iconView.frame.offsetBy(dx: box.minX, dy: box.minY) ?? .zero
        if session.onRoot {
            let inset = target?.large == nil ? grid.geo.icon * 0.16 : 0
            let center = iconBox.insetBy(dx: inset, dy: inset)
            if target == nil || index == session.rootIndex || !center.contains(local) {
                // After a large group slides, its lower cell can belong to a
                // different row of apps. Keep the initiating edge stable until
                // the pointer changes sides, enters a center or leaves the cell.
                if let start = session.insertionPoint, grid.geo.nearestSlot(to: start) == slot {
                    let x = grid.geo.center(slot).x
                    if (start.x < x) == (local.x < x) {
                        session.cancelInsertion()
                        return
                    }
                }
                let gap = index.map { number in
                    if local.x < center.minX { return number }
                    if local.x >= center.maxX { return number + 1 }
                    // Approaching vertically should not move the target away.
                    let origin = session.rootIndex.flatMap { grid.currentRange.contains($0) ? $0 : nil }
                    let current = session.reorder?.gap ?? origin ?? grid.currentRange.upperBound
                    return current > number ? number + 1 : number
                }
                previewInsertion(session, at: local, appGap: gap)
                return
            }
            session.cancelInsertion()
            session.insertionPoint = nil
            if let app = session.source.item.app, let target, duplicates(app, in: target.item) {
                // Keep the hit target so a release cannot commit a previous
                // insertion gap, but suppress both merge and hover previews.
                if session.target !== target {
                    clearTarget(session)
                    session.target = target
                }
                return
            }
            if let group = target, let metrics = group.large {
                let point = CGPoint(x: local.x - box.minX, y: local.y - box.minY)
                previewMember(session, in: group, metrics: metrics, at: point)
                return
            }
        } else if !box.contains(local) || !iconBox.insetBy(dx: -6, dy: -6).contains(local) ||
                    target?.number == session.source.number {
            target = nil
        }
        guard target !== session.target else {
            // Re-touching can continue a drag without leaving the folder.
            if let target, session.hover == nil, !session.hoverFrame.isEmpty, panel == nil, !confirmExit {
                scheduleHover(session, over: target)
            }
            return
        }
        clearTarget(session)
        session.target = target
        if !session.onRoot {
            // Folder sorting targets a final index instead of a gap.
            let source = session.source.number
            preview(target.map { GridReorder(source: source, gap: $0.number + (source < $0.number ? 1 : 0)) },
                    for: session)
            return
        }
        // Keep the gap while highlighting a shifted icon. Dropping on the
        // last member of the source group simply restores that group.
        guard let target, target !== session.survivor else { return }
        // Keep the original drop area even after the hover opens a card.
        session.hoverFrame = grid.convert(iconBox, to: surface).insetBy(dx: -7, dy: -7)
        if target.item.folder != nil {
            setFolderHover(target.iconView, active: true)
        } else {
            session.ring.frame = session.hoverFrame
            session.ring.layer?.cornerRadius = session.hoverFrame.width * 0.24
            surface.addSubview(session.ring, positioned: .below, relativeTo: session.icon)
            GridMotion.animate(session.ring, key: "opacity", from: 0, to: 1, duration: 0.11)
        }
        scheduleHover(session, over: target)
    }

    private func scheduleHover(_ session: IconDrag, over target: Tile,
                               since entered: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // The OS can keep a three-finger drag alive after the fingers lift.
        // Only the preview depends on continuous contact. Keep the drop target
        // until mouse-up, even when the timer expires between touches.
        let hover = DispatchWorkItem { [weak self, weak session, weak target] in
            guard let self, let session, drag === session, let target,
                  session.target === target, panel == nil else { return }
            session.hover = nil
            if let source = session.threeFingerSource {
                let began: TimeInterval
                switch source {
                case .device(let device):
                    guard let contact = surface.activeDragContact(), contact.device == device else { return }
                    began = contact.began
                case .view(let view):
                    guard let start = view.began else { return }
                    began = start
                }
                if began > entered {
                    scheduleHover(session, over: target, since: began)
                    return
                }
            }
            hideTargetHighlight(session)
            let preview: FolderPanel
            switch target.item {
            case .folder(let folder):
                preview = show(folder, page: (folder.apps.count - 1) / root.geo.capacity)
            case .app(let app):
                if let source = session.extraction, source.slot == target.number {
                    preview = show(source.remaining)
                } else {
                    preview = show(AppFolder(id: UUID(), title: "未命名", apps: [app]))
                }
            }
            session.enteredPreview = preview.cardFrame.contains(session.pointer)
        }
        session.hover = hover
        let remaining = max(0, entered + 0.72 - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: hover)
    }

    private func largeSource(on grid: PageDeck, for session: IconDrag) -> Tile? {
        guard let id = session.originalFolder,
              let i = grid.currentRange.first(where: { grid.entry(at: $0)?.folder?.id == id }) else { return nil }
        return grid.tile(at: i)?.members.first { $0.item.app?.iconID == session.source.item.app?.iconID }
    }

    private func shiftMembers(_ group: Tile, metrics: LargeFolderMetrics, order: GridReorder?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let animate = !reduceMotion
        for tile in group.members where tile.number != order?.source {
            let slot = order?.position(of: tile.number) ?? tile.number
            GridMotion.move(tile, to: metrics.frame(slot).origin, stride: metrics.stride, animated: animate)
        }
        CATransaction.commit()
    }

    private func previewMember(_ session: IconDrag, in group: Tile, metrics: LargeFolderMetrics, at point: CGPoint) {
        if session.target !== group {
            clearTarget(session)
            session.target = group
        }
        let gap = metrics.insertion(at: point, count: group.members.count, preview: session.memberPreview)
        if session.memberGap == gap { return }
        session.ring.removeFromSuperview()
        session.memberGap = gap
        // Keep the visible positions on an inert center. A second hit-test
        // on release must see the same member, even in a previously empty cell.
        guard let gap else { return }
        guard let app = session.source.item.app, let folder = group.item.folder else { return }
        let source = group.members.first { $0.item.app?.iconID == app.iconID }?.number
        guard source != nil || store.canAdd(app, to: folder.id) else { return }
        let order = GridReorder(source: source, gap: gap)
        session.memberPreview = order.destination == source ? nil : order
        shiftMembers(group, metrics: metrics, order: order)
        guard order.destination != source else { return }
        let frame = metrics.frame(order.destination)
        session.ring.frame = group.convert(frame, to: surface).insetBy(dx: metrics.icon * 0.08, dy: metrics.icon * 0.08)
        session.ring.layer?.cornerRadius = session.ring.frame.width * 0.24
        surface.addSubview(session.ring, positioned: .below, relativeTo: session.icon)
    }

    private func updatePaging(_ session: IconDrag, direction: Int) {
        guard direction != (session.edge?.direction ?? 0) else { return }
        session.stopPaging()
        let next = root.page + direction
        guard direction != 0, (-1...root.pageCount).contains(next) else { return }
        // One dwell per page, independent of pointer event frequency. On
        // arrival, re-evaluate the latest point to continue or stop paging.
        let turn = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, drag === session, panel == nil,
                  session.edge?.direction == direction else { return }
            self.turn(session, to: next)
        }
        session.edge = (direction, turn)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: turn)
    }

    private func turn(_ session: IconDrag, to page: Int) {
        session.stopPaging()
        clearTarget(session)
        preview(nil, for: session)
        root.turnForDrag(to: page) { [weak self, weak session] in
            guard let self, let session, drag === session else { return }
            move(session, to: session.pointer)
        }
        if let index = session.rootIndex { root.tile(at: index)?.alphaValue = 0 }
        largeSource(on: root, for: session)?.alphaValue = 0
    }

    private func previewInsertion(_ session: IconDrag, at point: CGPoint, appGap: Int? = nil) {
        if session.target != nil { clearTarget(session) }
        let geo = root.geo
        let range = root.currentRange
        let first = range.lowerBound
        // Only an origin on this very page frees a slot here.
        let source = session.rootIndex.flatMap { range.contains($0) ? $0 : nil }
        let gap: Int
        if session.source.item.isLarge, let index = session.rootIndex, root.layout.shape.largeLimit > 0 {
            // The source view can be evicted during paging. The saved slot and
            // both surface points stay valid even on a page of only apps.
            guard root.layout.slots.indices.contains(index) else {
                preview(nil, for: session)
                return
            }
            let origin = root.layout.slots[index]
            let delta = CGSize(width: session.pointer.x - session.pickup.x,
                               height: session.pointer.y - session.pickup.y)
            let target = geo.largeFolderSlot(from: origin, translation: delta)
            if source != nil && target == origin {
                scheduleInsertion(nil, for: session, at: point)
                return
            }
            // Reclaim the old footprint and skip the other groups' extra cells.
            var ordinal = target
            for i in range where i != source && root.layout.items[i].isLarge {
                let used = root.layout.shape.cells(root.layout.slots[i])
                ordinal -= used.dropFirst().filter { $0 < target }.count
            }
            if let source, source - first < ordinal { ordinal += 1 }
            gap = min(ordinal, range.count)
        } else if session.source.item.app != nil {
            let spill = source == nil && !fitsExtraApp(session, in: range)
            gap = min(appGap ?? range.upperBound, range.upperBound - (spill ? 1 : 0)) - first
        } else if range.contains(where: { root.layout.items[$0].isLarge }) {
            let slot = geo.nearestSlot(to: point)
            var proposed = range.count
            if let index = root.layout.owner(of: slot, on: root.page) {
                let offset = point.x - geo.center(slot).x
                let after = abs(offset) <= geo.icon / 2 ? (source ?? range.upperBound) < index : offset > 0
                proposed = index - first + (after ? 1 : 0)
            }
            let spills = source == nil && !session.source.item.isLarge && !fitsExtraApp(session, in: range)
            gap = min(proposed, range.count - (spills ? 1 : 0))
        } else {
            gap = geo.insertion(near: point, count: range.count, moving: source.map { $0 - first })
        }
        if source == nil && session.source.item.isLarge && !root.layout.canAddLarge(on: root.page) {
            preview(nil, for: session)
            return
        }
        let order = GridReorder(source: source, gap: first + gap)
        scheduleInsertion(order.destination == source ? nil : order, for: session, at: point)
    }

    private func scheduleInsertion(_ proposal: GridReorder?, for session: IconDrag, at point: CGPoint) {
        if proposal == session.reorder {
            session.cancelInsertion()
            if session.source.item.app != nil, proposal != nil { session.insertionPoint = point }
            return
        }
        // Crossing a row must not pull a merge target out from under the
        // pointer. Count time in the same logical gap, even across its midpoint.
        if let pending = session.pendingInsertion, pending.order == proposal { return }
        session.cancelInsertion()
        let page = root.page
        let work = DispatchWorkItem { [weak self, weak session] in
            guard let self, let session, drag === session, panel == nil,
                  root.page == page, !root.turningForDrag else { return }
            applyPendingInsertion(session)
        }
        session.pendingInsertion = (proposal, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func applyPendingInsertion(_ session: IconDrag) {
        guard let pending = session.pendingInsertion else { return }
        preview(pending.order, for: session)
        if session.source.item.app != nil, session.reorder != nil {
            session.insertionPoint = root.convert(session.pointer, from: surface)
        }
    }

    private func dissolves(_ item: GridItem, moving session: IconDrag) -> Bool {
        item.isLarge && item.folder?.id == session.originalFolder && item.folder?.apps.count == 2
    }

    private func fitsExtraApp(_ session: IconDrag, in range: Range<Int>) -> Bool {
        let large = root.layout.items[range].filter { $0.isLarge && !dissolves($0, moving: session) }.count
        return root.layout.shape.fits(items: range.count + 1, large: large)
    }

    private func drop(_ session: IconDrag, at point: CGPoint) {
        guard surface.bounds.contains(point) else { cancel(); return }
        if session.dockOnly {
            cancel()
            if root.tile(near: root.convert(point, from: surface)) !== session.source {
                surface.onFailure?("此应用有多个图标，请先定位要移动的图标。")
            }
            return
        }
        if let sheet = session.hiddenPanel {
            guard panel === sheet, sheet.cardFrame.contains(point),
                  let app = session.source.item.app, let target = session.target,
                  store.moveHidden(app, to: target.number, catalog: catalog) else { cancel(); return }
            let grid = sheet.deck
            let shifts = GridMotion.Snapshot(grid)
            let artwork = grid.visibleArtwork()
            endDrag()
            grid.display(store.hiddenApps(in: catalog), at: grid.page, reusing: artwork)
            shifts.resume(in: grid)
            land(session, on: grid.tile(at: target.number), in: grid)
            return
        }
        if session.onRoot, let panel, !panel.cardFrame.contains(point),
           !session.hoverFrame.contains(point) { cancel(); return }
        // Capture before applying an unexpired dwell. A quick drop has no
        // committed presentation frame from which to infer the old positions.
        let shifts = GridMotion.Snapshot(panel?.deck ?? root)
        let direct = session.thumbnails?.page(at: point)
        // A thumbnail can target a different page. Keep its insertion gap
        // out of the visible page's preview, especially if the drop fails.
        let gap: Int?
        if let page = direct {
            // A release is final even before the hover delay. Keep the dragged
            // item on the requested page when the old tail has to spill over.
            let range = root.layout.range(on: page)
            let source = session.rootIndex.flatMap { range.contains($0) ? $0 : nil }
            let spill = source == nil && !fitsExtraApp(session, in: range)
            gap = range.upperBound - (spill ? 1 : 0)
        } else {
            // Mouse-up already hit-tested the final point. An intentional
            // quick drop need not wait for its neighbors to slide first.
            applyPendingInsertion(session)
            gap = session.reorder?.gap
        }
        guard commit(session, page: direct ?? root.page, gap: gap) else { cancel(); return }
        endDrag()
        presentResult(session, shifts: shifts)
    }

    private func commit(_ session: IconDrag, page: Int, gap: Int?) -> Bool {
        if let folder = session.source.item.folder {
            if folder.isLarge, page != session.startPage, !root.layout.canAddLarge(on: page) {
                surface.onFailure?(CollectionStore.ResizeFailure.noSpace.rawValue)
                return false
            }
            guard let gap else { return false }
            return store.moveFolder(folder.id, to: gap, catalog: catalog, page: page)
        }
        guard let app = session.source.item.app, store.containsIcon(app) else { return false }
        if let survivor = session.survivor, session.target === survivor { return false }
        if session.onRoot, let target = session.target, duplicates(app, in: target.item) {
            surface.onFailure?("同一应用在一个分组里只能有一个图标。")
            return false
        }
        if let target = session.target, let folder = target.item.folder, folder.isLarge {
            guard let gap = session.memberGap else { return false }
            if folder.id == session.originalFolder {
                guard let source = folder.apps.firstIndex(where: { $0.iconID == app.iconID }) else { return false }
                let destination = GridReorder(source: source, gap: gap).destination
                guard destination != source else { return false }
                store.move(app, in: folder.id, to: destination)
                return true
            }
            if !store.canAdd(app, to: folder.id) {
                surface.onFailure?(CollectionStore.ResizeFailure.tooMany.rawValue)
                return false
            }
        }
        if let id = session.originalFolder, !session.exited {
            guard let target = session.target else { return false }
            store.move(app, in: id, to: target.number)
            return true
        }
        if let source = session.extraction, session.target?.number == source.slot {
            // Dropping back appends even when the preview shows one survivor.
            // Reorder in place to retain the title, identity and hidden members.
            let id = source.remaining.id
            guard store.folderID(containing: app) == id else { return false }
            store.move(app, in: id, to: source.remaining.apps.count)
            return true
        }
        if session.originalFolder != nil || app.isHidden {
            let destination: CollectionStore.ExtractionTarget
            switch session.target?.item {
            case .app(let app): destination = .app(app)
            case .folder(let folder):
                guard folder.id != session.originalFolder else { return false }
                destination = .folder(folder.id, at: session.memberGap)
            case nil:
                guard let gap else { return false }
                destination = .position(gap)
            }
            if let id = session.originalFolder {
                return store.moveOut(app, from: id, to: destination, catalog: catalog, page: page)
            }
            guard store.placeHidden(app, to: destination, catalog: catalog, page: page) else { return false }
            surface.updateAppMetadata()
            return true
        }
        switch session.target?.item {
        case .app(let other): return store.combine(app, with: other) != nil
        case .folder(let folder): return store.add(app, to: folder.id, at: session.memberGap)
        case nil:
            guard let gap else { return false }
            return store.moveApp(app, to: gap, catalog: catalog, page: page)
        }
    }

    private func presentResult(_ session: IconDrag, shifts: GridMotion.Snapshot) {
        defer { surface.updateHint() }
        let pages = home
        let items = pages.items
        let artwork = layoutArtwork(session)
        let destination: Int?
        switch session.source.item {
        case .folder(let folder):
            destination = items.firstIndex { $0.folder?.id == folder.id }
        case .app(let app):
            destination = items.firstIndex { $0.app?.iconID == app.iconID }
        }
        if let index = destination {
            root.displayPages(pages, at: pages.page(of: index) ?? 0, reusing: artwork)
            shifts.resume(in: root)
            land(session, on: root.tile(at: index), in: root)
            return
        }
        guard let iconID = session.source.item.app?.iconID,
              let index = items.firstIndex(where: { $0.folder?.apps.contains { $0.iconID == iconID } == true }),
              let folder = items[index].folder,
              let slot = folder.apps.firstIndex(where: { $0.iconID == iconID }) else {
            reset()
            root.displayPages(pages, at: root.page)
            session.icon.removeFromSuperview()
            return
        }
        // Only a panel already open at release stays open. This also covers
        // new folders, whose permanent ID is assigned during the drop.
        if folder.isLarge || panel == nil {
            detachPanel()
            root.displayPages(pages, at: pages.page(of: index) ?? 0, reusing: artwork)
            shifts.resume(in: root)
            let tile = root.tile(at: index)
            if folder.isLarge {
                let member = tile?.members.first { $0.item.app?.iconID == iconID }
                land(session, on: member, in: root)
            } else {
                // Reveal the new thumbnail only once the floating icon arrives.
                if !reduceMotion, let tile, folder.preview.indices.contains(slot),
                   let previous = FolderArtwork.beforeAppend(folder, reusing: artwork) {
                    GridMotion.animate(tile.iconView, key: "contents", from: previous, to: previous, duration: 0.25)
                }
                land(session, on: tile, in: root, folderSlot: slot)
            }
            return
        }
        detachPanel()
        // Avoid building hidden views or textures on the release frame.
        root.displayPages(pages, at: pages.page(of: index) ?? 0, covered: true, reusing: artwork)
        renamed = false
        let sheet = show(folder, page: slot / root.geo.capacity, animateEntry: false, reusing: artwork)
        shifts.resume(in: sheet.deck)
        land(session, on: sheet.deck.tile(at: slot), in: sheet.deck)
    }

    // Derive preview frames with the exact packing used after mouse-up.
    // Keep an empty footprint for the dragged item and omit any overflow.
    private func projectedSlots(_ order: GridReorder?, in grid: PageDeck, moving session: IconDrag) -> [Int] {
        let range = grid.currentRange
        guard let order else { return Array(grid.layout.slots[range]) }
        // A previous preview may belong to the page from before a refresh.
        guard (range.lowerBound...range.upperBound).contains(order.gap),
              order.source.map(range.contains) ?? true else { return [] }
        var flags = range.map { i -> Bool in
            let item = grid.layout.items[i]
            return item.isLarge && !dissolves(item, moving: session)
        }
        if let source = order.source { flags.remove(at: source - range.lowerBound) }
        flags.insert(session.source.item.isLarge, at: order.destination - range.lowerBound)
        let shape = grid.layout.shape
        if shape.largeLimit == 0 { return Array(0..<min(shape.capacity, flags.count)) }
        while !shape.fits(items: flags.count, large: flags.filter({ $0 }).count) { flags.removeLast() }
        return shape.slots(for: flags)
    }

    // Move only existing views. Their numbers and the store remain in the
    // original order until a successful mouse-up.
    private func preview(_ proposal: GridReorder?, for session: IconDrag, animated: Bool = true) {
        session.cancelInsertion()
        let previous = session.reorder
        guard previous != proposal else { return }
        let grid = session.onRoot ? root : (panel?.deck ?? root)
        let geo = grid.geo
        let first = grid.currentRange.lowerBound
        let mixed = session.source.item.isLarge || grid.currentRange.contains { grid.layout.items[$0].isLarge }
        let before = mixed ? projectedSlots(previous, in: grid, moving: session) : []
        var next = proposal
        var after = mixed ? projectedSlots(next, in: grid, moving: session) : []
        if mixed, let order = next, after.isEmpty || !after.indices.contains(order.destination - first) {
            // Never commit a gap whose physical slot couldn't be laid out.
            next = nil
            after = projectedSlots(nil, in: grid, moving: session)
        }
        session.reorder = next
        let source = next?.source ?? previous?.source
        session.insertionPoint = nil
        session.previewCells.removeAll(keepingCapacity: true)
        let mapCells = session.onRoot && next != nil && session.source.item.app != nil
        if mapCells, let next {
            let destination = next.destination - first
            session.previewCells[mixed ? after[destination] : destination] = .reserved
        }
        func slot(_ order: GridReorder?, _ index: Int, _ positions: [Int]) -> Int {
            let i = (order?.position(of: index) ?? index) - first
            guard mixed else { return i }
            return positions.indices.contains(i) ? positions[i] : -1
        }
        let animateShift = animated && !reduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for index in grid.currentRange where index != source {
            let from = slot(previous, index, before)
            let to = slot(next, index, after)
            if mapCells, (0..<geo.capacity).contains(to) {
                let item = grid.layout.items[index]
                if item.isLarge && !dissolves(item, moving: session) {
                    for cell in grid.layout.shape.cells(to) { session.previewCells[cell] = .item(index) }
                } else {
                    session.previewCells[to] = .item(index)
                }
            }
            guard let tile = grid.tile(at: index) else { continue }
            if dissolves(tile.item, moving: session) {
                // A 2-member group will become a single app. Preview that
                // footprint without destroying the source views needed by Esc.
                if next != nil {
                    tile.isHidden = true
                    if session.survivor == nil, let remaining = tile.members.first(where: {
                        $0.item.app?.iconID != session.source.item.app?.iconID
                    }) {
                        var images = GridArtwork()
                        remaining.collect(into: &images)
                        let standIn = Tile(remaining.item, number: index, slot: max(0, to), geo: geo,
                                           icons: surface.icons, priority: true, showHiddenBadge: false,
                                           reusing: images)
                        session.survivor = standIn
                        tile.superview?.addSubview(standIn)
                    }
                    session.survivor?.isHidden = to < 0
                    if to >= 0 { session.survivor?.frame = geo.tile(to) }
                    continue
                }
                session.survivor?.removeFromSuperview()
                session.survivor = nil
                tile.isHidden = false
            }
            guard from != to else { continue }
            // Only an item moving between visible slots has an old position.
            tile.isHidden = !(0..<geo.capacity).contains(to)
            guard !tile.isHidden else { continue }
            let box = geo.tile(to, large: tile.item.isLarge)
            GridMotion.move(tile, to: box.origin, stride: CGSize(width: geo.dx, height: geo.dy),
                            animated: animateShift && (0..<geo.capacity).contains(from))
        }
    }

    private func land(_ session: IconDrag, on tile: Tile?, in grid: PageDeck, folderSlot: Int? = nil) {
        guard let tile else {
            session.icon.removeFromSuperview()
            grid.arrange(false)
            return
        }
        let icon = session.icon
        // Keep a temporary hidden destination out of the Metal page cache.
        grid.arrange(true)
        // A closed folder keeps its own composite artwork visible under the icon.
        if folderSlot == nil {
            if tile.large == nil { tile.iconView.bitmap = icon.bitmap }
            tile.alphaValue = 0
        }
        landing = (icon, tile, grid)
        guard !reduceMotion, let layer = icon.layer else { finishLanding(); return }
        let destination = tile.iconView.convert(tile.iconView.bounds, to: surface)
        // The lift can still be in flight, and a large group's member can
        // have a different size from its new home in the main grid.
        let live = layer.presentation() ?? layer
        let liftedWidth = icon.bounds.width * live.transform.m11
        let initialOpacity = live.opacity
        let center = CGPoint(x: icon.frame.midX, y: icon.frame.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak icon] in
            guard let self, let icon, self.landing?.icon === icon else { return }
            finishLanding()
        }
        layer.setAffineTransform(.identity)
        var opacity: CGFloat = 1
        if let folderSlot {
            // Only the first nine members have a thumbnail. Later ones shrink
            // into the center of the plate and fade away.
            let visible = tile.item.folder?.preview.indices.contains(folderSlot) == true
            let frame = FolderArtwork.memberFrame(visible ? folderSlot : 4, in: destination)
            icon.setFrameOrigin(CGPoint(x: frame.midX - icon.bounds.midX, y: frame.midY - icon.bounds.midY))
            layer.transform = GridMotion.centeredScale(icon, frame.width / icon.bounds.width)
            if !visible { opacity = 0 }
        } else {
            icon.frame = destination
        }
        icon.alphaValue = opacity
        let dx = center.x - icon.frame.midX, dy = center.y - icon.frame.midY
        let before = CGPoint(x: layer.position.x + dx, y: layer.position.y + dy)
        let scale = GridMotion.centeredScale(icon, liftedWidth / max(1, icon.bounds.width))
        let duration = 0.15 + 0.10 * min(1, hypot(dx, dy) / (grid.geo.dx * 2.5))
        GridMotion.animate(icon, key: "position", from: NSValue(point: before), to: NSValue(point: layer.position),
                           duration: duration, curve: GridMotion.settle)
        GridMotion.animate(icon, key: "transform", from: NSValue(caTransform3D: scale),
                           to: NSValue(caTransform3D: layer.transform), duration: duration,
                           curve: folderSlot == nil ? GridMotion.settle : GridMotion.easeOut)
        GridMotion.animate(icon, key: "opacity", from: initialOpacity, to: opacity, duration: duration * 0.9)
        CATransaction.commit()
    }

    private func finishLanding() {
        guard let landing else { return }
        self.landing = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        landing.tile.alphaValue = 1
        landing.tile.iconView.layer?.removeAnimation(forKey: "contents")
        landing.tile.iconView.displayIfNeeded()
        landing.icon.removeFromSuperview()
        CATransaction.commit()
        landing.grid.arrange(false)
    }

    func renameGroup(_ folder: AppFolder) {
        if !folder.isLarge { show(folder).editName() }
    }

    // Menu operations may change the current group, dissolve it, or alter a
    // search result. Reuse the visible images and keep the user's context.
    func reloadLayout() {
        let folder = panel?.folder?.id
        let hiddenPage = hiddenAppsPage
        let page = panel?.deck.page ?? 0
        let artwork = layoutArtwork()
        let selection = surface.query.isEmpty && hiddenPage == nil ? nil : root.selection?.url
        reset()
        surface.updateAppMetadata()
        surface.reload(keeping: selection, preserveSearchPage: hiddenPage != nil, reusing: artwork)
        if let hiddenPage {
            showHiddenApps(page: hiddenPage, animateEntry: false, reusing: artwork)
        } else if let folder, let updated = store.grid(catalog).first(where: { $0.folder?.id == folder })?.folder {
            show(updated, page: page, animateEntry: false, reusing: artwork)
        }
    }
}
