import Foundation
import CoreGraphics
import QuartzCore

/// Use the same screen-local boundary for Dock handoff and drag paging.
struct DockRegion {
    private let bounds: CGRect
    let edge: CGRectEdge
    let inset: CGFloat
    static let hiddenSideInset: CGFloat = 12

    init(frame: CGRect, visible: CGRect, orientation: String?) {
        bounds = CGRect(origin: .zero, size: frame.size)
        // An auto-hidden Dock still needs a narrow strip to start a system drag.
        switch orientation {
        case "left":
            edge = .minXEdge
            inset = max(Self.hiddenSideInset, visible.minX - frame.minX + 2)
        case "right":
            edge = .maxXEdge
            inset = max(Self.hiddenSideInset, frame.maxX - visible.maxX + 2)
        default:
            edge = .maxYEdge // Surface uses a top-left origin.
            inset = max(20, visible.minY - frame.minY + 2)
        }
    }

    func contains(_ point: CGPoint) -> Bool {
        guard point.x >= 0, point.y >= 0, point.x <= bounds.maxX, point.y <= bounds.maxY else { return false }
        switch edge {
        case .minXEdge: return point.x <= inset
        case .maxXEdge: return point.x >= bounds.maxX - inset
        default: return point.y >= bounds.maxY - inset
        }
    }
}

/// Positions are in logical screen points. Origin at the top left.
struct GridGeometry {
    let size: CGSize
    let columns: Int
    let rows: Int
    let dx: CGFloat
    let dy: CGFloat
    let icon: CGFloat
    let search: CGRect
    let feedbackArea: CGRect
    let dotY: CGFloat
    static let folderTitleOffset: CGFloat = 49
    let folderArea: ClosedRange<CGFloat>
    private let startY: CGFloat
    var capacity: Int { columns * rows }

    init(size: CGSize, safeTop: CGFloat, dockHeight: CGFloat = 0) {
        self.size = size
        let width = size.width
        let height = size.height
        // Page boundaries belong to the saved layout, independent of display scale.
        columns = 7
        rows = 5
        let folderTop = ceil(safeTop) + Self.folderTitleOffset
        folderArea = folderTop...max(folderTop, floor(height - dockHeight) - 4)
        let top = max(safeTop + 10, min(74, (height * 0.057).rounded()))
        search = CGRect(x: (width - 254) / 2, y: top, width: 254, height: 36)
        dotY = height - dockHeight - min(58, max(24, height * 0.044))
        startY = search.maxY + min(24, max(6, height * 0.015))

        // Both notices start at the same point. Each sizes itself to its
        // contents within the remaining space in the search row.
        let left = search.maxX + 32
        let right = width - 16
        let halfHeight = min(28, floor(search.midY - safeTop - 3), floor(startY - search.midY - 4))
        feedbackArea = CGRect(x: left, y: search.midY - halfHeight,
                              width: max(0, right - left), height: 2 * halfHeight)
        let available = max(1, dotY - 22 - startY)
        dx = min(202, (width * (width < 1220 ? 0.90 : 0.80)) / CGFloat(columns))
        dy = min(198, available / CGFloat(rows))
        // Tile reserves 7 pt above the icon, 1 + 20 for its label and 4 between rows.
        icon = max(1, floor(min(128, dx * 0.68, dy * 0.71, dy - 32)))
    }

    // Keep the same columns and icon centres as the launcher. A short
    // collection collapses vertically, a full one reserves a row of dots.
    init(folderFor root: GridGeometry, appCount: Int) {
        columns = root.columns
        rows = min(root.rows, max(1, (appCount + columns - 1) / columns))
        dx = root.dx
        dy = root.dy
        icon = root.icon
        folderArea = root.folderArea
        let width = min(root.size.width - 16, dx * CGFloat(columns) + 48)
        // On compact screens reserve enough room for the last label above the dots.
        let extraBottom = ceil(max(0, (160 - dy) / 4))
        // On shorter displays compress the card padding, keeping the shared row pitch.
        let height = min((dy * CGFloat(rows) + 48 + extraBottom).rounded(),
                         folderArea.upperBound - folderArea.lowerBound)
        size = CGSize(width: width.rounded(), height: height)
        search = .zero
        feedbackArea = .zero
        dotY = size.height - 22
        // Shift the rows up 2 pt for the 32 pt page-dot hit target.
        startY = (appCount > root.capacity ? 38 : 42) - extraBottom
    }

