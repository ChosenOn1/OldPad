import AppKit
import ImageIO
import QuartzCore

/// Positions are local to the launcher's flipped content view. No overlay accepts input.
@MainActor
enum FestivalArt {
    private static var images = [String: CGImage]()
    private static var markers = [Festival: CGImage]()

    static func releaseAssets() {
        images.removeAll()
        markers.removeAll()
    }

    static func releaseIconAtlas() {
        images["FestivalAtlas"] = nil
    }

    private static func image(_ name: String) -> CGImage? {
        if let image = images[name] { return image }
        #if OLDPAD_QA
        let url = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name + ".png")
        #else
        let url = Bundle.main.url(forResource: name, withExtension: "png")
        #endif
        guard let url, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        images[name] = image
        return image
    }

    private static func sprite(_ picture: CGImage, frame: CGRect, scale: CGFloat) -> CALayer {
        let layer = CALayer()
        layer.frame = frame
        layer.contentsScale = scale
        layer.contents = picture
        layer.minificationFilter = .trilinear
        return layer
    }

    // MARK: - Header art

    static func header(_ festival: Festival, geo: GridGeometry, scale: CGFloat, animated: Bool) -> CALayer? {
        // Keep the top of the ornaments below the separate menu-bar cover window.
        let top = geo.folderArea.lowerBound - GridGeometry.folderTitleOffset + 1
        let firstRow = geo.center(0).y
        let search = geo.search
        if festival == .dragonBoat {
            let box = CGRect(x: 68, y: 125, width: 1640, height: 440)
            guard let picture = image("FestivalBoat")?.cropping(to: box) else { return nil }
            let rail = search.maxY - 0.5
            // The rail sits just under the pill. Only the straight part of the hull
            // stretches horizontally when the head and tail need a shorter scale.
            let sy = min(0.2025, (rail - top) / 285, (firstRow - 0.41 * geo.icon - 2 - rail) / 155)
            guard sy > 0 else { return nil }
            let sx = sy * (0.2315 / 0.2025)
            let frame = CGRect(x: search.midX - 107 - 323 * sx, y: rail - 285 * sy,
                               width: 214 + 716 * sx, height: box.height * sy)
            let boat = sprite(picture, frame: frame, scale: 1 / sx)
            boat.contentsCenter = CGRect(x: 323 / box.width, y: 0, width: 924 / box.width, height: 1)
            return boat
        }

        guard festival == .springFestival || festival == .midAutumn,
              let atlas = image("FestivalAtlas") else { return nil }
        let left = (geo.center(1).x + geo.center(2).x) / 2
        let right = (geo.center(4).x + geo.center(5).x) / 2
        // Reserve the entire width of the first row. A page swipe or a large
        // group can put an icon directly beneath a tassel between columns.
        let bottom = firstRow - 0.41 * geo.icon - 2
        let room = min(search.minX - left, right - search.maxX)
        let k = min(56.0 / 258, (bottom - top) / 444, (room - 4) / 150)
        guard k > 0 else { return nil }
        let y = max(top, min(bottom - 444 * k, search.midY - 250 * k))
        let group = CALayer()
        group.frame = CGRect(x: left - 164 * k, y: y, width: right - left + 328 * k, height: 444 * k)
        let spring = festival == .springFestival
        for (index, x) in [left, right].enumerated() {
            let cx: CGFloat = spring ? 217 : (index == 0 ? 625 : 1038)
            let joint: CGFloat = spring ? 340 : 344
            guard let silk = atlas.cropping(to: CGRect(x: cx - 153, y: 10, width: 306, height: joint - 8)),
                  let fringe = atlas.cropping(to: CGRect(x: cx - 48, y: joint - 1, width: 96, height: 455 - joint))
            else { return nil }
            let body = sprite(silk, frame: .zero, scale: scale)
            body.bounds.size = CGSize(width: 306 * k, height: (joint - 8) * k)
            body.anchorPoint = CGPoint(x: 0.5, y: 23 / (joint - 8))
            body.position = CGPoint(x: x - group.frame.minX, y: 23 * k)
            body.shadowPath = CGPath(ellipseIn: CGRect(x: 25 * k, y: 60 * k, width: 256 * k, height: 222 * k),
                                     transform: nil)
            body.shadowColor = spring ? CGColor(srgbRed: 1, green: 0.27, blue: 0.09, alpha: 1)
                                      : CGColor(srgbRed: 1, green: 0.76, blue: 0.31, alpha: 1)
            body.shadowOffset = .zero
            body.shadowOpacity = 0.52
            body.shadowRadius = 42 * k
            let tassel = sprite(fringe, frame: .zero, scale: scale)
            tassel.anchorPoint = CGPoint(x: 0.5, y: 0)
            tassel.bounds.size = CGSize(width: 96 * k, height: (455 - joint) * k)
            tassel.position = CGPoint(x: 153 * k, y: (joint - 11) * k)
            group.addSublayer(body)
            body.addSublayer(tassel)
            if animated {
                let phase = index == 0 ? 0.32 : 1.84
                func angle(_ t: Double) -> Double { t * (spring ? 4 : 3) + phase }
                sway(body) { t in (spring ? 0.052 : 0.046) * sin(angle(t)) + 0.013 * sin(2 * t + phase) }
                sway(tassel) { t in (spring ? 0.096 : 0.086) * sin(angle(t) - 1.24) + 0.012 * sin(2 * angle(t)) }
            }
        }
        return group
    }

    private static func sway(_ layer: CALayer, angle: (Double) -> Double) {
        let animation = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        animation.values = (0...96).map { angle(Double($0) * .pi / 48) }
        animation.duration = 6
        animation.repeatCount = .infinity
        layer.add(animation, forKey: "sway")
    }

    // MARK: - Icon decorations

    private final class Pumpkin: CALayer {
        weak var original: CALayer?
    }

    private static let flipKey = "OldPad.pumpkinFlip"

    static func stopIcon(_ effect: CALayer) {
        (effect as? Pumpkin)?.original?.removeAnimation(forKey: flipKey)
    }

    static func icon(_ festival: Festival, frame: CGRect, index: Int, scale: CGFloat, animated: Bool,
                     original: CALayer? = nil) -> CALayer? {
        guard let atlas = image("FestivalAtlas") else { return nil }
        let k = frame.width / 127
        if festival == .christmas {
            let hats: [(CGRect, CGFloat, CGFloat)] = [
                (CGRect(x: 6, y: 882, width: 403, height: 360), 0.64, 0.77),
                (CGRect(x: 420, y: 874, width: 408, height: 318), 0.33, 0.78),
                (CGRect(x: 839, y: 881, width: 408, height: 318), 0.34, 0.77)
            ]
            let (crop, ax, ay) = hats[index % 3]
            guard let hat = atlas.cropping(to: crop) else { return nil }
            let w = [68, 65, 70][index % 3] * k
            let h = w * crop.height / crop.width
            let x = frame.midX + (index % 3 == 0 ? -23 : 27) * k - ax * w
            let y = frame.midY - (index % 3 == 0 ? 26 : 32) * k - ay * h
            return sprite(hat, frame: CGRect(x: x, y: y, width: w, height: h), scale: scale)
        }

        let pumpkins = [CGRect(x: 26, y: 477, width: 377, height: 368),
                        CGRect(x: 439, y: 473, width: 367, height: 373),
                        CGRect(x: 847, y: 476, width: 382, height: 371)]
        guard festival == .halloween, let original, let face = atlas.cropping(to: pumpkins[index % 3]) else {
            return nil
        }
        let pumpkin = Pumpkin()
        pumpkin.frame = CGRect(x: frame.midX - 55 * k, y: frame.midY - 56 * k, width: 110 * k, height: 110 * k)
        pumpkin.contents = face
        pumpkin.contentsScale = scale
        pumpkin.minificationFilter = .trilinear
        pumpkin.opacity = 0
        pumpkin.original = original

        // The model layer and icon bitmap remain unchanged for drag snapshots,
        // accessibility and Metal paging. Only the presentation layer turns.
        func turn(_ layer: CALayer, showingFace: Bool) {
            let flip = CAAnimationGroup()
            let delay = Double(index) * 0.25
            let alpha = CAKeyframeAnimation(keyPath: "opacity")
            alpha.values = showingFace ? [0, 0, 1, 1, 0, 0] : [1, 1, 0, 0, 1, 1]
            alpha.keyTimes = [0, 0.079, 0.08, 0.92, 0.921, 1]
            alpha.duration = 1.5
            alpha.beginTime = delay
            flip.animations = [alpha]
            if animated {
                let x = CAKeyframeAnimation(keyPath: "transform.scale.x")
                x.values = showingFace ? [0, 0, 1, 1, 0, 0] : [1, 0, 0, 0, 0, 1]
                x.keyTimes = [0, 0.08, 0.16, 0.84, 0.92, 1]
                x.duration = alpha.duration
                x.beginTime = delay
                flip.animations?.append(x)
            }
            flip.duration = delay + alpha.duration
            layer.add(flip, forKey: flipKey)
        }
        turn(pumpkin, showingFace: true)
        turn(original, showingFace: false)
        return pumpkin
    }

    // MARK: - Page indicators

    static func marker(_ festival: Festival) -> CGImage? {
        if let icon = markers[festival] { return icon }
        let picture: CGImage?
        if festival == .dragonBoat {
            picture = image("FestivalBoat")?.cropping(to: CGRect(x: 801, y: 613, width: 169, height: 162))
        } else {
            picture = drawMarker(festival)
        }
        markers[festival] = picture
        return picture
    }
}

