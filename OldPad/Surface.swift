import AppKit
import QuartzCore

// The launcher's wallpaper and labels use dark Aqua. Only the controls
// should track the window's system appearance, including changes while open.
private final class LauncherCapsule: TopView {
    private var appearanceObservation: NSKeyValueObservation?

    init(frame: CGRect, content: TopView) {
        super.init(frame: frame)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            glass.cornerRadius = bounds.height / 2
            glass.contentView = content
            addSubview(glass)
        } else {
            let effect = NSVisualEffectView(frame: bounds)
            effect.autoresizingMask = [.width, .height]
            effect.blendingMode = .withinWindow
            effect.material = .popover
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = bounds.height / 2
            effect.layer?.masksToBounds = true
            effect.addSubview(content)
            addSubview(effect)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        appearanceObservation = window?.observe(\.effectiveAppearance, options: [.initial]) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.appearance = window.effectiveAppearance }
        }
    }
}

final class PageDots: TopView {
    // Draw the stationary dots together. Move only the selection over them.
    private final class Marks: TopView {
        var count = 1
        var spacing: CGFloat = 16

        override func draw(_ dirtyRect: NSRect) {
            let radius = min(4, spacing * 0.32)
            (count == 1 ? NSColor.labelColor : .tertiaryLabelColor).setFill()
            for i in 0..<count {
                let x = bounds.midX + (CGFloat(i) - CGFloat(count - 1) / 2) * spacing
                NSBezierPath(ovalIn: CGRect(x: x - radius, y: bounds.midY - radius,
                                            width: 2 * radius, height: 2 * radius)).fill()
            }
        }
    }

    var onPick: ((Int) -> Void)?
    private let marks = Marks()
    private let selection = Marks()
    private var current = 0
    private static let padding: CGFloat = 8
    private lazy var capsule: LauncherCapsule = {
        let view = LauncherCapsule(frame: bounds.insetBy(dx: 0, dy: 3), content: marks)
        selection.wantsLayer = true
        marks.addSubview(selection)
        addSubview(view)
        return view
    }()

    func refresh(_ page: Int, count: Int, geo: GridGeometry, animate: Bool) {
        let transition = animate && !isHidden && count == marks.count && current != page
        isHidden = count < 2
        current = page
        guard !isHidden else {
            selection.layer?.removeAnimation(forKey: "position.x")
            return
        }
        let spacing = min(16, (geo.size.width - 32) / CGFloat(count))
        let width = CGFloat(count) * spacing + 2 * Self.padding
        frame = CGRect(x: (geo.size.width - width) / 2, y: (geo.dotY - 16).rounded(), width: width, height: 32)
        capsule.frame = bounds.insetBy(dx: 0, dy: 3)
        if marks.count != count || marks.spacing != spacing {
            marks.count = count
            marks.spacing = spacing
            selection.spacing = spacing
            marks.needsDisplay = true
            selection.needsDisplay = true
        }

        guard let layer = selection.layer else { return }
        let start = (layer.presentation() ?? layer).position.x
        let x = Self.padding + (CGFloat(page) + 0.5) * spacing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: "position.x")
        selection.frame = CGRect(x: x - 4, y: capsule.bounds.midY - 4, width: 8, height: 8)
        if transition && !ProcessInfo.processInfo.isLowPowerModeEnabled {
            GridMotion.animate(selection, key: "position.x", from: start, to: layer.position.x, duration: 0.20)
        }
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x - Self.padding
        onPick?(min(marks.count - 1, max(0, Int(x / marks.spacing))))
    }
}

private final class SearchMenuButton: NSButton {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }
}

