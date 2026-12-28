import AppKit
import QuartzCore

#if OLDPAD_QA
struct EggPreview {
    let icon: IconEgg?
    let moon: Bool
    var row: Int? = nil
    var column: Int? = nil
}
#endif

/// One instance per Surface. A cancelled opening, even before its first icon
/// arrives, cannot be re-armed by a scan, a reversed swipe or a late callback.
@MainActor
final class PanelEggs {
    private enum State { case opening, waitingForGrid, finished }
    private var state = State.opening
    private var iconLayers = [CALayer]()
    private var iconTimeout: Task<Void, Never>?
    private(set) var festival: Festival?
    private var dailyDate = Date()
    private var festivalDate = Date()
    private var counters = UserDefaults.standard
    private var dailyAllowed = false
    private var active = false
    private var visible = false
    private(set) var sky: FestivalSky?
    private(set) var header: CALayer?
    private var animated: Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    #if OLDPAD_QA
    var preview: EggPreview?
    private(set) var shownSlot: Int?
    var decoration: CALayer? { iconLayers.first }
    var decorationCount: Int { iconLayers.count }
    #endif

    func configure(_ festival: Festival?, at date: Date, festivalDate: Date?, defaults: UserDefaults, daily: Bool) {
        self.festival = festival
        dailyDate = date
        self.festivalDate = festivalDate ?? date
        counters = defaults
        dailyAllowed = daily
    }

    func opened(in surface: Surface) {
        guard !active, let host = surface.content.layer, let window = surface.window else { return }
        active = true
        let geo = surface.deck.geo
        let scale = window.backingScaleFactor
        if let festival {
            switch festival {
            case .newYear, .springFestival, .christmas:
                let background = FestivalSky(size: geo.size, scale: scale, festival: festival,
                                             duration: festival.fireworksDuration(at: festivalDate),
                                             light: festival.lightFireworks(at: festivalDate))
                host.insertSublayer(background.layer, at: 0)
                sky = background
                background.start()
            default: break
            }
            if let layer = FestivalArt.header(festival, geo: geo, scale: scale, animated: animated) {
                header = layer
                host.insertSublayer(layer, below: surface.deck.layer)
            }
        }
        surface.refreshEggVisibility()
        // An early swipe cancels only icon ornaments, never the panel-wide effects.
        guard state == .opening else { return }
        state = .waitingForGrid
        showIfReady(in: surface)
    }

    func updateVisibility(_ show: Bool, in surface: Surface) {
        guard active else { return }
        visible = show
        sky?.setVisible(show)
        if !show { stop() }
        avoid(surface.eggObstruction)
    }

    func dismiss() {
        active = false
        stop()
        sky?.stop()
        sky = nil
        header?.removeFromSuperlayer()
        header = nil
        festival = nil
        FestivalArt.releaseAssets()
    }

    // A page change invalidates only decorations anchored to the original icons.
    func stop() {
        state = .finished
        iconTimeout?.cancel()
        iconTimeout = nil
        guard !iconLayers.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in iconLayers {
            FestivalArt.stopIcon(layer)
            layer.removeFromSuperlayer()
        }
        iconLayers.removeAll()
        CATransaction.commit()
    }

    func avoid(_ frame: CGRect?) {
        if let header {
            header.isHidden = !visible || frame?.intersects(header.frame) == true
        }
        if let frame, iconLayers.contains(where: { $0.frame.intersects(frame) }) { stop() }
    }

