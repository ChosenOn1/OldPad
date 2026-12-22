import AppKit
import Metal
import QuartzCore

/// A page owns its snapshot, so eviction, search and dismissal also retire
/// the texture. Only the grid rectangle is stored. No wallpaper or controls.
@MainActor
final class MetalPageImage {
    let texture: MTLTexture
    let rect: CGRect
    let scale: CGFloat
    private var context: CGContext?
    private var next = 0
    var ready: Bool { context == nil }

    init?(device: MTLDevice, geo: GridGeometry, scale: CGFloat) {
        self.scale = scale
        rect = geo.tile(0).union(geo.tile(geo.capacity - 1)).insetBy(dx: -3, dy: -3)
            .intersection(CGRect(origin: .zero, size: geo.size))
        let w = Int(rect.width * scale), h = Int(rect.height * scale)
        guard w > 0, h > 0, w * h <= 10_000_000 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                            width: w, height: h, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        let alignment = max(64, device.minimumLinearTextureAlignment(for: desc.pixelFormat))
        let stride = (w * 4 + alignment - 1) / alignment * alignment
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let buffer = device.makeBuffer(length: h * stride, options: .storageModeShared),
              let image = buffer.makeTexture(descriptor: desc, offset: 0, bytesPerRow: stride),
              let ctx = CGContext(data: buffer.contents(), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: format) else { return nil }
        texture = image
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        // AppKit tile frames are top-down. Flip around the entire cropped
        // bitmap once, including the positions of the rows.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        context = ctx
    }

    /// Work in bounded main-thread slices. Render the actual tiles so text
    /// truncation, scale and shadows match, independent of the page offset.
    func prepare(_ tiles: [Tile]) -> Bool {
        guard let context else { return true }
        let deadline = CACurrentMediaTime() + 0.002
        repeat {
            let tile = tiles[next]
            tile.layoutSubtreeIfNeeded()
            tile.displayIfNeeded()
            guard let layer = tile.layer else { return false }
            context.saveGState()
            context.translateBy(x: tile.frame.minX, y: tile.frame.minY)
            if layer.isGeometryFlipped {
                context.translateBy(x: 0, y: tile.bounds.height)
                context.scaleBy(x: 1, y: -1)
            }
            layer.render(in: context)
            context.restoreGState()
            next += 1
        } while next < tiles.count && CACurrentMediaTime() < deadline
        if next == tiles.count {
            context.flush()
            #if OLDPAD_QA
            if CommandLine.arguments.contains("--check-textures") {
                checkTexture(tiles, context: context)
            }
            #endif
            self.context = nil
        }
        return true
    }

}

