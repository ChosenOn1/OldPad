import AppKit
import QuartzCore

/// Only presentation changes here. AppKit frames always describe the current
/// drop targets, even when a pointer changes direction during an animation.
@MainActor
enum GridMotion {
    static let easeOut = CAMediaTimingFunction(controlPoints: 0.19, 0.81, 0.28, 1)
    static let settle = CAMediaTimingFunction(controlPoints: 0.23, 0.82, 0.31, 1.10)
    static let retract = CAMediaTimingFunction(controlPoints: 0.30, 0.04, 0.34, 1)

    private static func add(_ animation: CAPropertyAnimation, to view: NSView, forKey key: String? = nil) {
        guard let layer = view.layer else { return }
        if view is Tile, let path = animation.keyPath, keys.contains(path) {
            // Only reordering spans a tile rebuild. Menu feedback starts at
            // commit so native popup preparation cannot consume the press.
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        }
        if let rate = view.window?.screen?.maximumFramesPerSecond, rate > 60 {
            let hz = Float(rate)
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: hz, preferred: hz)
        }
        layer.add(animation, forKey: key ?? animation.keyPath)
    }

    static func centeredScale(_ view: NSView, _ scale: CGFloat) -> CATransform3D {
        let anchor = view.layer?.anchorPoint ?? CGPoint(x: 0.5, y: 0.5)
        var transform = CATransform3DMakeScale(scale, scale, 1)
        transform.m41 = (0.5 - anchor.x) * view.bounds.width * (1 - scale)
        transform.m42 = (0.5 - anchor.y) * view.bounds.height * (1 - scale)
        return transform
    }

    // Run alongside native menu tracking. Never move the anchor or leave a
    // pressed model value that a cancellation or a menu action has to undo.
    static func menuPress(_ view: NSView, scale: CGFloat) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let press = CAKeyframeAnimation(keyPath: "transform")
        press.isAdditive = true
        press.values = [1, scale, 1 + (1 - scale) * 0.16, 1].map {
            NSValue(caTransform3D: centeredScale(view, $0))
        }
        press.keyTimes = [0, 0.30, 0.76, 1]
        press.timingFunctions = [easeOut, easeOut, CAMediaTimingFunction(name: .easeInEaseOut)]
        press.duration = 0.17
        add(press, to: view, forKey: "menuPress")
    }

    static func animate(_ view: NSView, key: String, from: Any, to: Any, duration: Double,
                        curve: CAMediaTimingFunction? = nil) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = curve ?? easeOut
        add(animation, to: view)
    }

    private static let keys = ["position.x", "position.y", "opacity"]

    // Only for a fresh press. A running drag always uses the projected cells.
    static func visibleFrame(_ tile: Tile) -> CGRect {
        guard let layer = tile.layer,
              layer.animation(forKey: "position.x") != nil || layer.animation(forKey: "position.y") != nil,
              let live = layer.presentation() else { return tile.frame }
        if live.opacity < 0.05 { return .null }
        return tile.frame.offsetBy(dx: live.position.x - layer.position.x, dy: live.position.y - layer.position.y)
    }

    private struct State {
        let position: CGPoint
        let opacity: Float

        @MainActor init(_ layer: CALayer) {
            let live = layer.presentation() ?? layer
            position = live.position
            opacity = live.opacity
        }
    }

    static func move(_ tile: Tile, to origin: CGPoint, stride: CGSize, animated: Bool) {
        guard tile.frame.origin != origin, let layer = tile.layer else { return }
        let old = State(layer)
        for key in keys { layer.removeAnimation(forKey: key) }
        tile.setFrameOrigin(origin)
        if animated { slide(tile, from: old, stride: stride) }
    }

    private static func slide(_ tile: Tile, from old: State, stride: CGSize) {
        guard let layer = tile.layer else { return }
        let start = old.position, end = layer.position
        let dx = end.x - start.x, dy = end.y - start.y
        let duration = tile.container == nil ? 0.25 : 0.20
        if abs(dy) > stride.height * 0.5 && abs(dx) > stride.width * 1.5 {
            // One layer exits and re-enters. Change rows only during the
            // invisible interval, avoiding a diagonal sweep across the grid.
            let step = (dx < 0 ? 1 : -1) * stride.width * 0.30
            func wrap(_ key: String, _ values: [CGFloat]) {
                let animation = CAKeyframeAnimation(keyPath: key)
                animation.values = values
                animation.keyTimes = [0, 0.39, 0.41, 1]
                animation.timingFunctions = [retract, CAMediaTimingFunction(name: .linear), easeOut]
                animation.duration = duration
                add(animation, to: tile)
            }
            wrap("position.x", [start.x, start.x + step, end.x - step, end.x])
            wrap("position.y", [start.y, start.y, end.y, end.y])
            wrap("opacity", [CGFloat(old.opacity), 0, 0, 1])
            return
        }
        if abs(dx) > 0.5 {
            animate(tile, key: "position.x", from: start.x, to: end.x, duration: duration, curve: settle)
        }
        if abs(dy) > 0.5 {
            animate(tile, key: "position.y", from: start.y, to: end.y, duration: duration, curve: settle)
        }
        if old.opacity < 1 {
            animate(tile, key: "opacity", from: old.opacity, to: 1, duration: 0.12)
        }
    }

    // Rebuilding a page on mouse-up replaces all its views. Carry motion
    // across that boundary by icon identity, including independent clones.
    @MainActor
    struct Snapshot {
        private enum Key: Hashable {
            case app(IconID, parent: UUID?)
            case folder(UUID)
        }

        private struct Entry {
            let visible: State
            let destination: CGPoint
            let animations: [CAPropertyAnimation]
        }

        private var entries = [Key: Entry]()
        private let page: Int

        private static func visit(_ grid: PageDeck, _ action: (Key, Tile, CALayer, CGSize) -> Void) {
            let stride = CGSize(width: grid.geo.dx, height: grid.geo.dy)
            for index in grid.currentRange {
                guard let tile = grid.tile(at: index), !tile.isHidden, tile.alphaValue > 0,
                      let layer = tile.layer else { continue }
                switch tile.item {
                case .app(let app):
                    action(.app(app.iconID, parent: nil), tile, layer, stride)
                case .folder(let folder):
                    action(.folder(folder.id), tile, layer, stride)
                    guard let metrics = tile.large else { continue }
                    for member in tile.members where member.alphaValue > 0 {
                        if let id = member.item.app?.iconID, let sublayer = member.layer {
                            action(.app(id, parent: folder.id), member, sublayer, metrics.stride)
                        }
                    }
                }
            }
        }

        init(_ grid: PageDeck) {
            page = grid.page
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            Self.visit(grid) { key, _, layer, _ in
                let active = keys.compactMap { layer.animation(forKey: $0) as? CAPropertyAnimation }
                entries[key] = Entry(visible: State(layer), destination: layer.position, animations: active)
            }
        }

        func resume(in grid: PageDeck) {
            guard page == grid.page, !entries.isEmpty else { return }
            Self.visit(grid) { key, tile, layer, stride in
                // A newly created folder replaces its first member. Removing
                // the dragged app can move this anchor across a row boundary.
                var previous = entries[key]
                if previous == nil, let anchor = tile.item.folder?.apps.first {
                    previous = entries[.app(anchor.iconID, parent: nil)]
                }
                guard let old = previous else { return }
                if old.destination == layer.position {
                    // CA stores start time on committed animations. Preserve
                    // the phase instead of restarting a half-finished wrap.
                    for animation in old.animations {
                        layer.add(animation, forKey: animation.keyPath)
                    }
                } else {
                    slide(tile, from: old.visible, stride: stride)
                }
            }
        }
    }
}