final class Surface: TopView, NSTextFieldDelegate {
    let deck: PageDeck
    let field = NSTextField()
    fileprivate let background = BitmapView()
    let content = TopView()
    let icons: IconBank
    let collections: CollectionStore
    lazy var appMenu = AppMenu(surface: self)
    lazy var organizer = FolderController(surface: self)
    var folderPanel: FolderPanel? { organizer.panel }
    private let dots = PageDots()
    var pageDotsFrame: CGRect { dots.frame }
    private let hint = NSTextField(labelWithString: "")
    private(set) var catalog: [AppEntry]?
    private(set) var query = "" {
        didSet { updateGestureBanner() }
    }
    private var returnArtwork = GridArtwork()
    private(set) var lastPage: Int
    var onMenu: ((NSView) -> Void)?
    var onContextMenu: ((NSMenu, NSPoint) -> Void)?
    var onClose: (() -> Void)?
    var onSettings: (() -> Void)?
    var onGestureGuide: (() -> Void)?
    var onDismissGestureBanner: (() -> Void)?
    private(set) var gestureBanner: GestureBanner?
    var onUninstall: ((ApplicationActions.Removal) -> Void)?
    var onLaunchGroup: ((Tile) -> Void)?
    var onFailure: ((String) -> Void)?
    private(set) var confirmation: PanelConfirmation? {
        didSet { (window as? LauncherPanel)?.menuBarCover.shade.isHidden = confirmation == nil }
    }
    private var notice: PanelNotice? {
        didSet { updateGestureBanner() }
    }
    private var noticeRevision = 0
    var noticeText: String? { notice?.message }
    var noticeKind: NoticeKind? { notice?.kind }
    var activeDragContact: () -> ThreeFingerContact? = { nil }

    init(geo: GridGeometry, icons: IconBank, page: Int, backdrop: CGImage, dim: Bool,
         collections: CollectionStore = CollectionStore(defaults: nil)) {
        self.icons = icons
        self.collections = collections
        deck = PageDeck(geo: geo, icons: icons)
        lastPage = page
        super.init(frame: CGRect(origin: .zero, size: geo.size))
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        background.frame = bounds
        background.wantsLayer = true
        background.layerContentsRedrawPolicy = .onSetNeedsDisplay
        background.fill = true
        addSubview(background)
        setWallpaper(backdrop, dim: dim)
        content.frame = bounds
        content.wantsLayer = true
        addSubview(content)
        content.addSubview(deck)
        dots.wantsLayer = true
        content.addSubview(dots)
        hint.alignment = .center
        hint.textColor = NSColor.white.withAlphaComponent(0.8)
        hint.font = .systemFont(ofSize: 18, weight: .medium)
        hint.frame = CGRect(x: 0, y: bounds.midY-14, width: bounds.width, height: 28)
        content.addSubview(hint, positioned: .below, relativeTo: deck)
        makeSearch(at: geo.search)
        organizer.connect()
        dots.onPick = { [weak self] page in self?.deck.go(page) }
        deck.onBlank = { [weak self] in self?.onClose?() }
        deck.onPage = { [weak self] index, count, animate in
            guard let self else { return }
            let temporary = deck.onTemporaryPage
            dots.refresh(max(0, index), count: count + (temporary ? 1 : 0), geo: geo, animate: animate)
            // The page beneath a dragged icon is only a preview until drop.
            if query.isEmpty && catalog != nil && !organizer.dragging { lastPage = index }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func setWallpaper(_ image: CGImage, dim: Bool) {
        background.bitmap = image
        background.alphaValue = dim ? 0.69 : 1
        (window as? LauncherPanel)?.menuBarCover.match(background)
    }

    func zoom(_ amount: CGFloat) {
        guard let layer = content.layer else { return }
        let scale = 1 + 0.10 * (1-amount)
        let dx = (0.5 - layer.anchorPoint.x) * layer.bounds.width
        let dy = (0.5 - layer.anchorPoint.y) * layer.bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                                   tx: dx * (1-scale), ty: dy * (1-scale)))
        CATransaction.commit()
    }

