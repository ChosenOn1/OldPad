import AppKit
import CoreText
import QuartzCore

/// The icon's visible top centre is (0, 0), with positive y down. All motion
/// belongs to the returned layer tree. No view, timer or display link is kept.
@MainActor
enum IconEffects {
    static func make(_ effect: IconEgg, at anchor: CGPoint, scale: CGFloat, backingScale: CGFloat) -> CALayer {
        let root = CALayer()
        let bounds = effect == .kitten ? CGRect(x: -48, y: -60, width: 96, height: 74)
                                      : CGRect(x: 16, y: -82, width: 100, height: 108)
        root.bounds = bounds
        root.position = CGPoint(x: anchor.x + bounds.midX * scale, y: anchor.y + bounds.midY * scale)
        root.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        let animate = !ProcessInfo.processInfo.isLowPowerModeEnabled
                   && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let resolution = max(1, ceil(scale * backingScale))
        switch effect {
        case .nap: slumber(root, resolution: resolution, animate: animate)
        case .kitten: kitten(root, resolution: resolution, animate: animate)
        }
        return root
    }

    // Rasterize just the moving pieces once at the target screen's pixel density.
    private static func artwork(_ w: Int, _ h: Int, _ resolution: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        let width = w * Int(resolution), height = h * Int(resolution)
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: effectRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        c.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
        c.scaleBy(x: resolution, y: -resolution)
        draw(c)
        return c.makeImage()
    }

    private static func piece(_ image: CGImage?, in parent: CALayer, at center: CGPoint, _ resolution: CGFloat) -> CALayer {
        let layer = CALayer()
        if let image {
            layer.contents = image
            layer.contentsScale = resolution
            layer.bounds.size = CGSize(width: CGFloat(image.width) / resolution, height: CGFloat(image.height) / resolution)
        }
        layer.position = center
        parent.addSublayer(layer)
        return layer
    }

    // The placement test and the animated letters follow the same path.
    static func drift(_ t: CGFloat) -> CGPoint {
        CGPoint(x: 39 + 53 * t + 2.6 * sin(4.1 * t + 0.7), y: 9 - 67 * t + 2 * sin(6.3 * t + 0.2))
    }

