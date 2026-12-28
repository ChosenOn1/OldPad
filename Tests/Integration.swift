import AppKit
import Metal
import QuartzCore

@MainActor
private final class PanelLifetime {
    weak var window: LauncherPanel?
    weak var view: Surface?
    weak var layer: CALayer?

    init(_ app: AppDelegate) {
        window = app.panel
        view = app.surface
        layer = app.surface?.layer
    }

    var report: String {
        "released window=\(window == nil) surface=\(view == nil) layer=\(layer == nil)"
    }
}

// This source is only linked into a separate test process. It never sends
// input to the system or reads other windows. Only dedicated test hosts are launched.
extension AppDelegate {
    private func log(_ message: String) {
        print(message)
        fflush(stdout)
    }

    private func sample(_ label: String) {
        var usage = rusage_info_v4()
        let code = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        if code == 0 {
            let mib = Double(usage.ri_phys_footprint) / 1048576
            log(String(format: "%@ = %.2f MiB", label, mib))
        }
    }

    private func capture(_ label: String) {
        // The test panel can include local application names, icons and wallpaper.
        let arguments = CommandLine.arguments
        guard arguments.contains("--capture"), !arguments.contains("--no-capture") else { return }
        guard let view = surface, let root = view.layer else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
        let w = Int(view.bounds.width)
        let h = Int(view.bounds.height)
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        if root.isGeometryFlipped {
            context.translateBy(x: 0, y: CGFloat(h))
            context.scaleBy(x: 1, y: -1)
        }
        root.render(in: context)
        guard let image = context.makeImage() else { return }
        let frame = NSBitmapImageRep(cgImage: image)
        let data = frame.representation(using: .png, properties: [:])
        try? data?.write(to: URL(fileURLWithPath: ".build/\(label).png"))
    }

    private func press(_ code: UInt16) {
        guard let panel, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        panel.sendEvent(event)
    }

    private func check(_ success: Bool, _ message: String) {
        if !success {
            log("FAIL \(message)")
            exit(1)
        }
        log("OK \(message)")
    }

    private func verifyBitmaps(_ message: String) {
        guard let deck = surface?.deck else { check(false, message); return }
        let expected = min(deck.geo.capacity, deck.count - deck.geo.capacity * deck.page)
        let tiles = deck.subviews.flatMap { $0.subviews }.compactMap { $0 as? Tile }
            .filter { $0.number / deck.geo.capacity == deck.page }
        let drawn = tiles.compactMap { tile in
            (tile.subviews.first as? BitmapView)?.layer?.contents
        }
        check(drawn.count == expected, "\(message) (\(drawn.count)/\(expected))")
    }