    private func makeSearch(at rect: CGRect) {
        let pill = TopView(frame: CGRect(origin: .zero, size: rect.size))
        let icon = NSImageView(frame: CGRect(x: 12, y: 10, width: 16, height: 16))
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        pill.addSubview(icon)

        let menuFrame = CGRect(x: rect.width - 36, y: 3, width: 30, height: 30)
        let textX: CGFloat = 33
        field.frame = CGRect(x: textX, y: 8, width: menuFrame.minX - textX, height: 21)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.textColor = .labelColor
        field.placeholderAttributedString = NSAttributedString(string: "搜索", attributes: [
            .foregroundColor: NSColor.placeholderTextColor.withAlphaComponent(0.42),
            .font: NSFont.systemFont(ofSize: 15)
        ])
        field.cell?.usesSingleLineMode = true
        field.isAutomaticTextCompletionEnabled = false
        field.delegate = self
        field.setAccessibilityLabel("搜索应用")
        pill.addSubview(field)
        let more = SearchMenuButton(image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "更多")!,
                                    target: self, action: #selector(options(_:)))
        more.isBordered = false
        more.wantsLayer = true
        more.contentTintColor = .labelColor
        more.frame = menuFrame
        more.toolTip = "OldPad 菜单"
        pill.addSubview(more)
        content.addSubview(LauncherCapsule(frame: rect, content: pill))
    }

    private var canOpenSettings: Bool {
        confirmation == nil && folderPanel == nil && !organizer.dragging && appMenu.editor == nil &&
            (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
    }

    func setGestureBanner(visible: Bool) {
        let area = deck.geo.feedbackArea
        guard visible, area.width >= GestureBanner.minimumWidth else {
            gestureBanner?.removeFromSuperview()
            gestureBanner = nil
            return
        }
        guard gestureBanner == nil else { return }
        let banner = GestureBanner(area: area)
        banner.onGuide = { [weak self, weak banner] in
            guard let self, let banner, gestureBanner === banner, canOpenSettings else { return }
            onGestureGuide?()
        }
        banner.onDismiss = { [weak self, weak banner] in
            guard let self, let banner, gestureBanner === banner, canOpenSettings else { return }
            setGestureBanner(visible: false)
            onDismissGestureBanner?()
        }
        gestureBanner = banner
        content.addSubview(banner)
        updateGestureBanner()
    }

    private func updateGestureBanner() {
        gestureBanner?.isHidden = !query.isEmpty || notice != nil
    }

    @objc private func options(_ sender: NSButton) {
        guard confirmation == nil, folderPanel == nil, let onMenu else { return }
        GridMotion.menuPress(sender, scale: 0.86)
        onMenu(sender)
        if confirmation == nil && folderPanel == nil { window?.makeFirstResponder(field) }
    }

    override func accessibilityChildren() -> [Any]? {
        if let confirmation { return [confirmation] }
        return super.accessibilityChildren()
    }

    func confirm(icon: NSImage, title: String, detail: String, context: String? = nil,
                 action: String, destructive: Bool, reply: @escaping (Bool) -> Void) {
        guard let window, window.isVisible, !window.ignoresMouseEvents, confirmation == nil,
              !organizer.dragging else { return reply(false) }
        organizer.cancelLocation()
        deck.cancelPress()
        folderPanel?.deck.cancelPress()
        let prompt = PanelConfirmation(frame: bounds, icon: icon, title: title, detail: detail,
                                       context: context, action: action, destructive: destructive) { [weak self] accepted in
            guard let self, let prompt = self.confirmation else { return reply(false) }
            self.confirmation = nil
            prompt.removeFromSuperview()
            self.window?.makeFirstResponder(self.folderPanel as NSResponder? ?? self.field)
            reply(accepted)
        }
        confirmation = prompt
        addSubview(prompt, positioned: .above, relativeTo: nil)
        window.makeFirstResponder(prompt)
        NSAccessibility.post(element: prompt, notification: .focusedUIElementChanged)
    }

    func layoutNotice() {
        notice?.place(in: deck.geo.feedbackArea, avoiding: folderPanel?.titleFrame)
    }

    func showNotice(_ text: String, kind: NoticeKind = .warning) {
        noticeRevision += 1
        let revision = noticeRevision
        if let notice {
            notice.replace(with: text, kind: kind)
            layoutNotice()
        } else {
            let banner = PanelNotice(text, kind: kind)
            notice = banner
            layoutNotice()
            addSubview(banner, positioned: .above, relativeTo: nil)
            banner.animateVisibility(true)
        }
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: "\(kind.symbol.description)，\(text)",
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        // A replacement can arrive either during the hold or during the fade.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, noticeRevision == revision else { return }
            notice?.animateVisibility(false) { [weak self] in
                guard let self, self.noticeRevision == revision else { return }
                self.notice?.removeFromSuperview()
                self.notice = nil
            }
        }
    }