    private static func slumber(_ root: CALayer, resolution: CGFloat, animate: Bool) {
        let letter = artwork(52, 52, resolution) { c in
            let font = NSFont.systemFont(ofSize: 24, weight: .semibold)
            let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 24) }
            let text = NSAttributedString(string: "Z", attributes: [.font: rounded ?? font,
                                                                   .foregroundColor: NSColor(cgColor: ink(0xf3f8ff))!])
            let line = CTLineCreateWithAttributedString(text)
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            c.setShadow(offset: CGSize(width: 0, height: -resolution), blur: resolution * 1.25, color: ink(0x273457, 0.30))
            c.scaleBy(x: 1, y: -1)
            c.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
            CTLineDraw(line, c)
        }
        func transform(_ t: CGFloat) -> CATransform3D {
            let size = (12.7 + 11.2 * t) / 24
            let tilt = -0.12 + 0.16 * sin(5.8 * t + 0.9)
            return CATransform3DScale(CATransform3DMakeRotation(tilt, 0, 0, 1), size, size, 1)
        }

        // Offset three copies of the same arc by a third of the cycle. Start
        // with a visible trio even for short openings and reduced motion.
        let samples = (0...18).map { CGFloat($0) / 18 }
        let move = CAKeyframeAnimation(keyPath: "position")
        move.values = samples.map { NSValue(point: drift($0)) }
        let grow = CAKeyframeAnimation(keyPath: "transform")
        grow.values = samples.map { NSValue(caTransform3D: transform($0)) }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.14, 0.82, 1]
        let flight = CAAnimationGroup()
        flight.duration = 2.88
        flight.repeatCount = .infinity
        for part in [move, grow, fade] { part.duration = flight.duration }
        flight.animations = [move, grow, fade]
        for i in 0..<3 {
            let phase = (CGFloat(i) + 0.5) / 3
            let z = piece(letter, in: root, at: drift(phase), resolution)
            z.transform = transform(phase)
            if animate {
                flight.timeOffset = phase * flight.duration
                z.add(flight, forKey: "drift")
            }
        }
    }

    // Seconds from first appearance. One-shot tracks settle into model
    // values. The longer repeating tracks leave quiet intervals between looks.
    private static func track(_ layer: CALayer, _ key: String, _ frames: [(Double, CGFloat)], loop: Bool = true) {
        guard let duration = frames.last?.0 else { return }
        let motion = CAKeyframeAnimation(keyPath: key)
        motion.duration = duration
        motion.keyTimes = frames.map { NSNumber(value: $0.0 / duration) }
        motion.values = frames.map { $0.1 }
        motion.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: frames.count - 1)
        if loop { motion.repeatCount = .infinity }
        layer.add(motion, forKey: key)
    }

    private static func kitten(_ root: CALayer, resolution: CGFloat, animate: Bool) {
        // Clip the face at the top edge of the app. Only the paws sit in front.
        let edge = CALayer()
        edge.frame = CGRect(x: -48, y: -60, width: 96, height: 60)
        edge.masksToBounds = true
        root.addSublayer(edge)
        let face = artwork(96, 88, resolution) { Tabby($0).head() }
        let head = piece(face, in: edge, at: CGPoint(x: 48, y: 46.3), resolution)
        if animate {
            track(head, "position.y", [(0, 106), (0.05, 106), (0.63, 46.3)], loop: false)
            track(head, "position.x", [(0, 48), (0.76, 48), (1.08, 45.6), (1.53, 45.6), (1.84, 48.5),
                                       (2.12, 48.5), (2.42, 50.4), (2.84, 50.4), (3.14, 48), (8, 48)])
            track(head, "transform.rotation.z", [(0, 0), (0.76, 0), (1.08, -0.058), (1.53, -0.058),
                                                 (1.84, 0.012), (2.12, 0.012), (2.42, 0.058),
                                                 (2.84, 0.058), (3.14, 0), (8, 0)])
        }
        let white = artwork(20, 20, resolution) { Tabby($0).milk(catOval(0, 0.5, 8.4, 8.6)) }
        let iris = artwork(16, 16, resolution) { Tabby($0).iris() }
        let toe = artwork(30, 28, resolution) { Tabby($0).paw() }
        for side: CGFloat in [-1, 1] {
            let eye = piece(white, in: head, at: CGPoint(x: 48 + side * 13.5, y: 44.8), resolution)
            let pupil = piece(iris, in: eye, at: CGPoint(x: 10, y: 10), resolution)
            let paw = piece(toe, in: root, at: CGPoint(x: 21.5 * side, y: 0.9), resolution)
            if animate {
                let delay = side < 0 ? 0.22 : 0.29
                track(paw, "transform.scale", [(0, 0.001), (delay, 0.001), (delay + 0.25, 1)], loop: false)
                track(eye, "transform.scale.y", [(0, 1), (1.29, 1), (1.36, 0.001), (1.45, 1),
                                                (4.65, 1), (4.72, 0.001), (4.83, 1), (7, 1)])
                track(pupil, "position.x", [(0, 10), (0.70, 10), (0.89, 8.45), (1.43, 8.45), (1.71, 10.4),
                                            (2.02, 10.4), (2.15, 11.5), (2.75, 11.5), (2.97, 10), (8, 10)])
            }
        }
    }
}

private let effectRGB = CGColorSpace(name: CGColorSpace.sRGB)!
private func ink(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: effectRGB, components: [CGFloat(hex >> 16) / 255, CGFloat((hex >> 8) & 255) / 255,
                                               CGFloat(hex & 255) / 255, alpha])!
}

private func ptCat(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
private func catOval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - w, y: y - h, width: 2 * w, height: 2 * h), transform: nil)
}

// A start point followed by cubic segments (control 1, control 2, end).
private func catShape(_ a: [CGFloat]) -> CGPath {
    let p = CGMutablePath()
    p.move(to: ptCat(a[0], a[1]))
    for i in stride(from: 2, to: a.count, by: 6) {
        p.addCurve(to: ptCat(a[i + 4], a[i + 5]), control1: ptCat(a[i], a[i + 1]), control2: ptCat(a[i + 2], a[i + 3]))
    }
    return p
}

