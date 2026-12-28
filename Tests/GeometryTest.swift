import Foundation
import CoreGraphics
import QuartzCore

@main
struct GeometryTest {
    // Insert first to use the exact original gap, then remove the old copy.
    // Try every pair of slots, including both gaps beside the source.
    private static func verifyReorder(count: Int) {
        let items = Array(0..<count)
        for source in items.map(Optional.some) + [nil] {
            for gap in 0...count {
                let move = GridReorder(source: source, gap: gap)
                let dragged = source ?? count
                var expected = items
                expected.insert(dragged, at: gap)
                if let source { expected.remove(at: source < gap ? source : source + 1) }
                precondition(expected[move.destination] == dragged)
                for (slot, item) in expected.enumerated() where item < count {
                    precondition(move.position(of: item) == slot)
                }
            }
        }
    }

    private static func verifyDockPaging(_ grid: GridGeometry) {
        // Simulate a secondary display and exercise both sides in local coordinates.
        let frame = CGRect(origin: CGPoint(x: -grid.size.width, y: 200), size: grid.size)
        for side in ["left", "right"] {
            let left = side == "left"
            let direction = left ? -1 : 1
            func point(_ distance: CGFloat) -> CGPoint {
                CGPoint(x: left ? distance : frame.width - distance, y: grid.center(0).y)
            }
            func region(_ width: CGFloat) -> DockRegion {
                let visible = frame.divided(atDistance: width, from: left ? .minXEdge : .maxXEdge).remainder
                return DockRegion(frame: frame, visible: visible, orientation: side)
            }

            // A 68 pt Dock previously swallowed the entire 69.8 pt strip.
            let pinned = region(68)
            precondition(pinned.contains(point(70)) && !pinned.contains(point(71)))
            precondition(grid.pageDirection(at: point(70), avoiding: pinned) == 0)
            for distance in [71, 82, 93] {
                let location = point(CGFloat(distance))
                precondition(grid.pageDirection(at: location, avoiding: pinned) == direction)
                precondition(grid.pageDirection(at: location) == 0) // whole folder
            }
            precondition(grid.pageDirection(at: point(95), avoiding: pinned) == 0)
            precondition(grid.pageDirection(at: point(frame.width - 10), avoiding: pinned) == -direction)
            precondition(grid.pageDirection(at: point(frame.width - 82), avoiding: pinned) == 0)
            precondition(grid.pageDirection(at: CGPoint(x: point(82).x, y: grid.dotY), avoiding: pinned) == 0)

            // An oversized Dock leaves a narrower strip, preserving the outer insertion gap.
            let wide = region(128)
            precondition(grid.pageDirection(at: point(135), avoiding: wide) == direction)
            precondition(grid.pageDirection(at: point(140), avoiding: wide) == 0)
            for width: CGFloat in [0, 32] {
                let dock = region(width)
                precondition(grid.pageDirection(at: point(69), avoiding: dock) == direction)
                precondition(grid.pageDirection(at: point(70), avoiding: dock) == 0)
            }
        }
        let bottom = DockRegion(frame: frame, visible: frame.divided(atDistance: 68, from: .minYEdge).remainder,
                                orientation: "bottom")
        precondition(bottom.contains(CGPoint(x: 10, y: frame.height - 70)))
        for x: CGFloat in [1, 71, frame.width - 71, frame.width - 1] {
            let p = CGPoint(x: x, y: grid.center(0).y)
            precondition(grid.pageDirection(at: p, avoiding: bottom) == grid.pageDirection(at: p))
        }

        let small = GridGeometry(size: CGSize(width: 1024, height: 768), safeTop: 0)
        let screen = CGRect(origin: .zero, size: small.size)
        let dock = DockRegion(frame: screen, visible: screen.divided(atDistance: 40, from: .minXEdge).remainder,
                              orientation: "left")
        let gap = CGPoint(x: small.center(0).x - small.dx / 2, y: small.center(0).y)
        precondition(!dock.contains(gap) && small.pageDirection(at: gap, avoiding: dock) == 0)
        precondition(small.pageDirection(at: CGPoint(x: 43, y: gap.y), avoiding: dock) == 0)
    }