    func refresh(_ apps: [AppEntry]?) {
        confirmation?.cancel()
        appMenu.finishEditing(commit: true)
        let hiddenPage = organizer.hiddenAppsPage
        organizer.reset()
        returnArtwork.removeAll()
        catalog = apps.map(collections.decorated)
        if !query.isEmpty, let apps { _ = collections.pages(apps, capacity: deck.geo.capacity, columns: deck.geo.columns) }
        reload(keeping: deck.selection?.url, preserveSearchPage: hiddenPage != nil)
        if let hiddenPage { organizer.showHiddenApps(page: hiddenPage, animateEntry: false) }
    }

    func updateAppMetadata() {
        catalog = catalog.map(collections.decorated)
    }

    func reload(keeping selection: URL? = nil, preserveSearchPage: Bool = false, reusing artwork: GridArtwork = [:]) {
        let apps = catalog ?? []
        let pages = query.isEmpty ? collections.pages(apps, capacity: deck.geo.capacity, columns: deck.geo.columns)
            : GridPages(AppCatalog.search(query, in: apps).map(GridItem.app), capacity: deck.geo.capacity)
        let items = pages.items
        var selected = selection
        if !query.isEmpty, let selection, !items.isEmpty, !items.contains(where: { $0.url == selection }) {
            // Renaming can make the result stop matching. Stay on the current
            // results page, clamping if its final item just disappeared.
            selected = items[min(deck.page * deck.geo.capacity, items.count - 1)].url
        }
        // Swiping to another results page clears its selection. A change in the
        // hidden apps panel must not select the first result and jump back.
        let keepPage = preserveSearchPage && !query.isEmpty && selected == nil
        deck.displayPages(pages, at: keepPage ? deck.page : lastPage, searching: !query.isEmpty && !keepPage,
                         selectURL: selected, reusing: artwork)
        updateHint()
    }

    func updateHint() {
        hint.stringValue = catalog == nil ? "正在读取应用…" : (query.isEmpty ? "没有可见应用" : "没有找到匹配的应用")
        hint.isHidden = deck.count > 0
    }

    // An active drag owns the current tile. Changing the search via the ordinary
    // textDidChange path here would tear down that very session.
    func setDragQuery(_ value: String) {
        if !value.isEmpty && deck.page == lastPage { returnArtwork = deck.visibleArtwork() }
        query = value
        field.stringValue = value
        if let editor = field.currentEditor() as? NSTextView {
            editor.string = value
            editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
        }
    }

    func takeReturnArtwork() -> GridArtwork {
        defer { returnArtwork = [:] }
        return returnArtwork
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        search(field.stringValue)
    }

    private func search(_ value: String) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != query else { return }
        organizer.reset()
        if query.isEmpty { returnArtwork = deck.visibleArtwork() }
        query = text
        reload(reusing: text.isEmpty ? takeReturnArtwork() : [:])
    }

    // Let the field editor finish input method composition before interpreting
    // arrow keys, Escape or Return as launcher commands.
    func handle(_ event: NSEvent) -> Bool {
        if organizer.dragging {
            if event.keyCode == 53 { organizer.cancel() }
            return true
        }
        deck.cancelPress(keepingSwipe: true)
        if let panel = folderPanel {
            panel.deck.cancelPress(keepingSwipe: true)
            return panel.handle(event)
        }
        let editor = field.currentEditor() as? NSTextView
        guard editor?.hasMarkedText() != true else { return false }
        let modifiers = event.modifierFlags.intersection([.control, .option, .command, .shift])
        if modifiers == .command {
            switch Int(event.keyCode) {
            case 123: deck.go(deck.page-1)
            case 124: deck.go(deck.page+1)
            case 43: // Command-comma
                if !event.isARepeat && canOpenSettings { onSettings?() }
            case 12: NSApp.terminate(nil)
            case 0, 37: field.selectText(nil)
            case 9: editor?.pasteAsPlainText(nil)
            case 8: editor?.copy(nil)
            case 7: editor?.cut(nil)
            case 6: editor?.undoManager?.undo()
            default: return false
            }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch Int(event.keyCode) {
        case 53:
            if !field.stringValue.isEmpty || !query.isEmpty {
                field.stringValue = ""
                search("")
                window?.makeFirstResponder(field)
            } else { onClose?() }
        case 36, 76: deck.openSelected()
        case 123: deck.moveSelection(-1)
        case 124: deck.moveSelection(1)
        case 125: deck.moveSelection(deck.geo.columns)
        case 126: deck.moveSelection(-deck.geo.columns)
        case 116: deck.go(deck.page-1)
        case 121: deck.go(deck.page+1)
        default: return false
        }
        return true
    }
}