    func center(_ slot: Int) -> CGPoint {
        let x = size.width * 0.5 + (CGFloat(slot % columns) - CGFloat(columns - 1) * 0.5) * dx
        let extra = (dotY - 22 - startY - dy * CGFloat(rows)) / 2
        let y = startY + extra + dy * (CGFloat(slot / columns) + 0.407)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    func tile(_ slot: Int) -> CGRect {
        let c = center(slot)
        let width = floor(min(dx - 5, icon + 23))
        let height = floor(min(dy - 4, icon + 33))
        return CGRect(x: c.x - width/2, y: c.y - icon/2 - 7, width: width, height: height).integral
    }

    // Keep the outer insertion gaps reachable without starting a page turn.
    // Only the margins alongside the grid participate, even on a short last page.
    func pageDirection(at point: CGPoint, avoiding dock: DockRegion? = nil) -> Int {
        guard point.x >= 0, point.x < size.width,
              point.y >= tile(0).minY, point.y <= tile(capacity - 1).maxY,
              dock?.contains(point) != true else { return 0 }
        let limit = center(0).x - dx / 2 - 12
        let margin = min(size.width * 0.10, limit) / 2
        var left = margin, right = margin
        // If a pinned side Dock crowds the strip, restore up to 24 pt beside
        // it. On compact screens the outer insertion gap takes precedence.
        if let dock, dock.inset > DockRegion.hiddenSideInset {
            let extended = max(margin, min(limit, dock.inset + min(24, margin)))
            if dock.edge == .minXEdge { left = extended }
            if dock.edge == .maxXEdge { right = extended }
        }
        if point.x < left { return -1 }
        if point.x >= size.width - right { return 1 }
        return 0
    }

    func nearestSlot(to point: CGPoint) -> Int {
        let first = center(0)
        let row = min(rows - 1, max(0, Int(((point.y - first.y) / dy).rounded())))
        let column = min(columns - 1, max(0, Int(((point.x - first.x) / dx).rounded())))
        return row * columns + column
    }

    // Snap the whole 2x2 footprint by displacement, regardless of where
    // the user grabbed its plate or label.
    func largeFolderSlot(from slot: Int, translation: CGSize) -> Int {
        let column = slot % columns + Int((translation.width / dx).rounded())
        let row = slot / columns + Int((translation.height / dy).rounded())
        return max(0, min(rows - 2, row)) * columns + max(0, min(columns - 2, column))
    }

    // A whole folder takes the targeted slot. Both indices are page-relative.
    // Only a source already on this page makes room for itself.
    func insertion(near point: CGPoint, count: Int, moving source: Int? = nil) -> Int {
        let slot = nearestSlot(to: point)
        let offset = point.x - center(slot).x
        let local = source.flatMap { (0..<min(count, capacity)).contains($0) ? $0 : nil }
        let after = abs(offset) <= icon / 2 ? (local ?? capacity) < slot : offset > 0
        return min(count, local == nil ? capacity - 1 : capacity, slot + (after ? 1 : 0))
    }
}

/// Absolute indices in the original grid. An extracted app has no root slot to vacate.
struct GridReorder: Equatable {
    let source: Int?
    let gap: Int

    var destination: Int {
        if let source, source < gap { return gap - 1 }
        return gap
    }

    // Project the same removal and insertion as the eventual drop without
    // changing the original order used for hit testing.
    func position(of index: Int) -> Int {
        if index == source { return destination }
        var position = index
        if let source, source < index { position -= 1 }
        if position >= destination { position += 1 }
        return position
    }
}

/// Pick one axis for the whole gesture. Noise on the other axis must not
/// reverse the page when a finger slows down or moves diagonally.
struct ScrollAxis {
    private var horizontal: Bool?
    private var x: CGFloat = 0
    private var y: CGFloat = 0

