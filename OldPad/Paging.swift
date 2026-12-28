import AppKit
import Metal
import QuartzCore

@MainActor
final class Motion: NSObject {
    private var clock: CADisplayLink?
    private var frame: ((CGFloat) -> Void)?
    private var start = 0.0
    private var duration = 0.0

    func stop() {
        clock?.invalidate()
        clock = nil
        frame = nil
    }

    func animate(in view: NSView, duration: TimeInterval, action: @escaping (CGFloat) -> Void) {
        stop()
        if duration < 0.01 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            action(1)
            return
        }
        self.duration = duration
        start = CACurrentMediaTime()
        frame = action
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        if let hz = view.window?.screen?.maximumFramesPerSecond, hz > 60 {
            let maximum = Float(hz)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: maximum, preferred: maximum)
        }
        clock = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ sender: CADisplayLink) {
        guard let frame, clock === sender else { return }
        let t = min(1, max(0, (sender.targetTimestamp - start) / duration))
        if t >= 1 { stop() }
        frame(t)
    }
}

class TopView: NSView {
    override var isFlipped: Bool { true }
}

// A layout edit can discard the tiles while their images are still on
// screen. Match the artwork by content, independent of the old slot.
enum GridIconKey: Hashable {
    case app(URL)
    case folder(UUID, [URL])

    init(_ item: GridItem) {
        switch item {
        case .app(let app): self = .app(app.url)
        case .folder(let folder): self = .folder(folder.id, folder.preview.map(\.url))
        }
    }
}

typealias GridArtwork = [GridIconKey: CGImage]

final class Tile: TopView {
    let item: GridItem
    let number: Int
    let iconView = BitmapView()
    let label: NSTextField?
    let large: LargeFolderMetrics?
    private(set) weak var container: Tile?
    private(set) var members = [Tile]()
    var iconReady: Bool { iconView.bitmap != nil && members.allSatisfy(\.iconReady) }
    var dragImage: CGImage? {
        if let large { return large.artwork(members: members.map { $0.iconView.bitmap }) }
        return iconView.bitmap
    }

    func collect(into artwork: inout GridArtwork) {
        if large != nil {
            for member in members { member.collect(into: &artwork) }
        } else if let image = iconView.bitmap { artwork[GridIconKey(item)] = image }
    }
    var onIconReady: (() -> Void)?
    var onPress: (() -> Void)?
    private var chosen = false
    private(set) var located = false

    init(_ item: GridItem, number: Int, slot: Int, geo: GridGeometry, icons: IconBank, priority: Bool,
         showHiddenBadge: Bool, reusing artwork: GridArtwork, inlineFrame: CGRect? = nil) {
        self.item = item
        self.number = number
        label = inlineFrame == nil ? NSTextField(labelWithString: item.name) : nil
        large = item.isLarge ? LargeFolderMetrics(geo: geo, slot: slot) : nil
        let box = inlineFrame ?? geo.tile(slot, large: item.isLarge)
        super.init(frame: box)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        let centerY = large.map { $0.plate.maxY - (geo.icon * 0.4).rounded() } ?? (geo.center(slot).y - box.minY)
        let side = geo.icon
        let ordinary = CGRect(x: (bounds.width-side)/2, y: centerY-side/2, width: side, height: side)
        iconView.frame = large?.plate ?? (inlineFrame == nil ? ordinary : bounds)
        iconView.wantsLayer = true
        iconView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        addSubview(iconView)
        if let label {
            label.alignment = .center
            label.lineBreakMode = .byTruncatingMiddle
            label.maximumNumberOfLines = 1
            label.font = .systemFont(ofSize: geo.dy < 135 ? 12 : 13, weight: .regular)
            label.textColor = .white
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.75)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 2.0
            label.shadow = shadow
            label.frame = CGRect(x: 3, y: (centerY + side/2 + 1).rounded(),
                                 width: bounds.width-6, height: 20)
            label.cell?.truncatesLastVisibleLine = true
            addSubview(label)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(item.name)
        if let large, let folder = item.folder {
            setAccessibilityRole(.group)
            setAccessibilityHelp("大分组，直接选择应用打开。拖动背景或名称移动分组。")
            iconView.bitmap = large.artwork()
            let shadow = NSShadow()
            shadow.shadowOffset = NSSize(width: 0, height: -5)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
            shadow.shadowBlurRadius = 14
            iconView.shadow = shadow
            for (i, app) in folder.apps.enumerated() {
                let member = Tile(.app(app), number: i, slot: 0, geo: geo, icons: icons, priority: priority,
                                  showHiddenBadge: false, reusing: artwork, inlineFrame: large.frame(i))
                member.container = self
                member.onIconReady = { [weak self] in
                    if self?.iconReady == true { self?.onIconReady?() }
                }
                members.append(member)
                addSubview(member)
            }
            setAccessibilityChildren(members)
            return
        }
        if let folder = item.folder {
            setAccessibilityHelp("打开分组，包含 \(folder.apps.count) 个应用")
        } else if showHiddenBadge && item.app?.isHidden == true {
            let badge = NSImageView(image: NSImage(systemSymbolName: "eye.slash.fill",
                                                   accessibilityDescription: "已隐藏")!)
            badge.contentTintColor = .white
            badge.imageScaling = .scaleNone
            badge.frame = CGRect(x: iconView.frame.maxX - 24, y: iconView.frame.maxY - 24, width: 24, height: 24)
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 12
            badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.70).cgColor
            addSubview(badge)
            setAccessibilityHelp("已隐藏，仍可搜索和打开")
        }
        if !artwork.isEmpty, let image = artwork[GridIconKey(item)] {
            iconView.bitmap = image
            return
        }
        let ready: (CGImage) -> Void = { [weak self] image in
            self?.iconView.bitmap = image
            self?.onIconReady?()
        }
        switch item {
        case .app(let app):
            icons.request(app.url, priority: priority, completion: ready)
        case .folder(let folder):
            FolderArtwork.request(folder, icons: icons, priority: priority, reusing: artwork, ready: ready)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ value: Bool) {
        guard value != chosen else { return }
        chosen = value
        updateHighlight()
        setAccessibilitySelected(value)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if located || chosen { updateHighlight() }
    }