    func showIfReady(in surface: Surface, allowPartial: Bool = false) {
        guard state == .waitingForGrid, surface.catalog != nil,
              let window = surface.window, let host = surface.content.layer else { return }
        guard surface.canManageApps, surface.query.isEmpty, surface.field.stringValue.isEmpty,
              !window.ignoresMouseEvents, window.isVisible else { return stop() }
        let deck = surface.deck
        let tiles = deck.currentRange.compactMap { deck.tile(at: $0) }
        if let festival, festival.isTheme {
            guard festival == .christmas || festival == .halloween else { return stop() }
            let apps = tiles.filter { $0.item.app != nil }
            let ready = apps.filter { $0.iconReady }
            guard !ready.isEmpty else { return }
            if !allowPartial && ready.count < apps.count {
                // Give the rest of a cold page a brief chance to load, without
                // stalling on a broken app bitmap or keeping a retired grid alive.
                if iconTimeout == nil {
                    iconTimeout = Task { [weak self, weak surface] in
                        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                        if let surface { self?.showIfReady(in: surface, allowPartial: true) }
                    }
                }
                return
            }
            stop()
            showFestiveIcons(festival, tiles: ready, in: surface, host: host, scale: window.backingScaleFactor)
            return
        }
        guard dailyAllowed else { return stop() }
        let forced: IconEgg?
        #if OLDPAD_QA
        forced = preview?.icon
        #else
        forced = nil
        #endif
        let geo = deck.geo
        let scale = geo.icon / 127
        #if OLDPAD_QA
        func matches(_ slot: Int) -> Bool {
            if let row = preview?.row, slot / geo.columns + 1 != row { return false }
            if let column = preview?.column, slot % geo.columns + 1 != column { return false }
            return true
        }
        guard tiles.contains(where: {
            $0.item.app != nil && $0.iconReady && matches(deck.layout.slots[$0.number])
        }) else { return }
        #else
        guard tiles.contains(where: { $0.item.app != nil && $0.iconReady }) else { return }
        let pointer = surface.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        #endif
        var obstacles = [geo.search]
        if let frame = surface.eggObstruction { obstacles.append(frame) }
        var positions = [Position]()
        for tile in tiles {
            let box = tile.iconView.frame.offsetBy(dx: tile.frame.minX, dy: tile.frame.minY)
            // Other rows' title text (including its shadow) matters more than
            // the full cell width when a Z travels diagonally into a column gap.
            if let label = tile.label {
                let title = label.frame.offsetBy(dx: tile.frame.minX, dy: tile.frame.minY)
                let width = min(title.width, label.intrinsicContentSize.width + 6)
                obstacles.append(title.insetBy(dx: (title.width - width) / 2, dy: 0))
            }
            obstacles.append(box)
            guard tile.item.app != nil, tile.iconReady else { continue }
            let slot = deck.layout.slots[tile.number]
            #if OLDPAD_QA
            if !matches(slot) { continue }
            #else
            if box.insetBy(dx: -8, dy: -8).contains(pointer) { continue }
            #endif
            positions.append(Position(slot: slot, box: box, scale: scale))
        }

        state = .finished
        func candidates(_ kind: IconEgg) -> [Position] {
            let safe = positions.filter { position in
                position.fits(kind, in: surface.bounds, avoiding: obstacles)
            }
            #if OLDPAD_QA
            // Explicit placement can inspect a crowded cell without changing
            // the grid or making that cell eligible for an actual draw.
            if safe.isEmpty && preview?.row != nil { return positions }
            #endif
            return safe
        }
        lazy var naps = candidates(.nap)
        lazy var kittens = candidates(.kitten)
        guard let effect = forced ?? EggSchedule.draw(at: dailyDate, canNap: !naps.isEmpty,
                                                     canPeek: !kittens.isEmpty, defaults: counters) else { return }
        let choices = effect == .nap ? naps : kittens
        let first = effect == .kitten ? choices.filter { $0.slot < geo.columns } : []
        guard let target = (first.isEmpty ? choices : first).randomElement() else { return }
        #if OLDPAD_QA
        shownSlot = target.slot
        #endif
        // A layer above the grid never participates in hit testing, drag
        // snapshots or the cached Metal page textures.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let layer = IconEffects.make(effect, at: target.anchor, scale: scale, backingScale: window.backingScaleFactor)
        host.addSublayer(layer)
        iconLayers.append(layer)
        CATransaction.commit()
    }

    private func showFestiveIcons(_ festival: Festival, tiles: [Tile], in surface: Surface,
                                  host: CALayer, scale: CGFloat) {
        let pumpkin = festival == .halloween
        let count = pumpkin ? Int.random(in: 2...3) : max(1, (tiles.count + 2) / 4)
        let obstacles = [surface.deck.geo.search, surface.eggObstruction].compactMap { $0 }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer {
            CATransaction.commit()
            // The icon layers retain their own crops, even on a short-lived page.
            FestivalArt.releaseIconAtlas()
        }
        for tile in tiles.shuffled() {
            let box = tile.iconView.frame.offsetBy(dx: tile.frame.minX, dy: tile.frame.minY)
            guard let layer = FestivalArt.icon(festival, frame: box, index: iconLayers.count,
                                               scale: scale, animated: animated, original: tile.iconView.layer) else { continue }
            guard surface.bounds.contains(layer.frame), !obstacles.contains(where: layer.frame.intersects) else {
                FestivalArt.stopIcon(layer)
                continue
            }
            if pumpkin && iconLayers.isEmpty && !Festival.shouldShowPumpkins(at: festivalDate, defaults: counters) {
                FestivalArt.stopIcon(layer)
                return
            }
            host.addSublayer(layer)
            iconLayers.append(layer)
            if iconLayers.count == count { break }
        }
        if pumpkin && !iconLayers.isEmpty {
            let duration = 1500 + (iconLayers.count - 1) * 250
            iconTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(duration)) } catch { return }
                self?.stop()
            }
        }
    }

    private struct Position {
        let slot: Int
        let box: CGRect
        let scale: CGFloat
        // The visible plate occupies the middle ~80% of a standard Mac icon.
        var anchor: CGPoint { CGPoint(x: box.midX, y: box.minY + box.height * 0.105) }

        @MainActor func fits(_ effect: IconEgg, in bounds: CGRect, avoiding obstacles: [CGRect]) -> Bool {
            func clear(_ rect: CGRect) -> Bool {
                bounds.contains(rect) && !obstacles.contains { other in
                    other != box && other.intersects(rect)
                }
            }
            switch effect {
            case .kitten:
                return clear(CGRect(x: anchor.x - 46 * scale, y: anchor.y - 56 * scale,
                                    width: 92 * scale, height: 68 * scale))
            case .nap:
                // Include the growing glyph along the entire rising arc.
                for step in 0...10 {
                    let t = CGFloat(step) / 10
                    let radius = (10 + 6 * t) * scale
                    let offset = IconEffects.drift(t)
                    let x = anchor.x + offset.x * scale
                    let y = anchor.y + offset.y * scale
                    if !clear(CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)) {
                        return false
                    }
                }
                return true
            }
        }
    }
}
