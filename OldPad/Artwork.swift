import AppKit
import ImageIO
import CoreImage

/// AppKit can replace a backing layer when a view joins a new window.
/// Keep the bitmap with the view so a cache hit before attachment is safe.
final class BitmapView: NSView {
    var bitmap: CGImage? { didSet { needsDisplay = true } }
    var fill = false
    override var wantsUpdateLayer: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A replacement folder is populated off-window. Install its ready
        // images on the final layers before the first animation frame.
        if window != nil, bitmap != nil { applyBitmap() }
    }

    override func updateLayer() { applyBitmap() }

    private func applyBitmap() {
        layer?.contentsGravity = fill ? .resizeAspectFill : .resizeAspect
        layer?.contents = bitmap
    }
}

/// Keep a bounded cache while browsing and during a quick close/reopen.
/// The high-resolution originals stay inside a serial worker autorelease pool.
@MainActor
final class IconBank {
    private let cache = NSCache<NSURL, CGImage>()
    private let queue = OperationQueue()
    private var pending: [URL: [(CGImage) -> Void]] = [:]
    private var generation = 0

    init() {
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 72
    }

    func stop(clear: Bool = false) {
        generation &+= 1
        queue.cancelAllOperations()
        pending.removeAll(keepingCapacity: true)
        if clear { cache.removeAllObjects() }
    }

    func discardAfterDismissal() {
        // PageDeck.display starts a new generation before requesting any icons.
        // A timer from an earlier dismissal must never evict the reopened grid.
        let stamp = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, generation == stamp else { return }
            cache.removeAllObjects()
        }
    }

    func request(_ url: URL, priority: Bool, completion: @escaping (CGImage) -> Void) {
        if let image = cache.object(forKey: url as NSURL) {
            completion(image)
            return
        }
        if pending[url] != nil {
            pending[url]?.append(completion)
            return
        }
        pending[url] = [completion]
        let stamp = generation
        let task = BlockOperation { [weak self] in
            let image = autoreleasepool { Self.bitmap(for: url) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == stamp else { return }
                let handlers = self.pending.removeValue(forKey: url)
                guard let image else { return }
                self.cache.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
                handlers?.forEach { $0(image) }
            }
        }
        task.queuePriority = priority ? .veryHigh : .normal
        queue.addOperation(task)
    }

    nonisolated private static func bitmap(for url: URL) -> CGImage? {
        let image = NSWorkspace.shared.icon(forFile: url.path)
        let n = 224
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ctx.interpolationQuality = .high
        image.draw(in: CGRect(x: 0, y: 0, width: n, height: n), from: .zero, operation: .copy, fraction: 1)
        return ctx.makeImage()
    }
}

enum Wallpaper {
    /// Reduce before blurring. The low resolution result is all we keep.
    static func load(_ url: URL?) -> CGImage? {
        guard let url, url.isFileURL,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 480,
                  kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        let image = CIImage(cgImage: thumb)
        let soft = image.clampedToExtent().applyingGaussianBlur(sigma: 13).cropped(to: image.extent)
        let ci = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        return ci.createCGImage(soft, from: image.extent)
    }

    /// A static, subdued dusk palette when the system supplies a streaming wallpaper.
    static func dusk() -> CGImage {
        let width = 256, height = 164
        let stops: [[(Double,Double,Double)]] = [
            [(124,104,96),(86,88,107),(50,74,103),(42,66,101)],
            [(158,110,65),(120,84,71),(80,73,74),(110,55,40)],
            [(58,57,68),(58,59,70),(48,53,64),(78,59,60)],
            [(34,37,49),(68,60,63),(96,77,71),(42,50,64)]
        ]
        var pixels = [UInt8](repeating: 255, count: width*height*4)
        for y in 0..<height {
            for x in 0..<width {
                let u = Double(x)/Double(width), v = Double(y)/Double(height)
                let a = u * 3, b = min(2.999, max(0, (v + 0.047*sin(6*u + 3*v))*3))
                let col = Int(a), row = Int(b)
                let f = a - floor(a), g = b - floor(b)
                let p = f*f*(3-2*f), q = g*g*(3-2*g)
                func mix(_ i: Int, _ j: Int, _ weight: Double) -> [Double] {
                    let l = stops[i][j], r = stops[i][j+1]
                    return [l.0 + weight*(r.0-l.0), l.1 + weight*(r.1-l.1), l.2 + weight*(r.2-l.2)]
                }
                let l = mix(row, col, p), r = mix(row+1, col, p)
                for channel in 0...2 {
                    pixels[4*(y*width+x)+channel] = UInt8(l[channel] + q*(r[channel]-l[channel]))
                }
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}
