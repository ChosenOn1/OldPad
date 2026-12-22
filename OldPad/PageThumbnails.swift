import AppKit
import QuartzCore

// A short-lived, non-interactive overlay. The original mouse press stays
// with FolderController, even while the pointer crosses multiple previews.
final class PageThumbnails: TopView {
    private unowned let surface: Surface
    private weak var icon: NSView?
    private let layout: GridPages
    private let step: CGFloat
    private let visibleCount: Int
    private let inset: CGFloat
    private var first: Int
    private var cards = [Int: PreviewCard]()
    private var openTask: DispatchWorkItem?
    private var closeTask: DispatchWorkItem?
    private var hoverTask: DispatchWorkItem?
    private var lastScroll: TimeInterval = -.infinity
    private var point = CGPoint.zero
    private var current: Int
    private var hovered: Target?
    private enum Target: Equatable {
        case page(Int)
        case scroll(Int)
    }
    var onPage: ((Int) -> Void)?

    init(surface: Surface, icon: NSView) {
        self.surface = surface
        self.icon = icon
        let grid = surface.deck
        layout = grid.layout
        current = grid.page
        let maxWidth = max(128, surface.bounds.width - 64)
        let stride = min(158, max(112, (grid.geo.size.width * 0.115).rounded()))
        step = min(stride, maxWidth - 64)
        let count = max(1, min(grid.pageCount, Int((maxWidth - 64) / step)))
        visibleCount = count
        first = max(0, min(grid.pageCount - count, grid.page - count / 2))
        inset = count < grid.pageCount ? 32 : 9
        let width = step * CGFloat(count) + 2 * inset
        let height = min(144, step * 0.74 + 25)
        let bottom = surface.pageDotsFrame.minY - 4
        super.init(frame: CGRect(x: (surface.bounds.midX - width / 2).rounded(), y: bottom - height,
                                 width: width, height: height))
        wantsLayer = true
        layer?.cornerRadius = 19
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.23).cgColor
        layer?.backgroundColor = NSColor(white: 0.10, alpha: 0.94).cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 9
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        cards.removeAll()
        let grid = surface.deck
        var ready = GridArtwork()
        grid.collectArtwork(into: &ready)
        for page in first..<(first + visibleCount) {
            let frame = CGRect(x: inset + CGFloat(page - first) * step + 3, y: 10,
                               width: step - 6, height: bounds.height - 20)
            let card = PreviewCard(frame: frame, page: page, layout: layout,
                                   geo: grid.geo, icons: surface.icons, artwork: ready)
            cards[page] = card
            addSubview(card)
        }
        if first > 0 { arrow("chevron.left", x: 6) }
        if first + visibleCount < grid.pageCount { arrow("chevron.right", x: bounds.width - 26) }
        refreshBorders()
    }

    private func arrow(_ symbol: String, x: CGFloat) {
        let view = NSImageView(frame: CGRect(x: x, y: bounds.midY - 10, width: 20, height: 20))
        view.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        view.contentTintColor = .white
        addSubview(view)
    }

    private func refreshBorders() {
        for (page, card) in cards {
            card.mark(current: page == current, hovered: hovered == .page(page))
        }
    }

    private func target(at point: CGPoint) -> Target? {
        guard superview != nil, frame.contains(point) else { return nil }
        let local = convert(point, from: surface)
        if local.x < inset, first > 0 { return .scroll(-1) }
        if local.x > bounds.width - inset, first + visibleCount < layout.ranges.count { return .scroll(1) }
        return cards.first { $0.value.frame.contains(local) }.map { .page($0.key) }
    }

    func page(at point: CGPoint) -> Int? {
        if case .page(let page) = target(at: point) { return page }
        return nil
    }

    // The gap between the dots and the cards belongs to the overlay too.
    // A downward exit releases the Dock immediately, even during a page turn.
    func track(_ point: CGPoint) -> Bool {
        self.point = point
        let dots = surface.pageDotsFrame
        if superview == nil {
            guard dots.contains(point) else {
                openTask?.cancel()
                openTask = nil
                return false
            }
            if openTask == nil {
                let task = DispatchWorkItem { [weak self] in
                    guard let self, let icon, icon.superview === surface, surface.organizer.dragging,
                          surface.pageDotsFrame.contains(self.point), surface.window?.ignoresMouseEvents == false else { return }
                    openTask = nil
                    current = surface.deck.page
                    first = max(0, min(layout.ranges.count - visibleCount, current - visibleCount / 2))
                    surface.addSubview(self, positioned: .below, relativeTo: icon)
                    rebuild()
                    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        let fade = CABasicAnimation(keyPath: "opacity")
                        fade.fromValue = 0
                        fade.toValue = 1
                        fade.duration = 0.12
                        layer?.add(fade, forKey: "reveal")
                    }
                }
                openTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: task)
            }
            return true
        }
        if point.y >= dots.maxY {
            dismiss()
            return false
        }
        guard frame.union(dots).contains(point) else {
            setHover(nil)
            if closeTask == nil {
                let task = DispatchWorkItem { [weak self] in self?.dismiss() }
                closeTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: task)
            }
            return false
        }
        closeTask?.cancel()
        closeTask = nil
        setHover(target(at: point))
        return true
    }

    private func setHover(_ next: Target?) {
        guard next != hovered else { return }
        hoverTask?.cancel()
        hoverTask = nil
        hovered = next
        refreshBorders()
        guard let next, next != .page(current) else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self, hovered == next, target(at: point) == next,
                  surface.window?.ignoresMouseEvents == false else { return }
            hoverTask = nil
            switch next {
            case .page(let page):
                current = page
                refreshBorders()
                onPage?(page)
            case .scroll(let direction):
                shift(direction)
            }
        }
        hoverTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: task)
    }

    func scroll(_ event: NSEvent) {
        guard superview != nil, event.momentumPhase.isEmpty, event.timestamp - lastScroll > 0.12 else { return }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        guard abs(delta) > 0.01 else { return }
        lastScroll = event.timestamp
        shift(delta < 0 ? 1 : -1)
    }

    private func shift(_ direction: Int) {
        let start = max(0, min(layout.ranges.count - visibleCount, first + direction))
        guard start != first else { return }
        setHover(nil)
        first = start
        rebuild()
        setHover(target(at: point))
    }

    func dismiss() {
        openTask?.cancel()
        openTask = nil
        closeTask?.cancel()
        closeTask = nil
        setHover(nil)
        removeFromSuperview()
        subviews.forEach { $0.removeFromSuperview() }
        cards.removeAll()
    }
}