    static func main() {
        let ref = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        verifyDockPaging(ref)
        let dock = GridGeometry(size: ref.size, safeTop: 38, dockHeight: 78)
        precondition(dock.dotY == ref.dotY - 78 && dock.tile(dock.capacity - 1).maxY < dock.dotY - 8)
        precondition(ref.columns == 7 && ref.rows == 5 && ref.capacity == 35)
        precondition(ref.search == CGRect(x: 629, y: 56, width: 254, height: 36))
        precondition(ref.feedbackArea == CGRect(x: 915, y: 46, width: 581, height: 56))
        precondition(abs(ref.dx - 173) < 1 && abs(ref.dy - 162) < 1)
        for count in [0, 1, ref.capacity, 2 * ref.capacity + 3] { verifyReorder(count: count) }
        let small = GridGeometry(folderFor: ref, appCount: 2)
        precondition(small.size == CGSize(width: 1258, height: 210))
        precondition(GridGeometry(folderFor: ref, appCount: 37).capacity == 35)
        let screens = [(800,600,78), (1024,640,78), (1024,768,0), (1204,753,78), (1280,720,78),
                       (1280,832,128), (1366,768,78), (1408,881,128), (1440,900,0), (1470,956,78),
                       (1512,982,0), (1512,993,78), (1710,1107,78), (1728,1117,0), (1736,1133,78),
                       (1920,1080,0), (1080,1920,0), (2240,1260,78), (2560,1440,0)]
        for (w,h,dockHeight) in screens {
            let g = GridGeometry(size: CGSize(width: w, height: h), safeTop: 38, dockHeight: CGFloat(dockHeight))
            precondition(g.columns == 7 && g.rows == 5 && g.capacity == 35)
            let area = g.feedbackArea
            precondition(g.search.midX == g.size.width / 2 && g.search.midY == area.midY)
            precondition(area.minX == g.search.maxX + 32 && area.maxX == g.size.width - 16)
            precondition(area.minY >= 38 && area.maxY < g.tile(0).minY)
            precondition(GridGeometry(folderFor: g, appCount: 5).feedbackArea == .zero)
            precondition(g.dotY + 16 <= CGFloat(h - dockHeight))
            func checkLabel(_ grid: GridGeometry, _ slot: Int) {
                let tile = grid.tile(slot)
                let labelTop = (grid.center(slot).y - tile.minY + grid.icon / 2 + 1).rounded()
                precondition(labelTop + 20 <= tile.height)
            }
            for row in 0..<(g.rows - 1) {
                for column in 0..<(g.columns - 1) {
                    let start = row * g.columns + column
                    func shifted(_ x: CGFloat, _ y: CGFloat) -> Int {
                        g.largeFolderSlot(from: start, translation: CGSize(width: x * g.dx, height: y * g.dy))
                    }
                    precondition(shifted(0.49, -0.49) == start && shifted(-0.49, 0.49) == start)
                    precondition(shifted(0.51, 0) == (column < g.columns - 2 ? start + 1 : start))
                    precondition(shifted(-0.51, 0) == (column > 0 ? start - 1 : start))
                    precondition(shifted(0, 0.51) == (row < g.rows - 2 ? start + g.columns : start))
                    precondition(shifted(0, -0.51) == (row > 0 ? start - g.columns : start))
                    precondition(shifted(-20, -20) == 0)
                    precondition(shifted(20, 20) == (g.rows - 2) * g.columns + g.columns - 2)
                }
            }
            for count in [2, g.columns, g.columns + 1, g.capacity, g.capacity + 1] {
                let folder = GridGeometry(folderFor: g, appCount: count)
                precondition(folder.columns == g.columns && folder.icon == g.icon)
                precondition(folder.size.width < g.size.width && folder.size.height < g.size.height)
                precondition(folder.rows == min(g.rows, (count + g.columns - 1) / g.columns))
                let bounds = CGRect(origin: .zero, size: folder.size)
                for slot in 0..<folder.capacity {
                    precondition(bounds.contains(folder.tile(slot)))
                    checkLabel(folder, slot)
                    if count > g.capacity { precondition(folder.tile(slot).maxY <= folder.dotY - 16) }
                }
            }
            precondition(g.pageDirection(at: CGPoint(x: 1, y: g.search.midY)) == 0)
            precondition(g.pageDirection(at: CGPoint(x: g.size.width - 1, y: g.dotY)) == 0)
            // Halve the actual strip, including when the outer insertion gap limits it.
            let oldWidth = min(g.size.width * 0.10, g.center(0).x - g.dx / 2 - 12)
            let leftBoundary = oldWidth / 2
            let rightBoundary = g.size.width - leftBoundary
            let top = g.tile(0).minY, bottom = g.tile(g.capacity - 1).maxY
            precondition(g.pageDirection(at: CGPoint(x: leftBoundary.nextDown, y: top)) == -1)
            precondition(g.pageDirection(at: CGPoint(x: leftBoundary, y: top)) == 0)
            precondition(g.pageDirection(at: CGPoint(x: rightBoundary.nextDown, y: bottom)) == 0)
            precondition(g.pageDirection(at: CGPoint(x: rightBoundary, y: bottom)) == 1)
            precondition(g.pageDirection(at: CGPoint(x: 1, y: top.nextDown)) == 0)
            precondition(g.pageDirection(at: CGPoint(x: g.size.width - 1, y: bottom.nextUp)) == 0)
            var previous = [CGRect]()
            for i in 0..<g.capacity {
                let tile = g.tile(i)
                checkLabel(g, i)
                precondition(tile.contains(g.center(i)))
                precondition(tile.minY >= g.search.maxY && tile.maxY < g.dotY-10)
                precondition(tile.minX >= 0 && tile.maxX <= CGFloat(w))
                precondition(previous.allSatisfy { !$0.intersects(tile) })
                previous.append(tile)
                let center = g.center(i)
                let before = CGPoint(x: center.x - g.dx / 2, y: center.y)
                let after = CGPoint(x: center.x + g.dx / 2, y: center.y)
                precondition(g.pageDirection(at: CGPoint(x: 1, y: center.y)) == -1)
                precondition(g.pageDirection(at: CGPoint(x: g.size.width - 1, y: center.y)) == 1)
                precondition(g.pageDirection(at: before) == 0 && g.pageDirection(at: after) == 0)
                precondition(g.insertion(near: before, count: g.capacity) == i)
                precondition(g.insertion(near: after, count: g.capacity) == min(g.capacity - 1, i + 1))
                precondition(g.insertion(near: after, count: 2) == min(2, i + 1))
                // A folder can occupy every slot, including the last on a full page.
                for source in [0, g.capacity - 1] {
                    let gap = g.insertion(near: center, count: g.capacity, moving: source)
                    precondition(GridReorder(source: source, gap: gap).destination == i)
                    precondition(g.insertion(near: before, count: g.capacity, moving: source) == i)
                    precondition(g.insertion(near: after, count: g.capacity, moving: source) == i + 1)
                }
            }
            // A source on either side leaves the first slot available and
            // displaces the tail of a full destination in the same way.
            let left = CGPoint(x: g.center(0).x - g.dx / 2, y: g.center(0).y)
            let last = g.center(g.capacity - 1)
            let right = CGPoint(x: last.x + g.dx / 2, y: last.y)
            for source in [-g.capacity, -1, g.capacity, g.capacity * 2] {
                let leading = g.insertion(near: left, count: g.capacity, moving: source)
                let trailing = g.insertion(near: right, count: g.capacity, moving: source)
                precondition(leading == 0)
                precondition(trailing == g.capacity - 1)
            }
            precondition(g.insertion(near: left, count: 1, moving: -1) == 0)
            precondition(g.insertion(near: right, count: 1, moving: -1) == 1)
            precondition(g.insertion(near: .zero, count: g.capacity) == 0)
            let end = CGPoint(x: g.size.width, y: g.size.height)
            precondition(g.insertion(near: end, count: g.capacity) == g.capacity - 1)
            precondition(g.insertion(near: end, count: 0) == 0)
            precondition(g.insertion(near: end, count: g.capacity + 5, moving: 0) == g.capacity)
            precondition(g.insertion(near: end, count: 3, moving: 0) == 3)
        }
        var pan = PageDrag()
        pan.begin(position: 0, time: 0)
        let bounce = pan.move(by: -0.5, time: 0.2, lastPage: 3)
        precondition(bounce < 0 && bounce > -0.15)
        precondition(pan.target(lastPage: 3, time: 0.25) == 0)
        pan.begin(position: 1, time: 1)
        _ = pan.move(by: 0.12, time: 1.18, lastPage: 3)
        precondition(pan.target(lastPage: 3, time: 1.22) == 2)
        precondition(pan.target(lastPage: 3, time: 1.22, cancelled: true) == 1)
        pan.begin(position: 1.42, time: 2)
        _ = pan.move(by: -0.28, time: 2.04, lastPage: 3)
        precondition(pan.target(lastPage: 3, time: 2.06) == 1)
        pan.begin(position: 3, time: 3)
        let over = pan.move(by: 1.2, time: 3.02, lastPage: 3)
        precondition(over > 3 && over < 3.17)
        precondition(pan.target(lastPage: 3, time: 3.04) == 3)
        var horizontal = ScrollAxis()
        precondition(horizontal.take(dx: -1, dy: 1) == 0)
        precondition(horizontal.take(dx: -10, dy: 8) == -11)
        precondition(horizontal.take(dx: -8, dy: 10) == -8)
        precondition(horizontal.take(dx: 5, dy: -10) == 5)
        var vertical = ScrollAxis()
        precondition(vertical.take(dx: -1, dy: 6) == 6)
        precondition(vertical.take(dx: -7, dy: 2) == 2)
        precondition(pan.releaseVelocity(at: 3.04) > 0 && pan.releaseVelocity(at: 3.2) == 0)
        let period = 1.0 / 60
        var samples = PageSamples(0, at: 0)
        samples.append(0.6, at: period)
        precondition(samples.position(at: period) == 0)
        precondition(abs(samples.position(at: 1.5 * period) - 0.3) < 0.0001)
        samples.append(0.2, at: 2 * period)
        precondition(abs(samples.position(at: 2.5 * period) - 0.4) < 0.0001)
        precondition(samples.position(at: 0.5) == 0.2)
        samples.append(0.7, at: 1.0)
        precondition(abs(samples.position(at: 0.75) - 0.2) < 0.0001)
        precondition(samples.position(at: 1.1) == 0.7)
        for d: CGFloat in [-1, -0.25, 0.2, 1] {
            for v: CGFloat? in [nil, 0, -9, 1, 12] {
                let curve = PageSnap(distance: d, velocity: v)
                let timing = curve.timingFunction
                var first = [Float](repeating: 0, count: 2)
                var second = first
                timing.getControlPoint(at: 1, values: &first)
                timing.getControlPoint(at: 2, values: &second)
                precondition(abs(first[0] - 1.0/3) < 0.00001 && abs(second[0] - 2.0/3) < 0.00001)
                let slope = v.map { min(3, max(0, $0 * curve.duration / d)) } ?? 1.5
                var previous: CGFloat = 0
                for i in 0...100 {
                    let t = CGFloat(i)/100
                    let y1 = 3 * CGFloat(first[1]) * t * (1-t) * (1-t)
                    let y2 = 3 * CGFloat(second[1]) * t * t * (1-t)
                    let progress = y1 + y2 + t*t*t
                    let original = t*t*(3-2*t) + slope*t*(1-t)*(1-t)
                    precondition(abs(progress - original) < 0.00001 && progress >= previous)
                    precondition(abs(curve.progress(at: t * curve.duration) - progress) < 0.00001)
                    previous = progress
                }
            }
        }
        print("Grid and paging tests passed")
    }
}