    func setLocated(_ value: Bool) {
        located = value
        updateHighlight()
    }

    // Keep the visible state on the tile; AppKit can replace a backing layer
    // when a newly opened group moves into the window.
    private func updateHighlight() {
        let normal = chosen ? NSColor.black.withAlphaComponent(0.31).cgColor : nil
        layer?.backgroundColor = located ? NSColor.white.withAlphaComponent(0.24).cgColor : normal
        layer?.borderColor = located ? NSColor.white.withAlphaComponent(0.9).cgColor : nil
        layer?.borderWidth = located ? 2 : 0
    }

    override func accessibilityPerformPress() -> Bool {
        guard large == nil, let window, !window.ignoresMouseEvents, !isHiddenOrHasHiddenAncestor,
              (window.contentView as? Surface)?.confirmation == nil,
              (window.contentView as? Surface)?.organizer.dragging != true else { return false }
        onPress?()
        return true
    }
}

/// NSView geometry stays fixed. AppKit never has to lay out an entire
/// page of text fields in response to a trackpad delta.
private final class GridPage: TopView {
    var tiles = [Tile]()
    var image: MetalPageImage?
    private(set) var offset: CGFloat = .nan

    func move(to x: CGFloat, animation: CABasicAnimation? = nil) {
        guard x != offset else { return }
        let from = offset
        offset = x
        guard let layer else { return }
        layer.sublayerTransform = CATransform3DMakeTranslation(x, 0, 0)
        if let animation {
            // add(_:forKey:) copies the animation, including this page's endpoints.
            animation.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(from, 0, 0))
            animation.toValue = NSValue(caTransform3D: layer.sublayerTransform)
            layer.add(animation, forKey: Self.snapKey)
        }
    }

    static let snapKey = "OldPad.pageSnap"
}

// Keep the source of a three-finger drag across grid and folder transitions.
enum ThreeFingerSource {
    case device(UInt)
    case view(ViewContact)

    final class ViewContact {
        private(set) var touching = false
        private(set) var began: TimeInterval?

        func update(three: Bool) {
            if !three { began = nil }
            else if !touching { began = ProcessInfo.processInfo.systemUptime }
            touching = three
        }

        // AppKit can take over the sequence while the fingers are still down.
        // Stop initiating drags but don't infer a lift for the current one.
        func cancel() { touching = false }
    }
}

/// Owns at most three pages. Search and page dots are siblings.
final class PageDeck: TopView {
    let geo: GridGeometry
    private let icons: IconBank
    private let isInsideFolder: Bool
    private var pages: [Int: GridPage] = [:]
    private var pendingArtwork = GridArtwork()
    private var prefetch: Task<Void, Never>?
    private var scrollAxis = ScrollAxis()
    private(set) var layout = GridPages([], capacity: 1)
    private var items: [GridItem] { layout.items }
    var currentRange: Range<Int> { layout.range(on: page) }
    var onTemporaryPage: Bool { page < 0 || page >= pageCount }
    private var hold: DispatchWorkItem?
    private var threeAtPress: ThreeFingerSource?
    private let viewContact = ThreeFingerSource.ViewContact()
    private var arranging = false
    private var position: CGFloat = 0
    private(set) var page = 0
    private(set) var selected: Int?
    private var mouseStart: CGPoint?
    private weak var mouseItem: Tile?
    private var selectedMember: Int?
    private var dragged = false
    private var drag = PageDrag()
    private var tracking = false
    private var lastWheelTime: TimeInterval = -.infinity
    private var snap: (start: CGFloat, animation: CABasicAnimation, onArrival: (() -> Void)?)?
    private var metal: MetalPageDriver?
    private var metalSurface: MetalPageSurface?
    private var releaseSurface: DispatchWorkItem?
    private var metalVisible = false
    private var queue: MTLCommandQueue?
    private var warmup: Task<Void, Never>?
    private var triedMetal = false

