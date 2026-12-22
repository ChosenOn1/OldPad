import AppKit
import QuartzCore

/// Runs in the test launcher, with a real panel. Never posts system events.
/// CADisplayLink drives the synthetic input. Only the Metal drawable's
/// presentedTime is used for presentation and pixel-motion rates.
@MainActor
final class PagingBenchmark: NSObject {
    private var link: CADisplayLink?
    private weak var deck: PageDeck?
    private var previous: TimeInterval = 0
    private var started: TimeInterval = 0
    private var lastProgress: CGFloat = 0
    private var released = false
    private var direction: CGFloat = 0
    private var distance: CGFloat = 0
    private var gaps = [Double]()
    private var touchGaps = [Double]()
    private var dragCosts = [Double]()
    private var periods = [Double]()
    private var turns = 0
    private var active = false
    private var manual = false
    private var reversing = false
    private var windows = [Range<CFTimeInterval>]()
    private var presented = [CFTimeInterval: (pixel: Int, snapping: Bool)]()
    private var dualLayerFrames = 0
    private var offsetConflicts = 0
    private var sampledLayers = 0
    private var neitherLayerFrames = 0
    private var metalOnlyFrames = 0
    private var probe: DispatchSourceTimer?
    private var moving = false
    private var landed: Double?
    private var lastProbe: Double?
    private var work = [String: [Double]]()
    private var turnGaps = [Double]()
    private var builtViews = false