private extension FestivalArt {
    // Paint in a 100-unit square about the centre. Rasterize once per theme so
    // switching pages only moves the already rendered indicator.
    static func drawMarker(_ festival: Festival) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let g = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        g.translateBy(x: 50, y: 50)
        g.scaleBy(x: 1, y: -1)
        g.setLineCap(.round)
        g.setLineJoin(.round)
        func color(_ rgb: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        func shape(_ points: [CGFloat]...) -> CGPath {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: points[0][0], y: points[0][1]))
            for v in points.dropFirst() {
                let end = CGPoint(x: v[v.count - 2], y: v[v.count - 1])
                if v.count == 6 {
                    p.addCurve(to: end, control1: CGPoint(x: v[0], y: v[1]), control2: CGPoint(x: v[2], y: v[3]))
                } else if v.count == 4 {
                    p.addQuadCurve(to: end, control: CGPoint(x: v[0], y: v[1]))
                } else {
                    p.addLine(to: end)
                }
            }
            return p
        }
        func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath {
            CGPath(ellipseIn: CGRect(x: x-w, y: y-h, width: 2*w, height: 2*h), transform: nil)
        }
        func fill(_ p: CGPath, _ rgb: UInt32) {
            g.addPath(p)
            g.setFillColor(color(rgb))
            g.fillPath()
        }
        func line(_ p: CGPath, _ rgb: UInt32, _ width: CGFloat) {
            g.addPath(p)
            g.setLineWidth(width)
            g.setStrokeColor(color(rgb))
            g.strokePath()
        }
        func shade(_ p: CGPath, _ colors: [UInt32], light: CGPoint? = nil, radius: CGFloat = 0) {
            guard let gradient = CGGradient(colorsSpace: space, colors: colors.map(color) as CFArray, locations: nil)
            else { return }
            g.saveGState()
            g.addPath(p)
            g.clip()
            if let light {
                g.drawRadialGradient(gradient, startCenter: light, startRadius: 0,
                                     endCenter: light, endRadius: radius, options: .drawsAfterEndLocation)
            } else {
                let b = p.boundingBoxOfPath
                g.drawLinearGradient(gradient, start: CGPoint(x: 0, y: b.minY), end: CGPoint(x: 0, y: b.maxY),
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            g.restoreGState()
        }
        let tau = 2 * CGFloat.pi
        switch festival {
        case .midAutumn:
            func rim(_ y: CGFloat) -> CGPath {
                let p = CGMutablePath()
                p.move(to: CGPoint(x: 42, y: y))
                for i in 1...12 {
                    let t = CGFloat(i) * tau / 12
                    let centre = t - tau / 24
                    p.addQuadCurve(to: CGPoint(x: 42 * cos(t), y: y + 36 * sin(t)),
                                   control: CGPoint(x: 55 * cos(centre), y: y + 48 * sin(centre)))
                }
                p.closeSubpath()
                return p
            }
            fill(rim(7), 0xb9521b)
            line(rim(7), 0x963813, 2)
            for i in 0..<6 {
                let t = (CGFloat(i) + 0.5) * tau / 12, x = 47 * cos(t), y = 41 * sin(t)
                line(shape([x, y + 2], [x, y - 5]), 0xf89a2d, 4)
            }
            shade(rim(-6), [0xffed90, 0xeda03a, 0xdc7621])
            line(rim(-6), 0xffc755, 2)
            fill(oval(0,-6,34,30), 0xb35816)
            line(oval(0,-6,34,30), 0xffd667, 4)
            g.translateBy(x: 0, y: -6)
            g.scaleBy(x: 1, y: 0.86)
            for _ in 0..<6 {
                fill(shape([0,-3], [-7,-9,-13,-24,0,-28], [13,-24,7,-9,0,-3]), 0xffcf59)
                fill(oval(0,-20,3,4.5), 0xf3912a)
                g.rotate(by: tau / 6)
            }
            fill(oval(0,0,7,7), 0xffe895)
        case .christmas:
            fill(shape([-8,31], [8,31], [7,47], [-7,47]), 0xc58343)
            func bough(_ tip: CGFloat, _ w: CGFloat, _ y: CGFloat, _ colors: [UInt32]) {
                let p = shape([0, tip], [w * 0.6, y-16, w, y-3], [w+6, y+2, w-2, y+2],
                              [0, y+9, 2-w, y+2], [-w-6, y+2, -w, y-3], [-w * 0.6, y-16, 0, tip])
                shade(p, colors)
                line(p, 0x9befbd, 1.5)
            }
            bough(-12, 42, 33, [0x22cb7a, 0x006a45])
            bough(-24, 34, 11, [0x4deb8f, 0x00774b])
            bough(-36, 24, -8, [0xa4ff91, 0x05a45d])
            fill(oval(-18,6,5.5,5.5), 0xff533b)
            fill(oval(12,-10,5.5,5.5), 0xffec7a)
            fill(oval(23,26,5.5,5.5), 0xff5044)
            fill(oval(-19,29,5.5,5.5), 0xffec75)
            fill(oval(5,12,5.5,5.5), 0xfff49a)
            let star = CGMutablePath()
            star.move(to: CGPoint(x: 0, y: -49))
            for i in 1..<10 {
                let angle = tau * CGFloat(i) / 10, r: CGFloat = i % 2 == 0 ? 14 : 7
                star.addLine(to: CGPoint(x: r * sin(angle), y: -35 - r * cos(angle)))
            }
            star.closeSubpath()
            shade(star, [0xfffbc1, 0xffbe13])
            line(star, 0xffe785, 2)
        case .valentine:
            let heart = shape([0,-27], [-20,-57,-55,-36,-47,-9], [-43,9,-15,32,0,43],
                              [15,32,43,9,47,-9], [55,-36,20,-57,0,-27])
            shade(heart, [0xff9e98, 0xff344e, 0xff1a3f, 0xab0029], light: CGPoint(x: -16, y: -26), radius: 76)
            line(heart, 0xff8695, 2)
            line(shape([-36,-17], [-35,-31,-22,-32]), 0xfff0e6, 6)
            line(shape([8,-24], [18,-36,28,-32]), 0xffd1c3, 3)
        case .women:
            line(shape([5,-5], [4,20,-2,44]), 0x97df69, 7)
            shade(shape([-2,47], [-31,43,-34,25,-39,4], [-15,11,0,21,-2,47]), [0xdcff94, 0x37ad54])
            shade(shape([-3,47], [-2,20,17,12,41,3], [34,31,20,44,-3,47]), [0xbff988, 0x24a54a])
            shade(shape([-23,-14], [-6,-57,0,-63,22,-17], [1,9]), [0xffd5fc, 0xe0398c])
            shade(shape([-33,-42], [-5,-36,21,-16,21,1], [-2,21,-38,10,-33,-42]),
                  [0xffbaea, 0xff4d99, 0xc21970])
            shade(shape([34,-42], [38,3,12,19,-17,7], [-2,-3,0,-27,34,-42]),
                  [0xfff2fc, 0xff95ca, 0xff3687])
            line(shape([2,-9], [16,-32,27,-34]), 0xffe2f3, 3)
        case .fools:
            for side in [-1.0, 1.0] {
                g.saveGState()
                g.scaleBy(x: side, y: 1)
                for tuft in [oval(27,-23,15,16), oval(34,-7,15,16), oval(34,9,13,12)] {
                    shade(tuft, [0xffc284, 0xff6224, 0xc91a2b], light: CGPoint(x: 30, y: -13), radius: 34)
                }
                g.restoreGState()
            }
            shade(oval(0,1,35,42), [0xffffff, 0xfff6ec, 0xdac5cd], light: CGPoint(x: -10, y: -12), radius: 59)
            fill(oval(0,-37,15,10), 0x50acff)
            fill(oval(-10,-41,10,7), 0x8ce9fe)
            fill(oval(10,-41,10,7), 0x6fcafa)
            fill(oval(-14,-10,5.7,8.2), 0x2b2841)
            fill(oval(-15,-13,1.9,2.2), 0xffffff)
            line(shape([8,-7], [15,-17,22,-7]), 0x30283e, 5)
            fill(oval(-24,6,6.5,5.4), 0xff8a93)
            fill(oval(24,6,6.5,5.4), 0xff8a93)
            line(shape([-17,18], [-8,35,13,32,19,14]), 0xc92147, 6)
            shade(oval(0,4,11.8,11.4), [0xffcab1, 0xff3a2b, 0xc70721], light: CGPoint(x: -4, y: -1), radius: 17)
        case .children:
            line(shape([0,20], [13,32,-13,35,0,47]), 0xffe2af, 3.8)
            fill(shape([0,13], [-7,27], [7,27]), 0xe7293d)
            let balloon = shape([0,-48], [-49,-48,-40,10,0,20], [40,10,49,-48,0,-48])
            shade(balloon, [0xffb394, 0xff543f, 0xff2034, 0xb5002d], light: CGPoint(x: -11, y: -30), radius: 58)
            line(balloon, 0xff8e73, 2)
            line(shape([-22,-20], [-20,-34,-9,-36]), 0xfff9eb, 6)
        case .fathers:
            let tie = shape([-12,-23], [12,-23], [23,26], [0,48], [-23,26])
            shade(tie, [0x103b99, 0x298aff, 0x1246ad])
            g.saveGState()
            g.addPath(tie)
            g.clip()
            for i in stride(from: CGFloat(-17), through: 55, by: 23) {
                line(shape([-26, i + 15], [26, i - 15]), 0x89d9ff, 8)
                line(shape([-26, i + 21], [26, i - 9]), 0x294397, 3)
            }
            g.restoreGState()
            line(tie, 0x8bbdff, 2.4)
            let knot = shape([-20,-45], [0,-51,20,-45], [17,-28,10,-18], [0,-15,-10,-18], [-17,-28,-20,-45])
            shade(knot, [0x9ae5ff, 0x3586fc, 0x1648b0])
            line(knot, 0x9edaff, 2)
        case .mothers:
            for _ in 0..<5 {
                let petal = shape([0,4], [-25,-12,-23,-40,-7,-46], [0,-39], [7,-46], [23,-40,25,-12,0,4])
                shade(petal, [0xffe9f6, 0xffacd3, 0xef4e90])
                line(petal, 0xfff0f5, 2)
                line(shape([0,-5], [0,-21]), 0xf56499, 2)
                fill(oval(0,-19,3,3), 0xffd04a)
                g.rotate(by: tau / 5)
            }
            shade(oval(0,0,10,10), [0xfff9a0, 0xffbf25, 0xf89316], light: CGPoint(x: -3, y: -4), radius: 14)
        default:
            return nil
        }
        return g.makeImage()
    }
}