    #if OLDPAD_QA
    var onMetalPresented: ((CFTimeInterval, CGFloat, Bool) -> Void)?
    var onPagingWork: ((String, Double) -> Void)?
    var metalActive: Bool { metal != nil }
    var qaVisiblePosition: CGFloat { visiblePosition }
    func traceMetal(_ text: String) {
        if CommandLine.arguments.contains("--trace-metal") {
            print(String(format: "%.3f %@", CACurrentMediaTime(), text))
        }
    }
    #endif

    var onPage: ((_ page: Int, _ count: Int, _ animateIndicator: Bool) -> Void)?
    // The opening page stops being a safe anchor before the page number
    // changes (interactive swipe, drag, folder or replacement grid).
    var onLeaveGrid: (() -> Void)?
    var onVisibleIconReady: (() -> Void)?
    var onPress: ((AppEntry) -> Void)?
    var onOpenFolder: ((AppFolder) -> Void)?
    var onLift: ((Tile, CGPoint, ThreeFingerSource?) -> Bool)?
    var dragContact: () -> ThreeFingerContact? = { nil }
    var onContext: ((Tile, NSEvent) -> Void)?
    var onBlank: (() -> Void)?
    var count: Int { items.count }
    var pageCount: Int { max(1, layout.ranges.count) }
    var selection: GridItem? {
        guard let index = selected, items.indices.contains(index) else { return nil }
        return items[index]
    }