private struct Tabby {
    let g: CGContext
    init(_ g: CGContext) {
        self.g = g
        g.setLineCap(.round)
        g.setLineJoin(.round)
    }
    func draw(_ p: CGPath, _ color: UInt32, _ opacity: CGFloat = 1) {
        g.addPath(p)
    g.setFillColor(ink(color, opacity))
    g.fillPath()
    }
    func line(_ p: CGPath, _ color: UInt32, _ w: CGFloat, _ opacity: CGFloat = 1) {
        g.addPath(p)
    g.setStrokeColor(ink(color, opacity))
    g.setLineWidth(w)
    g.strokePath()
    }
    func glaze(_ p: CGPath, _ highlights: UInt32, _ mid: UInt32, _ base: UInt32) {
        g.saveGState()
        let r = p.boundingBoxOfPath
        g.addPath(p)
    g.clip()
        let grad = CGGradient(
            colorsSpace: effectRGB, colors: [ink(highlights), ink(mid), ink(base)] as CFArray, locations: [0, 0.64, 1])!
        g.drawLinearGradient(
            grad, start: ptCat(r.midX - r.width * 0.11, r.minY), end: ptCat(r.midX + r.width * 0.11, r.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }
    func fur(_ p: CGPath) {
        glaze(p, 0xffcd75, 0xf69744, 0xcc5e27)
        line(p, 0xffeba7, 0.8, 0.68)
    }
    func milk(_ p: CGPath) { glaze(p, 0xfffdef, 0xffefd8, 0xfbc79a) }
    func cast(_ p: CGPath) {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: ink(0x2a1516, 0.37))
        draw(p, 0x9c4622)
        g.restoreGState()
    }
    func iris() {
        glaze(catOval(0, 0, 6.9, 7.6), 0x281412, 0x65321a, 0xdb8635)
        draw(catOval(0, -0.6, 5.3, 6.1), 0x241519)
        draw(catOval(-2, -3.4, 2.1, 2.1), 0xffffff)
        draw(catOval(2.7, 1.7, 0.92, 0.92), 0xfff0bd)
    }

    func paw() {
        g.scaleBy(x: 0.89, y: 0.89)
        let p = catShape([
            -10, 3, -11, -4, -6, -10, 0, -10, 6, -10, 11, -4, 10, 3,
            10, 11, 4, 10, 3, 9, 1, 11, -2, 11, -4, 9, -9, 11, -10, 7, -10, 3,
        ])
        cast(p)
    milk(p)
        for x: CGFloat in [-3.5, 3.5] {
            line(catShape([x, 9, x - 0.6, 7, x - 0.75, 5, x, 4]), 0xc58568, 0.9, 0.78)
        }
    }

    func head() {
        for side: CGFloat in [-1, 1] {
            g.saveGState()
    g.scaleBy(x: side, y: 1)
            g.translateBy(x: 20, y: -14)
            g.rotate(by: 0.058)
            let e = catShape([-13, -4, -10, -11, 6, -26, 11, -23, 15, -20, 14, 1, 9, 11])
            fur(e)
            glaze(catShape([-6, -5, -3, -10, 5, -20, 9, -19, 12, -18, 10, -4, 7, 3]), 0xffada0, 0xe06b57, 0xad5037)
            draw(catShape([4, -4, 7, -6, 8, -9, 8, -11, 6, -8, 4, -8, 1, -8]), 0xffefd6)
            g.restoreGState()
        }
        let base = catShape([
            0, -26, 19, -26, 31, -15, 33, -1, 39, 16, 19, 26, 0, 26, -19, 26, -39, 16, -33, -1, -31, -15, -19, -26, 0, -26,
        ])
        cast(base)
    fur(base)
        g.saveGState()
    g.addPath(base)
    g.clip()
        draw(catShape([-3.6, -27, -3, -10, 0, -4, 3.6, -27]), 0xb84b19, 0.76)
        for s: CGFloat in [-1, 1] {
            g.saveGState()
    g.scaleBy(x: s, y: 1)
            draw(catShape([7, -27, 6, -8, 9, -9, 14, -27]), 0xc25121, 0.7)
            draw(catShape([35, -9, 24, -7, 24, -2, 36, -3]), 0xb9491a, 0.82)
            draw(catShape([36, -1, 25, 0, 24, 4, 36, 5]), 0xb9491a, 0.82)
            g.restoreGState()
        }
        let mask = catShape([
            -36, 5, -31, 11, -19, 12, -12, 8, -4, 5, -5, -5, 0, -5,
            5, -5, 4, 5, 12, 8, 19, 12, 31, 11, 36, 5, 36, 41, -36, 41, -36, 5,
        ])
        milk(mask)
        g.restoreGState()
        for s: CGFloat in [-1, 1] {
            g.saveGState()
    g.scaleBy(x: s, y: 1)
            draw(catOval(23, 8.5, 5.2, 2.8), 0xff8074, 0.62)
            line(catShape([23, 10, 30, 8.5, 36, 8, 41, 9]), 0xfff2d0, 1.15, 0.93)
            line(catShape([23, 13, 29, 13, 35, 15, 39, 17]), 0xfff2d0, 1.15, 0.9)
            draw(catShape([10, -10, 13, -14, 18, -13, 18, -11, 17, -10, 13, -10, 10, -10]), 0xffe2a3)
            // The closed lid is only visible while its overlaid eye blinks.
            line(catShape([7, 1, 10, 6, 16, 6, 20, 1]), 0x522717, 2.25)
            g.restoreGState()
        }
        line(catShape([-5, 11, -4, 13, -1, 13, 0, 10, 1, 13, 4, 13, 5, 11]), 0x8b4834, 1.15)
        line(catShape([0, 9, 0, 9, 0, 10, 0, 10]), 0x8b4834, 1)
        glaze(
            catShape([-3, 6.5, -3, 5, 3, 5, 3, 6.5, 2.7, 8, 1, 9.6, 0, 9.6, -1, 9.6, -2.7, 8, -3, 6.5]), 0xff8a86, 0xc9594d,
            0x8e3a34)
    }
}