private final class PagingOverlay: NSView {
    override func makeBackingLayer() -> CALayer { CAMetalLayer() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The display link is bound to the actual window before the first gesture.
/// Reuse it across adjacent swipes. It is paused whenever the grid is still.
@MainActor
final class MetalPageSurface {
    private let queue: MTLCommandQueue
    private let overlay: PagingOverlay
    private let cover = CALayer()
    let link: CAMetalDisplayLink
    let width: Int
    let inset: Int
    let scale: CGFloat

    init?(deck: PageDeck, image: MetalPageImage, queue: MTLCommandQueue, hz: Float) {
        self.queue = queue
        guard let parent = deck.superview else { return nil }
        scale = image.scale
        width = Int((deck.bounds.width * scale).rounded())
        inset = Int(image.rect.minX * scale)
        let frame = CGRect(x: deck.frame.minX, y: deck.frame.minY + image.rect.minY,
                           width: deck.bounds.width, height: image.rect.height)
        let view = PagingOverlay(frame: frame)
        view.wantsLayer = true
        guard let layer = view.layer as? CAMetalLayer else { return nil }
        overlay = view
        // A fully hidden surface can stop receiving drawables. While the
        // native grid owns the screen, expose only the clear top padding.
        cover.anchorPoint = .zero
        cover.bounds = CGRect(x: 0, y: 0, width: frame.width, height: 1 / scale)
        cover.backgroundColor = NSColor.black.cgColor
        layer.mask = cover
        layer.device = image.texture.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.framebufferOnly = false
        layer.displaySyncEnabled = true
        layer.presentsWithTransaction = false
        layer.contentsScale = scale
        layer.drawableSize = CGSize(width: width, height: image.texture.height)
        link = CAMetalDisplayLink(metalLayer: layer)
        parent.addSubview(view, positioned: .above, relativeTo: deck)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
        link.preferredFrameLatency = 1
        link.isPaused = true
        link.add(to: .main, forMode: .common)
    }

    func start(_ driver: MetalPageDriver) {
        link.delegate = driver
        link.isPaused = false
    }

    func setVisible(_ visible: Bool) {
        // Change bounds alongside the native pages' opacity. Removing a
        // mask immediately can expose the moving grid a refresh too early.
        if !visible { overlay.layer?.mask = cover }
        cover.bounds.size.height = visible ? overlay.bounds.height : 1 / scale
    }

    func removeExpandedMask() {
        guard overlay.layer?.mask != nil,
              cover.presentation()?.bounds.height == overlay.bounds.height else { return }
        // Once the handoff has reached the presentation tree there is no
        // reason to composite a full-screen mask on every subsequent frame.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.layer?.mask = nil
        CATransaction.commit()
    }

    func pause() {
        link.isPaused = true
        link.delegate = nil
    }

    func clearedBuffer(for output: MTLTexture) -> MTLCommandBuffer? {
        guard let buffer = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = output
        color.loadAction = .clear
        color.clearColor = MTLClearColorMake(0, 0, 0, 0)
        color.storeAction = .store
        guard let clear = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        clear.endEncoding()
        return buffer
    }

    func discard() {
        link.delegate = nil
        link.invalidate()
        overlay.removeFromSuperview()
        (overlay.layer as? CAMetalLayer)?.device = nil
    }
}

/// Give each gesture its own presentation callbacks. A late notification
/// cannot change a new gesture's hit testing or finish a newer animation.
@MainActor
final class MetalPageDriver: NSObject, @MainActor CAMetalDisplayLinkDelegate {
    private let surface: MetalPageSurface
    private var link: CAMetalDisplayLink { surface.link }
    private var width: Int { surface.width }
    private let images: [Int: MetalPageImage]
    private var samples: PageSamples
    private var lastInput = CACurrentMediaTime()
    private var snap: (time: Double, from: CGFloat, end: CGFloat, curve: PageSnap)?
    private var presentedTime = 0.0
    private(set) var submitted = false
    private(set) var visible: CGFloat
    private weak var deck: PageDeck?

    init(deck: PageDeck, surface: MetalPageSurface,
         images: [Int: MetalPageImage], start: CGFloat) {
        self.deck = deck
        self.surface = surface
        self.images = images
        visible = start
        samples = PageSamples(start, at: lastInput)
        super.init()
        #if OLDPAD_QA
        if CommandLine.arguments.contains("--check-textures"), images[0] != nil, images[1] != nil {
            checkBlit(images: images, width: width, encode: command)
        }
        #endif
        surface.start(self)
        // An occluded or disconnected screen may not deliver a first frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.presentedTime == 0 else { return }
            self.deck?.finishMetal(self)
        }
    }

    func stop() {
        deck = nil
        surface.pause()
    }

    func covers(from: CGFloat, to: CGFloat, lastPage: Int) -> Bool {
        let lower = max(0, Int(floor(min(from, to))))
        let upper = min(lastPage, Int(ceil(max(from, to))))
        return lower <= upper && (lower...upper).allSatisfy { images[$0] != nil }
    }

    func drag(to position: CGFloat) {
        lastInput = CACurrentMediaTime()
        if !submitted { visible = position }
        samples.append(position, at: lastInput)
        link.isPaused = false
    }

    func release(to end: CGFloat, velocity: CGFloat?) {
        let now = CACurrentMediaTime()
        let start = samples.position(at: now)
        let curve = PageSnap(distance: end - start, velocity: velocity)
        snap = (now, start, end, curve)
        link.isPaused = false
        DispatchQueue.main.asyncAfter(deadline: .now() + curve.duration + 0.20) { [weak self] in
            guard let self else { return }
            self.deck?.finishMetal(self)
        }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        guard let deck, self.link === link else { return }
        let now = CACurrentMediaTime()
        let position: CGFloat
        let final: Bool
        if !submitted {
            #if OLDPAD_QA
            deck.traceMetal("first drawable")
            #endif
            // Match the last native position exactly on handoff.
            position = visible
            samples = PageSamples(visible, at: now)
            submitted = true
            final = false
        } else if let snap {
            let t = snap.curve.progress(at: now - snap.time)
            position = snap.from + (snap.end - snap.from) * t
            final = t >= 1
        } else {
            position = samples.position(at: now)
            final = false
        }
        let x = Int((position * CGFloat(width)).rounded())
        let drawable = update.drawable
        guard let buffer = command(for: drawable.texture, offset: x) else {
            deck.finishMetal(self)
            return
        }
        let releasing = snap != nil
        drawable.addPresentedHandler { [weak self] display in
            let stamp = display.presentedTime
            guard stamp > 0 else { return }
            DispatchQueue.main.async { [weak self] in
                self?.presented(at: stamp, offset: x, releasing: releasing, final: final)
            }
        }
        buffer.present(drawable)
        buffer.commit()
        if final || (!releasing && now - lastInput > 0.08) { link.isPaused = true }
    }

    private func presented(at time: Double, offset: Int, releasing: Bool, final: Bool) {
        guard let deck, time > presentedTime else { return }
        visible = CGFloat(offset) / CGFloat(width)
        #if OLDPAD_QA
        deck.onMetalPresented?(time, visible, releasing)
        #endif
        if final {
            deck.finishMetal(self, completed: true)
        } else if presentedTime == 0 {
            deck.revealMetal(self)
        } else {
            surface.removeExpandedMask()
        }
        presentedTime = time
    }

    /// Pure translation of premultiplied BGRA pixels. Clearing the cropped
    /// drawable also covers outer-edge rubber banding and empty grid margins.
    private func command(for output: MTLTexture, offset: Int) -> MTLCommandBuffer? {
        guard output.width == width, output.height == images.values.first?.texture.height,
              let buffer = surface.clearedBuffer(for: output) else { return nil }
        guard let blit = buffer.makeBlitCommandEncoder() else { return nil }
        for (index, image) in images {
            let source = image.texture
            let x = index * width + surface.inset - offset
            let left = max(0, x)
            let right = min(width, x + source.width)
            guard right > left else { continue }
            blit.copy(from: source, sourceSlice: 0, sourceLevel: 0,
                      sourceOrigin: MTLOrigin(x: left - x, y: 0, z: 0),
                      sourceSize: MTLSize(width: right - left, height: source.height, depth: 1),
                      to: output, destinationSlice: 0, destinationLevel: 0,
                      destinationOrigin: MTLOrigin(x: left, y: 0, z: 0))
        }
        blit.endEncoding()
        return buffer
    }
}