    private func checkPagingGestures(_ deck: PageDeck, _ window: LauncherPanel) async {
        let requireMetal = CommandLine.arguments.contains("--require-metal")
        let forceCA = CommandLine.arguments.contains("--force-ca")
        if requireMetal {
            check(deck.pageCount > 1 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                  "Metal gesture test has multiple pages and animations enabled")
        }
        guard deck.pageCount > 1 else { return }
        let width = deck.bounds.width
        func pageLayer(_ number: Int) -> CALayer? {
            deck.subviews.first { ($0.subviews.first as? Tile)?.number == number * deck.geo.capacity }?.layer
        }
        func gridRestored() -> Bool {
            let overlays = deck.superview?.subviews.compactMap { $0.layer as? CAMetalLayer } ?? []
            return !deck.metalActive && deck.subviews.allSatisfy { $0.layer?.opacity == 1 }
                && overlays.allSatisfy { ($0.mask?.bounds.height ?? .infinity) <= 1 }
        }
        func waitForHandoff() async {
            for _ in 0..<24 {
                if !deck.metalActive || pageLayer(0)?.opacity == 0 { return }
                await delay(10)
            }
        }
        deck.go(0)
        await delay(450)
        let start = CACurrentMediaTime()
        deck.scroll(dx: 0, dy: 0, phase: .began, time: start)
        deck.scroll(dx: -width * 0.5, dy: 1, phase: .changed, time: start+0.1)
        check(deck.qaVisiblePosition == 0.5, "first drag delta is immediate")
        if deck.metalActive {
            let gpu = deck.superview?.subviews.compactMap { $0.layer as? CAMetalLayer }.first
            check((gpu?.mask?.bounds.height ?? .infinity) <= 1 && pageLayer(0)?.opacity == 1,
                  "native grid alone before first drawable")
        }
        await waitForHandoff()
        await delay(120)
        let offsets = deck.subviews.compactMap { $0.layer?.sublayerTransform.m41 }
        log("Drag midpoint Metal=\(deck.metalActive), page position=\(deck.qaVisiblePosition), offsets=\(offsets)")
        check(offsets.contains(-width/2) && offsets.contains(width/2), "both pages at midpoint")
        if requireMetal { check(deck.metalActive, "Metal handles the warmed drag") }
        if forceCA { check(!deck.metalActive, "forced Core Animation drag") }
        if deck.metalActive {
            let gpu = deck.superview?.subviews.compactMap { $0.layer as? CAMetalLayer }.first
            check(abs(deck.qaVisiblePosition - 0.5) * width <= 1 &&
                  gpu != nil && (gpu?.mask == nil || gpu?.mask?.bounds.height == gpu?.bounds.height) &&
                  pageLayer(0)?.opacity == 0 && pageLayer(1)?.opacity == 0,
                  "Metal presents the midpoint with the underlying pages hidden")
        } else {
            // CALayer.render(in:) can't read the drawable from CAMetalLayer.
            autoreleasepool { capture("halfway") }
        }

        let original = deck.onPress
        var hit: Int?
        let apps = catalog ?? []
        deck.onPress = { entry in hit = apps.firstIndex { $0.url == entry.url } }
        func click(_ slot: Int, offset: CGFloat) {
            hit = nil
            let center = deck.geo.center(slot)
            let point = deck.convert(CGPoint(x: center.x + offset, y: center.y), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: 1)!
                window.sendEvent(e)
            }
        }
        click(0, offset: width/2)
        check(hit == deck.geo.capacity, "correct hit on incoming page")
        deck.scroll(dx: width * 0.4, dy: 0, phase: .changed, time: start+0.3)
        deck.scroll(dx: 0, dy: 0, phase: .cancelled, time: start+0.32)
        await delay(450)
        check(deck.page == 0 && gridRestored() && deck.qaVisiblePosition == 0, "drag reversal and cancellation")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let key = "OldPad.pageSnap"
            let now = CACurrentMediaTime()
            deck.scroll(dx: -width * 0.23, dy: 0, phase: .began, time: now)
            await waitForHandoff()
            await delay(100)
            log("Before release Metal=\(deck.metalActive), position=\(deck.qaVisiblePosition), selection=\(String(describing: deck.selected))")
            deck.scroll(dx: 0, dy: 0, phase: .ended, time: now + 0.15)
            guard let outgoing = pageLayer(0), let incoming = pageLayer(1) else {
                check(false, "missing page layers after finger release")
                return
            }
            let metalSnap = deck.metalActive
            if requireMetal { check(metalSnap, "Metal continues through release") }
            if forceCA { check(!metalSnap, "forced Core Animation snap") }
            check(incoming.sublayerTransform.m41 == 0 && outgoing.sublayerTransform.m41 == -width,
                  "release commits the final page transforms")
            if metalSnap {
                check(incoming.animation(forKey: key) == nil && outgoing.animation(forKey: key) == nil,
                      "Metal is the sole snap driver")
            } else {
                guard let animation = incoming.animation(forKey: key) as? CABasicAnimation else {
                    check(false, "missing page animation after finger release")
                    return
                }
                check(animation.keyPath == "sublayerTransform", "snap animates the grid transform")
                if let hz = window.screen?.maximumFramesPerSecond, hz > 60 {
                    check(animation.preferredFrameRateRange.preferred == Float(hz), "snap prefers \(hz) Hz")
                }
            }
            await delay(105)
            let before: CGFloat
            if metalSnap {
                let position = deck.qaVisiblePosition
                check(deck.metalActive && position > 0.23 && position < 1,
                      "Metal presents an intermediate release position")
                // The outgoing page doesn't change selection on mouse-down.
                let slot = deck.geo.columns - 1
                click(slot, offset: -position * width)
                check(hit == slot, "mid-snap click hits the visible outgoing icon")
                before = -position * width
            } else {
                guard let x0 = outgoing.presentation()?.sublayerTransform.m41,
                      let x1 = incoming.presentation()?.sublayerTransform.m41 else {
                    check(false, "missing presentation layers")
                    return
                }
                log(String(format: "Presentation halfway, x = %.1f / %.1f pt", x0, x1))
                check(x0 < -width * 0.23 && x1 > 0 && abs(x1-x0-width) < 2, "pages move together after release")
                let slot = deck.geo.columns / 2
                let second = x1 < -x0
                click(slot, offset: second ? x1 : x0)
                check(hit == (second ? deck.geo.capacity : 0) + slot, "mid-snap click hits the visible icon")
                before = outgoing.presentation()?.sublayerTransform.m41 ?? x0
            }
            deck.scroll(dx: 0, dy: 0, phase: .began, time: now+0.26)
            let paused = outgoing.sublayerTransform.m41
            check(abs(paused-before) < width * 0.025 && incoming.animation(forKey: key) == nil,
                  "new drag takes over at the presentation position")
            deck.scroll(dx: width * 0.20, dy: 0, phase: .changed, time: now+0.30)
            check(abs(outgoing.sublayerTransform.m41 - paused - width * 0.20) < 1, "reverse drag is continuous")
            deck.scroll(dx: 0, dy: 0, phase: .ended, time: now+0.31)
            await delay(450)
            check(deck.page == 0 && gridRestored() && outgoing.sublayerTransform.m41 == 0 &&
                  outgoing.animation(forKey: key) == nil, "reverse snap finishes cleanly")
            deck.go(1)
            deck.go(0)
            check(gridRestored() && outgoing.sublayerTransform.m41 == 0 && outgoing.animation(forKey: key) == nil,
                  "retarget before first frame")
            if metalSnap {
                let t = CACurrentMediaTime()
                deck.scroll(dx: -width * 0.4, dy: 0, phase: .began, time: t)
                await waitForHandoff()
                await delay(100)
                deck.scroll(dx: 0, dy: 0, phase: .ended, time: t+0.1)
                await delay(60)
                check(deck.metalActive, "reload during Metal release")
                deck.display(apps, at: 0)
                check(gridRestored() && deck.page == 0, "reload stops Metal and restores the grid")
                await delay(450)
                check(gridRestored() && deck.qaVisiblePosition == 0, "late drawables cannot overwrite the reloaded page")
            }
            if deck.pageCount > 2 {
                deck.scroll(dx: -width * 0.6, dy: 0, phase: .began, time: CACurrentMediaTime())
                await delay(100)
                deck.go(2)
                let layers = (0...2).compactMap { pageLayer($0) }
                let animated = deck.metalActive || layers.allSatisfy { $0.animation(forKey: key) != nil }
                check(deck.subviews.count == 3 && layers.count == 3 && animated,
                      "all three pages prepared for a long snap")
                deck.display(apps, at: 0)
                check(gridRestored() && layers.allSatisfy { $0.animation(forKey: key) == nil } && deck.page == 0,
                      "reload cancels pending snap")
                await delay(360)
            }
        }
        deck.onPress = original
        deck.go(1)
        await delay(80)
        deck.go(0)
        await delay(460)
        check(deck.page == 0 && gridRestored(), "interrupted snap")
        for i in 1..<deck.pageCount {
            deck.go(i)
            await delay(95)
        }
        await delay(460)
        if deck.page != deck.pageCount-1 || deck.subviews.count > 3 || !gridRestored() {
            log("Rapid paging ended at \(deck.page) of \(deck.pageCount), views \(deck.subviews.count), " +
                "opacity \(deck.subviews.map { $0.layer?.opacity ?? -1 }), Metal \(deck.metalActive), " +
                "window active \(window.isKeyWindow)")
        }
        check(deck.page == deck.pageCount-1 && deck.subviews.count <= 3 && gridRestored(), "rapid paging")
        verifyBitmaps("final icons after rapid paging")
        if deck.pageCount >= 4 {
            // Start at page 2 with pages 1–3 loaded, then reverse while the
            // first page is only partly retired to make room for page 4.
            deck.display(apps, at: 1)
            await delay(750)
            var interrupted = false
            deck.onPagingWork = { [weak deck] task, _ in
                guard task == "eviction", let deck else { return }
                deck.onPagingWork = nil
                DispatchQueue.main.async { [weak deck] in
                    guard let deck, let group = deck.subviews.first(where: {
                        ($0.subviews.first as? Tile)?.number == 0
                    }), (1..<deck.geo.capacity).contains(group.subviews.count) else { return }
                    interrupted = true
                    deck.go(0)
                }
            }
            deck.go(2)
            await delay(850)
            deck.onPagingWork = nil
            check(interrupted && deck.page == 0 && deck.subviews.count <= 3, "returned to partially evicted page")
            let restored = deck.subviews.flatMap { $0.subviews }.compactMap { $0 as? Tile }
                .filter { $0.number < deck.geo.capacity }
            check(restored.map(\.number) == Array(0..<deck.geo.capacity) &&
                  restored.allSatisfy { $0.item.url == apps[$0.number].url }, "restored slots in order")
            verifyBitmaps("icons after interrupted eviction")
        }
        deck.go(0)
        await delay(400)
    }

    private func verifyContextMenu(_ window: LauncherPanel, _ ui: Surface) async {
        guard let tile = ui.deck.tile(at: 0),
              let more = ui.field.superview?.subviews.compactMap({ $0 as? NSButton }).first else {
            check(false, "menu checks need a visible first tile and search button")
            return
        }
        func probe(_ name: String, source: NSView, at location: NSPoint, open: () -> Void) async {
            let origin = window.convertPoint(toScreen: location)
            let point = NSPoint(x: origin.x + 36, y: origin.y - 18)
            func hit() -> Int { NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) }
            check(hit() == window.windowNumber, "launcher receives clicks before \(name)")
            let frame = source.frame
            var reachedMenu = false
            var minScale: CGFloat = 1
            var tracking: NSMenu?
            var started: CFTimeInterval = 0
            let begin: @MainActor @Sendable (NSMenu) -> Void = { menu in
                guard tracking == nil else { return }
                tracking = menu
                started = CACurrentMediaTime()
            }
            let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                object: nil, queue: .main) { note in
                if let menu = note.object as? NSMenu { MainActor.assumeIsolated { begin(menu) } }
            }
            // Sample the displayed layer during real menu tracking. Probe the first
            // row before cancelling, without choosing an item or sending global input.
            let sample: @MainActor @Sendable () -> Void = {
                guard let menu = tracking else { return }
                if let scale = source.layer?.presentation()?.transform.m11 {
                    minScale = min(minScale, scale)
                }
                guard CACurrentMediaTime() - started >= 0.35 else { return }
                let number = hit()
                reachedMenu = NSApp.windows.contains {
                    $0.windowNumber == number && $0.isVisible && $0.isOnActiveSpace &&
                    ($0.parent === window || $0.level == .popUpMenu)
                }
                tracking = nil
                menu.cancelTrackingWithoutAnimation()
            }
            let motion = Timer(timeInterval: 0.012, repeats: true) { _ in MainActor.assumeIsolated { sample() } }
            RunLoop.main.add(motion, forMode: .eventTracking)
            RunLoop.main.add(motion, forMode: .common)
            open()
            motion.invalidate()
            NotificationCenter.default.removeObserver(token)
            check(reachedMenu, "\(name) presents a hittable native menu above the grid")
            let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            check(reduced ? minScale == 1 : minScale < 0.999,
                  "\(name) press follows motion preference (minimum scale \(minScale))")
            await delay(250)
            check(source.frame == frame && source.layer?.animation(forKey: "menuPress") == nil &&
                  source.layer?.presentation()?.transform.m11 == 1, "\(name) returns to its original size and position")
            check(hit() == window.windowNumber && window.isKeyWindow && ui.field.currentEditor() != nil,
                  "cancelling \(name) restores grid hit testing and search focus")
        }
        // On a large folder the center can belong to a member. Use the plate's upper margin.
        let y = tile.large.map { $0.plate.minY + 2 } ?? tile.bounds.midY
        let location = tile.convert(NSPoint(x: tile.bounds.midX, y: y), to: nil)
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1)!
        await probe("right-click", source: tile.large == nil ? tile.iconView : tile, at: location) {
            window.sendEvent(click)
        }
        let anchor = more.convert(NSPoint(x: 0, y: more.isFlipped ? more.bounds.maxY + 3 : -3), to: nil)
        await probe("search options", source: more, at: anchor) { more.performClick(nil) }
    }

    private func verifyMenuCover() async {
        guard let window = panel, let screen = window.screen, let ui = surface,
              let background = ui.subviews.first as? BitmapView else {
            check(false, "menu cover needs a launcher and wallpaper on the selected display")
            return
        }
        let cover = window.menuBarCover
        check(window.styleMask.contains(.nonactivatingPanel) == (NSApp.activationPolicy() == .regular) &&
              window.canBecomeKey, "Dock mode uses a nonactivating launcher that can accept keyboard input")
        check(window.collectionBehavior.contains([.canJoinAllApplications, .fullScreenAuxiliary, .transient]) &&
              window.collectionBehavior.intersection([.canJoinAllSpaces, .stationary]).isEmpty &&
              cover.collectionBehavior == window.collectionBehavior,
              "launcher and cover share one Space, including in full-screen apps")
        check(window.isOnActiveSpace && cover.isOnActiveSpace,
              "launcher and cover are both on the active space")
        let frame = screen.frame
        let height = max(screen.safeAreaInsets.top, frame.maxY - screen.visibleFrame.maxY,
                         NSStatusBar.system.thickness)
        let strip = CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
        if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            let builtIn = CGDisplayIsBuiltin(id.uint32Value) != 0
            check((!CommandLine.arguments.contains("--internal") || builtIn) &&
                  (!CommandLine.arguments.contains("--external") || !builtIn), "requested display selected")
        }
        func visibleCovers() -> Int {
            NSApp.windows.filter { $0 is MenuBarCover && $0.isVisible }.count
        }
        check(visibleCovers() == 1 && cover.frame == strip && window.frame == frame &&
              ui.deck.geo.search.minY >= height, "only the launcher display has a top strip \(strip)")
        check(cover.level.rawValue > NSWindow.Level.statusBar.rawValue &&
              window.level.rawValue < Int(CGWindowLevelForKey(.dockWindow)), "cover above status items, launcher below Dock")
        check(!cover.canBecomeKey && !cover.canBecomeMain && window.isKeyWindow &&
              ui.field.currentEditor() != nil, "search retains focus")
        await verifyContextMenu(window, ui)
        // Ask the window server which window would receive the click. Never post global input.
        for x in [frame.minX + 50, frame.maxX - 50] {
            for y in [frame.maxY - 1, strip.midY, strip.minY + 1] {
                let point = CGPoint(x: x, y: y)
                check(NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == cover.windowNumber,
                      "menu bar is covered at \(point)")
            }
        }
        let image = cover.wallpaper
        check(image.bitmap != nil && image.bitmap === background.bitmap && image.fill &&
              image.frame == background.frame && image.alphaValue == background.alphaValue,
              "cover shares the full-size wallpaper and brightness")
        let replacement = Wallpaper.dusk()
        ui.setWallpaper(replacement, dim: background.alphaValue == 1)
        check(image.bitmap === replacement && image.alphaValue == background.alphaValue,
              "a late wallpaper change updates the cover")

        // Compare our two own layer trees using the synthetic gradient only.
        // A centered or upside-down crop can have the right frame and bitmap.
        func topPixels(_ view: NSView) -> [UInt8] {
            view.displayIfNeeded()
            let w = Int(frame.width), h = Int(height)
            let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let layer = view.layer!
            if layer.isGeometryFlipped {
                context.translateBy(x: 0, y: height)
                context.scaleBy(x: 1, y: -1)
            } else {
                context.translateBy(x: 0, y: height - view.bounds.height)
            }
            layer.render(in: context)
            return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
                                             count: w * h * 4))
        }
        let full = topPixels(ui), clipped = topPixels(cover.contentView!)
        let difference = zip(full, clipped).map { abs(Int($0) - Int($1)) }.max()!
        check(full[0] > 0 && difference <= 1, "top strip matches launcher pixels (max delta \(difference))")
        func clickStrip() {
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 50, y: height / 2),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: cover.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            cover.sendEvent(event)
        }
        var answers = [Bool]()
        ui.confirm(icon: NSImage(size: .init(width: 16, height: 16)), title: "测试", detail: "测试确认层",
                   action: "确认", destructive: false) { answers.append($0) }
        check(ui.confirmation != nil && !cover.shade.isHidden, "confirmation darkens the top strip")
        clickStrip()
        check(answers == [false] && ui.confirmation == nil && cover.shade.isHidden &&
              window.isKeyWindow && cover.isVisible, "top click cancels just the confirmation")
        clickStrip()
        await delay(400)
        check(panel == nil && !window.isVisible && !cover.isVisible && visibleCovers() == 0,
              "blank top click dismisses both windows")
        setVisible(true)
        await delay(350)
        setVisible(false)
        await delay(45)
        if let fading = panel {
            check(fading.menuBarCover.alphaValue == fading.alphaValue, "cover follows the closing animation")
        }
        setVisible(true)
        await delay(350)
        check(panel?.isKeyWindow == true && panel?.menuBarCover.alphaValue == 1 && visibleCovers() == 1,
              "reversing the close restores a single cover")
        if let current = panel, current.opensWithoutActivation {
            let other = NSPanel(contentRect: NSRect(x: frame.midX, y: frame.midY, width: 60, height: 30),
                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            defer { other.orderOut(nil) }
            other.makeKeyAndOrderFront(nil)
            check(other.isKeyWindow && !current.isKeyWindow, "another panel takes keyboard focus")
            await delay(45)
            setVisible(true)
            await delay(350)
            check(panel?.isKeyWindow == true && surface?.field.currentEditor() != nil && visibleCovers() == 1,
                  "immediate reopen after focus loss restores search")
            other.makeKeyAndOrderFront(nil)
            await delay(400)
            check(panel == nil && visibleCovers() == 0, "lasting focus loss dismisses the launcher and cover")
        } else {
            setVisible(false)
        }
        await delay(400)
        check(panel == nil && surface == nil && visibleCovers() == 0, "no orphaned menu cover")

        setVisible(true)
        await delay(350)
        guard let departing = panel, let content = surface else {
            check(false, "launcher reopened for Space checks")
            return
        }
        var decisions = [Bool]()
        content.confirm(icon: NSImage(size: .init(width: 16, height: 16)), title: "测试", detail: "切换桌面",
                        action: "确认", destructive: true) { decisions.append($0) }
        let prompt = content.confirmation
        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
        await delay(200)
        check(panel === departing && prompt != nil && content.confirmation === prompt && decisions.isEmpty,
              "a Space notification with the panel still on screen preserves the current interaction")
        dismissDepartedPanel(departing)
        check(panel == nil && surface == nil && !departing.isVisible && !departing.menuBarCover.isVisible &&
              !departing.hasRefreshRequest && decisions == [false],
              "leaving the Space immediately removes both windows and cancels the prompt")
        setVisible(true)
        prompt?.cancel()
        dismissDepartedPanel(departing)
        await delay(350)
        check(panel?.isKeyWindow == true && surface?.field.currentEditor() != nil &&
              visibleCovers() == 1 && decisions == [false], "late cleanup cannot affect a new launcher")
        if let fading = panel {
            setVisible(false)
            dismissDepartedPanel(fading)
            check(panel == nil && !fading.isVisible && visibleCovers() == 0, "Space exit also stops a pending fade")
        }
    }

    // Only the QA build supplies the simulated running state and Finder.
    // Use the real menu, panel and controls, with no system-wide input.
    private func verifyPrompts() async {
        guard let ui = surface, let window = panel, var apps = catalog, apps.count >= 2,
              let index = apps.firstIndex(where: { ApplicationActions.canUninstall($0) }) else {
            check(false, "prompts need a panel and one eligible application")
            return
        }
        if index != 0 {
            check(ui.collections.moveApp(apps[index], to: 0, catalog: apps, page: 0),
                  "put the confirmation target first in the test layout")
            let first = apps.remove(at: index)
            apps.insert(first, at: 0)
        }
        let app = apps[0]
        var opened = [URL]()
        var recycled = [URL]()
        var authorizations = [FinderTrash.Reply]()
        var results = [FinderTrash.Reply]()
        var approvingPanel: LauncherPanel?
        ui.deck.onPress = { opened.append($0.url) }
        let originalAuthorize = FinderTrash.testAuthorize
        let originalMove = FinderTrash.testMove
        FinderTrash.testAuthorize = { reply in
            self.check(self.panel == nil && self.surface == nil && approvingPanel?.isVisible == false &&
                       approvingPanel?.menuBarCover.isVisible == false,
                       "launcher is fully dismissed before requesting Automation")
            approvingPanel = nil
            authorizations.append(reply)
        }
        FinderTrash.testMove = { url, reply in
            self.check(self.panel == nil, "Finder receives the request with no launcher covering it")
            recycled.append(url)
            results.append(reply)
        }
        ApplicationActions.testRunning = false
        defer {
            ApplicationActions.testRunning = nil
            FinderTrash.testAuthorize = originalAuthorize
            FinderTrash.testMove = originalMove
        }
        ui.refresh(apps)
        ui.deck.go(0)
        await delay(400)

        func request() async {
            guard let ui = self.surface else {
                check(false, "expected a visible launcher")
                return
            }
            let grid = ui.folderPanel?.deck ?? ui.deck
            guard let tile = grid.tile(at: 0), tile.item.url == app.url else {
                check(false, "expected uninstall target in first slot")
                return
            }
            let menu = ui.appMenu.menu(for: tile)
            guard let item = menu.items.firstIndex(where: { $0.title == "卸载…" && $0.isEnabled }) else {
                check(false, "missing uninstall menu item")
                return
            }
            menu.performActionForItem(at: item)
            await delay(100)
        }
        func prompt() async -> PanelConfirmation {
            await request()
            guard let confirmation = self.surface?.confirmation, let window = self.panel, confirmation.window === window,
                  window.isVisible, NSApp.modalWindow == nil else {
                log("FAIL missing in-panel confirmation or unexpected modal window")
                exit(1)
            }
            return confirmation
        }

        ui.deck.select(0)
        let first = await prompt()
        check(ui.accessibilityChildren()?.count == 1 && ui.deck.tile(at: 0)?.accessibilityPerformPress() == false &&
              opened.isEmpty, "accessibility actions cannot activate a covered tile")
        for button in [first.cancelButton, first.confirmButton] {
            let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
            let hit = ui.hitTest(button.convert(center, to: ui.superview))
            check(hit === button || hit?.isDescendant(of: button) == true, "reachable \(button.title) button")
        }
        autoreleasepool { capture("qa-confirmation") }
        press(124)
        check(ui.deck.selected == 0 && ui.confirmation === first, "confirmation blocks grid navigation")
        press(36)
        check(ui.confirmation == nil && opened.isEmpty && recycled.isEmpty, "Return cancels without launching")
        _ = await prompt()
        press(53)
        check(ui.confirmation == nil && panel === window, "Escape closes only the confirmation")
        let second = await prompt()
        second.cancelButton.performClick(nil)
        check(ui.confirmation == nil && recycled.isEmpty, "Cancel performs no recycle")
        _ = await prompt()
        let point = ui.deck.convert(ui.deck.geo.center(0), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            window.sendEvent(event)
        }
        check(ui.confirmation == nil && opened.isEmpty && recycled.isEmpty,
              "background click cancels without reaching the underlying icon")

        ui.field.stringValue = app.name
        ui.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: ui.field))
        _ = await prompt()
        press(53)
        check(ui.query == app.name && ui.field.currentEditor() != nil && ui.deck.selection?.url == app.url,
              "cancelling returns to the search field with the selection intact")
        press(53)
        guard let id = ui.collections.combine(apps[1], with: app) else {
            check(false, "could not create test group for confirmation")
            return
        }
        ui.refresh(apps)
        ui.deck.select(0)
        ui.deck.openSelected()
        await delay(300)
        _ = await prompt()
        press(36)
        check(ui.folderPanel?.folder?.id == id && window.firstResponder === ui.folderPanel && recycled.isEmpty,
              "cancelling returns to the open group")
        ui.collections.dissolve(id)
        ui.refresh(apps)
        let superseded = await prompt()
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)
        launchFailed(apps[1], error: error)
        await delay(400)
        check(ui.confirmation === superseded && ui.noticeText?.contains(apps[1].name) == true && ui.noticeKind == .error,
              "delayed failure leaves a newer confirmation intact when the catalog has not changed")
        ui.refresh(apps)
        superseded.confirmButton.performClick(nil)
        check(ui.confirmation == nil && recycled.isEmpty, "a catalog refresh invalidates the old confirmation")

        ApplicationActions.testRunning = true
        await request()
        check(ui.confirmation == nil && ui.noticeKind == .warning && NSApp.modalWindow == nil && recycled.isEmpty,
              "running target shows a nonmodal notice")
        autoreleasepool { capture("qa-notice") }
        ui.deck.select(0)
        press(124)
        press(36)
        check(opened == [apps[1].url], "notice allows grid navigation and activation")
        await delay(3350)
        check(ui.noticeText == nil, "notice expires automatically")

        ApplicationActions.testRunning = false
        let stale = await prompt()
        toggle()
        stale.confirmButton.performClick(nil)
        check(ui.confirmation == nil && authorizations.isEmpty && recycled.isEmpty,
              "closing cancels and invalidates the old button before authorization")
        launchFailed(app, error: error)
        await delay(480)
        check(panel == nil && surface == nil, "failure during dismissal does not reopen the launcher")
        setVisible(true)
        await delay(350)
        check(surface?.noticeText?.contains(app.name) == true && surface?.confirmation == nil,
              "launch failure is visible after reopening without restoring the confirmation")
        setVisible(false)
        await delay(450)
        launchFailed(apps[1], error: error)
        check(panel == nil && NSApp.modalWindow == nil, "late failure stays hidden")
        setVisible(true)
        await delay(350)
        check(surface?.noticeText?.contains(apps[1].name) == true && surface?.noticeKind == .error,
              "hidden failure is delivered with its type on next open")

        surface?.refresh(apps)
        let denied = await prompt()
        approvingPanel = panel
        denied.confirmButton.performClick(nil)
        denied.confirmButton.performClick(nil)
        check(panel == nil && authorizations.count == 1 && recycled.isEmpty, "approval only requests access once")
        check(makeMenu().item(withTitle: "设置…")?.isEnabled == false, "settings stay disabled while waiting for Finder")
        toggle()
        check(panel == nil, "shortcut cannot cover the system permission prompt")
        authorizations[0](OSStatus(errAEEventNotPermitted))
        check(panel == nil && recycled.isEmpty, "denied permission never sends a delete event")
        setVisible(true)
        await delay(350)
        check(panel?.isKeyWindow == true && panel?.isVisible == true && !NSApp.isHidden &&
              panel?.isOnActiveSpace == true && surface?.field.currentEditor() != nil &&
              surface?.noticeText?.contains("自动化") == true, "immediate reopen after permission denial stays visible")
        surface?.refresh(apps)
        let approved = await prompt()
        approvingPanel = panel
        approved.confirmButton.performClick(nil)
        check(authorizations.count == 2 && panel == nil, "second approval creates a new request")
        authorizations[0](noErr)
        check(recycled.isEmpty, "a late grant cannot advance the new request")
        authorizations[1](noErr)
        authorizations[1](noErr)
        check(recycled == [app.url] && results.count == 1, "Finder receives the confirmed URL exactly once")
        results[0](OSStatus(errAETimeout))
        results[0](noErr)
        check(panel == nil && NSApp.modalWindow == nil, "Finder timeout remains nonmodal and never reopens")
        setVisible(true)
        await delay(350)
        check(surface?.noticeText?.contains("未及时回复") == true && recycled.count == 1,
              "timeout warns to check Finder without resending the command")

        // Keep the mock Finder in place. Exercise actual key dispatch and
        // editor focus across a shared rename, a dismissed hide and reopen.
        guard let fresh = surface, apps.count >= 3 else { check(false, "shortcut fixture"); return }
        fresh.refresh(apps)
        let store = fresh.collections
        guard let group = store.combine(apps[2], with: apps[1]),
              store.createShortcut(app, in: group) else { check(false, "create test shortcut"); return }
        fresh.refresh(apps)
        _ = await prompt()
        press(53)
        check(store.iconIDs(for: app).count == 2 && authorizations.count == 2,
              "cancelling uninstall preserves both icons and skips authorization")
        guard let target = fresh.deck.tile(at: 0) else { check(false, "shortcut menu target"); return }
        perform(fresh.appMenu.menu(for: target), "重命名")
        guard let editor = fresh.appMenu.editor?.currentEditor() as? NSTextView else {
            check(false, "shared rename has an active editor"); return
        }
        editor.selectAll(nil)
        editor.insertText("分身测试", replacementRange: NSRange(location: NSNotFound, length: 0))
        press(36)
        check(fresh.confirmation?.window === panel && fresh.appMenu.editor == nil,
              "Return in editor opens inline confirmation")
        press(36)
        check(fresh.confirmation == nil && fresh.field.currentEditor() != nil && target.item.name == app.name,
              "second Return cancels shared rename and restores focus")
        perform(fresh.appMenu.menu(for: target), "隐藏应用")
        guard let hide = fresh.confirmation else { check(false, "multiple icons require hide confirmation"); return }
        setVisible(false)
        await delay(400)
        setVisible(true)
        await delay(350)
        hide.confirmButton.performClick(nil)
        check(surface?.confirmation == nil && panel?.isKeyWindow == true && store.iconIDs(for: app).count == 2 &&
              !store.hasHiddenApps(in: apps), "late hide button cannot erase shortcuts after reopening")
    }

    // Use catalog entries with the in-memory QA layout and a simulated workspace.
    private func verifyGroupLaunch() async {
        guard let ui = surface, let apps = catalog, apps.count >= 6,
              let id = ui.collections.combine(apps[1], with: apps[0]) else {
            check(false, "group launch needs six installed applications")
            return
        }
        let store = ui.collections
        let members = [apps[0], apps[1], apps[2], apps[4], apps[3], apps[5]]
        for app in members[2...4] { check(store.add(app, to: id), "add launch group member") }
        check(store.createShortcut(apps[5], in: id), "include a shortcut in the launch group")
        store.rename(id, to: "启动测试")
        ui.refresh(apps)
        ui.deck.go(0)
        ui.deck.onPress = { _ in self.check(false, "unexpected individual launch") }
        let urls = members.map(\.url)
        let originalRunning = groupLauncher.runningURLs
        let originalOpen = groupLauncher.open
        defer {
            groupLauncher.runningURLs = originalRunning
            groupLauncher.open = originalOpen
        }
        func running(_ count: Int) {
            let active = Set(urls.prefix(count))
            groupLauncher.runningURLs = { active }
        }
        var calls = [(url: URL, activate: Bool)]()
        var lateReply: ((Bool) -> Void)?
        groupLauncher.open = { app, activate, reply in
            if calls.isEmpty {
                self.check(self.panel == nil && self.surface == nil, "dismiss before first group launch")
            }
            calls.append((app.url, activate))
            // The same app fails in the first batch and replies last in the second.
            if app.url == urls[2] && calls.count == 1 { lateReply = reply }
            else { reply(app.url != urls[2]) }
        }

        let action = "全部启动"
        func context(_ tile: Tile?) -> NSMenu {
            guard let tile, let panel, panel.isKeyWindow, let surface, tile.window === panel else {
                log("FAIL missing group menu target")
                exit(1)
            }
            let view: NSView = tile.item.isLarge ? tile.label! : tile.iconView
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            let original = surface.onContextMenu
            var result: NSMenu?
            surface.onContextMenu = { menu, _ in result = menu }
            let click = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            panel.sendEvent(click)
            surface.onContextMenu = original
            guard let result else { log("FAIL right click did not present a menu"); exit(1) }
            return result
        }
        func groupMenu() -> NSMenu {
            let menu = context(surface?.deck.tile(at: 0))
            check(menu.items.first?.title == action && menu.items.first?.isEnabled == true,
                  "launch all is the first enabled group command")
            return menu
        }
        func prompt(_ count: Int) -> PanelConfirmation {
            perform(groupMenu(), action)
            guard let prompt = surface?.confirmation, prompt.window === panel, NSApp.modalWindow == nil,
                  let card = prompt.confirmButton.superview else {
                log("FAIL missing in-panel group confirmation")
                exit(1)
            }
            let labels = card.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
            var expected = ["确定要启动“启动测试”中的 \(count) 个应用吗？"]
            if count == 5 { expected.append("另有 1 个应用已在运行，将自动跳过。") }
            check(labels == expected, "confirmation counts only pending apps and explains actual skips")
            return prompt
        }

        await delay(350)
        ui.deck.select(0)
        ui.deck.openSelected()
        await delay(350)
        check(context(ui.folderPanel?.deck.tile(at: 0)).item(withTitle: action) == nil,
              "opened small group members have no launch-all command")
        press(53)
        await delay(350)
        running(0)
        // Exercise the real native menu host and its handoff to the panel.
        if let tile = ui.deck.tile(at: 0), let present = ui.onContextMenu {
            let menu = ui.appMenu.menu(for: tile)
            let select: @MainActor @Sendable () -> Void = {
                self.perform(menu, action)
                menu.cancelTrackingWithoutAnimation()
            }
            let timer = Timer(timeInterval: 0.25, repeats: false) { _ in
                MainActor.assumeIsolated { select() }
            }
            RunLoop.main.add(timer, forMode: .eventTracking)
            RunLoop.main.add(timer, forMode: .common)
            present(menu, tile.convert(NSPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: ui))
            timer.invalidate()
            await delay(300)
            check(ui.confirmation != nil && panel?.isKeyWindow == true && calls.isEmpty,
                  "native menu returns focus before showing the group confirmation")
            ui.confirmation?.cancelButton.performClick(nil)
        } else { check(false, "no group tile or menu presenter") }
        _ = prompt(6)
        press(36)
        running(1)
        let cancelled = prompt(5)
        press(53)
        let changed = prompt(5)
        store.rename(id, to: "已变更")
        changed.confirmButton.performClick(nil)
        check(calls.isEmpty && ui.confirmation == nil, "do not launch a changed group from a stale prompt")
        store.rename(id, to: "启动测试")
        let rescanned = prompt(5)
        ui.refresh(apps)
        rescanned.confirmButton.performClick(nil)
        check(ui.confirmation == nil && ui.field.currentEditor() != nil && calls.isEmpty,
              "Return, Escape and a catalog refresh cancel without launching")
        let dismissed = prompt(5)
        setVisible(false)
        await delay(400)
        setVisible(true)
        await delay(350)
        dismissed.confirmButton.performClick(nil)
        guard let fresh = surface else { check(false, "reopen launch panel"); return }
        fresh.deck.onPress = ui.deck.onPress
        check(fresh !== ui && fresh.confirmation == nil && panel?.isKeyWindow == true && calls.isEmpty,
              "a dismissed confirmation cannot affect the new panel")

        perform(groupMenu(), "改为大分组")
        check(context(fresh.deck.tile(at: 0)?.members.last).item(withTitle: action) == nil,
              "inline large group members have no launch-all command")
        running(6)
        perform(groupMenu(), action)
        check(fresh.noticeText == "该分组中的应用均已运行。" && fresh.noticeKind == .info && panel?.isKeyWindow == true &&
              fresh.confirmation == nil && calls.isEmpty, "fully running group shows a notice and stays open")
        running(1)
        let approved = prompt(5)
        running(0)
        cancelled.confirmButton.performClick(nil)
        check(fresh.confirmation === approved && calls.isEmpty, "old button cannot approve the new batch")
        approved.confirmButton.performClick(nil)
        approved.confirmButton.performClick(nil)
        for _ in 0..<90 where calls.count < 5 { await delay(25) }
        await delay(350)
        check(panel == nil && calls.map({ $0.url }) == Array(urls.dropFirst()) &&
              calls.map({ $0.activate }) == [true, false, false, false, false],
              "one approval launches in group order and continues after a failed open")

        setVisible(true)
        await delay(350)
        check(surface?.noticeKind == .error && surface?.noticeText?.contains("无法启动") == true &&
              surface?.noticeText?.contains(apps[2].name) == true,
              "failed open is reported on the next manual reopen")
        calls.removeAll()
        running(2)
        perform(groupMenu(), action)
        for _ in 0..<30 where calls.isEmpty { await delay(10) }
        check(panel == nil && calls.count == 1, "four pending apps start directly, one at a time")
        setVisible(true)
        let reopened = panel
        for _ in 0..<80 where calls.count < 4 { await delay(25) }
        lateReply?(true)
        lateReply?(false)
        await delay(350)
        check(panel === reopened && panel?.isKeyWindow == true && surface?.noticeText == nil &&
              lateReply != nil && calls.map({ $0.url }) == Array(urls.dropFirst(2)) &&
              calls.map({ $0.activate }) == [true, false, false, false],
              "remaining background launches leave the reopened panel alone")

        calls.removeAll()
        running(3)
        perform(groupMenu(), action)
        setVisible(true)
        store.setHidden(true, for: members[4])
        surface?.refresh(apps)
        for _ in 0..<60 where calls.count < 2 { await delay(25) }
        check(calls.map({ $0.url }) == [urls[3], urls[5]] && panel?.isKeyWindow == true &&
              store.containsIcon(members[4]) && !store.containsIcon(members[4], includingHidden: false),
              "hiding a queued icon skips it without stopping later apps")
    }

    private func perform(_ menu: NSMenu, _ title: String) {
        guard let index = menu.items.firstIndex(where: { $0.title == title && $0.isEnabled }) else {
            log("FAIL missing enabled item \(title)")
            exit(1)
        }
        menu.performActionForItem(at: index)
    }

    // Use an in-memory layout and intercept launches of installed apps.
    private func verifyHiddenApps() async {
        guard let ui = surface, let window = panel, let installed = catalog,
              ui.deck.geo.columns >= 2, installed.count >= ui.deck.geo.capacity + 3 else {
            check(false, "hidden app checks need a launcher with two pages")
            return
        }
        let root = ui.deck
        let capacity = root.geo.capacity
        let apps = installed.prefix(capacity + 3).enumerated().map { index, app in
            AppEntry(url: app.url, name: index == 0 ? "Outside" : "OldPadHiddenQA\(index)", bundleID: app.bundleID)
        }
        var launched = [URL]()
        root.onPress = { launched.append($0.url) }
        let contactSource = ui.activeDragContact
        ui.activeDragContact = { nil }
        window.dockDrag.inspect = { [weak self] _ in self?.check(false, "hidden panel exported to the Dock") }
        defer {
            ui.activeDragContact = contactSource
            window.dockDrag.inspect = nil
        }
        let manage = "管理隐藏的应用"
        func disabled() -> Bool {
            let menu = makeMenu()
            menu.update()
            return menu.item(withTitle: manage)?.isEnabled == false
        }
        func open() -> FolderPanel {
            let menu = makeMenu()
            menu.update()
            check(menu.item(withTitle: manage)?.submenu == nil, "manage hidden apps is a direct action")
            // Exercise the search button's focus restoration without tracking a native menu.
            guard let button = ui.field.superview?.subviews.compactMap({ $0 as? NSButton }).first else {
                log("FAIL missing search menu button")
                exit(1)
            }
            let original = ui.onMenu
            ui.onMenu = { [weak self] _ in self?.perform(menu, manage) }
            button.performClick(nil)
            ui.onMenu = original
            guard let sheet = ui.folderPanel, sheet.showsHiddenApps, sheet.folder == nil,
                  ui.content.isHidden, window.firstResponder === sheet else {
                log("FAIL expected focused hidden apps panel")
                exit(1)
            }
            return sheet
        }
        func context(_ index: Int) -> NSMenu {
            guard let tile = ui.folderPanel?.deck.tile(at: index), tile.item.app?.isHidden == true else {
                log("FAIL missing hidden tile \(index)")
                exit(1)
            }
            return ui.appMenu.menu(for: tile)
        }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            window.sendEvent(event)
        }
        func click(_ point: CGPoint) {
            mouse(.leftMouseDown, point)
            mouse(.leftMouseUp, point)
        }
        func startReorder(_ sheet: FolderPanel, hold: Bool = false) async -> CGPoint {
            let grid = sheet.deck
            let first = grid.page * grid.geo.capacity
            let source = grid.convert(grid.geo.center(0), to: nil)
            let target = grid.convert(grid.geo.center(1), to: nil)
            for _ in 0..<100 where grid.tile(at: first)?.iconReady != true { await delay(15) }
            ui.activeDragContact = { !hold ? ThreeFingerContact(device: 1, began: 0) : nil }
            mouse(.leftMouseDown, source)
            if hold {
                for _ in 0..<80 where !ui.organizer.dragging { await delay(10) }
                check(ui.organizer.dragging, "mouse hold lifts the hidden app")
            }
            mouse(.leftMouseDragged, target)
            ui.activeDragContact = { nil }
            check(ui.organizer.dragging && ui.folderPanel === sheet &&
                  grid.tile(at: first + 1)?.frame == grid.geo.tile(0) &&
                  grid.entry(at: first)?.url == ui.collections.hiddenApps(in: apps).dropFirst(first).first?.url,
                  "hidden neighbors move before release without committing the order")
            return target
        }

        check(disabled(), "manage hidden apps disabled when empty")
        guard let group = ui.collections.combine(apps[0], with: apps[1]) else {
            check(false, "could not prepare an existing group for the hidden view")
            return
        }
        ui.collections.setHidden(true, for: apps[0])
        ui.refresh(apps)
        guard let editor = ui.field.currentEditor() as? NSTextView else {
            check(false, "missing search editor before managing hidden apps")
            return
        }
        editor.setMarkedText("wei", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        check(editor.hasMarkedText() && makeMenu().item(withTitle: "设置…")?.isEnabled == false && !disabled(),
              "composition blocks settings but keeps hidden app management available")
        editor.insertText("微", replacementRange: editor.markedRange())
        check(ui.query == "微" && makeMenu().item(withTitle: "设置…")?.isEnabled == true,
              "settings available after composition ends")
        press(53)
        check(ui.query.isEmpty && root.tile(at: 0) != nil, "Escape restores the grid after composition")
        let single = open()
        check(single.titleField.stringValue == "隐藏的应用" && !single.titleField.isEditable &&
              single.deck.count == 1 && single.deck.onContext != nil,
              "one hidden app has a fixed title and context menu")
        guard let coveredTile = root.tile(at: 0) else {
            check(false, "covered grid is missing its first tile on page \(root.page)")
            return
        }
        check(!coveredTile.accessibilityPerformPress() && launched.isEmpty,
              "covered root tiles cannot launch via accessibility")
        let blocked = context(0)
        var responses = [Bool]()
        ui.confirm(icon: NSImage(size: NSSize(width: 16, height: 16)), title: "QA", detail: "QA",
                   action: "QA", destructive: true) { responses.append($0) }
        perform(blocked, "取消隐藏")
        check(ui.confirmation != nil && ui.folderPanel === single && ui.collections.hasHiddenApps(in: apps),
              "confirmation blocks underlying hidden app actions")
        press(53)
        check(responses == [false] && window.firstResponder === single, "cancel restores hidden panel focus")
        await delay(300)
        let icon = single.deck.convert(single.deck.geo.center(0), to: nil)
        click(icon)
        check(launched == [apps[0].url] && ui.collections.decorated(apps)[0].isHidden,
              "clicking a hidden app routes to launch without unhiding")
        mouse(.leftMouseDown, icon)
        await delay(300)
        let outside = CGPoint(x: icon.x, y: window.frame.height - 60)
        mouse(.leftMouseDragged, outside)
        check(ui.folderPanel === single && ui.content.isHidden, "long drag cannot extract a hidden app")
        mouse(.leftMouseUp, outside)
        check(!ui.organizer.dragging && ui.folderPanel === single && single.deck.count == 1,
              "the single hidden app stays in its panel after release")
        click(single.deck.convert(single.deck.geo.center(1), to: nil))
        check(ui.folderPanel == nil && panel === window, "blank card space closes only the hidden panel")
        _ = open()
        click(outside)
        check(ui.folderPanel == nil && !ui.content.isHidden && launched.count == 1,
              "outside click reveals launcher without activating a tile")

        for app in apps[1...(capacity + 1)] { ui.collections.setHidden(true, for: app) }
        ui.refresh(apps)
        ui.field.stringValue = "OldPadHiddenQA"
        ui.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: ui.field))
        root.go(1)
        await delay(450)
        let large = open()
        check(large.deck.pageCount == 2 && large.deck.entry(at: 0)?.url == apps[0].url &&
              large.cardFrame.height > single.cardFrame.height, "hidden pages ignore the underlying query")
        let original = ui.collections.hiddenApps(in: apps).map(\.url)
        check(original.count == capacity + 2, "two apps are available on the second hidden page")
        let home = ui.collections.grid(apps).map(\.url)
        await delay(300)
        _ = await startReorder(large, hold: true)
        let lifted = ui.subviews.last
        let corner = CGPoint(x: ui.bounds.maxX - 1, y: ui.bounds.maxY - 1)
        let edge = window.dockDrag.contains(corner) ? corner : CGPoint(x: 1, y: corner.y)
        let dock = ui.convert(edge, to: nil)
        mouse(.leftMouseDragged, dock)
        check(window.dockDrag.contains(edge) && ui.organizer.dragging && ui.folderPanel === large &&
              ui.content.isHidden && lifted?.superview === ui && lifted?.frame.contains(edge) == true &&
              large.deck.tile(at: 1)?.frame == large.deck.geo.tile(1),
              "Dock edge keeps the lifted icon and cancels only the hidden reorder preview")
        mouse(.leftMouseUp, dock)
        await delay(350)
        check(!ui.organizer.dragging && ui.folderPanel === large && large.deck.tile(at: 0)?.alphaValue == 1 &&
              ui.collections.hiddenApps(in: apps).map(\.url) == original, "outside release restores the original slot")
        let target = await startReorder(large)
        press(53)
        mouse(.leftMouseUp, target)
        check(!ui.organizer.dragging && ui.folderPanel === large &&
              ui.collections.hiddenApps(in: apps).map(\.url) == original, "Escape cancels only the hidden drag")
        _ = await startReorder(large)
        mouse(.leftMouseDragged, outside)
        mouse(.leftMouseDragged, target)
        mouse(.leftMouseUp, target)
        var ordered = original
        ordered.swapAt(0, 1)
        check(ui.folderPanel === large && !ui.organizer.dragging && large.deck.entry(at: 1)?.url == apps[0].url &&
              ui.collections.hiddenApps(in: apps).map(\.url) == ordered && ui.collections.grid(apps).map(\.url) == home &&
              ui.query == "OldPadHiddenQA" && root.page == 1 && root.selection == nil && launched.count == 1,
              "dragging back inside commits only hidden order, preserving the search and launcher")
        press(53)
        let reopened = open()
        check(reopened.deck.entry(at: 0)?.url == apps[1].url, "hidden order survives closing and reopening")
        press(121)
        await delay(450)
        let secondTarget = await startReorder(reopened)
        mouse(.leftMouseUp, secondTarget)
        ordered.swapAt(capacity, capacity + 1)
        check(reopened.deck.page == 1 && reopened.deck.entry(at: capacity)?.url == apps[capacity + 1].url &&
              ui.collections.hiddenApps(in: apps).map(\.url) == ordered, "second hidden page uses absolute slots")
        perform(context(capacity), "取消隐藏")
        let oldMenu = context(capacity)
        ui.refresh(apps)
        perform(oldMenu, "取消隐藏")
        check(ui.folderPanel?.deck.page == 1 && ui.folderPanel?.deck.count == capacity + 1,
              "rescan keeps the hidden page and invalidates its old commands")
        perform(context(capacity), "取消隐藏")
        check(ui.folderPanel?.deck.page == 0 && ui.folderPanel?.deck.count == capacity,
              "restoring the last item on a page clamps the hidden page")
        press(53)
        check(ui.folderPanel == nil && ui.query == "OldPadHiddenQA" && ui.field.currentEditor() != nil &&
              root.page == 1, "Escape restores the query and search page even without selection")

        root.select(capacity + 1)
        let selection = root.selection?.url
        for app in apps[2..<capacity] { ui.collections.setHidden(false, for: app) }
        ui.refresh(apps)
        _ = open()
        perform(context(1), "取消隐藏")
        check(ui.folderPanel?.deck.count == 1, "one remaining hidden app keeps the panel open")
        perform(context(0), "取消隐藏")
        check(ui.folderPanel == nil && disabled() && selection != nil && root.selection?.url == selection &&
              root.page == 1 && ui.field.stringValue == "OldPadHiddenQA", "final restore returns to selected result")
        check(ui.collections.grid(apps).compactMap(\.folder).map(\.id) == [group],
              "hidden view preserves the real group")

        ui.collections.setHidden(true, for: apps[0])
        ui.refresh(apps)
        _ = open()
        ui.refresh(Array(apps.dropFirst()))
        check(ui.folderPanel == nil && disabled(), "rescan removing the last available hidden app closes the view")
        ui.refresh(apps)
        _ = open()
        setVisible(false)
        await delay(450)
        check(surface == nil && panel == nil, "launcher dismisses with hidden panel open")
        perform(makeMenu(), manage)
        await delay(450)
        check(surface?.folderPanel?.showsHiddenApps == true && surface?.folderPanel?.deck.count == 1,
              "status menu opens the hidden panel from the desktop")
        press(53)
        check(surface?.folderPanel == nil && surface?.content.isHidden == false &&
              surface?.content.alphaValue == 1 && surface?.content.layer?.animation(forKey: "opacity") == nil,
              "closing the hidden apps panel restores the grid without a fade")
        await verifyLaunch(fromHiddenPanel: true)
    }

    // Check Finder and uninstall by title only, without invoking either.
    private func verifyAppActions() async {
        guard let ui = surface, let window = panel, var installed = catalog,
              let eligible = installed.firstIndex(where: { ApplicationActions.canUninstall($0) }) else {
            check(false, "app actions need a panel and one eligible app to inspect the menu")
            return
        }
        let root = ui.deck
        let capacity = root.geo.capacity
        check(root.geo.columns >= 3 && capacity >= 8 && installed.count >= capacity + 5,
              "app actions have two pages and enough icons for transfers")
        // Keep real URLs and icons but give each item a unique test-only search key.
        if eligible != 0 {
            check(ui.collections.moveApp(installed[eligible], to: 0, catalog: installed, page: 0),
                  "put the eligible app at the start of the in-memory page layout")
            let first = installed.remove(at: eligible)
            installed.insert(first, at: 0)
        }
        let apps = installed.prefix(capacity + 5).enumerated().map { index, app in
            AppEntry(url: app.url, name: String(format: "OldPadQA%04d", index), bundleID: app.bundleID)
        }
        root.onPress = { [weak self] _ in self?.check(false, "unexpected app activation during editing") }
        let contactSource = ui.activeDragContact
        defer { ui.activeDragContact = contactSource }
        ui.activeDragContact = { nil }
        ui.refresh(apps)
        root.go(0)
        await delay(400)

        func search(_ text: String) {
            ui.field.stringValue = text
            ui.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: ui.field))
        }
        func menu(_ deck: PageDeck, _ index: Int) -> NSMenu {
            guard let tile = deck.tile(at: index) else {
                log("FAIL missing menu tile at \(index)")
                exit(1)
            }
            return ui.appMenu.menu(for: tile)
        }
        func rename(_ text: String, cancel: Bool) async {
            perform(menu(root, 0), "重命名")
            await delay(60)
            guard let editor = ui.appMenu.editor?.currentEditor() as? NSTextView else {
                check(false, "missing inline app name editor")
                return
            }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            press(cancel ? 53 : 36)
            await delay(60)
            check(ui.appMenu.editor == nil && ui.query.isEmpty, "name editor closes without typing into search")
        }

        let titles = menu(root, 0).items.map(\.title)
        check(["在访达中显示", "重命名", "隐藏应用", "移入分组", "卸载…"].allSatisfy(titles.contains) &&
              !titles.contains("显示简介") && !titles.contains("打开") && !titles.contains("复制应用路径"),
              "app menu keeps Reveal in Finder and omits Get Info")
        await rename("取消改名", cancel: true)
        check(root.entry(at: 0)?.name == apps[0].name, "Escape restores the original app name")
        await rename("星图工具", cancel: false)
        check(root.tile(at: 0)?.label?.stringValue == "星图工具" && root.entry(at: 0)?.url == apps[0].url,
              "Return renames the label without moving the app")
        for query in ["星图工具", "xtgj", apps[0].name] {
            search(query)
            check(root.selection?.url == apps[0].url && root.selection?.name == "星图工具",
                  "search resolves aliases, initials and original names")
        }
        perform(menu(root, 0), "恢复原名")
        check(ui.query == apps[0].name && root.entry(at: 0)?.name == apps[0].name,
              "resetting a name in search keeps the query")
        search("")
        perform(menu(root, 0), "隐藏应用")
        check(root.count == apps.count - 1 && root.entry(at: 0)?.url == apps[1].url, "hide removes only one tile")
        search(apps[0].name)
        check(root.entry(at: 0)?.app?.isHidden == true, "a hidden app remains searchable")
        perform(menu(root, 0), "取消隐藏")
        check(ui.query == apps[0].name && root.entry(at: 0)?.app?.isHidden == false,
              "unhide updates the search result in place")
        search("")
        check(root.entry(at: 0)?.url == apps[0].url && root.count == apps.count, "unhide restores the original slot")
        search("OldPadQA")
        check(root.selected == 0 && root.tile(at: 0)?.layer?.backgroundColor != nil,
              "search highlights the first result")
        press(124)
        let third = point(2)
        mouse(.leftMouseDown, third)
        check(root.selected == 1 && root.tile(at: 1)?.layer?.backgroundColor != nil &&
              root.tile(at: 2)?.layer?.backgroundColor == nil,
              "pressing a different result leaves the keyboard highlight in place")
        mouse(.leftMouseUp, point(1))
        check(root.selected == 1, "an abandoned click preserves the selected result")
        root.go(1)
        await delay(450)
        perform(menu(root, capacity + 1), "隐藏应用")
        check(root.page == 1 && root.selection?.app?.isHidden == true && ui.lastPage == 0,
              "context command on later search page keeps the edited result selected")
        perform(menu(root, capacity + 1), "取消隐藏")
        search("")

        func point(_ slot: Int) -> CGPoint { root.convert(root.geo.center(slot), to: nil) }
        func gap(_ slot: Int) -> CGPoint {
            let left = point(slot - 1), right = point(slot)
            return CGPoint(x: (left.x + right.x) / 2, y: left.y)
        }
        func mouse(_ type: NSEvent.EventType, _ location: CGPoint) {
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            window.sendEvent(event)
        }
        func dragResult(_ index: Int, to end: CGPoint, cancel: Bool = false) async {
            let page = ui.lastPage
            let before = ui.collections.grid(apps).map(\.url)
            let query = apps[index].name
            search(query)
            for _ in 0..<100 where root.tile(at: 0)?.iconReady != true { await delay(15) }
            check(root.count == 1 && root.entry(at: 0)?.url == apps[index].url &&
                  root.tile(at: 0)?.iconReady == true, "unique draggable result")
            let start = point(0)
            // Exercise direct mouse drag for a single result, plus three-finger pickup.
            ui.activeDragContact = { index != 0 ? ThreeFingerContact(device: 1, began: 0) : nil }
            mouse(.leftMouseDown, start)
            mouse(.leftMouseDragged, CGPoint(x: start.x + 12, y: start.y))
            ui.activeDragContact = { nil }
            mouse(.leftMouseDragged, end)
            check(ui.organizer.dragging && ui.query.isEmpty && ui.field.stringValue.isEmpty &&
                  root.page == page && root.count == before.count && ui.collections.grid(apps).map(\.url) == before,
                  "dragging a search result restores page \(page) without committing")
            if cancel { press(53) }
            mouse(.leftMouseUp, end)
            await delay(340)
            check(!ui.organizer.dragging, "search drag finished")
            if cancel {
                check(ui.query == query && ui.field.stringValue == query && root.entry(at: 0)?.url == apps[index].url &&
                      ui.lastPage == page && root.selection?.url == apps[index].url &&
                      ui.collections.grid(apps).map(\.url) == before,
                      "Escape restores the search and leaves the saved layout intact")
            }
        }
        func closeFolder() async {
            if ui.folderPanel != nil { press(53); await delay(320) }
        }
        // Stop at AppKit's pasteboard boundary. The QA process never changes
        // the user's Dock, starts a real file drag, or sends system mouse input.
        check(window.level.rawValue < Int(CGWindowLevelForKey(.dockWindow)),
              "the system Dock can appear above the launcher")
        check(window.dockDrag.operationMask(for: .outsideApplication) == .generic,
              "Dock handoff offers only the destination-defined operation")
        check(window.dockDrag.operationMask(for: .withinApplication).isEmpty,
              "Dock handoff offers no local operation")
        check(!window.dockDrag.contains(CGPoint(x: ui.bounds.midX, y: ui.bounds.maxY + 10)),
              "pointer beyond this screen does not initiate a Dock export")
        let edges = [CGPoint(x: ui.bounds.midX, y: ui.bounds.maxY - 1),
                     CGPoint(x: 1, y: ui.bounds.midY), CGPoint(x: ui.bounds.maxX - 1, y: ui.bounds.midY)]
        guard let dockPoint = edges.first(where: window.dockDrag.contains) else {
            check(false, "missing Dock handoff edge")
            return
        }
        func handoff(_ start: CGPoint, app: AppEntry) async {
            let grid = ui.folderPanel?.deck ?? root
            let source = grid.tile(near: grid.convert(start, from: nil))
            for _ in 0..<100 where source?.iconReady != true { await delay(15) }
            check(source?.iconReady == true && source?.item.url == app.url, "Dock source is ready for pickup")
            var offered: NSURL?
            window.dockDrag.inspect = { item in offered = item.item as? NSURL }
            defer { window.dockDrag.inspect = nil }
            let before = ui.collections.grid(apps).map(\.name)
            ui.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
            mouse(.leftMouseDown, start)
            mouse(.leftMouseDragged, gap(2))
            ui.activeDragContact = { nil }
            check(ui.organizer.dragging, "drag is live before Dock handoff")
            mouse(.leftMouseDragged, ui.convert(dockPoint, to: nil))
            await delay(100)
            check(offered?.isFileURL == true && (offered as URL?) == app.url,
                  "Dock handoff uses the original app file URL as its NSURL writer")
            check(!ui.organizer.dragging && ui.collections.grid(apps).map(\.name) == before,
                  "Dock handoff ends the local drag without committing a layout move")
        }
        await handoff(point(0), app: apps[0])
        check(root.tile(at: 0)?.alphaValue == 1, "Dock handoff restores the source before releasing the mouse")
        root.go(1)
        await delay(450)
        check(ui.lastPage == 1, "search target is the second page")
        await dragResult(0, to: gap(2), cancel: true)
        await dragResult(0, to: gap(2))
        var expected = apps.map(\.url)
        let moved = expected.removeFirst()
        expected.insert(moved, at: capacity + 1)
        check(root.page == 1 && ui.collections.grid(apps).compactMap(\.url) == expected,
              "release accounts for the original app vacating a slot on the previous page")
        root.go(0)
        await delay(450)
        let first = capacity + 3, second = capacity + 4
        await dragResult(first, to: point(0))
        check(ui.folderPanel == nil && !ui.content.isHidden &&
              root.entry(at: 0)?.folder?.apps.map(\.url) == [apps[1].url, apps[first].url],
              "quick search drop creates a closed group")
        await dragResult(second, to: point(0))
        check(ui.folderPanel == nil && !ui.content.isHidden &&
              root.entry(at: 0)?.folder?.apps.map(\.url) == [apps[1].url, apps[first].url, apps[second].url],
              "quick search drop appends a member without opening the group")
        await dragResult(first, to: gap(2))
        check(root.entry(at: 0)?.folder?.apps.map(\.url) == [apps[1].url, apps[second].url] &&
              root.entry(at: 2)?.url == apps[first].url, "dragging a grouped search result extracts it once")
        ui.collections.setHidden(true, for: apps[4])
        ui.refresh(apps)
        await dragResult(4, to: gap(1), cancel: true)
        check(root.entry(at: 0)?.app?.isHidden == true, "cancelling leaves the app hidden")
        await handoff(point(0), app: apps[4])
        check(ui.query == apps[4].name && root.entry(at: 0)?.app?.isHidden == true,
              "external drag preserves a hidden search result")
        await dragResult(4, to: gap(1))
        check(root.entry(at: 1)?.url == apps[4].url && root.entry(at: 1)?.app?.isHidden == false,
              "dropping a hidden result reveals it at the chosen gap")

        guard let id = root.entry(at: 0)?.folder?.id else { check(false, "missing first group"); return }
        ui.collections.rename(id, to: "办公软件")
        ui.refresh(apps)
        search(apps[3].name)
        guard let choices = menu(root, 0).item(withTitle: "移入分组")?.submenu else {
            check(false, "missing search group submenu")
            return
        }
        perform(choices, "办公软件")
        check(ui.query == apps[3].name && ui.collections.grid(apps).first?.folder?.apps.last?.url == apps[3].url,
              "group submenu appends from search without clearing the query")
        search("")
        mouse(.leftMouseDown, point(0))
        mouse(.leftMouseUp, point(0))
        await delay(330)
        guard let sheet = ui.folderPanel else { check(false, "group opens for menu editing"); return }
        await handoff(sheet.deck.convert(sheet.deck.geo.center(1), to: nil), app: apps[second])
        guard let sheet = ui.folderPanel else { check(false, "Dock handoff restores source group"); return }
        perform(menu(sheet.deck, 2), "移出分组")
        await closeFolder()
        check(root.entry(at: 1)?.url == apps[3].url && root.entry(at: 0)?.folder?.apps.count == 2,
              "extracting via a member menu places the app after its group")
        guard let source = ui.collections.combine(apps[6], with: apps[5]) else {
            check(false, "could not create a transfer source")
            return
        }
        ui.collections.rename(source, to: "个人软件")
        ui.refresh(apps)
        search(apps[5].name)
        guard let targets = menu(root, 0).item(withTitle: "移入分组")?.submenu else {
            check(false, "missing transfer targets")
            return
        }
        check(targets.item(withTitle: "个人软件") == nil, "transfer menu omits the current group")
        perform(targets, "办公软件")
        search("")
        check(root.entry(at: 0)?.folder?.apps.last?.url == apps[5].url &&
              ui.collections.grid(apps).compactMap(\.folder).count == 1, "transfer collapses a one-member group")
        ui.collections.move(apps[5], in: id, to: 0)
        ui.refresh(apps)
        let tail = ui.collections.grid(apps).dropFirst().compactMap(\.url)
        perform(menu(root, 0), "解散分组")
        let expanded = [apps[5].url, apps[1].url, apps[second].url] + tail
        check(root.count == apps.count && (0..<root.count).compactMap { root.entry(at: $0)?.url } == expanded,
              "dissolve expands in the edited group order and shifts following apps")
    }

    // Simulate a pinned Dock on both sides without touching the system preference.
    private func verifyDockPaging() async {
        guard let ui = surface, let window = panel, ui.deck.pageCount > 1,
              let tile = ui.deck.tile(at: 0), let app = tile.item.app else {
            check(false, "dock paging needs two pages and an initial application")
            return
        }
        let deck = ui.deck, dock = window.dockDrag
        let original = dock.region
        defer { dock.region = original; dock.inspect = nil }
        var offered: URL?
        dock.inspect = { offered = $0.item as? URL }
        let frame = ui.bounds
        let start = deck.convert(deck.geo.center(0), to: nil)
        check(deck.onLift?(tile, start, nil) == true, "lift first app for side Dock test")
        func drag(_ x: CGFloat) {
            let point = ui.convert(CGPoint(x: x, y: frame.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
        // Position the Dock edge just past the unadjusted paging margin.
        let limit = deck.geo.center(0).x - deck.geo.dx / 2 - 12
        let inset = ceil(min(frame.width * 0.1, limit) / 2)
        for left in [false, true] {
            let visible = frame.divided(atDistance: inset - 2, from: left ? .minXEdge : .maxXEdge).remainder
            dock.region = DockRegion(frame: frame, visible: visible, orientation: left ? "left" : "right")
            let x = inset + min(10, (limit - inset) / 2)
            drag(left ? x : frame.width - x)
            let target = left ? 0 : 1
            for _ in 0..<150 where deck.page != target || deck.turningForDrag { await delay(10) }
            check(deck.page == target && ui.organizer.dragging && offered == nil,
                  "the strip beside a pinned Dock turns one page with the original app lifted")
        }
        drag(inset - 1)
        check(offered == app.url && !ui.organizer.dragging && deck.entry(at: 0)?.url == app.url,
              "entering the Dock exports the original URL without moving its icon")
    }

    // Only local NSEvents. Intercept launches and use the QA memory-only store.
    private func verifyFolders() async {
        guard let ui = surface, let window = panel, let apps = catalog, apps.count >= 3 else {
            check(false, "folder test needs a panel and three applications")
            return
        }
        let root = ui.deck
        var launched: [URL] = []
        root.onPress = { launched.append($0.url) }
        let contactSource = ui.activeDragContact
        defer { ui.activeDragContact = contactSource }
        ui.activeDragContact = { nil }
        func point(_ deck: PageDeck, _ slot: Int) -> CGPoint {
            deck.convert(deck.geo.center(slot), to: nil)
        }
        func gap(_ index: Int) -> CGPoint {
            let left = point(root, index - 1), right = point(root, index)
            return CGPoint(x: (left.x + right.x) / 2, y: left.y)
        }
        func shown(_ index: Int, at slot: Int) -> Bool {
            guard let tile = root.tile(at: index) else { return false }
            return !tile.isHidden && tile.alphaValue == 1 && tile.frame == root.geo.tile(slot)
        }
        // The dwell precedes the slide. Observe its start so tests can still
        // check the animation or release partway through it.
        func waitForShift(_ index: Int, to slot: Int) async {
            for _ in 0..<90 {
                if shown(index, at: slot) { return }
                await delay(10)
            }
            check(false, "tile \(index) did not shift to slot \(slot) after dwelling in a gap")
        }
        func mouse(_ type: NSEvent.EventType, _ location: CGPoint, queued: Bool = false) {
            // Keep simulated contact through a hold unless the test lifts early.
            if type == .leftMouseUp { ui.activeDragContact = { nil } }
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                           clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            if queued { NSApp.postEvent(event, atStart: false) }
            else { window.sendEvent(event) }
        }
        func click(_ location: CGPoint) {
            mouse(.leftMouseDown, location)
            mouse(.leftMouseUp, location)
        }
        func clickTitle(_ location: CGPoint) async {
            // The AppKit field editor runs a nested event loop while selecting.
            // Queue both events locally so mouse-up can be consumed in that loop.
            mouse(.leftMouseDown, location, queued: true)
            mouse(.leftMouseUp, location, queued: true)
            await delay(100)
        }
        func hold(_ start: CGPoint) async {
            let time = CACurrentMediaTime()
            mouse(.leftMouseDown, start)
            // Pixel comparison can occupy the main thread. Synchronize on the
            // actual lift before injecting any horizontal pointer movement.
            for _ in 0..<80 {
                if ui.organizer.dragging { return }
                await delay(10)
            }
            let grid = ui.folderPanel?.deck ?? root
            let tile = grid.tile(near: grid.convert(start, from: nil))
            check(false, "no lift after \(CACurrentMediaTime() - time)s, key \(window.isKeyWindow), " +
                  "tile \(tile?.number ?? -1), bitmap \(tile?.iconReady == true), Metal \(grid.metalActive)")
        }
        let dockRegion = window.dockDrag.region
        func edgePoint(_ edge: CGRectEdge) -> CGPoint {
            let distance = dockRegion.edge == edge ? dockRegion.inset + 1 : 12
            let x = edge == .minXEdge ? distance : ui.bounds.maxX - distance
            return ui.convert(CGPoint(x: x, y: ui.bounds.midY), to: nil)
        }
        let outside = edgePoint(.minXEdge)
        // The first event outside starts a dwell. A stationary pointer must
        // complete it without needing another drag event or a mouse-up.
        func waitForExit() async {
            guard let card = ui.folderPanel, ui.organizer.dragging else {
                check(false, "the card should stay open when the pointer first crosses its edge")
                return
            }
            for _ in 0..<140 where ui.folderPanel === card { await delay(10) }
            check(ui.folderPanel == nil && ui.organizer.dragging && !ui.content.isHidden,
                  "staying outside reveals the launcher while dragging")
        }
        enum DragInput { case hold, threeAtDown, threeAtMove }
        func drag(_ start: CGPoint, _ end: CGPoint, using input: DragInput = .hold, cancel: Bool = false,
                  previewCount: Int? = nil, checkLanding: Bool = false, viaGrid: Bool = false) async {
            let beforeCount = root.count
            let original = ui.folderPanel?.folder
            if input == .hold {
                await hold(start)
            } else {
                // Simulate only the contact count. Deliver real window events in
                // the same turn, without waiting for the long-press timer.
                ui.activeDragContact = { input == .threeAtDown ? ThreeFingerContact(device: 1, began: 0) : nil }
                mouse(.leftMouseDown, start)
                ui.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
            }
            let first = viaGrid ? CGPoint(x: start.x + 3, y: start.y)
                                : CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            mouse(.leftMouseDragged, first)
            if input != .hold {
                check(ui.organizer.dragging, "\(input) lifts the icon on the first drag event")
            }
            let lifted = viaGrid ? ui.subviews.last : nil
            if viaGrid {
                mouse(.leftMouseDragged, outside)
                await waitForExit()
                check(lifted?.superview === ui && lifted?.frame.contains(ui.convert(outside, from: nil)) == true,
                      "the lifted icon stays under the pointer as the card closes")
            }
            await delay(40)
            mouse(.leftMouseDragged, end)
            await delay(previewCount == nil ? 180 : 980)
            if let original, let lifted {
                let current = ui.collections.grid(apps).first { $0.folder?.id == original.id }?.folder
                let pointer = ui.convert(end, from: nil)
                let follows = ui.organizer.dragging && lifted.superview === ui && !lifted.isHidden &&
                    lifted.frame.contains(pointer)
                if !follows {
                    log("dragging \(ui.organizer.dragging), attached \(lifted.superview === ui), " +
                        "hidden \(lifted.isHidden), frame \(lifted.frame), pointer \(pointer), key \(window.isKeyWindow)")
                }
                check(follows, "the same icon follows the pointer after crossing the card")
                check(current?.apps.map(\.url) == original.apps.map(\.url),
                      "the saved folder retains all \(original.apps.count) members in order until release")
            }
            if let previewCount {
                check(ui.organizer.dragging && ui.folderPanel?.folder?.apps.count == previewCount &&
                      ui.folderPanel?.folder?.id != original?.id &&
                      ui.collections.grid(apps).count == beforeCount,
                      "hover opens a preview without committing the source")
            }
            if cancel { press(53) }
            mouse(.leftMouseUp, end)
            if checkLanding && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                guard let layer = ui.subviews.last?.layer,
                      let flight = layer.animation(forKey: "position") as? CABasicAnimation,
                      let from = (flight.fromValue as? NSValue)?.pointValue,
                      let to = (flight.toValue as? NSValue)?.pointValue else {
                    check(false, "drop animation is missing")
                    return
                }
                let distance = hypot(to.x - from.x, to.y - from.y)
                check(distance > 50 && layer.contents != nil, "lifted icon travels to a distinct slot")
                await delay(65)
                if let current = layer.presentation()?.position {
                    let delta = hypot(to.x - current.x, to.y - current.y)
                    check(delta > 0 && delta < distance, "an intermediate position is visible during the drop")
                }
            }
            await delay(550)
        }
        func opened() -> FolderPanel {
            guard let folder = ui.folderPanel else {
                log("FAIL expected an open folder")
                exit(1)
            }
            return folder
        }
        func hover(_ location: CGPoint) async -> FolderPanel {
            mouse(.leftMouseDragged, location)
            for _ in 0..<80 where ui.folderPanel == nil { await delay(20) }
            return opened()
        }
        func openedGroup() -> AppFolder {
            guard let group = opened().folder else {
                log("FAIL expected a saved group in the open panel")
                exit(1)
            }
            return group
        }
        func verifyPage(_ deck: PageDeck, _ label: String) async {
            let first = deck.currentRange.lowerBound
            let end = deck.currentRange.upperBound
            func ready() -> Bool {
                first < end && (first..<end).allSatisfy { deck.tile(at: $0)?.iconReady == true }
            }
            for _ in 0..<80 {
                if ready() { break }
                await delay(25)
            }
            check(ready(), "\(label) icons loaded")
            autoreleasepool { capture(label) }
        }
        root.go(0)
        await delay(420)
        let target = point(root, 0)
        let source = point(root, 1)
        if CommandLine.arguments.contains("--folder-motion") {
            let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let row = root.geo.columns
            guard root.currentRange.count > row + 1 else {
                check(false, "folder motion needs two populated rows")
                return
            }
            await verifyPage(root, "motion-start")

            // The same gesture moves neighbors both within a row and across its end.
            var expected = ui.collections.grid(apps).compactMap { $0.app?.iconID }
            await hold(point(root, row + 1))
            let floating = ui.subviews.last
            mouse(.leftMouseDragged, gap(1))
            check(shown(1, at: 1), "a passing pointer still respects the insertion dwell")
            await waitForShift(1, to: 2)
            check(shown(row - 1, at: row) &&
                  ui.collections.grid(apps).compactMap { $0.app?.iconID } == expected,
                  "row wrap and horizontal preview leave the stored order intact")
            if !reduced {
                let wrap = root.tile(at: row - 1)?.layer
                check(root.tile(at: 1)?.layer?.animation(forKey: "position.x") != nil &&
                      wrap?.animation(forKey: "position.x") != nil && wrap?.animation(forKey: "opacity") != nil,
                      "ordinary neighbors slide while the wrapped icon enters from the row edge")
            }
            await delay(45)
            let wrapStart = root.tile(at: row - 1)?.layer?.animation(forKey: "position.x")?.beginTime
            mouse(.leftMouseUp, gap(1))
            if !reduced {
                let resumed = root.tile(at: row)?.layer?.animation(forKey: "position.x")
                check(wrapStart != nil && wrapStart == resumed?.beginTime && (wrapStart ?? 0) > 0,
                      "the rebuilt grid keeps the original row transition clock")
                check(floating?.layer?.animation(forKey: "position") != nil &&
                      floating?.layer?.animation(forKey: "transform") != nil,
                      "a mid-slide release animates the floating icon into place")
            }
            let moved = expected.remove(at: row + 1)
            expected.insert(moved, at: 1)
            await delay(380)
            check(floating?.superview == nil && (0...row + 1).allSatisfy { shown($0, at: $0) } &&
                  ui.collections.grid(apps).compactMap { $0.app?.iconID } == expected,
                  "the row wrap settles without duplicate icons or a second reorder")

            // No rendering turn between dragging and releasing. Verify that the
            // displaced neighbor still starts its slide on the rebuilt grid.
            await hold(point(root, 3))
            mouse(.leftMouseDragged, gap(1))
            mouse(.leftMouseUp, gap(1))
            let quick = expected.remove(at: 3)
            expected.insert(quick, at: 1)
            check(root.entry(at: 1)?.app?.iconID == quick &&
                  (reduced || root.tile(at: 2)?.layer?.animation(forKey: "position.x") != nil),
                  "quick drop before the dwell animates the neighbor into its new slot")
            await delay(360)

            // Create and append through the closed thumbnail, without firing a
            // hover preview or launching any application in the user's catalog.
            for count in 2...3 {
                await hold(source)
                let icon = ui.subviews.last
                mouse(.leftMouseDragged, target)
                mouse(.leftMouseUp, target)
                if !reduced {
                    check(icon?.layer?.animation(forKey: "transform") != nil &&
                          (icon?.layer?.transform.m11 ?? 1) < 0.3,
                          "the lifted icon shrinks into thumbnail slot \(count)")
                }
                await delay(360)
                check(icon?.superview == nil && ui.folderPanel == nil && root.tile(at: 0)?.iconReady == true &&
                      root.entry(at: 0)?.folder?.apps.map(\.iconID) == Array(expected.prefix(count)),
                      "closed folder shows the \(count) members exactly once after landing")
            }

            click(target)
            let first = opened()
            check(ui.content.isHidden && ui.content.alphaValue == 1 &&
                  ui.content.layer?.animation(forKey: "opacity") == nil,
                  "opening a folder hides the grid immediately without fading it")
            check(first.motionView.frame == first.titleFrame.union(first.cardFrame) &&
                  first.motionView.frame.height < ui.bounds.height &&
                  first.layer?.animation(forKey: "transform") == nil &&
                  first.layer?.animation(forKey: "opacity") == nil,
                  "only the title and card participate in the folder animation")
            if !reduced {
                let animation = first.motionView.layer?.animation(forKey: "transform")
                let value = (animation as? CABasicAnimation)?.fromValue ?? (animation as? CAKeyframeAnimation)?.values?.first
                guard let start = (value as? NSValue)?.caTransform3DValue, let layer = first.motionView.layer,
                      let source = first.sourceFrame else {
                    check(false, "missing opening transform")
                    return
                }
                let card = first.motionView.convert(first.cardFrame, from: first)
                let x = layer.position.x + start.m41 +
                    (card.midX - layer.bounds.width * layer.anchorPoint.x) * start.m11
                let y = layer.position.y + start.m42 +
                    (card.midY - layer.bounds.height * layer.anchorPoint.y) * start.m22
                check(abs(x - source.midX) < 1 && abs(y - source.midY) < 1 &&
                      x < ui.bounds.midX - root.geo.dx && start.m11 < 0.9 &&
                      abs((animation?.duration ?? 0) - 0.28) < 0.05,
                      "the folder expands from the first column instead of scaling at the center")
                await delay(90)
                let liveScale = layer.presentation()?.transform.m11 ?? 0
                check(liveScale > start.m11 && liveScale < 1.05, "the folder is visibly expanding")
            }
            press(53)
            check(ui.folderPanel == nil && !ui.content.isHidden &&
                  ui.content.alphaValue == 1 && ui.content.layer?.animation(forKey: "opacity") == nil &&
                  (first.superview == nil || first.hitTest(ui.convert(target, from: nil)) == nil),
                  "Escape immediately restores the grid and its input while the folder retracts")
            if !reduced {
                check(first.motionView.layer?.animation(forKey: "transform") != nil &&
                      first.layer?.animation(forKey: "opacity") == nil, "Escape reverses the card animation")
                await delay(45)
                let fade = first.motionView.layer?.presentation()?.opacity ?? 0
                check(fade > 0 && fade < 1, "the retiring sheet stays visible partway through its return")
            }
            click(target)
            let second = opened()
            await delay(360)
            check(ui.folderPanel === second && first.superview == nil && second.superview === ui &&
                  ui.content.isHidden && ui.content.alphaValue == 1 &&
                  first.motionView.layer?.animation(forKey: "transform") == nil &&
                  second.motionView.layer?.animation(forKey: "opacity") == nil &&
                  second.folder?.apps.map(\.iconID) == Array(expected.prefix(3)),
                  "rapid reopen ignores the previous transition completion")
            click(outside)
            await delay(340)
            check(ui.folderPanel == nil && second.superview == nil && !ui.content.isHidden &&
                  ui.content.alphaValue == 1 && ui.content.layer?.animation(forKey: "opacity") == nil &&
                  ui.subviews.compactMap({ $0 as? FolderPanel }).isEmpty &&
                  ui.field.currentEditor() != nil && shown(0, at: 0) && launched.isEmpty,
                  "normal close restores a single visible source and the search field")

            click(target)
            let settled = opened()
            await delay(360)
            let title = settled.titleFrame
            await clickTitle(settled.convert(CGPoint(x: title.midX, y: title.midY), to: nil))
            check(settled.titleField.currentEditor() != nil, "the title is editable inside the moving container")
            press(53)
            click(settled.convert(CGPoint(x: settled.cardFrame.minX + 8, y: title.midY), to: nil))
            // Let the refresh request expire without moving the pointer or taking a screenshot.
            await delay(5300)
            check(ui.folderPanel == nil && settled.superview == nil && !ui.content.isHidden &&
                  ui.content.layer?.presentation()?.opacity == 1 &&
                  ui.content.layer?.animation(forKey: "opacity") == nil && ui.field.currentEditor() != nil,
                  "a click beside the title returns to the fully visible, idle grid")

            // Removing the source shifts the target into the previous row.
            await hold(source)
            let nextRow = point(root, row)
            mouse(.leftMouseDragged, nextRow)
            mouse(.leftMouseUp, nextRow)
            let paired = root.tile(at: row - 1)
            check(paired?.item.folder?.apps.count == 2 &&
                  (reduced || paired?.layer?.animation(forKey: "position.y") != nil),
                  "the new folder inherits its target app's cross-row movement")
            await delay(390)
            guard let id = root.entry(at: 0)?.folder?.id, ui.collections.resize(id, large: true) == nil else {
                check(false, "prepare the large folder motion fixture")
                return
            }
            ui.refresh(apps)
            await verifyPage(root, "motion-large")
            guard let group = root.tile(at: 0), let metrics = group.large else {
                check(false, "large folder on first page")
                return
            }
            let last = metrics.frame(2), firstCell = metrics.frame(0)
            await hold(group.convert(CGPoint(x: last.midX, y: last.midY), to: nil))
            let leading = group.convert(CGPoint(x: firstCell.minX + metrics.icon * 0.10, y: firstCell.midY), to: nil)
            mouse(.leftMouseDragged, leading)
            check(group.members[0].frame == metrics.frame(1) &&
                  (reduced || group.members[0].layer?.animation(forKey: "position.x") != nil),
                  "large folder members animate into the preview slots")
            press(53)
            mouse(.leftMouseUp, leading)
            await delay(360)
            check(group.members[0].frame == firstCell && group.members[2].alphaValue == 1 &&
                  !ui.organizer.dragging && launched.isEmpty, "Escape restores the large folder in place")
            log("Folder motion checks finished")
            return
        }
        if CommandLine.arguments.contains("--icon-reuse") {
            // Evict the shared cache while old tiles still hold their bitmaps.
            // A delayed check alone would miss a blank frame on mouse-up.
            func visible(_ deck: PageDeck) -> [Tile] {
                return deck.currentRange.compactMap { deck.tile(at: $0) }
            }
            var images = [URL: CGImage]()
            func remember(_ deck: PageDeck) {
                for tile in visible(deck) {
                    if let url = tile.item.url, let image = tile.iconView.bitmap { images[url] = image }
                }
            }
            func verify(_ label: String) async {
                let deck = ui.folderPanel?.deck ?? root
                let tiles = visible(deck).filter { $0.item.url.flatMap { images[$0] } != nil }
                let missing = tiles.filter { !$0.iconReady }.count
                let reused = tiles.filter { $0.iconView.bitmap === images[$0.item.url!] }.count
                let motion = Motion()
                var samples = 0, blanks = 0
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    motion.animate(in: ui, duration: 0.36) { progress in
                        samples += 1
                        if tiles.contains(where: { $0.alphaValue > 0 && $0.iconView.layer?.contents == nil }) {
                            if blanks == 0 { self.log("\(label) first blank at sample \(samples)") }
                            blanks += 1
                        }
                        if progress == 1 { done.resume() }
                    }
                }
                log("\(label) at release: \(missing) missing, \(reused)/\(tiles.count) reused, \(blanks)/\(samples) samples missing contents")
                check(!tiles.isEmpty && missing == 0 && reused == tiles.count && blanks == 0 &&
                      tiles.allSatisfy { $0.alphaValue == 1 }, "\(label) retains the visible icons through landing")
            }
            func release(_ start: CGPoint, _ end: CGPoint, exit: Bool = false, evict: Bool = true) {
                let grid = ui.folderPanel?.deck ?? root
                remember(grid)
                let pressed = grid.tile(near: grid.convert(start, from: nil))
                ui.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
                mouse(.leftMouseDown, start)
                check(pressed != nil && pressed?.layer?.backgroundColor == nil && grid.selected == nil,
                      "three-finger press does not add a selection background before pickup")
                mouse(.leftMouseDragged, exit ? outside : end)
                if exit {
                    remember(root)
                    mouse(.leftMouseDragged, end)
                    check(ui.folderPanel != nil && ui.organizer.dragging, "quick release starts during the exit delay")
                }
                if evict { ui.icons.stop(clear: true) }
                mouse(.leftMouseUp, end)
            }
            let gap = CGPoint(x: target.x - root.geo.dx / 2, y: target.y)
            await verifyPage(root, "reuse-start")
            mouse(.leftMouseDown, source)
            check(root.selected == nil && root.tile(at: 1)?.layer?.backgroundColor == nil,
                  "mouse press keeps the source free of selection fill")
            mouse(.leftMouseUp, source)
            check(launched == [apps[1].url], "click activates the pressed app exactly once")
            launched.removeAll()
            release(source, gap, evict: false)
            await verify("ordinary reorder")
            release(source, gap)
            await verify("evicted reorder")
            remember(root)
            await hold(source)
            mouse(.leftMouseDragged, target)
            ui.icons.stop(clear: true)
            mouse(.leftMouseUp, target)
            check(ui.folderPanel == nil && !ui.content.isHidden && root.tile(at: 0)?.iconReady == true &&
                  root.entry(at: 0)?.folder?.apps.map(\.url) == [apps[0].url, apps[1].url],
                  "a quick mouse drop creates a closed folder with a visible thumbnail after cache eviction")
            await verify("merge")
            click(target)
            await verifyPage(opened().deck, "reuse-new-members")
            let group = opened().deck
            release(point(group, 1), point(group, 0))
            await verify("folder reorder")
            ui.icons.stop(clear: true)
            press(53)
            await verify("uncover launcher")
            let preview = root.tile(at: 0)?.iconView.bitmap
            release(target, source)
            await verify("whole folder")
            check(preview != nil && root.tile(at: 1)?.iconView.bitmap === preview,
                  "an unchanged folder retains its preview")
            click(source)
            await verifyPage(opened().deck, "reuse-members")
            release(point(opened().deck, 1), point(opened().deck, 0))
            await verify("change preview order")
            ui.icons.stop(clear: true)
            press(53)
            check(root.tile(at: 1)?.iconReady == true && root.tile(at: 1)?.iconView.bitmap !== preview,
                  "a changed folder rebuilds its preview from the reordered members")
            click(source)
            await verifyPage(opened().deck, "reordered-members")
            let extracted = openedGroup().apps[1].url
            release(point(opened().deck, 1), gap, exit: true)
            check(!ui.content.isHidden && ui.content.alphaValue == 1 &&
                  ui.content.layer?.animation(forKey: "opacity") == nil,
                  "dragging out restores the grid without a fade before the icon lands")
            await verify("extract and dissolve")
            check(root.count == apps.count && ui.folderPanel == nil && launched.isEmpty &&
                  root.entry(at: 0)?.url == extracted,
                  "release before the exit delay expires extracts to the chosen gap without launching")
            let row = root.geo.columns
            if row + 1 < min(root.geo.capacity, root.count) {
                let before = ui.collections.grid(apps).map(\.url)
                await hold(point(root, row + 1))
                mouse(.leftMouseDragged, gap)
                check(shown(row - 1, at: row - 1), "crossing a gap does not wrap the last icon immediately")
                await waitForShift(row - 1, to: row)
                check(shown(row - 1, at: row) && ui.collections.grid(apps).map(\.url) == before,
                      "the last icon wraps to the next row before release")
                await delay(40)
                mouse(.leftMouseUp, gap)
                await delay(380)
                var expected = before
                let moved = expected.remove(at: row + 1)
                expected.insert(moved, at: 0)
                check(ui.collections.grid(apps).map(\.url) == expected && shown(row, at: row) &&
                      root.tile(at: row)?.layer?.opacity == 1, "quick release finishes the previewed row shift")
            }
            // A physical lift can precede AppKit's mouse-up by a whole hover interval.
            // Exercise the same sequence on an ordinary app and on a saved folder.
            func delayedDrop() -> NSView? {
                let floating = ui.subviews.last
                ui.icons.stop(clear: true)
                mouse(.leftMouseUp, target)
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    check(floating?.layer?.animation(forKey: "transform") != nil &&
                          (floating?.layer?.transform.m11 ?? 1) < 0.3, "delayed drop still shrinks into the thumbnail")
                }
                return floating
            }
            func liftEarly() async {
                remember(root)
                ui.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
                mouse(.leftMouseDown, source)
                mouse(.leftMouseDragged, target)
                await delay(140)
                ui.activeDragContact = { nil }
                await delay(810)
            }
            let beforeMerge = ui.collections.grid(apps).map(\.url)
            await liftEarly()
            check(ui.folderPanel == nil && ui.organizer.dragging &&
                  ui.collections.grid(apps).map(\.url) == beforeMerge,
                  "early three-finger lift suppresses the new folder preview and waits for mouse-up")
            let merging = delayedDrop()
            check(ui.folderPanel == nil && !ui.organizer.dragging && !ui.content.isHidden &&
                  root.count == beforeMerge.count - 1 && root.tile(at: 0)?.iconReady == true &&
                  root.entry(at: 0)?.folder?.apps.map(\.url) == beforeMerge.prefix(2).compactMap { $0 },
                  "delayed mouse-up creates one closed folder with the original target first")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                check(root.tile(at: 0)?.iconView.layer?.animation(forKey: "contents") != nil,
                      "the new folder holds the first thumbnail until the second icon lands")
            }
            await verify("new group before quick drop")
            check(ui.folderPanel == nil && merging?.superview == nil &&
                  root.tile(at: 0)?.iconView.layer?.animation(forKey: "contents") == nil,
                  "delayed merge settles on the grid")
            // The target must stay visible even if only its composite survived.
            await verifyPage(root, "quick-drop-start")
            let oldPlate = root.tile(at: 0)?.iconView.bitmap
            let added = root.entry(at: 1)?.app?.iconID
            await hold(source)
            mouse(.leftMouseDragged, target)
            await delay(100)
            let lifted = ui.subviews.last
            ui.icons.stop(clear: true)
            mouse(.leftMouseUp, target)
            let tile = root.tile(at: 0)
            check(ui.folderPanel == nil && tile?.item.folder?.apps.last?.iconID == added &&
                  tile?.alphaValue == 1 && tile?.iconReady == true && tile?.iconView.bitmap !== oldPlate,
                  "quick drop updates the closed folder without a blank frame after cache eviction")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                await delay(65)
                let scale = lifted?.layer?.presentation()?.transform.m11 ?? 0
                check(scale > 0.20 && scale < 1.06 && lifted?.superview === ui,
                      "the floating app shrinks into the visible thumbnail")
            }
            await delay(800)
            check(ui.folderPanel == nil && lifted?.superview == nil && tile?.iconView.layer?.contents != nil &&
                  tile?.iconView.layer?.animation(forKey: "contents") == nil,
                  "quick drop retires the floating icon and cancels delayed opening")
            if apps.count >= 4 {
                guard let group = tile?.item.folder, let next = root.entry(at: 1)?.app else {
                    check(false, "missing quick-drop folder or adjacent source")
                    return
                }
                let before = group.apps.map(\.iconID)
                await liftEarly()
                check(ui.folderPanel == nil && ui.organizer.dragging &&
                      ui.collections.grid(apps).first?.folder?.apps.map(\.iconID) == before,
                      "early three-finger lift suppresses preview without committing before mouse-up")
                let floating = delayedDrop()
                check(ui.folderPanel == nil && !ui.organizer.dragging && root.entry(at: 0)?.folder?.id == group.id &&
                      root.entry(at: 0)?.folder?.apps.map(\.iconID) == before + [next.iconID],
                      "delayed mouse-up appends exactly once to the closed folder")
                await delay(350)
                check(ui.folderPanel == nil && floating?.superview == nil, "delayed drop settles on the grid")
            }
            ui.icons.stop(clear: true)
            ui.refresh(apps)
            check(visible(root).allSatisfy { !$0.iconReady }, "a forced scan discards the previous artwork")
            return
        }
        if root.geo.columns >= 6 && apps.count >= 6 {
            let original = apps.map(\.url)
            let start = point(root, 3)
            await hold(start)
            let liftedLayers = ui.subviews.count
            mouse(.leftMouseDragged, gap(1))
            await delay(100)
            check(shown(1, at: 1) && shown(2, at: 2), "a brief pass through a gap leaves B and C in place")
            await waitForShift(1, to: 2)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let shift = root.tile(at: 1)?.layer?.animation(forKey: "position.x") as? CABasicAnimation
                let end = (shift?.toValue as? NSNumber)?.doubleValue ?? 0
                let origin = (shift?.fromValue as? NSNumber)?.doubleValue ?? 0
                check(abs(end - origin - root.geo.dx) <= 1, "B starts a one-slot slide before mouse-up")
            }
            await delay(300)
            check(ui.subviews.count == liftedLayers && shown(0, at: 0) && shown(1, at: 2) &&
                  shown(2, at: 3) && shown(4, at: 4) &&
                  root.tile(at: 3)?.alphaValue == 0 && ui.collections.grid(apps).map(\.url) == original,
                  "D before B opens a slot without a marker, a commit or shifting A and E")
            mouse(.leftMouseDragged, gap(1))
            await delay(800)
            check(ui.folderPanel == nil && shown(1, at: 2) && shown(2, at: 3),
                  "holding the same gap keeps the preview stable without a merge")
            mouse(.leftMouseDragged, source)
            mouse(.leftMouseDragged, CGPoint(x: source.x + 10, y: source.y))
            await delay(850)
            check(shown(1, at: 2) && shown(2, at: 3) && ui.folderPanel == nil &&
                  ui.subviews.count == liftedLayers, "the vacated center stays empty on both sides through the hover delay")
            let shiftedB = point(root, 2)
            mouse(.leftMouseDragged, CGPoint(x: shiftedB.x - root.geo.icon * 0.45, y: shiftedB.y))
            mouse(.leftMouseDragged, shiftedB)
            await delay(250)
            check(shown(1, at: 2) && shown(2, at: 3) && ui.folderPanel == nil &&
                  ui.subviews.count == liftedLayers + 1, "crossing B's shifted edge and center highlights it in place")
            mouse(.leftMouseDragged, source)
            await delay(800)
            check(ui.folderPanel == nil && shown(1, at: 2) && ui.subviews.count == liftedLayers,
                  "returning to the gap cancels the pending merge preview")
            mouse(.leftMouseDragged, gap(5))
            check(shown(1, at: 2) && shown(2, at: 3), "the current gap stays open while a new gap is pending")
            await waitForShift(4, to: 3)
            check(shown(1, at: 1) && shown(2, at: 2) && shown(4, at: 3) && shown(5, at: 5),
                  "reversing past E restores B and C and moves E into D's old slot")
            press(53)
            mouse(.leftMouseUp, gap(5))
            await delay(400)
            check((0..<6).allSatisfy { shown($0, at: $0) } && ui.collections.grid(apps).map(\.url) == original,
                  "Escape restores every previewed tile and leaves the order untouched")
            await hold(start)
            mouse(.leftMouseDragged, gap(1))
            await waitForShift(1, to: 2)
            mouse(.leftMouseDragged, shiftedB)
            await delay(950)
            check(ui.folderPanel?.folder?.apps.map(\.url) == [apps[1].url] &&
                  ui.collections.grid(apps).map(\.url) == original,
                  "hovering after a shift previews B, without committing D")
            press(53)
            mouse(.leftMouseUp, shiftedB)
            await delay(400)
            check(ui.folderPanel == nil && (0..<6).allSatisfy { shown($0, at: $0) },
                  "Escape from a shifted hover preview restores the root tiles")
            await hold(start)
            mouse(.leftMouseDragged, gap(1))
            ui.refresh(apps)
            mouse(.leftMouseUp, gap(1))
            await delay(400)
            check(!ui.organizer.dragging && (0..<6).allSatisfy { shown($0, at: $0) } &&
                  ui.collections.grid(apps).map(\.url) == original, "refresh cancels the preview without a drop")
        }
        await drag(source, target, using: .threeAtDown, cancel: true, previewCount: 1)
        check(ui.folderPanel == nil && root.count == apps.count && root.page == 0 && launched.isEmpty,
              "Escape cancels drag without opening an app or changing pages")
        if root.geo.rows > 1 && apps.count > root.geo.columns + 1 {
            await drag(source, point(root, root.geo.columns + 1), using: .threeAtMove, cancel: true)
            check(!ui.organizer.dragging && root.tile(at: 1)?.alphaValue == 1 &&
                  root.page == 0 && root.count == apps.count && launched.isEmpty,
                  "vertical three-finger drag cancels back to the source without activation")
        }
        if root.pageCount > 1 && root.geo.columns > 1 {
            let right = point(root, root.geo.columns - 1)
            for (start, end, page) in [(right, target, 1), (target, right, 0)] {
                mouse(.leftMouseDown, start)
                mouse(.leftMouseDragged, end)
                check(!ui.organizer.dragging, "quick mouse drag does not lift an icon")
                mouse(.leftMouseUp, end)
                await delay(520)
                check(root.page == page && ui.folderPanel == nil && launched.isEmpty,
                      "quick mouse drag reaches page \(page) without activation")
            }
        }
        await hold(source)
        mouse(.leftMouseDragged, target)
        ui.refresh(apps)
        mouse(.leftMouseUp, target)
        await delay(780)
        check(!ui.organizer.dragging && ui.folderPanel == nil && root.count == apps.count && launched.isEmpty,
              "catalog refresh during drag cancels the hover and pending click")
        await drag(source, target, using: .threeAtMove, previewCount: 1, checkLanding: true)
        let pair = [apps[0].url, apps[1].url]
        let id = openedGroup().id
        check(openedGroup().apps.map(\.url) == pair && root.count == apps.count - 1 && launched.isEmpty,
              "releasing after the preview opens keeps the new folder open with the target before the source")
        let smallHeight = opened().cardFrame.height
        await verifyPage(opened().deck, "folder-open")
        let title = opened().titleField
        let titlePoint = title.convert(CGPoint(x: title.bounds.midX, y: title.bounds.midY), to: nil)
        await clickTitle(titlePoint)
        title.currentEditor()?.string = "取消改名"
        press(53)
        check(opened().titleField.currentEditor() == nil && title.stringValue == "未命名", "Escape cancels only title editing")
        await clickTitle(titlePoint)
        guard let editor = opened().titleField.currentEditor() as? NSTextView else {
            check(false, "folder title editor")
            return
        }
        editor.selectAll(nil)
        editor.insertText("常用工具", replacementRange: NSRange(location: NSNotFound, length: 0))
        press(36)
        await delay(100)
        press(53)
        await delay(420)
        check(ui.folderPanel == nil && root.entry(at: 0)?.folder?.title == "常用工具",
              "Return commits the title and Escape returns to the folder tile")
        guard let search = ui.field.currentEditor() as? NSTextView else {
            check(false, "search focus after closing folder")
            return
        }
        search.insertText(apps[0].name, replacementRange: NSRange(location: NSNotFound, length: 0))
        await delay(160)
        check(root.selection?.url == apps[0].url, "global search finds a folder member")
        press(36)
        press(53)
        await delay(450)
        check(launched == [apps[0].url] && root.entry(at: 0)?.folder?.id == id,
              "search dispatches the member and clearing restores the folder")

        let last = root.currentRange.count - 1
        if last > 1 {
            await hold(target)
            mouse(.leftMouseDragged, source)
            await delay(980)
            check(ui.organizer.dragging && ui.folderPanel == nil && ui.collections.grid(apps).first?.folder?.id == id,
                  "hovering a whole folder over an app neither opens a preview nor changes the saved order")
            check(shown(1, at: 0), "the neighboring app makes room for the folder before release")
            mouse(.leftMouseUp, source)
            await delay(420)
            check(root.entry(at: 0)?.url == apps[2].url && root.entry(at: 1)?.folder?.id == id &&
                  root.count == apps.count - 1 && ui.folderPanel == nil,
                  "a long press moves the folder onto the adjacent slot without grouping")
            let end = point(root, last)
            await drag(source, end, using: .threeAtMove, cancel: true)
            check(root.entry(at: 1)?.folder?.id == id && root.tile(at: 1)?.alphaValue == 1 &&
                  ui.collections.grid(apps).dropFirst().first?.folder?.id == id && !ui.organizer.dragging,
                  "Escape restores the folder tile and its original position")
            await drag(source, end, using: .threeAtDown)
            check(ui.folderPanel == nil && root.page == 0 && root.entry(at: last)?.folder?.id == id &&
                  root.tile(at: last)?.alphaValue == 1 &&
                  (0..<last).allSatisfy { root.entry(at: $0)?.url == apps[$0 + 2].url },
                  "the folder reaches the last slot and intervening apps shift once across rows")
            ui.refresh(apps)
            await delay(420)
            click(end)
            await delay(420)
            let moved = openedGroup()
            check(moved.id == id && moved.title == "常用工具" && moved.apps.map(\.url) == pair,
                  "the moved folder opens with its original title and ordered members after a refresh")
            press(53)
            await delay(420)
            await drag(end, target, using: .threeAtMove)
            check(root.entry(at: 0)?.folder?.id == id && root.entry(at: 1)?.url == apps[2].url &&
                  root.tile(at: 0)?.alphaValue == 1 && ui.folderPanel == nil && launched == [apps[0].url],
                  "dragging the whole folder back restores the first slot without activation")
        }

        guard let folderTile = root.tile(at: 0), let icon = folderTile.iconView.layer,
              let artwork = folderTile.iconView.bitmap else {
            check(false, "existing folder artwork is ready for hover")
            return
        }
        let iconFrame = folderTile.iconView.frame
        let labelFrame = folderTile.label!.frame
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        await hold(source)
        let views = ui.subviews.count
        mouse(.leftMouseDragged, target)
        await delay(200)
        let scale: CGFloat = reduced ? 1 : 1.10
        let live = icon.presentation() ?? icon
        check(ui.subviews.count == views && icon.shadowPath?.boundingBoxOfPath ==
              FolderArtwork.plate(in: folderTile.iconView.bounds).boundingBoxOfPath && live.shadowOpacity > 0,
              "existing folder brightens within its own plate without a second frame")
        check(abs(live.transform.m11 - scale) < 0.001 && abs(live.transform.m22 - scale) < 0.001 &&
              folderTile.iconView.bitmap === artwork && folderTile.iconView.frame == iconFrame &&
              folderTile.label?.frame == labelFrame && CATransform3DIsIdentity(folderTile.layer!.transform),
              "only the folder artwork scales, preserving label, cached image and hit area")
        let edge = CGPoint(x: target.x, y: target.y + root.geo.icon * 0.43)
        mouse(.leftMouseDragged, edge)
        check(reduced || icon.animation(forKey: "transform") != nil, "leaving the folder animates back")
        await delay(200)
        check(CATransform3DIsIdentity(icon.transform) && icon.shadowOpacity == 0,
              "leaving the center restores the folder")
        mouse(.leftMouseDragged, target)
        mouse(.leftMouseDragged, edge)
        mouse(.leftMouseDragged, target)
        press(53)
        mouse(.leftMouseUp, target)
        await delay(840)
        check(!ui.organizer.dragging && ui.folderPanel == nil && CATransform3DIsIdentity(icon.transform) &&
              icon.shadowOpacity == 0 && root.entry(at: 0)?.folder?.apps.map(\.url) == pair,
              "rapid re-entry and Escape cancel the delayed preview without changing the group")

        // The first row is outside a short card. Moving in the gap must
        // not dismiss it until the pointer has actually entered the card.
        await hold(source)
        let card = await hover(target)
        let bounds = card.cardFrame
        let nearCard = ui.convert(CGPoint(x: bounds.midX, y: bounds.minY - 8), to: nil)
        check(!bounds.contains(ui.convert(target, from: nil)), "short preview opens away from the hovered icon")
        for location in [source, nearCard, source] {
            mouse(.leftMouseDragged, location)
            check(ui.folderPanel === card, "outside motion before entry preserves the same preview")
        }
        await delay(850)
        check(ui.folderPanel === card, "waiting outside before entry does not start the exit delay")
        mouse(.leftMouseDragged, point(card.deck, 0))
        check(ui.folderPanel === card, "entering the card keeps the preview open")
        mouse(.leftMouseDragged, nearCard)
        await delay(500)
        check(ui.folderPanel === card, "a brief crossing keeps the preview open")
        mouse(.leftMouseDragged, point(card.deck, 0))
        await delay(850)
        check(ui.folderPanel === card && ui.organizer.dragging, "re-entry cancels the pending preview exit")
        mouse(.leftMouseDragged, target)
        await waitForExit()
        press(53)
        mouse(.leftMouseUp, target)
        await delay(400)

        if let slot = root.currentRange.first(where: { bounds.contains(root.geo.center($0)) }) {
            await hold(source)
            let inside = point(root, slot)
            let covered = await hover(inside)
            check(covered.cardFrame.contains(ui.convert(inside, from: nil)), "the preview opens under the pointer")
            mouse(.leftMouseDragged, nearCard)
            await waitForExit()
            press(53)
            mouse(.leftMouseUp, nearCard)
            await delay(400)
        }

        await drag(source, target, using: .threeAtDown, previewCount: 2, checkLanding: true)
        check(CATransform3DIsIdentity(icon.transform) && icon.shadowOpacity == 0,
              "opening the preview retires the original icon highlight")
        check(openedGroup().id == id && openedGroup().apps.map(\.url) == pair + [apps[2].url],
              "drop on existing folder appends without nesting")
        await hold(point(opened().deck, 1))
        mouse(.leftMouseDragged, outside)
        await waitForExit()
        check(ui.organizer.dragging && ui.folderPanel == nil &&
              root.tile(at: 0)?.item.folder?.apps.map(\.url) == [apps[0].url, apps[2].url] &&
              ui.collections.grid(apps).first?.folder?.apps.map(\.url) == pair + [apps[2].url],
              "the source thumbnail closes its middle gap on exit without saving")
        press(53)
        mouse(.leftMouseUp, outside)
        await delay(400)
        check(openedGroup().id == id && openedGroup().apps.map(\.url) == pair + [apps[2].url] &&
              root.entry(at: 0)?.folder?.apps.map(\.url) == pair + [apps[2].url],
              "Escape restores the original member and order in both grids")
        await drag(point(opened().deck, 2), point(opened().deck, 0), using: .threeAtMove)
        check(openedGroup().apps.map(\.url) == [apps[2].url] + pair, "reorder inside a folder")
        await hold(point(opened().deck, 0))
        mouse(.leftMouseDragged, outside)
        await waitForExit()
        let returning = await hover(target)
        check(returning.folder?.id == id && returning.folder?.apps.map(\.url) == pair &&
              ui.collections.grid(apps).first?.folder?.apps.map(\.url) == [apps[2].url] + pair,
              "hovering again previews the source without the extracted member")
        mouse(.leftMouseUp, target)
        await delay(420)
        check(openedGroup().id == id && openedGroup().apps.map(\.url) == pair + [apps[2].url],
              "returning a first member appends it once at the end")
        click(outside)
        await delay(420)
        check(ui.folderPanel == nil && panel === window, "outside click closes only the folder")
        click(target)
        await delay(420)
        click(point(opened().deck, 1))
        check(launched == pair, "clicking a member dispatches exactly that app")
        if ui.folderPanel == nil { click(target); await delay(420) }
        await drag(point(opened().deck, 2), target, using: .threeAtDown, viaGrid: true)
        check(ui.folderPanel == nil && root.entry(at: 0)?.folder?.id == id &&
              root.entry(at: 0)?.folder?.apps.map(\.url) == pair + [apps[2].url],
              "quick return appends the last member once and keeps the source closed")
        click(target)
        await delay(420)

        var expected = apps.map(\.url)
        var insertion = 1
        if apps.count >= 4 && root.geo.columns >= 3 {
            await drag(point(opened().deck, 2), source, using: .threeAtMove, viaGrid: true)
            check(ui.folderPanel == nil && !ui.content.isHidden &&
                  root.entry(at: 1)?.folder?.apps.map(\.url) == [apps[3].url, apps[2].url],
                  "quick extraction onto an app creates a closed folder")
            click(source)
            await delay(420)
            let other = openedGroup()
            check(other.id != id && other.apps.map(\.url) == [apps[3].url, apps[2].url] &&
                  root.entry(at: 0)?.folder?.apps.map(\.url) == pair,
                  "a member dropped on another app creates a folder in one drag")
            await drag(point(opened().deck, 1), target, using: .threeAtDown, cancel: true,
                       previewCount: 2, viaGrid: true)
            check(openedGroup().id == other.id && openedGroup().apps.map(\.url) == other.apps.map(\.url) &&
                  root.entry(at: 0)?.folder?.apps.map(\.url) == pair,
                  "Escape from the destination preview restores the source without moving the member")
            await drag(point(opened().deck, 1), target, using: .threeAtDown, viaGrid: true)
            check(ui.folderPanel == nil && root.entry(at: 0)?.folder?.id == id &&
                  root.entry(at: 0)?.folder?.apps.map(\.url) == pair + [apps[2].url] &&
                  root.entry(at: 1)?.url == apps[3].url,
                  "quick transfer keeps the destination closed and leaves the survivor at the source")
            click(target)
            await delay(420)
            // Choose a different position than the catalog would have assigned.
            insertion = 2
            expected.swapAt(2, 3)
        }
        await drag(point(opened().deck, 2), gap(insertion), using: .threeAtDown, viaGrid: true)
        check(ui.folderPanel == nil && root.entry(at: 0)?.folder?.apps.map(\.url) == pair &&
              root.entry(at: insertion)?.url == apps[2].url, "drop inserts the member in the chosen launcher gap")
        click(target)
        await delay(420)
        await drag(point(opened().deck, 1), gap(1), viaGrid: true)
        check(ui.folderPanel == nil && root.count == apps.count && launched == pair &&
              apps.indices.allSatisfy { root.entry(at: $0)?.url == expected[$0] },
              "removing the second member dissolves the folder and preserves the chosen launcher order")

        let size = root.geo.capacity + 2
        guard apps.count >= size else { return }
        guard let largeID = ui.collections.combine(apps[1], with: apps[0]) else {
            check(false, "new folder after dissolution")
            return
        }
        check(apps[2..<size].allSatisfy { ui.collections.add($0, to: largeID) }, "fill a paged folder")
        ui.refresh(apps)
        await delay(700)
        check(root.entry(at: 0)?.folder?.apps.count == size, "large folder survives a catalog refresh")
        await verifyPage(root, "folder-grid")
        click(target)
        await delay(850)
        check(opened().cardFrame.height > smallHeight && opened().deck.pageCount > 1,
              "card grows with its rows and exposes more pages")
        await verifyPage(opened().deck, "folder-large")
        press(121)
        await delay(450)
        check(root.page == 0 && opened().deck.page == 1, "Page Down advances only the folder")
        let next = opened().deck.geo.capacity
        await drag(point(opened().deck, 0), gap(1), using: .threeAtMove, cancel: true, viaGrid: true)
        check(openedGroup().id == largeID && opened().deck.page == 1 &&
              opened().deck.tile(at: next)?.alphaValue == 1 && launched == pair,
              "Escape from the launcher restores the exact folder page and visible source tile")
        click(point(opened().deck, 0))
        check(launched == pair + [apps[next].url], "second page maps to the correct member")

        // Lift off-centre and cross the edge in the very first drag event.
        // The gap is page-relative, but storage and tile numbers are absolute.
        guard apps.count >= next + 5, root.geo.columns >= 4 else { return }
        ui.collections.dissolve(largeID)
        guard let secondID = ui.collections.combine(apps[next + 1], with: apps[next]) else {
            check(false, "create a folder on the second launcher page")
            return
        }
        ui.refresh(apps)
        root.go(1)
        await delay(650)
        await drag(target, gap(2), using: .threeAtDown)
        check(root.page == 1 && root.entry(at: next)?.url == apps[next + 2].url &&
              root.entry(at: next + 1)?.folder?.id == secondID,
              "the second page uses the gap before removing the source folder")
        await drag(source, target, using: .threeAtMove)
        click(target)
        await delay(500)
        let member = point(opened().deck, 0)
        ui.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
        mouse(.leftMouseDown, CGPoint(x: member.x + 12, y: member.y - 8))
        mouse(.leftMouseDragged, outside)
        let end = gap(2)
        mouse(.leftMouseDragged, end)
        await waitForExit()
        let cursor = ui.convert(end, from: nil)
        let frame = ui.subviews.last?.frame ?? .zero
        check(ui.folderPanel == nil && root.page == 1 && ui.organizer.dragging &&
              abs(cursor.x - frame.midX - 12) < 1 && abs(cursor.y - frame.midY - 8) < 1,
              "the first drag starts an exit that keeps the latest pointer position and original grab offset on page two")
        await waitForShift(next + 2, to: 3)
        await delay(300)
        check(shown(next + 2, at: 3) && root.entry(at: next)?.url == apps[next + 1].url &&
              ui.collections.folderID(containing: apps[next]) == secondID,
              "only the survivor remains on page two before release, with storage unchanged")
        if root.currentRange.count == next, let lastTile = root.tile(at: 2 * next - 1) {
            check(lastTile.isHidden || lastTile.alphaValue == 0 || !root.bounds.intersects(lastTile.frame),
                  "inserting into a full page moves the last tile out of view")
        }
        mouse(.leftMouseUp, end)
        check(shown(next + 3, at: 3) && root.tile(at: next + 3)?.layer?.animation(forKey: "position.x") == nil,
              "the settled neighbor does not slide again on mouse-up")
        await delay(450)
        check(root.page == 1 && root.entry(at: next)?.url == apps[next + 1].url &&
              root.entry(at: next + 1)?.url == apps[next + 2].url &&
              root.entry(at: next + 2)?.url == apps[next].url &&
              root.tile(at: next + 2)?.alphaValue == 1 && root.count == apps.count &&
              launched == pair + [apps[next].url], "second-page insertion preserves the survivor and launch targets")

        // Exercise real page animations under the same lifted icon. Only
        // the simulated contact count and the in-memory catalog are local.
        let left = outside
        let right = edgePoint(.maxXEdge)
        func liftToEdge(_ start: CGPoint, _ edge: CGPoint) {
            let initialPanel = ui.folderPanel
            ui.activeDragContact = { ThreeFingerContact(device: 1, began: 0) }
            mouse(.leftMouseDown, start)
            mouse(.leftMouseDragged, edge)
            check(ui.organizer.dragging && ui.folderPanel === initialPanel, "edge drag starts on the source grid")
        }
        func reach(_ page: Int, settled: Bool = true) async {
            for _ in 0..<180 {
                if root.page == page && (!settled || !root.turningForDrag) { return }
                await delay(10)
            }
            check(false, "edge turn expected page \(page), got \(root.page)")
        }
        let before = ui.collections.grid(apps).map(\.url)
        liftToEdge(target, left)
        await delay(110)
        mouse(.leftMouseDragged, gap(2))
        await delay(530)
        check(root.page == 1 && ui.organizer.dragging, "passing briefly through the edge does not turn")
        mouse(.leftMouseDragged, left)
        await reach(0, settled: false)
        check(ui.lastPage == 1 && ui.collections.grid(apps).map(\.url) == before,
              "previewing another page does not persist the page or order")
        let bottomRight = root.geo.center(next - 1)
        let tail = root.convert(CGPoint(x: bottomRight.x + root.geo.dx / 2, y: bottomRight.y), to: nil)
        mouse(.leftMouseUp, tail)
        await delay(380)
        check(root.page == 0 && root.entry(at: next - 1)?.url == before[next] &&
              root.tile(at: next - 1)?.alphaValue == 1 && ui.folderPanel == nil,
              "release during the slide reaches the final slot of the previous full page")
        await hold(point(root, next - 1))
        mouse(.leftMouseDragged, right)
        let lifted = ui.subviews.last
        await reach(1)
        check(lifted?.superview === ui && lifted?.frame.contains(ui.convert(right, from: nil)) == true,
              "mouse hold keeps the same icon under the pointer through the turn")
        mouse(.leftMouseDragged, gap(1))
        await delay(550)
        mouse(.leftMouseUp, gap(1))
        await delay(350)
        check(root.page == 1 && ui.lastPage == 1 && ui.collections.grid(apps).map(\.url) == before,
              "leaving the edge stops repeats and a standalone app reaches the first slot of the next page")

        root.go(0)
        await delay(520)
        liftToEdge(source, left)
        await reach(-1)
        await delay(520)
        check(root.page == -1 && root.currentRange.isEmpty && ui.lastPage == 0,
              "before the first page there is only one unsaved blank page")
        mouse(.leftMouseDragged, right)
        await reach(0)
        let far = min(3, root.pageCount - 1)
        for page in 1...far { await reach(page) }
        if far == root.pageCount - 1 {
            await reach(far + 1)
            await delay(550)
            check(root.page == far + 1 && root.currentRange.isEmpty && root.pageCount == far + 1,
                  "the trailing blank page does not create further pages")
            mouse(.leftMouseDragged, left)
            await reach(far)
        }
        mouse(.leftMouseDragged, left)
        for page in (0..<far).reversed() { await reach(page) }
        check(root.tile(at: 1)?.alphaValue == 0, "returning to a rebuilt page keeps the original tile hidden")
        mouse(.leftMouseDragged, right)
        await reach(1, settled: false)
        press(53)
        mouse(.leftMouseUp, right)
        await delay(600)
        check(root.page == 0 && ui.lastPage == 0 && root.tile(at: 1)?.alphaValue == 1 &&
              ui.collections.grid(apps).map(\.url) == before && !ui.organizer.dragging,
              "Escape cancels a repeated turn and restores the original page and app")

        let crossID = ui.collections.combine(apps[1], with: apps[0])!
        ui.refresh(apps)
        await delay(450)
        // Six percent from the edge used to turn the page on the built-in display.
        liftToEdge(target, ui.convert(CGPoint(x: ui.bounds.width * 0.94, y: ui.bounds.midY), to: nil))
        await delay(550)
        check(root.page == 0 && ui.organizer.dragging, "a folder can wait outside the narrower paging strip")
        mouse(.leftMouseDragged, ui.convert(CGPoint(x: ui.bounds.maxX - 12, y: ui.bounds.midY), to: nil))
        await reach(1)
        mouse(.leftMouseDragged, source)
        let secondStart = root.currentRange.lowerBound
        await waitForShift(secondStart + 1, to: 2)
        check(shown(secondStart, at: 0) && shown(secondStart + 1, at: 2) &&
              ui.collections.grid(apps).first?.folder?.id == crossID,
              "a cross-page folder preview opens the chosen slot without pulling anything onto page one")
        mouse(.leftMouseUp, source)
        await delay(410)
        check(root.page == 1 && root.entry(at: secondStart)?.folder?.id == crossID && root.currentRange.lowerBound == secondStart - 1,
              "a whole folder moves to the chosen slot on a different page")
        click(source)
        await delay(420)
        liftToEdge(point(opened().deck, 0), left)
        await waitForExit()
        await reach(0)
        mouse(.leftMouseUp, gap(2))
        await delay(410)
        check(root.page == 0 && root.entry(at: 2)?.url == apps[0].url && root.count == apps.count &&
              ui.folderPanel == nil && launched == pair + [apps[next].url],
              "an extracted app crosses a page and lands without launching or losing its sibling")
        let order = ui.collections.grid(apps).map(\.url)
        let origin = order[1]
        await hold(source)
        let preview = await hover(target)
        mouse(.leftMouseDragged, point(preview.deck, 0))
        check(ui.folderPanel === preview, "app drag enters a folder preview before changing pages")
        mouse(.leftMouseDragged, right)
        await waitForExit()
        await reach(1)
        mouse(.leftMouseDragged, gap(1))
        ui.refresh(apps)
        mouse(.leftMouseUp, gap(1))
        await delay(540)
        check(root.page == 0 && !ui.organizer.dragging && ui.collections.grid(apps).map(\.url) == order,
              "a rescan after leaving a preview cancels the edge turn and preserves the original page")
        liftToEdge(source, right)
        await reach(1)
        let mergeTarget = root.currentRange.lowerBound + 2
        mouse(.leftMouseUp, point(root, 2))
        await delay(400)
        check(ui.folderPanel == nil && !ui.content.isHidden && root.page == 1 &&
              root.entry(at: root.currentRange.lowerBound + 2)?.folder?.apps.map(\.url) ==
              [order[mergeTarget], origin].compactMap { $0 },
              "a quick cross-page drop creates a closed folder on the target page")
    }

    // A display link here would change the refresh rate under test. Sample
    // framebuffer timestamps only during short, otherwise idle windows.
    private func sampleRefresh(_ screen: NSScreen, _ label: String) async {
        let minGap = 0.5 / Double(screen.maximumFramesPerSecond)
        let start = CACurrentMediaTime()
        var previous = screen.lastDisplayUpdateTimestamp
        var count = 0
        while CACurrentMediaTime() - start < 0.8 {
            await delay(3)
            let stamp = screen.lastDisplayUpdateTimestamp
            if stamp - previous > minGap {
                previous = stamp
                count += 1
            }
        }
        let rate = Double(count) / (CACurrentMediaTime() - start)
        log(String(format: "Panel %@ observed %.1f framebuffer updates/s", label, rate))
    }

    private func verifyPanelRefresh() async {
        guard let window = panel, let screen = window.screen else { check(false, "panel creation"); return }
        check(screen.maximumFramesPerSecond > 60 && !ProcessInfo.processInfo.isLowPowerModeEnabled,
              "high-refresh screen with low power mode off")
        check(window.acceptsMouseMovedEvents && window.hasRefreshRequest, "opening requests high refresh")
        // Suppress real pointer activity during the idle interval. Synthetic
        // events still go through the launcher's normal sendEvent override.
        window.acceptsMouseMovedEvents = false
        func move(_ x: CGFloat) {
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: x, y: 80),
                                           modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 0, pressure: 0)!
            window.sendEvent(event)
        }

        let generation = window.refreshRequestGeneration
        await sampleRefresh(screen, "open")
        await delay(1500)
        for x in 0..<12 {
            move(CGFloat(120 + x))
            await delay(8)
        }
        move(132)
        let lastMove = CACurrentMediaTime()
        check(window.hasRefreshRequest && window.refreshRequestGeneration == generation,
              "pointer burst reuses the existing refresh request")
        await delay(2800)
        check(window.hasRefreshRequest && window.refreshRequestGeneration == generation,
              "movement extends the request past its original deadline")
        await delay(1550)
        while window.hasRefreshRequest && CACurrentMediaTime() - lastMove < 5.7 { await delay(15) }
        let elapsed = CACurrentMediaTime() - lastMove
        log(String(format: "Idle release %.3f seconds after the last movement", elapsed))
        check(!window.hasRefreshRequest && elapsed >= 4.95 && elapsed < 5.75,
              "five seconds of inactivity release high refresh")
        await delay(250)
        await sampleRefresh(screen, "idle")
        move(148)
        check(window.hasRefreshRequest && window.refreshRequestGeneration == generation + 1,
              "first pointer event after idle requests high refresh again")
        window.acceptsMouseMovedEvents = true
        await sampleRefresh(screen, "reactivated")

        setVisible(false)
        check(!window.hasRefreshRequest, "closing releases the request immediately")
        await delay(50)
        setVisible(true)
        await delay(300)
        check(panel?.hasRefreshRequest == true && panel?.acceptsMouseMovedEvents == true,
              "rapid reopening restores high refresh and pointer delivery")
        press(53)
        check(panel?.hasRefreshRequest != true, "Escape releases high refresh immediately")
        await delay(550)
        check(panel == nil && surface == nil, "panel dismissed after refresh test")
    }

    private func verifyDeck(gesturesOnly: Bool = false) async {
        guard let ui = surface, let window = panel else { check(false, "panel creation"); return }
        let deck = ui.deck
        let g = deck.geo
        log("frame \(window.frame), grid \(g.columns)x\(g.rows), page count \(deck.pageCount)")
        check(window.frame == window.screen?.frame, "full screen")
        check(deck.count == catalog?.count && deck.count > 0, "loaded app list")
        check(window.isKeyWindow, "keyboard focus")
        guard let editor = ui.field.currentEditor() as? NSTextView else { check(false, "search field editor"); return }
        sample("first grid")
        autoreleasepool { capture("grid") }
        verifyBitmaps("grid icons")
        if gesturesOnly {
            check(deck.pageCount > 1, "gesture test needs multiple pages")
            await checkPagingGestures(deck, window)
        }
        for p in 0..<deck.pageCount {
            deck.go(p)
            await delay(460)
            check(deck.page == p && deck.subviews.count <= 3, "page \(p+1)")
            verifyBitmaps("page icons")
            if gesturesOnly, let apps = catalog {
                let group = deck.subviews.first { $0.layer?.sublayerTransform.m41 == 0 }
                let tiles = group?.subviews.compactMap { $0 as? Tile } ?? []
                let start = p * g.capacity
                check(tiles.count == min(g.capacity, apps.count-start) &&
                      tiles.enumerated().allSatisfy { i, tile in
                          tile.number == start+i && tile.accessibilityLabel() == apps[start+i].name
                      }, "page \(p+1) labels match app indices")
                let original = deck.onPress
                var opened: URL?
                deck.onPress = { opened = $0.url }
                _ = tiles.last?.accessibilityPerformPress()
                deck.onPress = original
                check(opened == apps[start+tiles.count-1].url, "page \(p+1) launches matching app")
            }
        }
        sample("after paging")
        if gesturesOnly { return }
        // Use two deterministic matches and start on page two so clearing
        // search also exercises navigation back to the original page.
        let names = ["卫星", "卫星地图"]
        let fixtures = (0..<(g.capacity + 1)).map { index in
            AppEntry(url: URL(fileURLWithPath: "/OldPadTests/Sample\(index).app"),
                     name: index < names.count ? names[index] : "Sample \(index)",
                     bundleID: "local.oldpad.tests.search.\(index)")
        }
        ui.refresh(fixtures)
        deck.go(1)
        check(deck.page == 1, "search starts on the second page")
        var selected: AppEntry?
        deck.onPress = { selected = $0 }
        editor.insertText("wx", replacementRange: NSRange(location: NSNotFound, length: 0))
        await delay(250)
        let expected = fixtures[0].url
        check(deck.count == names.count && deck.selection?.url == expected,
              "typed search and preselection")
        autoreleasepool { capture("search") }
        verifyBitmaps("search icons")
        press(124)
        check(deck.selection?.url == fixtures[1].url, "right arrow")
        press(123)
        press(36)
        check(selected?.url == expected, "Return dispatches selected app")
        press(53)
        check(deck.count == fixtures.count && deck.page == 1 && ui.field.stringValue.isEmpty, "Escape restores page")
        editor.insertText("没有匹配结果zz000", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(deck.count == 0 && deck.selection == nil, "no results")
        press(53)
        editor.setMarkedText("wei", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, characters: "\r",
                                        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            check(editor.hasMarkedText() && !ui.handle(event), "composition passes Return to input method")
        }
        editor.insertText(names[0], replacementRange: editor.markedRange())
        await delay(70)
        check(deck.selection?.url == expected, "Chinese input commit")
        press(53)
        ui.refresh(catalog)
        deck.go(0)
        await delay(430)
        let slot = g.center(0)
        let p = deck.convert(slot, to: nil)
        selected = nil
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                       clickCount: 1, pressure: 1)!
            window.sendEvent(e)
        }
        check(selected?.url == catalog?.first?.url, "icon click dispatches correct app")
        press(53)
    }

    private func delay(_ millis: UInt64) async {
        try? await Task.sleep(nanoseconds: millis * 1_000_000)
    }

    private func verifyLaunch(fromHiddenPanel: Bool = false) async {
        let probe = URL(fileURLWithPath: ".build/OldPadLaunchProbe.app").standardizedFileURL
        let log = probe.deletingLastPathComponent().appendingPathComponent("probe-started")
        let start = Date()
        let app = AppEntry(url: probe, name: "Launch Probe", bundleID: "local.oldpad.tests.probe")
        if fromHiddenPanel, let ui = surface {
            // Only icons in the current catalog can be hidden. Register the probe first.
            ui.refresh([app])
            ui.collections.setHidden(true, for: app)
            ui.refresh([app])
            perform(makeMenu(), "管理隐藏的应用")
            press(124)
            check(ui.folderPanel?.deck.selection?.url == probe, "keyboard selects only the hidden launch probe")
        } else {
            surface?.deck.display([app], at: 0, searching: true)
        }
        press(36)
        for _ in 0..<40 {
            await delay(100)
            if let time = try? log.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               time >= start, panel == nil {
                check(true, "NSWorkspace opened local probe and closed the panel")
                return
            }
        }
        check(false, "Launch Services probe or panel dismissal")
    }

    private func exerciseGrid(_ icons: IconBank) async {
        guard let all = catalog else { return }
        let g = GridGeometry(size: CGSize(width: 1512, height: 982), safeTop: 38)
        let wallpaper = Wallpaper.dusk()
        for pass in 1...20 {
            var grid: Surface? = Surface(geo: g, icons: icons, page: 0, backdrop: wallpaper, dim: false)
            let released = { [weak grid] in grid == nil }
            grid?.refresh(all)
            let pages = grid?.deck.pageCount ?? 0
            for i in 0..<pages {
                if i > 0 { grid?.deck.display(all, at: i) }
                await delay(120)
            }
            grid?.deck.clear()
            grid = nil
            await delay(30)
            if !released() { check(false, "retained offscreen grid") }
            if [1, 5, 10, 20].contains(pass) { sample("offscreen grid cycle \(pass)") }
        }
    }

    private func profileHidden(seconds: Int) async {
        let t0 = CACurrentMediaTime()
        for sec in [1, 5, 10, 30] where sec <= seconds {
            let remaining = Double(sec) - (CACurrentMediaTime() - t0)
            if remaining > 0 { await delay(UInt64(remaining * 1000)) }
            check(panel == nil && surface == nil, "still dismissed")
            sample("\(sec)s hidden")
        }
    }

    private func waitForFirstPage(from start: TimeInterval) async {
        guard let deck = surface?.deck else { check(false, "missing panel"); return }
        let first = deck.page * deck.geo.capacity
        let end = min(first + deck.geo.capacity, deck.count)
        let tiles = deck.subviews.flatMap { $0.subviews }.compactMap { $0 as? Tile }
            .filter { (first..<end).contains($0.number) }
        check(tiles.count == end - first && end > first, "restored page contents")
        for _ in 0..<300 {
            if tiles.allSatisfy({ ($0.subviews.first as? BitmapView)?.layer?.contents != nil }) {
                log(String(format: "Reopen to populated icon layers %.1f ms", (CACurrentMediaTime()-start)*1000))
                return
            }
            await delay(5)
        }
        check(false, "reopened page did not populate")
    }

    private func chooseSettingsFromMore() {
        guard let more = surface?.field.superview?.subviews.compactMap({ $0 as? NSButton }).first else {
            check(false, "search bar More button missing"); return
        }
        var tracking: NSMenu?
        let begin: @MainActor @Sendable (NSMenu) -> Void = { tracking = $0 }
        let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                           object: nil, queue: .main) { note in
            if let menu = note.object as? NSMenu { MainActor.assumeIsolated { begin(menu) } }
        }
        let select: @MainActor @Sendable () -> Void = {
            guard let menu = tracking else { return }
            self.perform(menu, "设置…")
            self.check(self.settings.window == nil && self.panel?.isVisible == true,
                       "More finishes tracking before handing off its window")
            menu.cancelTrackingWithoutAnimation()
        }
        let timer = Timer(timeInterval: 0.35, repeats: false) { _ in MainActor.assumeIsolated { select() } }
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .common)
        more.performClick(nil)
        timer.invalidate()
        NotificationCenter.default.removeObserver(token)
        check(tracking != nil, "opened the search bar's native More menu")
    }

    private func verifySettingsMenu(fullScreen: Bool) async throws {
        guard let screen = targetScreen(),
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            check(false, "settings test requires the selected display")
            return
        }
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let other = Process()
        other.executableURL = URL(fileURLWithPath: ".build/OldPadFullScreenHost")
        other.arguments = [root.path, display.stringValue] + (fullScreen ? [] : ["--desktop"])
        try other.run()
        let ready = root.appendingPathComponent("ready")
        for _ in 0..<160 where other.isRunning && !files.fileExists(atPath: ready.path) { await delay(50) }
        let ids = try String(contentsOf: ready, encoding: .utf8).split(separator: " ").compactMap { Int($0) }
        // Check overlap on the desktop and use an uncovered edge to identify the full-screen Space.
        let probe = fullScreen ? NSPoint(x: screen.frame.minX + 35, y: screen.frame.midY)
                               : NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        func onHostSpace() -> Bool {
            ids.count == 2 && ids[0] == other.processIdentifier && other.isRunning &&
                NSWindow.windowNumber(at: probe, belowWindowWithWindowNumber: 0) == ids[1]
        }
        func readyForLauncher() -> Bool {
            onHostSpace() && NSWorkspace.shared.frontmostApplication?.processIdentifier == other.processIdentifier
        }
        for _ in 0..<60 where !readyForLauncher() { await delay(50) }
        check(readyForLauncher(), "another foreground app owns the test point on display \(display)")
        setVisible(true)
        await delay(750)
        guard let launcher = panel, launcher.isKeyWindow, launcher.isOnActiveSpace, launcher.screen == screen else {
            check(false, "launcher visible above foreground app"); return
        }
        chooseSettingsFromMore()
        await delay(600)
        guard let preferences = settings.window else { check(false, "More opened settings"); return }
        let center = NSPoint(x: preferences.frame.midX, y: preferences.frame.midY)
        let hit = NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0)
        check(panel == nil && !launcher.isVisible && !launcher.menuBarCover.isVisible && preferences.isVisible &&
              preferences.screen == screen && preferences.isOnActiveSpace && preferences.isKeyWindow &&
              hit == preferences.windowNumber && (!fullScreen || onHostSpace()),
              "More → Settings takes focus and receives clicks on the original display and Space " +
              "(key \(preferences.isKeyWindow), hit \(hit), settings \(preferences.windowNumber), host \(ids[1]))")
        if fullScreen {
            preferences.close()
            await delay(300)
            setVisible(true)
            await delay(750)
            guard let panel, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: ",", charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43) else {
                check(false, "launcher reopened above full-screen host"); return
            }
            panel.sendEvent(event)
            await delay(600)
            guard let owner = settings.window else {
                check(false, "Command-comma opened settings"); return
            }
            check(onHostSpace() && self.panel == nil && owner.isKeyWindow && owner.isOnActiveSpace,
                  "settings took focus without leaving the other app's full-screen Space")
            await verifySourceMenu(owner, onHostSpace: onHostSpace)
            check(onHostSpace(), "settings stayed in the full-screen Space after both pickers")
            owner.close()
        } else {
            settings.page = .support
            try Data().write(to: root.appendingPathComponent("refocus"))
            for _ in 0..<40 where !readyForLauncher() { await delay(50) }
            await delay(350)
            check(readyForLauncher() && preferences.isVisible && preferences.level == .normal,
                  "the previous app can come back in front of Settings")
            perform(makeMenu(), "设置…")
            await delay(400)
            check(settings.window === preferences && settings.page == .support && preferences.isKeyWindow &&
                  NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == preferences.windowNumber,
                  "reopening Settings brings the same window and page forward")
            preferences.close()
        }
        try Data().write(to: root.appendingPathComponent("stop"))
        for _ in 0..<100 where other.isRunning { await delay(50) }
        check(!other.isRunning && other.terminationStatus == 0, "settings test host exited normally")
    }

    private func verifySourceMenu(_ owner: NSWindow, onHostSpace: () -> Bool) async {
        func findButton(_ view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton, button.item(withTitle: "添加应用…") != nil { return button }
            for child in view.subviews {
                if let button = findButton(child) { return button }
            }
            return nil
        }
        for title in ["", "添加应用…", "添加文件夹…"] {
            guard let content = owner.contentView, let button = findButton(content), let menu = button.menu else {
                check(false, "custom source button missing"); return
            }
            func buttonReady() -> Bool {
                let location = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                let center = owner.convertPoint(toScreen: location)
                return button.isEnabled && button.window === owner &&
                    NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == owner.windowNumber
            }
            // A sheet can still cover the button while its dismissal animation finishes.
            for _ in 0..<60 where !buttonReady() { await delay(50) }
            check(buttonReady(), "Add button receives clicks")
            var reached = false
            let inspect: @MainActor @Sendable () -> Void = {
                if title.isEmpty { self.setVisible(true) }
                reached = self.panel == nil && self.settings.isChoosingCustomSource && NSApp.windows.contains { popup in
                    guard popup.level == .popUpMenu || popup.parent === owner, popup.isVisible, popup.isOnActiveSpace,
                          popup.frame.intersects(owner.frame), !popup.ignoresMouseEvents else { return false }
                    let frame = popup.frame
                    return [frame.maxY - 16, frame.minY + 16].allSatisfy { y in
                        NSWindow.windowNumber(at: NSPoint(x: frame.midX, y: y),
                                              belowWindowWithWindowNumber: 0) == popup.windowNumber
                    }
                }
                if reached && !title.isEmpty { self.perform(menu, title) }
                menu.cancelTrackingWithoutAnimation()
            }
            let timer = Timer(timeInterval: 0.35, repeats: false) { _ in MainActor.assumeIsolated { inspect() } }
            RunLoop.main.add(timer, forMode: .eventTracking)
            RunLoop.main.add(timer, forMode: .common)
            button.performClick(nil)
            for _ in 0..<30 where timer.isValid { await delay(25) }
            timer.invalidate()
            check(reached, "both native menu rows are visible and hit-testable above Settings")
            await delay(400)
            if !title.isEmpty {
                for _ in 0..<60 where owner.attachedSheet?.isKeyWindow != true { await delay(50) }
                guard let sheet = owner.attachedSheet as? NSOpenPanel else {
                    check(false, "\(title) opens a sheet"); return
                }
                let point = NSPoint(x: sheet.frame.midX, y: sheet.frame.midY)
                check(onHostSpace() && sheet.isVisible && sheet.isOnActiveSpace && sheet.isKeyWindow &&
                      sheet.canChooseFiles == (title == "添加应用…") &&
                      sheet.canChooseDirectories == (title == "添加文件夹…") &&
                      NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == sheet.windowNumber,
                      "\(title) shows the correct focused, unobscured picker")
                sheet.cancel(nil)
                for _ in 0..<60 where !owner.isKeyWindow || settings.isChoosingCustomSource { await delay(50) }
            }
            check(owner.isKeyWindow && owner.attachedSheet == nil && !settings.isChoosingCustomSource &&
                  settings.customSources.isEmpty, "cancel restores settings focus and preserves empty sources")
        }
    }

    // Use a private watched directory, never install fixtures into /Applications.
    private func verifyAutomaticInstall() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let source = CustomAppSource(url: root, kind: .folder)
        let fixture = URL(fileURLWithPath: ".build/OldPadPortableProbe.app")
        var target = root.appendingPathComponent("NewArrival.app", isDirectory: true)
        func found() -> Bool {
            catalog?.contains { $0.url.standardizedFileURL == target.standardizedFileURL } == true
        }
        func waitFor(_ message: String, _ condition: () -> Bool) async {
            let start = CACurrentMediaTime()
            for _ in 0..<160 where !condition() { await delay(50) }
            check(condition(), "\(message) (\(Int((CACurrentMediaTime() - start) * 1000)) ms)")
        }
        perform(makeMenu(), "设置…")
        await waitFor("test settings ready") { settings.window?.isKeyWindow == true }
        settings.addCustomSources([source])
        await waitFor("watching empty install directory") {
            settings.customSources.contains(source) && !settings.scanning && !found()
        }
        settings.window?.close()
        setVisible(true)
        await delay(500)
        guard let ui = surface else { check(false, "no launcher"); return }
        let deck = ui.deck
        let initial = deck.count
        let page = deck.page
        // Deliver already-debounced notifications in one main-actor turn so
        // even a fast scan cannot return before the pending request is set.
        @MainActor func overlappingScans(manual: Bool = false) async {
            let before = completedScans
            simulateScanEvent()
            simulateScanEvent()
            if manual { perform(makeMenu(), "重新扫描应用") }
            simulateScanEvent()
            await waitFor("a scan in progress gets a follow-up") { self.completedScans >= before + 2 }
        }
        var answers = [Bool]()
        ui.confirm(icon: NSImage(size: NSSize(width: 32, height: 32)), title: "测试确认",
                   detail: "仅检查扫描期间的交互状态", action: "确认", destructive: true) { answers.append($0) }
        guard let prompt = ui.confirmation else { check(false, "missing scan test prompt"); return }
        await overlappingScans()
        check(ui.confirmation === prompt && answers.isEmpty, "unchanged automatic scans preserve the live prompt")
        try files.copyItem(at: fixture, to: target)
        await waitFor("complete copy automatically adds one grid item") {
            found() && deck.count == initial + 1
        }
        check(ui.confirmation == nil && answers == [false], "a real catalog change still cancels the prompt once")
        check(deck.page == page && panel?.isVisible == true, "installation leaves the current page open")
        deck.go(deck.pageCount - 1)
        await delay(450)
        func visible() -> Bool {
            guard let last = deck.currentRange.last, let tile = deck.tile(at: last) else { return false }
            return tile.item.url?.standardizedFileURL == target.standardizedFileURL && tile.iconReady
        }
        await waitFor("new icon rendered at end of last page", visible)
        guard let last = deck.currentRange.last, let tile = deck.tile(at: last) else {
            check(false, "missing installed tile"); return
        }
        let point = deck.convert(CGPoint(x: tile.frame.midX, y: tile.frame.midY), to: nil)
        check(deck.onLift?(tile, point, nil) == true, "lift the temporary application")
        await overlappingScans()
        check(ui.organizer.dragging && deck.tile(at: last) === tile, "unchanged scans keep the drag and its tile")
        ui.organizer.cancel()
        try files.removeItem(at: target)
        await waitFor("removal detected") { !found() && deck.count == initial }
        // Use a fresh path so Bundle cannot have a previous working executable cached.
        target = root.appendingPathComponent("StagedArrival.app", isDirectory: true)
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        await delay(2800)
        check(!found(), "empty .app stays out of the launcher")
        let contents = target.appendingPathComponent("Contents", isDirectory: true)
        try files.copyItem(at: fixture.appendingPathComponent("Contents"), to: contents)
        let binary = contents.appendingPathComponent("MacOS/OldPadLaunchProbe")
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: binary.path)
        await delay(2800)
        check(!found(), "unexecutable install stays out of the launcher")
        func search(_ text: String) {
            ui.field.stringValue = text
            ui.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: ui.field))
        }
        search("stagedarrival")
        check(deck.count == 0, "no results before installation finishes")
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        await waitFor("completing a slow install updates active search without manual scan") {
            found() && deck.count == 1 && ui.query == "stagedarrival" && visible()
        }
        search("")
        deck.go(deck.pageCount - 1)
        await waitFor("completed install visible in the grid") { deck.count == initial + 1 && visible() }
        let previousTile = deck.currentRange.last.flatMap { deck.tile(at: $0) }
        await overlappingScans(manual: true)
        await waitFor("queued manual reload wins over automatic events and retains a single icon") {
            found() && deck.count == initial + 1 && visible() &&
                deck.currentRange.last.flatMap { deck.tile(at: $0) } !== previousTile
        }
        setVisible(false)
        await waitFor("launcher closed") { panel == nil }
        try files.removeItem(at: target)
        await waitFor("background removal detected") { !found() }
        try files.copyItem(at: fixture, to: target)
        await waitFor("background install discovered without opening panel") { found() && panel == nil }
        setVisible(true)
        await waitFor("reopening renders the updated grid") { surface?.deck.count == initial + 1 }
    }

    private func verifyCustomApps() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("工具", isDirectory: true)
        let offline = root.appendingPathComponent("离线", isDirectory: true)
        let empty = root.appendingPathComponent("空目录", isDirectory: true)
        let app = folder.appendingPathComponent("Portable.app", isDirectory: true)
        let fixture = URL(fileURLWithPath: ".build/OldPadPortableProbe.app")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        try files.createDirectory(at: empty, withIntermediateDirectories: false)
        let direct = CustomAppSource(url: app, kind: .app)
        let directory = CustomAppSource(url: folder, kind: .folder)
        let suite = "local.oldpad.tests.sources." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var list = AppSources(defaults: preferences)
        check(list.update([direct, directory, direct]) && AppSources(defaults: preferences).items == [direct, directory],
              "independent folder and app preferences survive reload without duplicate paths")
        check(list.update([]) && AppSources(defaults: preferences).items.isEmpty, "removing final source persists")
        func eventually(_ message: String, _ test: () -> Bool) async {
            for _ in 0..<120 {
                if test() { check(true, message); return }
                await delay(50)
            }
            check(false, message)
        }
        func custom() -> [AppEntry] { catalog?.filter(\.isCustom) ?? [] }
        perform(makeMenu(), "设置…")
        await eventually("opening General") { settings.window?.isKeyWindow == true }
        guard let host = settings.window else { return }
        check(settings.customSources.isEmpty && !settings.customExpanded, "QA starts isolated and collapsed")
        let systemPicker = settings.presentCustomPicker
        var sheet: NSOpenPanel?
        settings.presentCustomPicker = { chooser, owner, finish in
            sheet = chooser
            systemPicker(chooser, owner, finish)
        }
        settings.chooseCustomSource(.folder)
        await eventually("native folder picker attached to the settings window") {
            sheet != nil && host.attachedSheet === sheet && sheet?.isVisible == true
        }
        setVisible(true)
        toggle()
        check(panel == nil && settings.window === host && settings.isChoosingCustomSource,
              "launcher stays closed during source selection")
        sheet?.cancel(nil)
        await eventually("canceling the sheet restores focus without adding sources") {
            !settings.isChoosingCustomSource && settings.customSources.isEmpty && host.isKeyWindow
        }
        var reply: (([URL]) -> Void)?
        settings.presentCustomPicker = { chooser, _, finish in
            sheet = chooser
            reply = finish
        }
        settings.chooseCustomSource(.app)
        check(sheet?.canChooseFiles == true && sheet?.canChooseDirectories == false &&
              sheet?.allowsMultipleSelection == true, "application picker supports multiple apps")
        let old = reply
        settings.page = .gestures
        old?([app])
        settings.page = .general
        settings.chooseCustomSource(.folder)
        let closing = reply
        host.close()
        perform(makeMenu(), "设置…")
        await eventually("reopened settings accepts a fresh choice") { settings.window?.isKeyWindow == true }
        settings.chooseCustomSource(.folder)
        old?([app])
        closing?([empty])
        check(settings.isChoosingCustomSource && settings.customSources.isEmpty,
              "late callbacks after switching pages and closing cannot consume a new selection")
        reply?([folder, empty, folder])
        reply?([app])
        await eventually("multi-select expands once, deduplicates, and accepts empty folders") {
            settings.customExpanded && settings.customSources.count == 2 && !settings.scanning &&
            settings.customIssues.isEmpty && custom().isEmpty
        }
        try files.copyItem(at: fixture, to: app)
        await eventually("folder monitor discovers an added application") { custom().count == 1 }
        settings.chooseCustomSource(.app)
        reply?([app, app])
        await eventually("explicit and folder sources share one launchable entry") {
            settings.customSources.contains(direct) && !settings.scanning && custom().count == 1
        }
        settings.removeCustomItem(directory)
        await eventually("removing the folder retains the explicit app") {
            !settings.scanning && !settings.customSources.contains(directory) && custom().count == 1
        }
        try files.moveItem(at: app, to: root.appendingPathComponent("Moved.app"))
        await eventually("missing app only has a warning in settings") {
            settings.customIssues[direct.id] != nil && custom().isEmpty
        }
        try files.moveItem(at: root.appendingPathComponent("Moved.app"), to: app)
        await eventually("restoring a direct app reattaches the monitor") {
            settings.customIssues.isEmpty && custom().count == 1
        }
        settings.chooseCustomSource(.folder)
        reply?([folder])
        await eventually("adding the folder again") { settings.customSources.contains(directory) && !settings.scanning }
        settings.removeCustomItem(direct)
        await eventually("removing the app leaves the folder source intact") {
            !settings.scanning && !settings.customSources.contains(direct) && custom().count == 1
        }
        try files.moveItem(at: folder, to: offline)
        await eventually("unavailable folder keeps its configuration") {
            settings.customIssues[directory.id] != nil && settings.customSources.contains(directory) && custom().isEmpty
        }
        try files.moveItem(at: offline, to: folder)
        await eventually("folder return restores the application") { settings.customIssues.isEmpty && custom().count == 1 }
        guard let entry = custom().first else { return }
        check(!ApplicationActions.canUninstall(entry), "custom app cannot be uninstalled")
        setVisible(true)
        await delay(400)
        try files.moveItem(at: folder, to: offline)
        surface?.deck.onPress?(entry)
        await eventually("stale icon shows an inline message without closing the panel") {
            surface?.noticeKind == .warning && surface?.noticeText?.contains("暂时不可用") == true && panel?.isVisible == true
        }
        await eventually("stale icon disappears on refresh") { custom().isEmpty }
        try files.moveItem(at: offline, to: folder)
        await eventually("custom entry returns to grid") { custom().count == 1 }
        surface?.deck.onPress?(entry)
        await eventually("Launch Services opened only the test bundle") {
            panel == nil && files.fileExists(atPath: folder.appendingPathComponent("probe-started").path)
        }
        perform(makeMenu(), "设置…")
        await eventually("reopened settings starts collapsed") {
            settings.window?.isKeyWindow == true && !settings.customExpanded
        }
        settings.customExpanded = true
        settings.scan()
        for source in settings.customSources { settings.removeCustomItem(source) }
        await eventually("edits during a scan cannot bring removed applications back") {
            !settings.scanning && settings.customSources.isEmpty && settings.customIssues.isEmpty && custom().isEmpty
        }
        check(files.fileExists(atPath: app.path), "removal leaves the bundle on disk")
        settings.window?.close()
    }

    private func verifySettings() async {
        // Drive the real AppKit windows without changing macOS preferences.
        let savedSystem = settings.readSystem
        let savedMonitor = settings.readMonitor
        let conflict = GestureDetection(pinch: true, spread: true)
        let clear = GestureDetection(pinch: false, spread: true)
        let menu = makeMenu()
        check(menu.item(withTitle: "设置…") != nil && !menu.items.contains { $0.title.contains("捏合") },
              "shared menu keeps Settings and has no pinch controls")
        settings.readMonitor = { ([.four, .five], true) }
        settings.readSystem = { conflict }
        settings.refresh()
        check(settings.needsBanner, "connected and both pinch gestures enabled")
        settings.readMonitor = { ([.four], true) }
        settings.refresh()
        check(settings.needsBanner, "four fingers alone still warn about a system conflict")
        settings.readMonitor = { ([.five], true) }
        settings.refresh()
        check(!settings.needsBanner && !settings.showGuide, "five fingers alone never trigger a four-finger warning")
        settings.readMonitor = { ([.five], false) }
        settings.refresh()
        check(settings.needsConnection && !settings.needsBanner, "five fingers alone can retry connection")
        settings.readMonitor = { ([.four, .five], false) }
        settings.refresh()
        check(settings.needsConnection && !settings.needsBanner, "disconnected monitor stays quiet")
        settings.readMonitor = { ([], false) }
        settings.refresh()
        check(!settings.needsConnection && !settings.needsBanner, "disabled monitor needs no reconnect or warning")
        settings.readMonitor = { ([.four, .five], true) }
        settings.readSystem = { GestureDetection(pinch: nil, spread: true) }
        settings.refresh()
        check(!settings.needsBanner, "missing system flags stay quiet")
        settings.readSystem = { conflict }
        setVisible(true)
        await delay(700)
        guard let ui = surface, let first = ui.gestureBanner else { check(false, "banner missing"); return }
        let geo = ui.deck.geo
        let grid = (0..<35).map(geo.tile)
        let original = first.frame
        let editor = ui.field.currentEditor()
        let left = geo.search.maxX + 32
        let right = ui.bounds.maxX - 16
        func aligned(_ frame: CGRect) -> Bool {
            frame.minX == left && frame.maxX <= right && frame.midY == geo.search.midY
        }
        check(aligned(original), "gesture reminder aligns 32 points to the right of search")
        let latest = CollectionStore.ResizeFailure.noSpace.rawValue
        var longWidth: CGFloat = 0
        let examples: [(String, NoticeKind)] = [
            ("已保存当前布局，原始记录已保留。", .success), ("该分组中的应用均已运行。", .info),
            (String(repeating: "无法打开应用，请稍后重试。", count: 12), .error), (latest, .warning)
        ]
        for (message, kind) in examples {
            ui.showNotice(message, kind: kind)
            let notices = ui.subviews.compactMap { $0 as? PanelNotice }
            guard notices.count == 1, let notice = notices.first else { check(false, "expected one notice"); return }
            check(notice.message == message && notice.kind == kind && first.isHidden && aligned(notice.frame) &&
                  notice.frame.maxY <= grid[0].minY && ui.bounds.contains(notice.frame),
                  "latest notice replaces the reminder without covering search or icons")
            check(notice.hitTest(CGPoint(x: notice.frame.midX, y: notice.frame.midY)) == nil,
                  "notice does not consume pointer events")
            check(editor != nil && ui.field.currentEditor() === editor, "notice preserves search focus")
            if kind == .error {
                longWidth = notice.frame.width
                await delay(500)
            } else if kind == .warning && right - left >= 400 {
                check(notice.frame.height == 36 && notice.frame.width < longWidth,
                      "large group warning fits a shorter single-line notice")
            }
        }
        await delay(2750)
        check(ui.noticeText == latest && ui.noticeKind == .warning && first.isHidden,
              "expired notice cannot clear its replacement")
        await delay(600)
        check(ui.noticeText == nil && ui.gestureBanner === first && !first.isHidden && first.frame == original &&
              (0..<35).map(ui.deck.geo.tile) == grid, "notice expiry restores the same reminder without moving tiles")
        check(first.subviews.compactMap { $0 as? NSButton }.count == 2, "only guide and close actions are available")
        first.guideButton.performClick(nil)
        await delay(700)
        guard let window = settings.window else { check(false, "settings did not open"); return }
        check(panel == nil && surface == nil && window.isKeyWindow && window.isOnActiveSpace,
              "settings receive focus on the active space after the panel retires")
        check(settings.page == .gestures && settings.showGuide, "guide takes user to gestures")
        settings.readSystem = { clear }
        settings.refresh()
        check(!settings.showGuide && !settings.needsBanner, "resolving pinch collapses guide even when spread remains on")
        let hotKey = settings.hotKey
        let previous = hotKey.active
        check(previous == .doubleOption, "double Option is the default launcher shortcut")
        func input(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: code)!
            window.sendEvent(event)
        }
        hotKey.begin()
        input(40)
        check(hotKey.recording && hotKey.message != nil, "reject a single letter in the recorder")
        input(53)
        check(!hotKey.recording && hotKey.active == previous && window.isKeyWindow, "Esc only cancels recording")
        hotKey.begin()
        input(40, [.control, .option, .shift, .command])
        guard case .chord(let custom) = hotKey.active else { check(false, "register a custom key"); return }
        check(!hotKey.recording && custom.code == 40, "record and register a custom key")
        handleHotKey(LauncherChord.fallback.id)
        check(window.isKeyWindow && panel == nil, "ignore a retired hotkey event")
        hotKey.begin()
        handleHotKey(custom.id)
        check(!hotKey.recording && panel == nil, "the active hotkey cancels recording without opening the panel")
        hotKey.reset()
        check(hotKey.active == .doubleOption, "reset restores double Option")
        handleHotKey(custom.id)
        check(panel == nil, "the previous combination is inactive after reset")
        hotKey.begin()
        settings.page = .general
        check(!hotKey.recording, "leaving the page cancels recording")
        for _ in 0..<60 where settings.loginItem.status == nil || settings.loginItem.busy { await delay(50) }
        check(settings.loginItem.status != nil && !settings.loginItem.busy, "login status refreshed on General")
        perform(makeMenu(), "设置…")
        check(settings.window === window && settings.page == .general, "menu reuses settings window")
        check(settings.visiblePages == [.general, .gestures, .support, .about] &&
              SettingsWindow.Page.allCases.allSatisfy {
                  NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) != nil
              }, "default sidebar contains four pages and all sidebar icons exist")
        settings.page = .support
        await delay(150)
        perform(makeMenu(), "设置…")
        check(settings.window === window && window.isKeyWindow && settings.page == .support && panel == nil,
              "reopening settings keeps feedback and support in the same window")
        window.performClose(nil)
        await delay(250)
        check(settings.window == nil && panel == nil, "closing settings does not open launcher")
        setVisible(true)
        await delay(600)
        check(surface?.gestureBanner == nil && panel?.isKeyWindow == true, "launcher opens normally with spread only")
        perform(makeMenu(), "设置…")
        await delay(450)
        check(settings.window?.isKeyWindow == true && panel == nil && settings.page == .general,
              "menu opens a new settings window on General")
        settings.page = .gestures
        settings.readSystem = { conflict }
        settings.refresh()
        check(settings.conflict && !settings.showGuide, "a conflict shows a collapsed guide by default")
        settings.showGuide = true
        settings.readSystem = { GestureDetection(pinch: nil, spread: true) }
        settings.refresh()
        check(!settings.conflict && !settings.showGuide, "unknown pinch status removes the whole guide")
        settings.hotKey.begin()
        settings.window?.close()
        check(!settings.hotKey.recording, "closing settings cancels recording")

        settings.readSystem = { conflict }
        setVisible(true)
        await delay(500)
        guard let banner = surface?.gestureBanner else { check(false, "new conflict not detected"); return }
        banner.dismissButton.performClick(nil)
        check(surface?.gestureBanner == nil && settings.conflict && !settings.needsBanner,
              "closing a reminder keeps the conflict diagnosis")
        setVisible(false)
        await delay(450)
        var reads = 0
        settings.readSystem = { reads += 1; return conflict }
        setVisible(true)
        await delay(500)
        check(reads > 0 && settings.conflict && surface?.gestureBanner == nil,
              "reopening checks the system even after dismissal for this run")
        check((0..<35).allSatisfy { surface?.deck.geo.tile($0) == grid[$0] },
              "all 35 tiles keep their frames after reopening without a reminder")
        setVisible(false)
        await delay(450)
        let freshSettings = SettingsWindow()
        freshSettings.readMonitor = { ([.four, .five], true) }
        freshSettings.readSystem = { conflict }
        freshSettings.refresh()
        check(freshSettings.needsBanner, "a fresh session warns about an existing conflict")
        settings.readMonitor = savedMonitor
        settings.readSystem = savedSystem
        settings.refresh()
        await verifyIconVisibility()
        log("Settings checks finished")
    }

    private func verifyIconVisibility() async {
        let initial = settings.visibleIcons
        perform(makeMenu(), "设置…")
        check(settings.page == .general, "icon preferences are available on General")
        await delay(350)
        guard let window = settings.window else { check(false, "icon settings missing"); return }
        func verify(_ icons: Set<LauncherIcon>, _ message: String) {
            let policy: NSApplication.ActivationPolicy = icons.contains(.dock) ? .regular : .accessory
            check(settings.visibleIcons == icons && settings.failedIcons.isEmpty &&
                  NSApp.activationPolicy() == policy && (status?.button != nil) == icons.contains(.menuBar) &&
                  window.isVisible && window.isKeyWindow && panel == nil, message)
        }
        verify(initial, "startup applies icon preferences")
        settings.setIcon(.dock, visible: true, persist: false)
        settings.setIcon(.menuBar, visible: true, persist: false)
        await delay(400)
        verify([.dock, .menuBar], "both icons can be enabled together")
        let item = status
        settings.setIcon(.menuBar, visible: true, persist: false)
        check(item != nil && status === item, "repeating enable keeps a single menu bar item")
        settings.setIcon(.dock, visible: false, persist: false)
        await delay(450)
        verify([.menuBar], "hiding Dock keeps menu bar and settings focus")
        settings.setIcon(.dock, visible: true, persist: false)
        settings.setIcon(.menuBar, visible: false, persist: false)
        await delay(450)
        verify([.dock], "showing only Dock keeps settings focus")
        settings.setIcon(.dock, visible: false, persist: false)
        await delay(450)
        verify([], "both icons can be hidden without losing settings")
        window.close()
        await delay(200)
        check(applicationShouldHandleReopen(NSApp, hasVisibleWindows: false), "manual reopen with both icons hidden")
        await delay(500)
        check(panel?.isKeyWindow == true && surface?.field.currentEditor() != nil,
              "launcher remains reachable with both icons hidden")
        perform(makeMenu(), "设置…")
        await delay(350)
        check(settings.window?.isKeyWindow == true && panel == nil, "launcher can restore settings with no icons")
        settings.restoreIcons()
        await delay(450)
        check(settings.visibleIcons == initial && settings.window?.isKeyWindow == true,
              "restoring preferences does not hide settings")
        settings.window?.close()
        await delay(200)
    }

    private final class RecoveryDefaults: UserDefaults {
        var state: [String: Data] = [LayoutStorage.key: Data([0xff])]
        override func object(forKey key: String) -> Any? { state[key] }
        override func data(forKey key: String) -> Data? { state[key] }
        override func set(_ value: Any?, forKey key: String) { state[key] = value as? Data }
    }

    func recoveryFixture() -> CollectionStore {
        CollectionStore(defaults: RecoveryDefaults())
    }

    private func verifyRecovery() async {
        let label = "保存当前临时布局…"
        func prompt() -> PanelConfirmation {
            let menu = makeMenu()
            let index = menu.indexOfItem(withTitle: label)
            check(index >= 0 && menu.items[index].isEnabled, "recovery enabled")
            menu.performActionForItem(at: index)
            check(surface?.confirmation != nil, "recovery confirmation in launcher")
            return surface!.confirmation!
        }
        check(surface?.noticeKind == .warning && surface?.noticeText == LayoutStorage.Recovery.empty.message,
              "temporary layout warning")
        let old = prompt()
        press(36)
        check(surface?.confirmation == nil && makeMenu().item(withTitle: label) != nil, "Return cancels recovery")
        _ = prompt()
        press(53)
        check(surface?.confirmation == nil, "Esc cancels recovery")
        let closing = prompt()
        setVisible(false)
        await delay(500)
        check(panel == nil, "dismiss cancels recovery")
        setVisible(true)
        await delay(500)
        let active = prompt()
        old.confirmButton.performClick(nil)
        closing.confirmButton.performClick(nil)
        check(surface?.confirmation === active, "stale buttons do not act on a new panel")
        active.confirmButton.performClick(nil)
        active.confirmButton.performClick(nil)
        check(surface?.confirmation == nil && makeMenu().item(withTitle: label) == nil && surface?.noticeKind == .success,
              "one explicit recovery with success feedback")
        setVisible(false)
        await delay(500)
        setVisible(true)
        await delay(500)
        check(surface?.noticeText == nil && makeMenu().item(withTitle: label) == nil, "saved state after reopen")
    }

    func verifyStartup() {
        Task { @MainActor in
            @MainActor func checkSharedMenu() {
                let items = makeMenu().items
                check(items.first?.title == "设置…" && !items.contains {
                    $0.title.hasPrefix("打开 OldPad") || $0.title.hasPrefix("收起 OldPad")
                }, "shared menu starts with Settings and omits the launcher toggle")
            }
            await delay(600)
            if CommandLine.arguments.contains("--expect-silent") {
                check(panel == nil && surface == nil, "silent startup creates no panel")
                checkSharedMenu()
                check(applicationShouldHandleReopen(NSApp, hasVisibleWindows: false), "manual reopen accepted")
                await delay(400)
            }
            check(panel?.isKeyWindow == true && surface?.field.currentEditor() != nil, "manual open focuses search")
            checkSharedMenu()
            setVisible(false)
            await delay(400)
            check(panel == nil && surface == nil, "dismissal after startup")
            log("Startup checks finished")
            NSApp.terminate(nil)
        }
    }

    // With a named effect this is a live, manually dismissible preview.
    // Without one it runs only the deterministic egg checks.
    private func verifyEggs() async {
        let args = CommandLine.arguments
        if args.contains("--kitten") || args.contains("--nap") || args.contains("--moon") {
            let kind: IconEgg? = args.contains("--kitten") ? .kitten : (args.contains("--nap") ? .nap : nil)
            let defaults = UserDefaults.standard
            eggPreview = EggPreview(icon: kind, moon: args.contains("--moon"),
                                    row: args.contains("-EggRow") ? defaults.integer(forKey: "EggRow") : nil,
                                    column: args.contains("-EggColumn") ? defaults.integer(forKey: "EggColumn") : nil)
            setVisible(true)
            await delay(1100)
            guard let ui = surface else { return }
            if let slot = ui.eggs.shownSlot {
                log("Preview row \(slot / ui.deck.geo.columns + 1), column \(slot % ui.deck.geo.columns + 1)")
            } else if kind != nil && ui.query.isEmpty {
                log("No eligible app at this position. Choose a visible app on the opening page.")
            }
            capture("egg-preview")
            log("Preview ready. Press Escape to close.")
            while panel != nil { await delay(120) }
            return
        }

        @MainActor func show(_ preview: EggPreview) async -> Surface {
            eggPreview = preview
            setVisible(true)
            await delay(800)
            check(surface != nil && panel?.isKeyWindow == true, "egg test panel opened and focused")
            let ui = surface!
            if preview.icon != nil {
                check(ui.eggs.decoration?.superlayer === ui.content.layer, "icon decoration belongs to this panel")
            }
            return ui
        }
        let peek = EggPreview(icon: .kitten, moon: true, row: 1, column: 2)
        let nap = EggPreview(icon: .nap, moon: false, row: 2)
        let cat = await show(peek)
        check(cat.moonVisible && cat.eggs.shownSlot == 1, "kitten and moon on a chosen cell")
        capture("eggs-kitten-moon")
        guard let window = panel, let layer = cat.eggs.decoration else { exit(1) }
        let center = cat.deck.geo.center(1)
        let location = cat.convert(center, to: nil)
        let motion = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
        window.sendEvent(motion)
        check(cat.hitTest(center) === cat.deck && cat.eggs.decoration === layer,
              "decoration passes input through and stays on pointer approach")
        let t = ProcessInfo.processInfo.systemUptime
        cat.deck.scroll(dx: -1, dy: 0, phase: .began, time: t)
        check(layer.superlayer != nil, "sub-threshold movement leaves the decoration")
        cat.deck.scroll(dx: -25, dy: 0, phase: .changed, time: t + 0.02)
        check(layer.superlayer == nil && cat.eggs.decoration == nil, "removed before swipe settles")
        cat.deck.scroll(dx: 0, dy: 0, phase: .cancelled, time: t + 0.04)
        await delay(400)
        check(cat.eggs.decoration == nil && cat.moonVisible, "cancelled swipe does not roll again")
        press(121)
        await delay(380)
        check(cat.deck.page == 1 && cat.moonVisible, "moon survives keyboard navigation")
        capture("eggs-moon-next")
        press(116)
        await delay(350)
        setVisible(false)
        await delay(250)

        let sleepy = await show(nap)
        check(!sleepy.moonVisible && (7..<14).contains(sleepy.eggs.shownSlot ?? -1), "nap on specified row")
        capture("eggs-nap")
        panel?.acceptsMouseMovedEvents = false
        let start = clock()
        await delay(5000)
        log(String(format: "Nap, 5s process CPU time: %.3fs", Double(clock() - start) / Double(CLOCKS_PER_SEC)))
        check(sleepy.eggs.decoration != nil && panel?.hasRefreshRequest == false,
              "nap stays visible without holding a high refresh request")
        sleepy.refresh(catalog)
        await delay(250)
        check(sleepy.eggs.decoration == nil, "layout refresh ends the effect without replay")
        setVisible(false)
        await delay(250)

        let find = await show(EggPreview(icon: .kitten, moon: true))
        find.field.stringValue = "a"
        find.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: find.field))
        check(!find.moonVisible && find.eggs.decoration == nil, "search removes icon effect and lunar navigation")
        press(53)
        check(find.moonVisible && find.eggs.decoration == nil, "return from search restores only moon phases")
        setVisible(false)
        await delay(250)

        eggPreview = peek
        setVisible(true)
        surface?.deck.go(1)
        await delay(650)
        check(surface?.deck.page == 1 && surface?.moonVisible == true && surface?.eggs.decoration == nil,
              "early change of page cancels the opening draw")
        surface?.deck.go(0)
        setVisible(false)
        await delay(250)

        let covered = await show(peek)
        let folder = AppFolder(id: UUID(), title: "QA", apps: Array((covered.catalog ?? []).prefix(2)))
        covered.deck.onOpenFolder?(folder)
        check(covered.folderPanel != nil && covered.eggs.decoration == nil,
              "opening a folder removes the icon decoration")
        setVisible(false)
        await delay(250)

        let last = await show(EggPreview(icon: .nap, moon: true))
        let retiring = { [weak layer = last.eggs.decoration] in layer }
        press(53)
        check(last.eggs.decoration == nil && retiring()?.superlayer == nil, "dismissal detaches animation immediately")
        await delay(400)
        check(retiring() == nil && surface == nil && panel == nil, "released decoration after Escape")
        log("Egg checks finished")
    }

    // Exercise the live window and keyboard route with a private clock suite.
    // Unlike --eggs the previews below go through the production date resolver.
    private func verifyFestivals() async {
        let calendar = Calendar(identifier: .gregorian)
        func missing(_ description: String) -> Never {
            log("FAIL \(description) (active=\(NSApp.isActive), hidden=\(NSApp.isHidden), " +
                "launcher=\(panel?.isVisible == true), settings=\(settings.window?.isVisible == true))")
            exit(1)
        }
        func date(_ month: Int, _ day: Int, _ hour: Int = 20) -> Date {
            calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
        }
        @MainActor func enter(_ string: String, in ui: Surface) {
            ui.field.stringValue = string
            ui.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: ui.field))
        }
        @MainActor func timeField(in view: NSView) -> NSDatePicker? {
            if let picker = view as? NSDatePicker, picker.datePickerElements == .hourMinuteSecond { return picker }
            for child in view.subviews {
                if let picker = timeField(in: child) { return picker }
            }
            return nil
        }
        @MainActor func choose(_ day: Date, expecting festival: Festival?) async -> Surface {
            guard let ui = surface else { missing("Missing panel before command") }
            enter("#oldpad-time", in: ui)
            press(36)
            await delay(180)
            check(panel == nil && settings.window?.isKeyWindow == true && settings.page == .eggDebug,
                  "Return retires the panel and opens the debug settings")
            if festival == .springFestival {
                guard let content = settings.window?.contentView, let picker = timeField(in: content) else {
                    missing("Missing time picker")
                }
                picker.dateValue = day.addingTimeInterval(37)
                check(picker.sendAction(picker.action, to: picker.target) &&
                      settings.draftDate == day.addingTimeInterval(37), "native picker submits seconds")
                picker.dateValue = day
                _ = picker.sendAction(picker.action, to: picker.target)
            } else {
                settings.draftDate = day
            }
            check(settings.selectedFestival == festival, "date picker resolves \(festival?.name ?? "ordinary day")")
            settings.setEggTime(settings.draftDate)
            check(settings.lockedDate == day && FestivalClock.locked(in: settings.eggDefaults) == day,
                  "clock persists before the next opening")
            setVisible(true)
            if festival == .springFestival, let opening = surface {
                enter("app", in: opening)
                await delay(350)
                check(opening.eggs.sky?.layer.isHidden == true && opening.eggs.header?.isHidden == true,
                      "search before opening completes suppresses the initial sky and lanterns")
                press(53)
            }
            await delay(640)
            guard let next = surface else { missing("Missing panel after locking \(festival?.name ?? "ordinary day")") }
            check(settings.window == nil && panel?.isKeyWindow == true && next.eggs.festival == festival,
                  "reopening uses the locked date and keyboard focus")
            check(next.deck.pageCount >= 2, "multipage fixture")
            return next
        }
        @MainActor func checkSearchAndFolder(_ ui: Surface, marker: Festival?) async {
            let header = ui.eggs.header
            let sky = ui.eggs.sky
            let page = ui.deck.page
            let count = ui.deck.count
            enter(" app ", in: ui)
            check(ui.query == "app" && ui.festivalMarker == nil &&
                  header?.isHidden != false && sky?.layer.isHidden != false, "padded search hides effects")
            for spaces in [" ", " \u{3000} "] {
                enter(spaces, in: ui)
                check(ui.field.stringValue == spaces && ui.query.isEmpty && ui.deck.count == count &&
                      ui.deck.page == page && ui.festivalMarker == marker && ui.eggs.decoration == nil &&
                      header?.isHidden != true && sky?.layer.isHidden != true,
                      "whitespace restores the grid and persistent effects without replaying icons")
            }
            enter("app", in: ui)
            check(!ui.query.isEmpty && ui.festivalMarker == nil && ui.eggs.decorationCount == 0 &&
                  header?.isHidden != false && sky?.layer.isHidden != false, "search excludes every effect")
            press(53)
            await delay(100)
            check(ui.query.isEmpty && ui.deck.page == page && ui.festivalMarker == marker &&
                  header?.isHidden != true && sky?.layer.isHidden != true && ui.eggs.decorationCount == 0,
                  "Escape restores only persistent ornaments and keeps the page")
            let folder = AppFolder(id: UUID(), title: "QA", apps: Array((ui.catalog ?? []).prefix(2)))
            ui.deck.onOpenFolder?(folder)
            check(ui.folderPanel != nil && ui.festivalMarker == nil &&
                  header?.isHidden != false && sky?.layer.isHidden != false, "folder has no effects")
            press(53)
            await delay(280)
            check(ui.folderPanel == nil && ui.festivalMarker == marker && ui.eggs.header === header &&
                  ui.eggs.sky === sky && header?.isHidden != true && sky?.layer.isHidden != true,
                  "folder exit restores the same layers")
        }
        settings.readSystem = { GestureDetection(pinch: false, spread: false) }
        settings.readMonitor = { ([], true) }
        setVisible(true)
        await delay(720)
        guard let first = surface else { missing("Missing first window") }
        check(!settings.visiblePages.contains(.eggDebug) && first.eggs.festival == nil, "hidden at startup")
        enter("#oldpad-tim", in: first)
        check(first.query == "#oldpad-tim" && settings.window == nil, "partial command stays a normal search")
        press(53)
        let spring = await choose(date(2, 6), expecting: .springFestival)
        guard let header = spring.eggs.header, let sky = spring.eggs.sky else { missing("Missing Spring art") }
        check(header.superlayer === spring.content.layer && sky.layer.superlayer === spring.content.layer &&
              !header.isHidden && !sky.layer.isHidden && spring.festivalMarker == nil && !spring.moonVisible,
              "theme is exclusive and layered on the main page")
        capture("festival-spring")
        let grid = spring.deck.geo
        let savedFrames = (0..<35).map(grid.tile)
        spring.setGestureBanner(visible: true)
        if let notice = spring.eggObstruction, header.frame.intersects(notice) {
            check(header.isHidden && !sky.layer.isHidden, "header yields to gesture notice")
        }
        spring.setGestureBanner(visible: false)
        check(!header.isHidden && savedFrames == (0..<35).map(spring.deck.geo.tile), "header returns without reflow")
        let drag = CACurrentMediaTime()
        spring.deck.scroll(dx: 0, dy: 0, phase: .began, time: drag)
        spring.deck.scroll(dx: -spring.deck.bounds.width / 2, dy: 0, phase: .changed, time: drag + 0.1)
        await delay(140)
        check(abs(spring.deck.qaVisiblePosition - 0.5) < 0.01 &&
              header.presentation()?.isHidden == false && sky.layer.presentation()?.isHidden == false &&
              header.presentation()?.position == header.position, "half swipe leaves the header and sky in place")
        log("Spring midpoint Metal=\(spring.deck.metalActive)")
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled {
            let layers = sky.layer.sublayers ?? []
            check(layers.contains { ($0 as? CAEmitterLayer)?.emitterCells?.isEmpty == false },
                  "snow emitter active during paging")
            let sparks = layers.flatMap { $0.sublayers ?? [] }.filter {
                ($0.presentation()?.opacity ?? 0) > 0.01 && $0.animation(forKey: "flight") != nil
            }
            check(!sparks.isEmpty, "live fireworks still playing mid-swipe after early search")
        }
        spring.deck.scroll(dx: 0, dy: 0, phase: .cancelled, time: drag + 0.25)
        await delay(420)
        check(spring.deck.page == 0 && spring.eggs.sky === sky, "cancelled spring swipe preserves sky")
        press(121)
        await delay(340)
        check(spring.deck.page == 1 && spring.eggs.sky === sky && spring.eggs.header === header,
              "paging keeps fireworks and lanterns")
        await checkSearchAndFolder(spring, marker: nil)
        spring.deck.go(0)
        await delay(300)
        let newYear = await choose(date(1, 1), expecting: .newYear)
        check(sky.layer.superlayer == nil && header.superlayer == nil, "previous ornaments were released")
        guard let burst = newYear.eggs.sky?.layer else { missing("Missing fireworks") }
        enter("app", in: newYear)
        await delay(4100)
        press(53)
        check(newYear.query.isEmpty && burst.superlayer == nil, "expired fireworks do not restart after search")

        let valentine = await choose(date(2, 14), expecting: .valentine)
        check(valentine.festivalMarker == .valentine, "marker visible at opening")
        let start = ProcessInfo.processInfo.systemUptime
        valentine.deck.scroll(dx: -2, dy: 0, phase: .began, time: start)
        valentine.deck.scroll(dx: -30, dy: 0, phase: .changed, time: start + 0.03)
        valentine.deck.scroll(dx: 0, dy: 0, phase: .cancelled, time: start + 0.06)
        await delay(380)
        check(valentine.deck.page == 0 && valentine.festivalMarker == .valentine, "cancelled swipe keeps marker")
        press(121)
        await delay(350)
        check(valentine.deck.page == 1 && valentine.festivalMarker == .valentine, "keyboard paging keeps marker")
        await checkSearchAndFolder(valentine, marker: .valentine)
        valentine.deck.go(0)
        await delay(300)
        let boat = await choose(date(6, 9), expecting: .dragonBoat)
        check(boat.eggs.header != nil && boat.festivalMarker == .dragonBoat, "boat and zongzi")
        capture("festival-boat")
        let moon = await choose(date(9, 15), expecting: .midAutumn)
        check(moon.eggs.header != nil && moon.festivalMarker == .midAutumn && !moon.moonVisible, "moon cake wins")
        capture("festival-midautumn")
        let halloween = await choose(date(10, 31, 23), expecting: .halloween)
        check((2...3).contains(halloween.eggs.decorationCount), "first opening gets pumpkins")
        await delay(2100)
        check(halloween.eggs.decoration == nil, "automatic pumpkin restoration")
        let again = await choose(date(10, 31, 23), expecting: .halloween)
        check(again.eggs.decoration != nil, "re-lock resets simulated first use")
        again.deck.go(1)
        check(again.eggs.decoration == nil, "pumpkins stop before pages move")
        again.deck.go(0)
        await delay(310)
        let christmas = await choose(date(12, 25), expecting: .christmas)
        check(christmas.festivalMarker == .christmas && christmas.eggs.decorationCount > 0 &&
              christmas.eggs.sky != nil, "hats, snow and tree present")
        capture("festival-christmas")
        christmas.deck.go(1)
        check(christmas.eggs.decoration == nil && christmas.festivalMarker == .christmas &&
              christmas.eggs.sky?.layer.isHidden == false, "only hats disappear on page turn")
        await delay(330)
        await checkSearchAndFolder(christmas, marker: .christmas)
        christmas.confirm(icon: NSImage(size: .init(width: 16, height: 16)), title: "QA",
                          detail: "QA", action: "QA", destructive: false) { _ in }
        check(christmas.confirmation != nil && christmas.eggs.sky?.layer.isHidden == true, "prompt hides effects")
        setVisible(false)
        check(christmas.confirmation == nil && christmas.eggs.sky?.layer.isHidden == true &&
              christmas.festivalMarker == nil, "closing prompt cannot restore effects during fade-out")
        setVisible(true)
        await delay(310)
        check(surface === christmas && christmas.eggs.sky?.layer.isHidden == false &&
              christmas.festivalMarker == .christmas && christmas.eggs.decoration == nil,
              "reversed close restores persistent decorations only")
        christmas.deck.go(0)
        await delay(310)
        for (festival, day) in [(Festival.women, date(3, 8)), (.fools, date(4, 1)), (.children, date(6, 1)),
                                (.mothers, date(5, 9)), (.fathers, date(6, 20))] {
            let ui = await choose(day, expecting: festival)
            check(ui.festivalMarker == festival && !ui.moonVisible, "\(festival.name) marker")
        }
        let moonDay = (1...28).map { date(3, $0) }.first { EggSchedule.isMoonNight($0) && Festival.active(at: $0) == nil }!
        let ordinary = await choose(moonDay, expecting: nil)
        check(ordinary.moonVisible, "ordinary moon follows the locked date")
        ordinary.onSettings?()
        await delay(220)
        check(settings.visiblePages.contains(.eggDebug) && settings.page == .general,
              "ordinary settings exposes clock only while locked")
        settings.page = .eggDebug
        settings.setEggTime(nil)
        check(FestivalClock.locked(in: settings.eggDefaults) == nil, "Clear removes lock")
        setVisible(true)
        await delay(510)
        surface?.onSettings?()
        await delay(150)
        check(settings.window?.isKeyWindow == true && !settings.visiblePages.contains(.eggDebug),
              "Clear hides debug entry on next settings opening")
        settings.window?.close()
        log("Festival checks finished")
    }

    func runIntegrationTests(_ icons: IconBank) {
        Task { @MainActor in
            let mode = WindowTestMode.selected
            log("pid \(getpid()), shortcut \(shortcut), gesture registration \(gestureReady)")
            for _ in 0..<100 where catalog == nil { await delay(50) }

            @MainActor func openPanel() async {
                sample("before opening")
                setVisible(true)
                await delay(1200)
            }
            @MainActor func closePanel(_ label: String, delayMS: UInt64 = 550) async {
                setVisible(false)
                await delay(delayMS)
                check(panel == nil && surface == nil, "\(label) dismissed")
            }
            switch mode {
            case .festivals:
                await verifyFestivals()
            case .eggs:
                await verifyEggs()
            case .startup:
                preconditionFailure("Startup checks run in applicationDidFinishLaunching")
            case .fullscreenMenu, .desktopMenu:
                do { try await verifySettingsMenu(fullScreen: mode == .fullscreenMenu) }
                catch { check(false, "settings menu fixture failed: \(error)") }
            case .installScan:
                do { try await verifyAutomaticInstall() }
                catch { check(false, "automatic install fixture failed: \(error)") }
            case .customApps:
                do { try await verifyCustomApps() }
                catch { check(false, "custom app fixture failed: \(error)") }
                log("Custom app checks finished")
            case .settings:
                await verifySettings()
            case .groupLaunch:
                await openPanel()
                await verifyGroupLaunch()
                await closePanel("group launch panel")
                log("Group launch checks finished")
            case .menuCover:
                await openPanel()
                await verifyMenuCover()
                log("Menu cover checks finished")
            case .panelRefresh:
                await openPanel()
                await verifyPanelRefresh()
                await delay(3500)
                sample("after refresh test, panel dismissed")
                log("Panel refresh checks finished")
            case .recovery:
                await openPanel()
                await verifyRecovery()
                await closePanel("recovery")
                log("Recovery checks finished")
            case .prompts:
                await openPanel()
                await verifyPrompts()
                await closePanel("prompt panel")
                log("Prompt checks finished")
            case .hiddenApps:
                await openPanel()
                await verifyHiddenApps()
                await closePanel("hidden app checks")
                log("Hidden app checks finished")
            case .appActions:
                await openPanel()
                await verifyAppActions()
                await closePanel("app action checks", delayMS: 650)
                log("App action checks finished")
            case .dockPaging:
                await openPanel()
                await verifyDockPaging()
                await closePanel("Dock paging")
                log("Dock paging checks finished")
            case .folders, .folderMotion:
                await openPanel()
                await verifyFolders()
                await closePanel("folder panel and launcher", delayMS: 650)
                log("Folder checks finished")
            case .gestures:
                await openPanel()
                await verifyDeck(gesturesOnly: true)
                await closePanel("gesture checks")
                log("Gesture checks finished")
            case .paging:
                await openPanel()
                if let deck = surface?.deck {
                    await PagingBenchmark().run(on: deck)
                    verifyBitmaps("icons after swiping")
                    sample("after swiping")
                    await delay(2600)
                    sample("panel still open after settling")
                } else { check(false, "window unavailable") }
                setVisible(false)
                await delay(5000)
                sample("after paging, 5s hidden")
            case .stress:
                check(catalog?.isEmpty == false, "app list available for stress test")
                await exerciseGrid(icons)
            case .idle, .memory:
                await openPanel()
                check(surface != nil && panel != nil, "profile panel opened")
                let lifetime = PanelLifetime(self)
                sample("first grid")
                await closePanel("profile panel")
                sample("after dismissal")
                if mode == .memory {
                    await profileHidden(seconds: 5)
                    log(lifetime.report)
                    let start = CACurrentMediaTime()
                    toggle()
                    await waitForFirstPage(from: start)
                    await closePanel("reopened panel")
                    sample("after reopening and dismissal")
                }
                await profileHidden(seconds: 30)
            case .all:
                await openPanel()
                await verifyDeck()
                await delay(600)
                check(panel == nil && surface == nil, "Escape dismissed")
                sample("after dismissal")
                toggle()
                await delay(650)
                check(panel?.isKeyWindow == true && surface?.deck.page == 0, "reopened, page restored")
                verifyBitmaps("reopened icons")
                setVisible(false)
                await delay(50)
                setVisible(true)
                await delay(250)
                check(panel?.alphaValue == 1 && panel?.isKeyWindow == true, "reversed close")
                await verifyLaunch()
                await delay(550)
                sample("after reopening and dismissal")
                log("Integration checks finished")
            }
            NSApp.terminate(nil)
        }
    }
}

