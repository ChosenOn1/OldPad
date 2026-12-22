import AppKit

extension GridGeometry {
    func tile(_ slot: Int, large: Bool) -> CGRect {
        guard large, columns >= 2, rows >= 2 else { return tile(slot) }
        return tile(slot).union(tile(slot + columns + 1))
    }
}

// All coordinates are relative to the tile, with the same top-left origin
// for the AppKit children, the nine insertion targets and the drag image.
struct LargeFolderMetrics {
    let plate: CGRect
    let stride: CGSize
    let icon: CGFloat
    var radius: CGFloat { min(plate.width, plate.height) * 0.173 }

    init(geo: GridGeometry, slot: Int) {
        let tile = geo.tile(slot, large: true)
        let first = geo.center(slot)
        let last = geo.columns >= 2 && geo.rows >= 2 ? geo.center(slot + geo.columns + 1) : first
        let inset = (geo.icon * 0.40).rounded()
        plate = CGRect(x: first.x - inset - tile.minX, y: first.y - inset - tile.minY,
                       width: last.x - first.x + 2 * inset, height: last.y - first.y + 2 * inset)
        stride = CGSize(width: (plate.width * 0.30).rounded(), height: (plate.height * 0.303).rounded())
        icon = (min(stride.width, stride.height) * 1.01).rounded()
    }

    func frame(_ index: Int) -> CGRect {
        let x = plate.midX + CGFloat(index % 3 - 1) * stride.width
        let y = plate.midY + CGFloat(index / 3 - 1) * stride.height
        return CGRect(x: x - icon / 2, y: y - icon / 2, width: icon, height: icon)
    }

    func hit(_ point: CGPoint, count: Int) -> Int? {
        (0..<count).first { frame($0).insetBy(dx: icon * 0.09, dy: icon * 0.09).contains(point) }
    }

    // The centers are deliberately inert. Either side of an icon gives a
    // precise gap; unused cells and remaining background append at the end.
    func insertion(at point: CGPoint, count: Int, preview: GridReorder? = nil) -> Int? {
        guard plate.contains(point) else { return nil }
        func covers(_ box: CGRect) -> Bool {
            abs(point.x - box.midX) <= stride.width * 0.55 && abs(point.y - box.midY) <= stride.height * 0.49
        }
        if let preview, covers(frame(preview.destination)) { return preview.gap }
        for i in 0..<count where i != preview?.source {
            let box = frame(preview?.position(of: i) ?? i)
            guard covers(box) else { continue }
            let delta = point.x - box.midX
            if abs(delta) < icon * 0.25 && abs(point.y - box.midY) < icon * 0.40 { return nil }
            return i + (delta > 0 ? 1 : 0)
        }
        return count
    }

    // Render only the glass at rest. A whole-group drag composites the same
    // geometry with the current bitmaps, without grabbing the desktop.
    func artwork(members: [CGImage?] = []) -> CGImage? {
        let width = Int(plate.width * 2), height = Int(plate.height * 2)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: 2, y: 2)
        let bounds = CGRect(origin: .zero, size: plate.size)
        let shape = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius,
                           cornerHeight: radius, transform: nil)
        func white(_ alpha: CGFloat) -> CGColor { CGColor(gray: 1, alpha: alpha) }
        func wash(_ colors: [CGColor], stops: [CGFloat], vertical: Bool = false) {
            guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            colors: colors as CFArray, locations: stops) else { return }
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: bounds.height),
                                   end: CGPoint(x: vertical ? 0 : bounds.width, y: 0), options: [])
        }
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        ctx.setFillColor(white(0.155))
        ctx.fill(bounds)
        wash([CGColor(red: 0.79, green: 0.88, blue: 1, alpha: 0.215), white(0.112),
              CGColor(red: 1, green: 0.84, blue: 0.82, alpha: 0.18)], stops: [0, 0.63, 1])
        wash([white(0.28), white(0.08), white(0.013), white(0), white(0.07)],
             stops: [0, 0.018, 0.19, 0.91, 1], vertical: true)
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.setLineWidth(1)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        wash([white(0.82), white(0.31), white(0.12), white(0.45)], stops: [0, 0.3, 0.65, 1])
        ctx.restoreGState()
        ctx.interpolationQuality = .high
        for (i, bitmap) in members.enumerated() {
            let rect = frame(i)
            if let bitmap {
                ctx.draw(bitmap, in: CGRect(x: rect.minX - plate.minX, y: plate.maxY - rect.maxY,
                                            width: rect.width, height: rect.height))
            }
        }
        return ctx.makeImage()
    }
}