    init(geo: GridGeometry, icons: IconBank, isInsideFolder: Bool = false) {
        self.isInsideFolder = isInsideFolder
        self.geo = geo
        self.icons = icons
        super.init(frame: CGRect(origin: .zero, size: geo.size))
        allowedTouchTypes.insert(.indirect)
        wantsLayer = true
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            viewContact.cancel()
            cancelPress()
            stopPrefetch()
            removeSnap()
            discardMetal()
        } else if !tracking && snap == nil { prefetchNeighbors() }
    }

    func clear() {
        if !items.isEmpty { onLeaveGrid?() }
        cancelPress()
        arranging = false
        stopPrefetch()
        removeSnap()
        discardMetal()
        tracking = false
        if !isInsideFolder { icons.stop() }
        pages.values.forEach { $0.removeFromSuperview() }
        pages.removeAll()
        pendingArtwork = [:]
        layout = GridPages([], capacity: geo.capacity)
        selected = nil
        selectedMember = nil
    }

    // Pin only the return page for the duration of a search. A forced scan
    // invalidates these images even if an app was replaced at the same path.
    func visibleArtwork() -> GridArtwork {
        var result = GridArtwork()
        for tile in pages[page]?.tiles ?? [] {
            tile.collect(into: &result)
        }
        return result
    }

    func collectArtwork(into images: inout GridArtwork) {
        images.merge(pendingArtwork) { _, new in new }
        for group in pages.values {
            for tile in group.tiles {
                tile.collect(into: &images)
            }
        }
    }

    func display(_ apps: [AppEntry], at index: Int, searching: Bool = false, reusing artwork: GridArtwork = [:]) {
        displayPages(GridPages(apps.map(GridItem.app), capacity: geo.capacity), at: index,
                     searching: searching, reusing: artwork)
    }

    func displayPages(_ contents: GridPages, at index: Int, searching: Bool = false,
                      selectURL: URL? = nil, covered: Bool = false, reusing artwork: GridArtwork = [:]) {
        // A rescan can refresh the grid while the second of two identical
        // shortcuts is selected. Only search has one result per installation.
        let retainedIcon = !searching && selectURL != nil && selection?.url == selectURL
            ? selection?.app?.iconID : nil
        clear()
        layout = contents
        page = max(0, min(pageCount - 1, index))
        if let url = selectURL, let i = items.firstIndex(where: { item in
            if let retainedIcon { return item.app?.iconID == retainedIcon }
            return item.url == url
        }) {
            selected = i
            page = layout.page(of: i) ?? 0
        } else if searching && !items.isEmpty {
            selected = 0
            page = 0
        }
        position = CGFloat(page)
        arranging = covered
        if covered {
            // The launcher is built on close. Keep only the returning page,
            // including inputs for any preview that just changed.
            for item in items[currentRange] {
                let key = GridIconKey(item)
                if let image = artwork[key] {
                    pendingArtwork[key] = image
                } else if let folder = item.folder {
                    for member in folder.preview {
                        pendingArtwork[.app(member.url)] = artwork[.app(member.url)]
                    }
                }
            }
        } else {
            pendingArtwork = artwork
            movePages()
            prefetchNeighbors()
        }
        onPage?(page, pageCount, false)
    }

    private func tileCount(_ index: Int) -> Int {
        layout.range(on: index).count
    }

    private func populate(_ index: Int, visible: Bool, limit: Int = .max) {
        let count = tileCount(index)
        guard pages[index]?.tiles.count != count else { return }
        let group: GridPage
        if let existing = pages[index] {
            group = existing
        } else {
            if pages.count == 3, let farthest = pages.keys.max(by: {
                abs(CGFloat($0) - position) < abs(CGFloat($1) - position)
            }), let outgoing = pages[farthest] {
                #if OLDPAD_QA
                let eviction = CACurrentMediaTime()
                defer { onPagingWork?("eviction", eviction) }
                #endif
                // Retire a distant page gradually. Removing from the end
                // leaves a valid prefix if a reverse swipe needs it again.
                if !visible {
                    outgoing.image = nil
                    for _ in 0..<min(6, outgoing.tiles.count) {
                        outgoing.tiles.removeLast().removeFromSuperview()
                    }
                    if !outgoing.tiles.isEmpty { return }
                }
                pages.removeValue(forKey: farthest)
                outgoing.removeFromSuperview()
                if !visible { return }
            }
            group = GridPage(frame: bounds)
            group.wantsLayer = true
            if metalVisible { group.layer?.opacity = 0 }
            pages[index] = group
            addSubview(group)
            group.move(to: (CGFloat(index) - position) * bounds.width)
        }
        let start = group.tiles.count
        for slot in start..<(start + min(count - start, limit)) {
            let number = layout.range(on: index).lowerBound + slot
            let entry = items[number]
            let tile = Tile(entry, number: number, slot: layout.slots[number], geo: geo, icons: icons, priority: visible,
                            showHiddenBadge: !isInsideFolder, reusing: pendingArtwork)
            tile.select(number == selected && selectedMember == nil)
            tile.onPress = { [weak self] in self?.activate(entry) }
            for member in tile.members {
                let item = member.item
                member.select(number == selected && member.number == selectedMember)
                member.onPress = { [weak self] in self?.activate(item) }
            }
            if !tile.iconReady {
                tile.onIconReady = { [weak self, weak group] in
                    guard let self, let group else { return }
                    if group === self.pages[self.page] { self.onVisibleIconReady?() }
                    if group.tiles.allSatisfy(\.iconReady) { self.prepareMetal() }
                }
            }
            group.tiles.append(tile)
            group.addSubview(tile)
        }
        if visible && index == page { pendingArtwork = [:] }
    }

    private func stopPrefetch() {
        prefetch?.cancel()
        prefetch = nil
        warmup?.cancel()
        warmup = nil
    }

    private var nextNeighbor: Int? {
        for index in [page + 1, page - 1] where index >= 0 && index < pageCount {
            if pages[index]?.tiles.count != tileCount(index) { return index }
        }
        return nil
    }

    private func prefetchNeighbors() {
        guard window != nil, !arranging, prefetch == nil else { return }
        guard nextNeighbor != nil else { prepareMetal(); return }
        // A whole row of labels can occupy an entire 120 Hz frame before
        // AppKit even lays it out. Give input a turn between small batches.
        prefetch = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000)
            guard let self, !Task.isCancelled else { return }
            while let index = nextNeighbor {
                prepareBatch(index)
                let finished = CACurrentMediaTime()
                try? await Task.sleep(nanoseconds: 1_500_000)
                guard !Task.isCancelled else { return }
                // AppKit can spend most of a refresh committing a replaced
                // page. Give overdue input a turn before adding more views.
                if CACurrentMediaTime() - finished > 0.005 {
                    try? await Task.sleep(nanoseconds: 1_000_000)
                    guard !Task.isCancelled else { return }
                }
            }
            prefetch = nil
            prepareMetal()
        }
    }

    private func prepareBatch(_ index: Int) {
        #if OLDPAD_QA
        let batch = CACurrentMediaTime()
        defer { onPagingWork?("views", batch) }
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        populate(index, visible: false, limit: 2)
        CATransaction.commit()
    }

    private var metalRate: Float? {
        #if OLDPAD_QA
        if CommandLine.arguments.contains("--force-ca") { return nil }
        #endif
        guard !arranging, !isInsideFolder, pageCount > 1, selected == nil, let screen = window?.screen,
              screen.maximumFramesPerSecond > 60,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
        return Float(screen.maximumFramesPerSecond)
    }

    // Build only complete pages while idle. No snapshot or device setup
    // belongs on the input path. A missing page always has a native fallback.
    private func prepareMetal() {
        guard prefetch == nil, warmup == nil, !tracking, snap == nil, metal == nil, let hz = metalRate,
              let scale = window?.backingScaleFactor else { return }
        warmup = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { warmup = nil } }
            if queue == nil {
                let deviceQueue = await Task.detached(priority: .userInitiated) {
                    MTLCreateSystemDefaultDevice()?.makeCommandQueue()
                }.value
                guard !Task.isCancelled else { return }
                queue = deviceQueue
            }
            guard let queue else { return }
            var pending = [page, page + 1, page - 1]
            while let index = pending.first(where: { index in
                guard let group = self.pages[index], !group.tiles.isEmpty, group.tiles.count == self.tileCount(index) else { return false }
                return group.tiles.allSatisfy(\.iconReady)
            }), let group = pages[index] {
                pending.removeAll { $0 == index }
                if group.image?.scale != scale {
                    #if OLDPAD_QA
                    let allocation = CACurrentMediaTime()
                    #endif
                    group.image = MetalPageImage(device: queue.device, geo: geo, scale: scale)
                    #if OLDPAD_QA
                    onPagingWork?("texture", allocation)
                    #endif
                    // Keep allocation and the first tile render in separate turns.
                    try? await Task.sleep(nanoseconds: 2_000_000)
                    guard !Task.isCancelled else { return }
                }
                guard let image = group.image else { continue }
                while !image.ready {
                    #if OLDPAD_QA
                    let slice = CACurrentMediaTime()
                    #endif
                    guard !Task.isCancelled, pages[index] === group, selected == nil,
                          image.prepare(group.tiles) else { return }
                    #if OLDPAD_QA
                    onPagingWork?("render", slice)
                    #endif
                    try? await Task.sleep(nanoseconds: 1_000_000)
                }
                guard !Task.isCancelled else { return }
                if metalSurface == nil {
                    metalSurface = MetalPageSurface(deck: self, image: image, queue: queue, hz: hz)
                }
                #if OLDPAD_QA
                traceMetal("texture ready page \(index)")
                #endif
            }
        }
    }

    private func beginMetal(to next: CGFloat) {
        guard let hz = metalRate, let queue, let window else { return }
        let images = pages.compactMapValues { group -> MetalPageImage? in
            guard let image = group.image, image.ready, image.scale == window.backingScaleFactor else { return nil }
            return image
        }
        let lower = max(0, Int(floor(min(position, next))))
        let upper = min(pageCount - 1, Int(ceil(max(position, next))))
        #if OLDPAD_QA
        traceMetal("start \(lower)...\(upper) ready \(images.keys.sorted())")
        #endif
        guard lower <= upper, (lower...upper).allSatisfy({ images[$0] != nil }) else { return }
        if metalSurface == nil, let image = images[lower] {
            metalSurface = MetalPageSurface(deck: self, image: image, queue: queue, hz: hz)
        }
        guard let metalSurface, metalSurface.scale == window.backingScaleFactor else { return }
        releaseSurface?.cancel()
        releaseSurface = nil
        metal = MetalPageDriver(deck: self, surface: metalSurface, images: images, start: position)
    }

    func revealMetal(_ driver: MetalPageDriver) {
        guard driver === metal else { return }
        #if OLDPAD_QA
        traceMetal("first presented")
        #endif
        setMetalVisible(true)
    }

    // Never expose the previous drawable over moving AppKit tiles. A clear
    // submitted on a later display-link callback could race the next swipe.
    private func setMetalVisible(_ visible: Bool) {
        guard metalVisible != visible else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalVisible = visible
        movePages()
        metalSurface?.setVisible(visible)
        for group in pages.values { group.layer?.opacity = visible ? 0 : 1 }
        CATransaction.commit()
    }

    private func stopMetal(keepSurface: Bool = false) {
        metal?.stop()
        metal = nil
        setMetalVisible(false)
        releaseSurface?.cancel()
        releaseSurface = nil
        if keepSurface {
            // Reuse the drawable pool for a sequence of swipes, then release
            // it even if the user leaves the panel open.
            let work = DispatchWorkItem { [weak self] in
                guard let self, metal == nil else { return }
                metalSurface?.discard()
                metalSurface = nil
                releaseSurface = nil
            }
            releaseSurface = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        } else {
            metalSurface?.discard()
            metalSurface = nil
        }
    }

    func finishMetal(_ driver: MetalPageDriver, completed: Bool = false) {
        guard driver === metal else { return }
        #if OLDPAD_QA
        traceMetal("retired with overlay \(metalVisible) tracking \(tracking)")
        let finish = CACurrentMediaTime()
        if completed { onPagingWork?("landed", finish) }
        defer { onPagingWork?("handoff", finish) }
        #endif
        stopMetal(keepSurface: completed)
        movePages()
        if !tracking { prefetchNeighbors() }
    }

    private func discardMetal() {
        stopMetal()
        queue = nil
        for group in pages.values { group.image = nil }
    }

    private func movePages() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        // Normal swipes use two ready pages. Only complete a partial page if
        // the user outruns prefetch or directly jumps to a distant page.
        let p = min(CGFloat(max(pageCount - 1, page)), max(CGFloat(min(0, page)), position))
        for index in Int(floor(p))...Int(ceil(p)) {
            if pages[index]?.tiles.count != tileCount(index) { populate(index, visible: true) }
        }
        for (i, group) in pages {
            group.move(to: (CGFloat(i) - position) * bounds.width)
        }
    }

    func select(_ next: Int?, member: Int? = nil) {
        let child = next.flatMap { items.indices.contains($0) && items[$0].isLarge ? member ?? 0 : nil }
        guard selected != next || selectedMember != child else { return }
        selected = next
        selectedMember = child
        for group in pages.values {
            for tile in group.tiles {
                tile.select(tile.number == next && child == nil)
                for app in tile.members { app.select(tile.number == next && app.number == child) }
            }
        }
        if next == nil { prepareMetal() }
    }

    func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        if let selected, let child = selectedMember, let folder = items[selected].folder {
            let vertical = abs(delta) == geo.columns
            let next = child + (vertical ? delta.signum() * 3 : delta)
            if folder.apps.indices.contains(next), vertical || next / 3 == child / 3 {
                select(selected, member: next)
                return
            }
        }
        var n = min(items.count-1, max(0, (selected.map { $0 + delta }) ?? currentRange.lowerBound))
        if let selected, currentRange.contains(selected), currentRange.contains(where: { items[$0].isLarge }) {
            var slot = layout.slots[selected]
            if items[selected].isLarge && delta > 0 && layout.shape.largeLimit > 0 { slot += delta }
            let target = slot + delta
            if let index = layout.owner(of: target, on: page) { n = index }
        }
        if let target = layout.page(of: n), target != page { go(target) }
        select(n)
    }

    func openSelected() {
        if let child = selectedMember, let folder = selection?.folder, folder.apps.indices.contains(child) {
            onPress?(folder.apps[child])
        } else if let item = selection { activate(item) }
    }

    private func activate(_ item: GridItem) {
        switch item {
        case .app(let entry): onPress?(entry)
        case .folder(let folder): if !folder.isLarge { onOpenFolder?(folder) }
        }
    }

    // During a snap the model is already at the destination. Read one
    // visible page for both hit testing and handing control back to a drag.
    private var visiblePosition: CGFloat {
        if let metal { return metal.visible }
        guard let snap else { return position }
        let anchor = Int(snap.start.rounded())
        guard let layer = pages[anchor]?.layer, layer.animation(forKey: GridPage.snapKey) != nil,
              bounds.width > 0 else { return position }
        guard let live = layer.presentation() else { return snap.start }
        return CGFloat(anchor) - live.sublayerTransform.m41 / bounds.width
    }

    private func removeSnap() {
        guard snap != nil else { return }
        snap = nil
        for group in pages.values { group.layer?.removeAnimation(forKey: GridPage.snapKey) }
    }

    private func interruptSnap() {
        guard snap != nil || metal != nil else { return }
        position = visiblePosition
        stopMetal()
        removeSnap()
        movePages()
    }

    // Arranging uses the native page animation. Defer hit testing until the
    // visible page agrees with the model, including when the pointer is still.
    var turningForDrag: Bool { snap?.onArrival != nil }

    func turnForDrag(to number: Int, onArrival: @escaping () -> Void) {
        go(number, allowTemporary: arranging && !isInsideFolder)
        if snap == nil { onArrival() }
        else { snap?.onArrival = onArrival }
    }

    func settleDragTurn() {
        // The model is already at the destination. A release during the slide
        // should resolve there without waiting for another pointer event.
        if turningForDrag { removeSnap() }
    }

    func go(_ number: Int, velocity: CGFloat? = nil, allowTemporary: Bool = false) {
        cancelPress()
        stopPrefetch()
        // A drag can visit one unsaved page just outside the real range.
        let target = allowTemporary ? max(-1, min(number, pageCount)) : max(0, min(number, pageCount-1))
        if target != page { onLeaveGrid?() }
        let end = CGFloat(target)
        let handoff = tracking && metalVisible && metalRate != nil &&
            abs(position-end) <= 1.6 && metal?.covers(from: position, to: end, lastPage: pageCount-1) == true
        tracking = false
        if !handoff { interruptSnap() }
        let changed = target != page
        if changed { select(nil) }
        page = target
        onPage?(page, pageCount, changed)
        if handoff, let metal {
            position = end
            movePages()
            metal.release(to: end, velocity: velocity)
            // Decode missing icons off the main thread during the snap.
            // Wait for the last presented frame before replacing AppKit views.
            if let index = nextNeighbor {
                for entry in items[layout.range(on: index)] {
                    if let url = entry.url { icons.request(url, priority: false) { _ in } }
                }
            }
            return
        }
        let start = position
        if start != end { stopMetal() }
        guard abs(start-end) >= 0.0005, abs(start-end) <= 1.6, let screen = window?.screen,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            position = end
            movePages()
            prefetchNeighbors()
            return
        }
        let curve = PageSnap(distance: end - start, velocity: velocity)
        let animation = CABasicAnimation(keyPath: "sublayerTransform")
        animation.duration = curve.duration
        animation.timingFunction = curve.timingFunction
        let hz = Float(screen.maximumFramesPerSecond)
        if hz > 60 {
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: hz, preferred: hz)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Keep both pages at the starting position while preparing a third
        // page for a rapid second swipe. Eviction uses the current position.
        populate(target, visible: true)
        position = end
        snap = (start, animation, nil)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, snap?.animation === animation else { return }
            let onArrival = snap?.onArrival
            snap = nil
            onArrival?()
            prefetchNeighbors()
        }
        for (index, group) in pages {
            group.move(to: (CGFloat(index) - end) * bounds.width, animation: animation)
        }
        CATransaction.commit()
    }

    private func beginDrag(time: TimeInterval) {
        cancelHold()
        tracking = true
        triedMetal = false
        scrollAxis = ScrollAxis()
        stopPrefetch()
        interruptSnap()
        drag.begin(position: position, time: time)
    }

    private func apply(delta: CGFloat, at time: TimeInterval) {
        let next = drag.move(by: delta / max(1, bounds.width), time: time, lastPage: pageCount-1)
        if !triedMetal {
            onLeaveGrid?()
            triedMetal = true
            beginMetal(to: next)
        }
        if let metal, !metal.covers(from: position, to: next, lastPage: pageCount-1) { stopMetal() }
        position = next
        metal?.drag(to: next)
        if metal?.submitted != true || metalVisible { movePages() }
    }

    private func finish(time: TimeInterval, cancel: Bool = false) {
        guard tracking else { return }
        go(drag.target(lastPage: pageCount-1, time: time, cancelled: cancel),
           velocity: cancel ? 0 : drag.releaseVelocity(at: time))
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty, pageCount > 1 else { return }
        scroll(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, phase: event.phase, time: event.timestamp)
    }

    func scroll(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, time t: TimeInterval) {
        if phase.isEmpty {
            let motion = abs(dx) >= abs(dy) ? dx : dy
            if abs(motion) > 0.01 && t - lastWheelTime > 0.30 {
                go(page + (motion < 0 ? 1 : -1))
                lastWheelTime = t
            }
            return
        }
        if phase.contains(.began) || (phase.contains(.changed) && !tracking) {
            beginDrag(time: t)
        }
        guard tracking else { return }
        let motion = scrollAxis.take(dx: dx, dy: dy)
        if abs(motion) > 0 { apply(delta: -motion, at: t) }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            finish(time: t, cancel: phase.contains(.cancelled))
        }
    }

    private func item(at point: CGPoint, followShift: Bool = false) -> Tile? {
        let current = visiblePosition
        for (index, group) in pages {
            let local = CGPoint(x: point.x - (CGFloat(index) - current) * bounds.width, y: point.y)
            guard group.bounds.contains(local) else { continue }
            for tile in group.tiles {
                let frame = followShift ? GridMotion.visibleFrame(tile) : tile.frame
                guard frame.contains(local) else { continue }
                if let large = tile.large {
                    let inner = CGPoint(x: local.x - frame.minX, y: local.y - frame.minY)
                    if followShift {
                        let inset = large.icon * 0.09
                        if let member = tile.members.first(where: {
                            GridMotion.visibleFrame($0).insetBy(dx: inset, dy: inset).contains(inner)
                        }) { return member }
                    } else if let member = large.hit(inner, count: tile.members.count) {
                        return tile.members[member]
                    }
                }
                return tile
            }
        }
        return nil
    }

    func entry(at number: Int) -> GridItem? {
        items.indices.contains(number) ? items[number] : nil
    }

    func tile(at number: Int) -> Tile? {
        guard let index = layout.page(of: number), let group = pages[index] else { return nil }
        let slot = number - layout.range(on: index).lowerBound
        return group.tiles.indices.contains(slot) ? group.tiles[slot] : nil
    }

    func tile(near point: CGPoint) -> Tile? {
        guard let tile = item(at: point), currentRange.contains(tile.container?.number ?? tile.number) else { return nil }
        return tile
    }

    func arrange(_ value: Bool, preservingSelection: Bool = false) {
        arranging = value
        if value {
            onLeaveGrid?()
            stopPrefetch()
            if !preservingSelection { select(nil) }
        } else if !tracking && snap == nil && metal == nil {
            if pages[page] == nil { movePages() }
            prefetchNeighbors()
        }
    }

    private func cancelHold() {
        hold?.cancel()
        hold = nil
        threeAtPress = nil
    }

    // macOS drives three-finger drag with ordinary mouse events. Count touches
    // only on touch events. Once lifted, AppKit's mouse-up owns the drop, even
    // when fingers leave and re-touch the trackpad to extend a long drag.
    private func updateTouches(_ event: NSEvent) {
        viewContact.update(three: event.touches(matching: .touching, in: self).count == 3)
        if viewContact.touching, hold != nil { threeAtPress = pickupSource }
    }

    override func touchesBegan(with event: NSEvent) { updateTouches(event) }
    override func touchesEnded(with event: NSEvent) { updateTouches(event) }
    override func touchesCancelled(with event: NSEvent) { viewContact.cancel() }

    private var pickupSource: ThreeFingerSource? {
        if let contact = dragContact(), contact.isRecent { return .device(contact.device) }
        return threeAtPress ?? (viewContact.touching ? .view(viewContact) : nil)
    }

    private func liftPressedIcon() {
        guard hold != nil, !dragged, !tracking, snap == nil, metal == nil,
              let origin = mouseStart, let tile = mouseItem,
              window?.isKeyWindow == true else { return }
        if onLift?(tile, convert(origin, to: nil), pickupSource) == true { cancelPress() }
    }

    func liftForDrag(_ event: NSEvent, searching: Bool) {
        guard hold != nil, let origin = mouseStart else { return }
        // A single results page has no horizontal paging gesture to disambiguate.
        // On longer lists a quick horizontal swipe still pages as usual.
        let point = convert(event.locationInWindow, from: nil)
        let dx = abs(point.x - origin.x), dy = abs(point.y - origin.y)
        let resultDrag = searching && max(dx, dy) > 5 && (pageCount == 1 || dy > dx)
        threeAtPress = pickupSource
        guard resultDrag || threeAtPress != nil else { return }
        liftPressedIcon()
    }

    func cancelPress(keepingSwipe: Bool = false) {
        cancelHold()
        if keepingSwipe && dragged && tracking { return }
        mouseStart = nil
        mouseItem = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !tracking, metal == nil, snap == nil,
              let tile = item(at: convert(event.locationInWindow, from: nil), followShift: true),
              currentRange.contains(tile.container?.number ?? tile.number) else { return }
        cancelPress()
        onContext?(tile, event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        cancelHold()
        let p = convert(event.locationInWindow, from: nil)
        mouseStart = p
        // Track the pressed tile separately so pickup never flashes a selection
        // or replaces the current keyboard or search highlight.
        mouseItem = item(at: p, followShift: true)
        dragged = false
        guard let mouseItem else { return }
        let parent = mouseItem.container ?? mouseItem
        guard currentRange.contains(parent.number) else { return }
        guard !tracking, snap == nil, metal == nil, onLift != nil else { return }
        threeAtPress = pickupSource
        let task = DispatchWorkItem { [weak self] in self?.liftPressedIcon() }
        hold = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: task)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = mouseStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let delta = origin.x-p.x
        if abs(origin.y - p.y) > 5 { cancelHold() }
        if !dragged && abs(delta) > 5 {
            dragged = true
            beginDrag(time: event.timestamp)
            select(nil)
        }
        if dragged {
            apply(delta: delta, at: event.timestamp)
            mouseStart = p
        }
    }

    override func mouseUp(with event: NSEvent) {
        cancelHold()
        guard mouseStart != nil else { return }
        mouseStart = nil
        let end = item(at: convert(event.locationInWindow, from: nil), followShift: true)
        if dragged { finish(time: event.timestamp) }
        else if end === mouseItem {
            if let end { activate(end.item) }
            else { onBlank?() }
        }
    }
}