// Pixel tests use only the launcher’s own offscreen buffers.
extension MetalPageImage {
    func checkTexture(_ tiles: [Tile], context: CGContext) {
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        // Horizontal blits preserve the clear border used by the staging mask.
        for row in [0, context.height - 1] {
            for x in 0..<context.width where bytes[row * context.bytesPerRow + x * 4 + 3] != 0 {
                print("FAIL nontransparent surface edge at \(x), \(row)")
                exit(1)
            }
        }
        if let deck = tiles.first?.superview?.superview as? PageDeck,
           tiles.first?.number == deck.page * deck.geo.capacity, let layer = deck.layer {
            let reference = CGContext(data: nil, width: context.width, height: context.height,
                bitsPerComponent: 8, bytesPerRow: context.bytesPerRow, space: context.colorSpace!,
                bitmapInfo: context.bitmapInfo.rawValue)!
            reference.scaleBy(x: scale, y: scale)
            reference.translateBy(x: -rect.minX, y: rect.maxY - deck.bounds.height)
            if !layer.isGeometryFlipped {
                reference.translateBy(x: 0, y: deck.bounds.height)
                reference.scaleBy(x: 1, y: -1)
            }
            layer.render(in: reference)
            reference.flush()
            let source = reference.data!.assumingMemoryBound(to: UInt8.self)
            var different = 0
            for i in 0..<(context.bytesPerRow * context.height) where abs(Int(source[i])-Int(bytes[i])) > 8 {
                different += 1
            }
            print("AppKit reference vs Metal input, bytes differing > 8: \(different)")
            if different > context.width * context.height / 20 { print("FAIL texture mismatch"); exit(1) }
        }
        for tile in tiles {
            for child in tile.subviews where child is NSTextField || child is BitmapView {
                let inset: CGFloat = child is BitmapView ? 8 : 0
                let box = child.frame.insetBy(dx: inset, dy: inset)
                    .offsetBy(dx: tile.frame.minX - rect.minX, dy: tile.frame.minY - rect.minY)
                    .intersection(CGRect(origin: .zero, size: rect.size))
                let found = (Int(box.minY * scale)..<Int(box.maxY * scale)).contains { y in
                    (Int(box.minX * scale)..<Int(box.maxX * scale)).contains { x in
                        bytes[y * context.bytesPerRow + x * 4 + 3] > 128
                    }
                }
                if !found { print("FAIL texture tile \(tile.number) \(type(of: child))"); exit(1) }
            }
        }
        print("OK Metal texture \(tiles.count) icons and labels, \(texture.width)x\(texture.height)")
    }
}