    // Replay only inside this window. Timer intervals measure main-queue
    // responsiveness, not the refresh rate of the system pointer.
    private func startProbe(_ deck: PageDeck) {
        deck.onPagingWork = { [weak self] task, start in
            guard let self else { return }
            if task == "landed" { self.landed = start; return }
            if task == "views" { self.builtViews = true }
            self.work[task, default: []].append((CACurrentMediaTime()-start)*1000)
        }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(8_333_333))
        timer.setEventHandler { [weak self] in self?.probeTick() }
        probe = timer
        timer.resume()
    }

    private func probeTick() {
        guard active, released, let deck, let window = deck.window else { lastProbe = nil; return }
        let now = CACurrentMediaTime()
        if let previous = lastProbe, let landed, now >= landed {
            turnGaps.append((now-previous)*1000)
        }
        lastProbe = now
        guard moving else { return }
        let x = deck.bounds.width * (0.5 + 0.38 * sin((now-started)*10))
        let p = deck.convert(CGPoint(x: x, y: deck.bounds.midY), to: nil)
        if let event = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil,
                                         eventNumber: 0, clickCount: 0, pressure: 0) {
            let t = CACurrentMediaTime()
            window.sendEvent(event)
            work["move", default: []].append((CACurrentMediaTime()-t)*1000)
        }
    }

    // Inspect the app's presentation tree at the drawable callback. This
    // samples layer state, not a screen recording or panel response time.
    private func sampleLayers(position: CGFloat, width: CGFloat) {
        guard let deck, let overlay = deck.superview?.subviews
            .compactMap({ $0.layer as? CAMetalLayer }).first,
            let gpu = overlay.presentation() else { return }
        let page = Int(position.rounded())
        guard let group = deck.subviews.first(where: {
            ($0.subviews.first as? Tile)?.number == page * deck.geo.capacity
        })?.layer, let native = group.presentation() else { return }
        sampledLayers += 1
        let metalShown = !gpu.isHidden && gpu.opacity > 0 && (gpu.mask?.bounds.height ?? gpu.bounds.height) > 1
        let nativeShown = !native.isHidden && native.opacity > 0
        if !metalShown && !nativeShown { neitherLayerFrames += 1 }
        if metalShown && !nativeShown { metalOnlyFrames += 1 }
        guard metalShown && nativeShown else { return }
        dualLayerFrames += 1
        let nativePosition = CGFloat(page) - native.sublayerTransform.m41 / deck.bounds.width
        print("Handoff conflict on turn \(turns + 1), Metal \(position), AppKit \(nativePosition)")
        if abs(nativePosition - position) * width > 1 { offsetConflicts += 1 }
    }

    func run(on deck: PageDeck) async {
        guard deck.pageCount >= 2, let screen = deck.window?.screen else {
            print("FAIL need two or more pages and a screen"); exit(1)
        }
        self.deck = deck
        if CommandLine.arguments.contains("--settle-refresh") {
            await checkRefresh(deck, screen: screen)
            return
        }
        manual = CommandLine.arguments.contains("--manual-replay")
        print("Paging on \(screen.frame.size), max \(screen.maximumFramesPerSecond) Hz, \(deck.count) apps")
        deck.go(0)
        try? await Task.sleep(nanoseconds: 520_000_000)
        let width = deck.convertToBacking(deck.bounds).width
        let inspect = CommandLine.arguments.contains("--check-handoff")
        if CommandLine.arguments.contains("--pointer-replay") { startProbe(deck) }
        deck.onMetalPresented = { [weak self] time, position, snapping in
            guard time > 0, time.isFinite, position.isFinite else { return }
            if inspect { self?.sampleLayers(position: position, width: width) }
            // One position per physical presentation, even if handlers repeat.
            self?.presented[time] = (Int((position * width).rounded()), snapping)
        }
        let link = deck.displayLink(target: self, selector: #selector(tick(_:)))
        if manual {
            let hz = Float(screen.maximumFramesPerSecond)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
        }
        self.link = link
        link.add(to: .main, forMode: .common)
        let last = min(3, deck.pageCount - 1)
        for cycle in 0..<2 {
            for target in Array(1...last) + Array((0..<last).reversed()) {
                direction = target > deck.page ? 1 : -1
                reversing = manual && cycle == 1
                distance = cycle == 0 ? 0.62 : 0.28
                if probe != nil {
                    reversing = false
                    distance = 0.62
                    moving = (turns + cycle) % 2 == 1
                    landed = nil
                    lastProbe = nil
                    builtViews = false
                    turnGaps.removeAll(keepingCapacity: true)
                }
                lastProgress = 0
                started = 0
                released = false
                active = true
                for _ in 0..<120 where active { try? await Task.sleep(nanoseconds: 12_000_000) }
                check(!active && deck.page == target, "swipe target \(target)")
                check(deck.subviews.count <= 3, "view bound")
                if inspect {
                    let overlays = deck.superview?.subviews.compactMap { $0.layer as? CAMetalLayer } ?? []
                    let covered = overlays.allSatisfy { ($0.presentation()?.mask?.bounds.height ?? .infinity) <= 1 }
                    let restored = deck.subviews.allSatisfy { $0.layer?.presentation()?.opacity == 1 }
                    check(!deck.metalActive && restored && covered, "native grid alone after turn \(turns + 1)")
                }
                if probe != nil {
                    check(landed != nil && !turnGaps.isEmpty, "observed landing")
                    let mode = moving ? "moving" : "still"
                    work[mode, default: []] += turnGaps
                    work[builtViews ? "loading" : "ready", default: []] += turnGaps
                    print(String(format: "Pointer turn %d %@ loading=%d max gap %.2f ms", turns+1, mode, builtViews ? 1 : 0, turnGaps.max()!))
                }
                turns += 1
            }
        }
        link.invalidate()
        self.link = nil
        deck.onMetalPresented = nil
        probe?.cancel()
        probe = nil
        deck.onPagingWork = nil
        for name in work.keys.sorted() {
            let values = work[name]!
            report(values, "Probe \(name) n=\(values.count) above12.5=\(values.filter { $0 > 12.5 }.count)")
        }
        let nominal = percentile(periods, 0.5)
        let period = percentile(gaps, 0.5)
        let stalls = gaps.filter { $0 > period * 1.5 }.count
        print(String(format: "Input callbacks over %d turns, %d intervals, nominal %.2f ms, observed %.2f ms, %d gaps > 1.5x observed",
                     turns, gaps.count, nominal, period, stalls))
        report(gaps, "input driver callback")
        print("During finger contact: \(touchGaps.count) intervals, \(touchGaps.filter { $0 > period * 1.5 }.count) gaps > 1.5x")
        print("Intervals over 25 ms: \(touchGaps.filter { $0 > 25 }.count) during contact, \(gaps.filter { $0 > 25 }.count) overall")
        report(touchGaps, "contact callback")
        report(dragCosts, "drag handler")
        let hz = screen.maximumFramesPerSecond
        let drags = reportMetal(snapping: false, hz: hz)
        let snaps = reportMetal(snapping: true, hz: hz)
        if inspect {
            print("Handoff samples \(sampledLayers), both layers visible \(dualLayerFrames), offsets differ > 1 px \(offsetConflicts)")
            print("Handoff metal only \(metalOnlyFrames), neither visible \(neitherLayerFrames)")
            check(metalOnlyFrames >= turns && sampledLayers > metalOnlyFrames, "sampled both sides of handoff")
            check(dualLayerFrames == 0 && neitherLayerFrames == 0, "exactly one grid visible at handoff")
        }
        if CommandLine.arguments.contains("--require-metal") {
            check(drags == turns && snaps == turns, "visible Metal movement during every drag and snap")
        }
        fflush(stdout)
    }

    // Drive the gesture with sleeps. An always-running CADisplayLink in
    // the benchmark would change the refresh behavior we want to measure.
    private func checkRefresh(_ deck: PageDeck, screen: NSScreen) async {
        var stamps = [Double]()
        var polls = [Double]()
        check(screen.maximumFramesPerSecond > 60 && !ProcessInfo.processInfo.isLowPowerModeEnabled,
              "high-refresh display with low power mode off")
        let compare = CommandLine.arguments.contains("--compare-indicator")
        let notify = deck.onPage
        print("Screen max \(screen.maximumFramesPerSecond), variable interval \(screen.minimumRefreshInterval)...\(screen.maximumRefreshInterval)")
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(2))
        let minGap = 0.5 / Double(max(1, screen.maximumFramesPerSecond))
        timer.setEventHandler {
            polls.append(CACurrentMediaTime())
            let stamp = screen.lastDisplayUpdateTimestamp
            // The same update can be reported with small timestamp revisions.
            if stamp > (stamps.last ?? 0) + minGap { stamps.append(stamp) }
        }
        timer.resume()
        defer {
            timer.cancel()
            deck.onPage = notify
            deck.onPagingWork = nil
        }
        deck.onPagingWork = { [weak self] task, time in
            if task == "landed" { self?.landed = time }
        }
        func describe(_ name: String, _ start: Double, _ duration: Double) {
            let ticks = stamps.filter { $0 >= start && $0 < start + duration }
            let samples = polls.filter { $0 >= start && $0 < start + duration }
            let gaps = zip(ticks.dropFirst(), ticks).map { ($0 - $1) * 1000 }
            let polling = zip(samples.dropFirst(), samples).map { ($0 - $1) * 1000 }
            let first = ((ticks.first ?? start + duration) - start) * 1000
            print(String(format: "Refresh %@ count=%d observed=%.1f/s first=%.2fms p50=%.2fms p95=%.2fms max=%.2fms pollMax=%.2fms",
                         name, ticks.count, Double(ticks.count) / duration, first, percentile(gaps, 0.5),
                         percentile(gaps, 0.95), gaps.max() ?? 0, polling.max() ?? 0))
        }
        deck.go(0)
        try? await Task.sleep(nanoseconds: 900_000_000)
        describe("rest", CACurrentMediaTime() - 0.48, 0.48)
        for turn in 0..<8 {
            // Repeat the same route with each leg in both conditions.
            let trial = !compare || [1, 2, 4, 7].contains(turn)
            deck.onPage = { index, count, animate in notify?(index, count, animate && trial) }
            landed = nil
            let forward = deck.pageCount > 2 ? turn % 4 < 2 : turn.isMultiple(of: 2)
            let sign: CGFloat = forward ? -1 : 1
            let target = deck.page + (forward ? 1 : -1)
            deck.scroll(dx: 0, dy: 0, phase: .began, time: CACurrentMediaTime())
            for _ in 0..<24 {
                try? await Task.sleep(nanoseconds: 16_666_667)
                deck.scroll(dx: sign * deck.bounds.width / 40, dy: 0, phase: .changed, time: CACurrentMediaTime())
            }
            deck.scroll(dx: 0, dy: 0, phase: .ended, time: CACurrentMediaTime())
            for _ in 0..<90 {
                if landed != nil { break }
                try? await Task.sleep(nanoseconds: 8_000_000)
            }
            guard let t = landed else { check(false, "no Metal landing on \(turn)"); return }
            check(deck.page == target, "settled on expected page")
            try? await Task.sleep(nanoseconds: 1_290_000_000)
            let tag = trial ? "indicator" : "baseline"
            describe("moving-\(turn)", t - 0.40, 0.40)
            describe("\(tag)-\(turn)", t, 0.5)
            describe("idle-\(turn)", t + 0.75, 0.5)
            fflush(stdout)
        }
    }

    private func reportMetal(snapping: Bool, hz: Int) -> Int {
        let phase = snapping ? "snap" : "drag"
        let frames = presented.filter { $0.value.snapping == snapping }.sorted { $0.key < $1.key }
        let longGap = 1500.0 / Double(max(hz, 1))
        var intervals = [Double]()
        var changes = [Double]()
        var covered = 0
        for (i, window) in windows.enumerated() {
            let segment = frames.filter { window.contains($0.key) }
            guard let first = segment.first, let last = segment.last, last.key > first.key else {
                if !presented.isEmpty { print("Metal \(phase) turn \(i+1) insufficient presentations") }
                continue
            }
            // Reset both baselines at phase and turn boundaries. Preserve
            // repeated pixels and all long gaps in the shared denominator.
            var lastChange = first.key
            let before = changes.count
            for (a, b) in zip(segment, segment.dropFirst()) {
                intervals.append((b.key - a.key) * 1000)
                if a.value.pixel != b.value.pixel {
                    changes.append((b.key - lastChange) * 1000)
                    lastChange = b.key
                }
            }
            let changed = changes.count - before
            if changed > 0 { covered += 1 }
            let elapsed = last.key - first.key
            print(String(format: "Metal %@ turn %d, %.2f presented Hz, %.2f changed Hz", phase, i+1,
                         Double(segment.count - 1) / elapsed, Double(changed) / elapsed))
        }
        print("Metal \(phase) movement in \(covered)/\(turns) turns")
        let seconds = intervals.reduce(0, +) / 1000
        guard seconds > 0 else { return covered }
        print(String(format: "Metal %@ over %.3f s, %.2f presented Hz, %.2f changed Hz, %d repeated positions, %d/%d gaps > %.2f ms",
                     phase, seconds, Double(intervals.count) / seconds, Double(changes.count) / seconds,
                     intervals.count - changes.count, intervals.filter { $0 > longGap }.count, intervals.count, longGap))
        report(intervals, "Metal \(phase) presentation")
        if !changes.isEmpty { report(changes, "Metal \(phase) pixel change") }
        return covered
    }

    private func percentile(_ values: [Double], _ part: Double) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1)*part)]
    }

    private func report(_ times: [Double], _ name: String) {
        print(String(format: "%@ ms: p50 %.3f, p95 %.3f, p99 %.3f, max %.3f", name,
                     percentile(times, 0.50), percentile(times, 0.95),
                     percentile(times, 0.99), times.max() ?? 0))
    }

    private func check(_ success: Bool, _ label: String) {
        guard success else { print("FAIL \(label)"); exit(1) }
    }

    @objc private func tick(_ sender: CADisplayLink) {
        guard let deck, active else { return }
        let now = CACurrentMediaTime()
        if started == 0 {
            started = now
            deck.scroll(dx: 0, dy: 0, phase: .began, time: now)
        } else {
            periods.append((sender.targetTimestamp-sender.timestamp)*1000)
            gaps.append((now-previous)*1000)
            if !released { touchGaps.append((now-previous)*1000) }
        }
        previous = now
        let duration = manual ? (reversing ? 0.62 : 0.44) : 0.225
        // Allow the final drawable of a 400 ms snap to reach the display.
        if now-started >= duration + 0.55 {
            windows.append(started..<now)
            active = false
            return
        }
        guard !released else { return }
        let progress = min(1, (now-started)/duration)
        let movement: CGFloat
        if reversing {
            // Cross the midpoint, back up, then finish in the original direction.
            if progress < 0.42 {
                movement = progress / 0.42 * 0.58
            } else if progress < 0.7 {
                movement = 0.58 - (progress - 0.42) / 0.28 * 0.22
            } else {
                movement = 0.36 + (progress - 0.7) / 0.3 * 0.36
            }
        } else {
            movement = progress * distance
        }
        let amount = direction * (movement-lastProgress)
        lastProgress = movement
        let before = CACurrentMediaTime()
        deck.scroll(dx: -amount * deck.bounds.width, dy: 0, phase: .changed, time: now)
        dragCosts.append((CACurrentMediaTime()-before)*1000)
        if progress == 1 {
            released = true
            deck.scroll(dx: 0, dy: 0, phase: .ended, time: now)
        }
    }
}
