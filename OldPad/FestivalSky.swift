import AppKit
import QuartzCore

/// A transparent sibling behind the page deck. Only the render server moves
/// particles. The app does not redraw the wallpaper or poll a display link.
@MainActor
final class FestivalSky {
    let layer = CALayer()
    private let spring: Bool
    private let snow: Bool
    private let light: Bool
    private let duration: TimeInterval
    private let resolution: CGFloat
    private var started: CFTimeInterval?
    private var stopped = false
    private weak var fireworks: CALayer?
    private var expiry: DispatchWorkItem?

    init(size: CGSize, scale: CGFloat, festival: Festival, duration: TimeInterval, light: Bool) {
        spring = festival == .springFestival
        snow = spring || festival == .christmas
        self.light = light
        self.duration = duration
        resolution = max(1, ceil(scale))
        layer.frame = CGRect(origin: .zero, size: size)
        layer.masksToBounds = true
    }

    func start() {
        guard !stopped, started == nil else { return }
        let now = CACurrentMediaTime()
        started = now
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion &&
                       !ProcessInfo.processInfo.isLowPowerModeEnabled
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Even if an early search already hid the sky, schedule in real
        // time first. Otherwise convertTime would read a paused zero clock.
        layer.speed = 1
        defer {
            if layer.isHidden { layer.speed = 0 }
            CATransaction.commit()
        }
        if snow { addSnow(animated: animated) }
        guard duration > 0 else { return }

        let group = CALayer()
        group.frame = layer.bounds
        layer.addSublayer(group)
        fireworks = group
        addBursts(to: group, at: group.convertTime(now, from: nil), animated: animated)
        let remove = DispatchWorkItem { [weak self] in self?.endFireworks() }
        expiry = remove
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, duration - (CACurrentMediaTime() - now)),
                                      execute: remove)
    }

    func setVisible(_ visible: Bool) {
        guard !stopped else { return }
        if fireworks != nil, let started, CACurrentMediaTime() - started >= duration { endFireworks() }
        guard layer.isHidden == visible else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Keep the original timeline. On reveal, expired shells stay gone
        // and the rest resume at their current age, never from frame zero.
        layer.isHidden = !visible
        layer.speed = visible ? 1 : 0
        CATransaction.commit()
    }

    private func endFireworks() {
        guard let fireworks else { return }
        expiry?.cancel()
        expiry = nil
        fireworks.removeFromSuperlayer()
        self.fireworks = nil
        if !snow { layer.removeFromSuperlayer() }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        expiry?.cancel()
        expiry = nil
        layer.removeFromSuperlayer()
        layer.sublayers = nil
    }

    // MARK: Snow

    private func addSnow(animated: Bool) {
        let bounds = layer.bounds
        let soft = sprite(24, 24) { c in
            Self.glow(c, at: CGPoint(x: 12, y: 12), radius: 12, color: CGColor(gray: 1, alpha: 1))
        }
        let crystal = sprite(18, 18) { c in
            c.translateBy(x: 9, y: 9)
            c.setStrokeColor(CGColor(gray: 1, alpha: 1))
            c.setLineWidth(1.2)
            c.setLineCap(.round)
            for _ in 0..<6 {
                c.move(to: .zero)
                c.addLine(to: CGPoint(x: 0, y: 8))
                c.move(to: CGPoint(x: -2, y: 6))
                c.addLine(to: CGPoint(x: 0, y: 4))
                c.addLine(to: CGPoint(x: 2, y: 6))
                c.strokePath()
                c.rotate(by: .pi / 3)
            }
        }
        let density = min(1.6, bounds.width * bounds.height / (1920 * 1080)) * (spring ? 0.7 : 1)
        guard animated else {
            for i in 0..<Int(128 * density) {
                let flake = CALayer()
                let size = i % 12 == 0 ? 10 : CGFloat.random(in: 2...8)
                flake.contents = i % 12 == 0 ? crystal : soft
                flake.bounds.size = CGSize(width: size, height: size)
                flake.position = CGPoint(x: .random(in: 0...bounds.width), y: .random(in: 0...bounds.height))
                flake.opacity = .random(in: 0.34...0.84)
                layer.addSublayer(flake)
            }
            return
        }
        let emitter = CAEmitterLayer()
        emitter.frame = bounds
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .volume
        emitter.seed = .random(in: 1...UInt32.max)
        // Particles are already in flight when the panel first appears.
        emitter.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - 8
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY - 180)
        emitter.emitterSize = CGSize(width: bounds.width + 240, height: bounds.height + 360)
        emitter.birthRate = Float(density)
        func stream(_ image: CGImage?, _ rate: Float, _ size: CGFloat, _ speed: CGFloat,
                    _ alpha: CGFloat) -> CAEmitterCell {
            let cell = CAEmitterCell()
            cell.contents = image
            cell.contentsScale = resolution
            cell.birthRate = rate
            cell.lifetime = 7
            cell.lifetimeRange = 1.6
            cell.emissionLongitude = .pi / 2 - 0.12
            cell.emissionRange = 0.56
            cell.velocity = speed
            cell.velocityRange = speed * 0.45
            cell.xAcceleration = -1.1
            cell.spinRange = 0.94
            cell.scale = size
            cell.scaleRange = size * 0.62
            cell.color = CGColor(red: 0.94, green: 0.98, blue: 1, alpha: alpha)
            cell.alphaSpeed = -Float(alpha) / 7
            return cell
        }
        emitter.emitterCells = [
            stream(soft, 47, 0.14, 20, 0.82), stream(soft, 30, 0.27, 32, 0.96),
            stream(soft, 12, 0.46, 44, 1), stream(crystal, 4, 0.72, 48, 0.92),
            stream(soft, 5, 0.95, 64, 0.47)
        ]
        layer.addSublayer(emitter)
    }

    // MARK: Fireworks

    private struct Ink {
        let streak: CGImage?
        let halo: CGImage?
    }

    private func addBursts(to group: CALayer, at now: CFTimeInterval, animated: Bool) {
        let colors = spring ? [0xff2817, 0xffb443] : [0x5fbaff, 0xff5595, 0xffb443, 0xb88bff, 0x38e4de]
        let palette = colors.map { ink($0) }
        let bounds = group.bounds
        let count = !animated ? 2 : light ? 3 : spring ? 7 : 6
        let reverse = Bool.random()
        let phase = Int.random(in: palette.indices)
        let radius = min(280, bounds.height * 0.23, bounds.width * 0.16)
        for i in 0..<count {
            let left = i.isMultiple(of: 2) == reverse
            let x = CGFloat.random(in: 0.075...0.16)
            let y = CGFloat.random(in: 0.16...0.36) + (i / 2 == 1 ? 0.36 : i / 2 == 2 ? 0.14 : 0)
            let center = CGPoint(x: bounds.width * (left ? x : 1 - x), y: bounds.height * y)
            let r = radius * CGFloat.random(in: i % 3 == 2 ? 0.56...0.78 : 0.82...1.04)
            let start = i == 0 ? -0.23 : Double(i - 1) * (duration - 1.48) / Double(max(1, count - 2)) + 0.05
            let life = min(duration - start, Double.random(in: 1.4...1.84))
            guard life > 0 else { continue }
            let at = now + start
            let outer = palette[(i + phase) % palette.count]
            let inner = palette[(i + phase + 1) % palette.count]
            if animated && start > 0.53 {
                let base = CGPoint(x: center.x + CGFloat.random(in: -76...76), y: bounds.maxY + 12)
                animate(group, sprite: inner.streak, center: base, at: at - 0.52, life: 0.52,
                        frames: [0.0, 0.35, 0.65, 0.85, 1].map { t in
                    Self.ray(x: t * (center.x - base.x), y: t * (center.y - base.y),
                             dx: center.x - base.x, dy: center.y - base.y, length: 65 - 40 * t, width: 1.3)
                }, opacity: [0, 0.94, 1, 1, 0])
            }
            let glow = CALayer()
            glow.contents = outer.halo
            glow.position = center
            glow.bounds.size = CGSize(width: r * 2.6, height: r * 2.6)
            glow.opacity = animated ? 0 : 0.32
            if animated {
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, 0.76, 0.36, 0]
                fade.keyTimes = [0, 0.045, 0.27, 1]
                fade.duration = life
                fade.beginTime = at
                glow.add(fade, forKey: "flash")
            }
            group.addSublayer(glow)
            for innerShell in [false, true] {
                let n = innerShell ? 15 : 45
                let spin = CGFloat.random(in: 0...(2 * .pi))
                let ring = !spring && i % 3 == 1
                for j in 0..<n {
                    let angle = spin + (CGFloat(j) + .random(in: 0...0.56)) * 2 * .pi / CGFloat(n)
                    let z = CGFloat.random(in: 0...1)
                    let depth = ring ? 0.94 : sqrt(1 - 0.82 * z * z)
                    let reach = r * (innerShell ? 0.44 : 1) * depth * .random(in: 0.87...1.08)
                    let vx = cos(angle) * reach, vy = sin(angle) * reach
                    let fall = reach * CGFloat.random(in: 0.46...0.8)
                    let width = CGFloat.random(in: 0.65...1.17)
                    let trail = CGFloat.random(in: 0.2...0.36)
                    // Drag slows the expanding shell while gravity bends the
                    // tails downwards. Orient each streak along its recent path.
                    func frame(_ t: CGFloat) -> NSValue {
                        let prior = max(0, t - trail)
                        let d = 1 - exp(-3.62 * t), distance = exp(-3.62 * prior) - exp(-3.62 * t)
                        let dx = vx * distance, dy = vy * distance + fall * (t * t - prior * prior)
                        let length = hypot(dx, dy)
                        return Self.ray(x: vx * d, y: vy * d + fall * t * t, dx: dx, dy: dy,
                                        length: max(8, length), width: width * min(1, 0.52 + length / 60))
                    }
                    let image = innerShell ? inner.streak : outer.streak
                    if animated {
                        let sparkLife = life * (innerShell ? 0.70 : 0.96) * Double.random(in: 0.78...1)
                        animate(group, sprite: image, center: center, at: at + .random(in: 0...0.042),
                                life: sparkLife, frames: (0...12).map { frame(CGFloat($0) / 12) },
                                opacity: [0, 1, 0.96, 0.9, 0.94, 0.79, Double.random(in: 0.35...0.85), 0.8, 0.38, 0])
                    } else {
                        let streak = Self.piece(image, at: center)
                        streak.transform = frame(0.32).caTransform3DValue
                        group.addSublayer(streak)
                    }
                }
            }
        }
    }

    private static func ray(x: CGFloat, y: CGFloat, dx: CGFloat, dy: CGFloat, length: CGFloat, width: CGFloat) -> NSValue {
        var t = CATransform3DMakeTranslation(x, y, 0)
        t = CATransform3DRotate(t, atan2(dy, dx), 0, 0, 1)
        t = CATransform3DScale(t, length / 64, width, 1)
        return NSValue(caTransform3D: t)
    }

    private static func piece(_ sprite: CGImage?, at center: CGPoint) -> CALayer {
        let piece = CALayer()
        piece.contents = sprite
        piece.bounds.size = CGSize(width: 72, height: 12)
        piece.anchorPoint = CGPoint(x: 64.0 / 72, y: 0.5)
        piece.position = center
        return piece
    }

    private func animate(_ group: CALayer, sprite: CGImage?, center: CGPoint, at start: Double,
                         life: Double, frames: [NSValue], opacity: [Double]) {
        let streak = Self.piece(sprite, at: center)
        streak.opacity = 0
        let move = CAKeyframeAnimation(keyPath: "transform")
        move.values = frames
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = opacity
        let flight = CAAnimationGroup()
        move.duration = life
        fade.duration = life
        flight.animations = [move, fade]
        flight.beginTime = start
        flight.duration = life
        streak.add(flight, forKey: "flight")
        group.addSublayer(streak)
    }

    // MARK: Shared particle textures

    private func sprite(_ width: Int, _ height: Int, draw: (CGContext) -> Void) -> CGImage? {
        guard let c = CGContext(data: nil, width: width * Int(resolution), height: height * Int(resolution),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: resolution, y: resolution)
        draw(c)
        return c.makeImage()
    }

    private static func glow(_ c: CGContext, at point: CGPoint, radius: CGFloat, color: CGColor) {
        guard let clear = color.copy(alpha: 0), let half = color.copy(alpha: 0.46),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [color, half, clear] as CFArray, locations: [0, 0.34, 1]) else { return }
        c.drawRadialGradient(gradient, startCenter: point, startRadius: 0, endCenter: point, endRadius: radius, options: [])
    }

    private func ink(_ rgb: Int) -> Ink {
        let color = CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        let halo = sprite(72, 72) { c in
            Self.glow(c, at: CGPoint(x: 36, y: 36), radius: 36, color: color)
        }
        let streak = sprite(72, 12) { c in
            c.setLineCap(.round)
            for i in 0..<16 {
                let x = CGFloat(i * 4)
                let strength = CGFloat(i + 1) / 16
                for (width, alpha) in [(6.0, 0.16), (2.4, 0.78), (1.1, 1.0)] {
                    c.setLineWidth(width)
                    c.setStrokeColor(width < 2 ? CGColor(gray: 1, alpha: 1) : color)
                    c.setAlpha(strength * strength * alpha)
                    c.move(to: CGPoint(x: x, y: 6))
                    c.addLine(to: CGPoint(x: x + 4, y: 6))
                    c.strokePath()
                }
            }
            c.setAlpha(1)
            for (x, y) in [(15.0, 5.0), (31, 7), (36, 6), (50, 5)] {
                c.setFillColor(CGColor(gray: 1, alpha: 0.76))
                c.fillEllipse(in: CGRect(x: x, y: y, width: 1.4, height: 1.2))
            }
            Self.glow(c, at: CGPoint(x: 64, y: 6), radius: 6, color: color)
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.fillEllipse(in: CGRect(x: 62.65, y: 4.65, width: 2.7, height: 2.7))
        }
        return Ink(streak: streak, halo: halo)
    }
}