extension MetalPageDriver {
    func checkBlit(images: [Int: MetalPageImage], width: Int,
                   encode: (MTLTexture, Int) -> MTLCommandBuffer?) {
        let image = images[0]!
        let height = image.texture.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        let result = image.texture.device.makeTexture(descriptor: descriptor)!
        var row = [UInt32](repeating: 0, count: width)
        var input = [UInt32](repeating: 0, count: image.texture.width)
        let inset = Int(image.rect.minX * image.scale)
        for dx in [-width / 10, 0, width / 2, width] {
            let work = encode(result, dx)!
            work.commit()
            work.waitUntilCompleted()
            guard work.status == .completed else { print("FAIL Metal blit"); exit(1) }
            for y in stride(from: 0, to: height, by: 31) {
                result.getBytes(&row, bytesPerRow: width * 4,
                                from: MTLRegionMake2D(0, y, width, 1), mipmapLevel: 0)
                var expected = [UInt32](repeating: 0, count: width)
                for (page, grid) in images {
                    grid.texture.getBytes(&input, bytesPerRow: input.count * 4,
                        from: MTLRegionMake2D(0, y, input.count, 1), mipmapLevel: 0)
                    for x in input.indices {
                        let destination = x + inset + page * width - dx
                        if expected.indices.contains(destination) { expected[destination] = input[x] }
                    }
                }
                guard row == expected else { print("FAIL Metal row \(y) at \(dx)"); exit(1) }
            }
        }
        print("OK GPU output rows at edge, rest, midpoint and destination")
    }
}