/// Only this thin strip sits above the menu bar. The grid stays below the
/// Dock, and neither window changes the user's presentation preferences.
final class MenuBarCover: NSPanel {
    private weak var surface: Surface?
    let wallpaper = BitmapView()
    let shade = NSView()
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    static func stripFrame(on screen: NSScreen) -> CGRect {
        let frame = screen.frame
        // Keep the hot edge covered even when the menu bar is auto-hidden.
        let height = max(frame.maxY - screen.visibleFrame.maxY,
                         screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        return CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
    }

    init(screen: NSScreen, surface: Surface) {
        self.surface = surface
        let strip = Self.stripFrame(on: screen)
        super.init(contentRect: strip, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isMovable = false
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        level = .init(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = LauncherPanel.spaceBehavior
        backgroundColor = .black

        // Clip the very top of the same full-screen aspect fill. Scaling the
        // image to the strip itself would show its middle and create a seam.
        let clip = TopView(frame: CGRect(origin: .zero, size: strip.size))
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.backgroundColor = NSColor.black.cgColor
        wallpaper.frame = surface.bounds
        wallpaper.wantsLayer = true
        wallpaper.layerContentsRedrawPolicy = .onSetNeedsDisplay
        wallpaper.fill = true
        clip.addSubview(wallpaper)
        shade.frame = clip.bounds
        shade.wantsLayer = true
        shade.layer?.backgroundColor = PanelConfirmation.dimColor
        shade.isHidden = true
        clip.addSubview(shade)
        match(surface.background)
        contentView = clip
        setFrame(strip, display: false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func match(_ background: BitmapView) {
        wallpaper.bitmap = background.bitmap
        wallpaper.alphaValue = background.alphaValue
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown else { return super.sendEvent(event) }
        // Consume the click here so it cannot select a hidden status item.
        guard isVisible, let surface, surface.window?.ignoresMouseEvents == false,
              !surface.organizer.dragging else { return }
        if let confirmation = surface.confirmation { confirmation.cancel() }
        else if surface.appMenu.editor != nil {
            surface.appMenu.finishEditing(commit: true, allowConfirmation: true)
        }
        else if let folder = surface.folderPanel { folder.onClose?() }
        else { surface.onClose?() }
    }
}

final class LauncherPanel: NSPanel {
    // Both panels belong to the Space where they open, including another
    // app's full-screen Space. Let WindowServer move them with that desktop.
    static let spaceBehavior: NSWindow.CollectionBehavior = [
        .canJoinAllApplications, .fullScreenAuxiliary, .transient, .ignoresCycle
    ]

    let dockDrag: DockDrag
    let menuBarCover: MenuBarCover
    var opensWithoutActivation: Bool { styleMask.contains(.nonactivatingPanel) }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { !opensWithoutActivation }

    private static let refreshHold: TimeInterval = 5
    private var refreshActive = false
    private var refreshRate: Float = 0
    private var refreshDeadline: DispatchTime = .now()
    private var idleCheck: DispatchWorkItem?
    private let refreshLayer = CALayer()
    #if OLDPAD_QA
    var hasRefreshRequest: Bool { refreshLayer.animation(forKey: "pointerRefresh") != nil }
    private(set) var refreshRequestGeneration = 0
    #endif

    init(screen: NSScreen, surface: Surface) {
        dockDrag = DockDrag(screen: screen)
        menuBarCover = MenuBarCover(screen: screen, surface: surface)
        // A regular app's activating window cannot reliably join a different
        // app's full-screen space. Choose the panel style at creation time.
        let style: NSWindow.StyleMask = NSApp.activationPolicy() == .regular
            ? [.borderless, .nonactivatingPanel] : .borderless
        super.init(contentRect: screen.frame, styleMask: style, backing: .buffered, defer: false)
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        // Leave the system Dock above the launcher, including when it reveals
        // itself at the screen edge. Never change the user's Dock preferences.
        level = .init(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        collectionBehavior = Self.spaceBehavior
        animationBehavior = .none
        contentView = surface
        initialFirstResponder = surface.field
        setFrame(screen.frame, display: false)
        refreshLayer.frame = CGRect(x: 8, y: 8, width: 2, height: 2)
        refreshLayer.backgroundColor = NSColor.white.cgColor
        refreshLayer.opacity = 0.001
    }

    func setRefreshActive(_ active: Bool) {
        refreshActive = active
        updateRefreshPolicy()
        if active { noteActivity() }
    }

    func updateRefreshPolicy() {
        let hz = screen?.maximumFramesPerSecond ?? 0
        let enabled = refreshActive && hz > 60 && !ProcessInfo.processInfo.isLowPowerModeEnabled
        #if OLDPAD_QA
        // The historical page-dot A/B test measures that animation in isolation.
        if CommandLine.arguments.contains("--compare-indicator") { return }
        #endif
        let next: Float = enabled ? Float(hz) : 0
        guard next != refreshRate else { return }
        stopRefresh()
        refreshRate = next
        acceptsMouseMovedEvents = enabled
    }

    private func noteActivity() {
        guard refreshRate > 0 else { return }
        refreshDeadline = .now() + Self.refreshHold
        guard idleCheck == nil, let parent = contentView?.layer else { return }

        // A display link alone woke the app without updating the framebuffer.
        // Composite only a tiny, sub-1/255 opacity change above the static grid.
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.0001
        pulse.toValue = 0.001
        pulse.duration = 0.8
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.preferredFrameRateRange = CAFrameRateRange(minimum: refreshRate, maximum: refreshRate,
                                                        preferred: refreshRate)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        parent.addSublayer(refreshLayer)
        refreshLayer.add(pulse, forKey: "pointerRefresh")
        CATransaction.commit()
        #if OLDPAD_QA
        refreshRequestGeneration += 1
        #endif
        checkIdle()
    }

    // A stream of input only advances the deadline. Keep one pending check.
    private func checkIdle() {
        guard refreshDeadline > .now() else { stopRefresh(); return }
        let check = DispatchWorkItem { [weak self] in self?.checkIdle() }
        idleCheck = check
        DispatchQueue.main.asyncAfter(deadline: refreshDeadline, execute: check)
    }

    private func stopRefresh() {
        idleCheck?.cancel()
        idleCheck = nil
        refreshLayer.removeAnimation(forKey: "pointerRefresh")
        refreshLayer.removeFromSuperlayer()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .keyDown:
            noteActivity()
        case .scrollWheel where event.momentumPhase.isEmpty:
            noteActivity()
        default: break
        }
        if let surface = contentView as? Surface {
            // The full-window overlay owns clicks. Do not route keys, wheel
            // events or drags to the field, a folder or the page behind it.
            if let prompt = surface.confirmation {
                switch event.type {
                case .keyDown: prompt.handleKey(event)
                case .keyUp, .scrollWheel, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                     .otherMouseDown, .otherMouseUp, .otherMouseDragged, .swipe: break
                default: super.sendEvent(event)
                }
                return
            }
            if surface.appMenu.editor != nil {
                if !surface.appMenu.routeEditing(event) { super.sendEvent(event) }
                return
            }
            if surface.organizer.route(event) { return }
            if event.type == .keyDown && surface.handle(event) { return }
            if event.type == .scrollWheel {
                (surface.folderPanel?.deck ?? surface.deck).scrollWheel(with: event)
                return
            }
        }
        super.sendEvent(event)
    }
}