// Keep only small bitmaps for the visible cards. No extra PageDeck, texture,
// or full-size tile tree is created for pages outside the three-page cache.
private final class PreviewCard: TopView {
    private var iconsBySlot = [Int: CGImage]()
    private var largeSlots = Set<Int>()
    private let geo: GridGeometry

    init(frame: CGRect, page: Int, layout: GridPages, geo: GridGeometry,
         icons: IconBank, artwork: GridArtwork) {
        self.geo = geo
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        let label = NSTextField(labelWithString: "第 \(page + 1) 页")
        label.frame = CGRect(x: 0, y: bounds.height - 20, width: bounds.width, height: 16)
        label.alignment = .center
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        addSubview(label)
        for index in layout.range(on: page) {
            let item = layout.items[index], slot = layout.slots[index]
            if item.isLarge && layout.shape.largeLimit > 0 { largeSlots.insert(slot) }
            let receive: (CGImage) -> Void = { [weak self] image in
                guard let self, let ctx = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 40, height: 40))
                iconsBySlot[slot] = ctx.makeImage()
                needsDisplay = true
            }
            if item.isLarge, let group = item.folder {
                let metrics = LargeFolderMetrics(geo: geo, slot: slot)
                var parts = [CGImage?](repeating: nil, count: group.apps.count)
                var remaining = parts.count
                for (i, app) in group.apps.enumerated() {
                    let ready: (CGImage) -> Void = { [weak self] bitmap in
                        guard self != nil else { return }
                        parts[i] = bitmap
                        remaining -= 1
                        if remaining == 0, let composite = metrics.artwork(members: parts) { receive(composite) }
                    }
                    if let bitmap = artwork[.app(app.url)] { ready(bitmap) }
                    else { icons.request(app.url, priority: false, completion: ready) }
                }
            } else if let image = artwork[GridIconKey(item)] { receive(image) }
            else if let app = item.app { icons.request(app.url, priority: false, completion: receive) }
            else if let folder = item.folder {
                FolderArtwork.request(folder, icons: icons, priority: false, reusing: artwork, ready: receive)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func mark(current: Bool, hovered: Bool) {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(hovered ? 0.24 : (current ? 0.15 : 0.065)).cgColor
        layer?.borderWidth = hovered || current ? 2 : 0
        layer?.borderColor = (hovered ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.78)).cgColor
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dx = (bounds.width - 16) / CGFloat(geo.columns)
        let dy = (bounds.height - 29) / CGFloat(geo.rows)
        let side = min(dx, dy)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        for (slot, icon) in iconsBySlot {
            let x = 8 + (CGFloat(slot % geo.columns) + 0.5) * dx
            let y = 7 + (CGFloat(slot / geo.columns) + 0.5) * dy
            if largeSlots.contains(slot) {
                let margin = side * 0.40
                ctx.draw(icon, in: CGRect(x: x - margin, y: bounds.height - y - dy - margin,
                                          width: dx + 2 * margin, height: dy + 2 * margin))
            } else {
                ctx.draw(icon, in: CGRect(x: x - side/2, y: bounds.height - y - side/2, width: side, height: side))
            }
        }
        ctx.restoreGState()
    }
}