    mutating func take(dx: CGFloat, dy: CGFloat) -> CGFloat {
        if let horizontal { return horizontal ? dx : dy }
        x += dx
        y += dy
        guard max(abs(x), abs(y)) >= 3 else { return 0 }
        let useX = abs(x) >= abs(y)
        horizontal = useX
        return useX ? x : y
    }
}

/// Normalized cubic with a bounded initial velocity and zero end velocity.
struct PageSnap {
    let duration: TimeInterval
    private let slope: CGFloat

    init(distance: CGFloat, velocity: CGFloat?) {
        duration = 0.12 + 0.18 * sqrt(min(1, abs(distance)))
        if let velocity, abs(distance) > 0.0005 {
            slope = max(0, min(3, velocity * duration / distance))
        } else {
            slope = 1.5
        }
    }

    var timingFunction: CAMediaTimingFunction {
        // With linear x(t), Bézier y(t) is the original cubic with
        // initial slope `slope` and zero velocity at the destination.
        CAMediaTimingFunction(controlPoints: 1.0/3, Float(slope/3), 2.0/3, 1)
    }

    func progress(at elapsed: TimeInterval) -> CGFloat {
        let t = max(0, min(1, elapsed / duration))
        return t*t*(3-2*t) + slope*t*(1-t)*(1-t)
    }
}

/// Resample the most recent input interval. Holding the latest sample when
/// input stops avoids predicting motion through a reversal or finger lift.
struct PageSamples {
    private var points: [(time: TimeInterval, position: CGFloat)]
    private let delay = 1.0 / 60

    init(_ position: CGFloat, at time: TimeInterval) {
        points = [(time, position)]
    }

    mutating func append(_ position: CGFloat, at time: TimeInterval) {
        while points.count > 1 && (points[1].time < time - delay || points.count >= 12) {
            points.removeFirst()
        }
        points.append((time, position))
    }

    func position(at now: TimeInterval) -> CGFloat {
        let time = now - delay
        var a = points[0]
        for b in points.dropFirst() {
            if b.time > time && b.time > a.time {
                let span = min(b.time - a.time, 2 * delay)
                return b.position + (a.position - b.position) * min(1, (b.time - time) / span)
            }
            a = b
        }
        return a.position
    }
}

/// Direct manipulation uses screen widths.
struct PageDrag {
    private(set) var anchor: CGFloat = 0
    private(set) var distance: CGFloat = 0
    private var velocity: CGFloat = 0
    private var lastTime: TimeInterval = 0

    mutating func begin(position: CGFloat, time: TimeInterval) {
        anchor = position
        distance = 0
        velocity = 0
        lastTime = time
    }

    mutating func move(by delta: CGFloat, time: TimeInterval, lastPage: Int) -> CGFloat {
        let dt = time - lastTime
        if dt > 0.10 { velocity = 0 }
        if dt > 0 && abs(delta) > 0.00001 {
            velocity = velocity * 0.42 + 0.58 * delta / max(0.008, dt)
        }
        lastTime = time
        distance += delta
        let raw = anchor + distance
        let clamped = min(CGFloat(lastPage), max(0, raw))
        let excess = raw - clamped
        return clamped + excess / (1 + 6 * abs(excess))
    }

    func releaseVelocity(at time: TimeInterval) -> CGFloat {
        time - lastTime < 0.11 ? velocity : 0
    }

    func target(lastPage: Int, time: TimeInterval, cancelled: Bool = false) -> Int {
        let limit = CGFloat(lastPage)
        let projection = releaseVelocity(at: time) * 0.14
        let predicted = anchor + distance + min(0.38, max(-0.38, projection))
        var page = predicted.rounded()
        if cancelled {
            page = anchor.rounded()
        } else if abs(distance) > 0.085 || (abs(distance) > 0.016 && abs(projection) > 0.13) {
            if distance > 0 && projection > -0.12 {
                page = max(page, floor(anchor + 0.015) + 1)
            } else if distance < 0 && projection < 0.12 {
                page = min(page, ceil(anchor - 0.015) - 1)
            }
        }
        return Int(min(limit, max(0, page)))
    }
}
