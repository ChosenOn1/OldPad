import AppKit
import Carbon.HIToolbox
import QuartzCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let icons = IconBank()
    let groupLauncher = GroupLauncher()
    private var noticeGeneration = 0
    private var collections = CollectionStore(defaults: nil)
    private var blockWindow: LaunchBlockWindow?
    private var ready = false
    let settings = SettingsWindow()
    private let monitor = PinchMonitor()
    private let transition = Motion()
    private let scanQueue = DispatchQueue(label: "local.oldpad.scan", qos: .userInitiated)
    private var scanInFlight = false
    private var needsRescan = false
    private var scanPredatesRemoval = false
    private var refreshTask: DispatchWorkItem?
    private var watchers = [DispatchSourceFileSystemObject]()
    private var lastScan: TimeInterval = 0
    private(set) var catalog: [AppEntry]?
    private var wallpaperURL: URL?
    private var wallpaper: CGImage?
    private lazy var fallback = Wallpaper.dusk()
    private(set) var status: NSStatusItem?
    private var legacyDockAppearance: NSKeyValueObservation?
    private var hotkey: EventHotKeyRef?
    private var listener: EventHandlerRef?
    private(set) var shortcut = ""
    var gestureReady: Bool { monitor.isConnected }
    private(set) var panel: LauncherPanel?
    private(set) var surface: Surface?
    private var visibility: CGFloat = 0
    private var presenting = false
    private var pendingFailure: String?
    private var finderTrash: FinderTrash?
    private weak var trackingMenu: NSMenu?
    private var inMenu: Bool { trackingMenu != nil }
    private var inGesture = false
    private var hidingAfterDismissal = false
    private var page = 0

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let showPanel = LaunchPolicy.shouldShowPanel(
            onLaunch: notification, arguments: CommandLine.arguments,
            event: NSAppleEventManager.shared().currentAppleEvent
        )
        #if OLDPAD_QA
        if CommandLine.arguments.contains("--layout-recovery") { collections = recoveryFixture() }
        #else
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)
        if let block = LayoutStorage.admit(.standard, build: build ?? 0) {
            guard showPanel else {
                DispatchQueue.main.async { NSApp.terminate(nil) }
                return
            }
            blockWindow = LaunchBlockWindow(title: block.title, message: block.message) { NSApp.terminate(nil) }
            blockWindow?.show()
            return
        }
        collections = CollectionStore()
        #endif
        collections.onStorageFailure = { [weak self] message in self?.reportFailure(message) }
        groupLauncher.isCurrent = { [weak self] app in
            guard let self, collections.containsIcon(app, includingHidden: false) else { return false }
            return catalog?.contains { $0.appID == app.appID && $0.url == app.url && $0.version == app.version } == true
        }
        page = UserDefaults.standard.integer(forKey: "LastPage")
        ready = true
        scan()
        watchDirectories()
        registerShortcut()
        configureSettings()
        NotificationCenter.default.addObserver(self, selector: #selector(powerChanged),
                                               name: .NSProcessInfoPowerStateDidChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activeSpaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        monitor.isPresented = { [weak self] in
            guard let self else { return false }
            dismissIfOffSpace()
            return presenting
        }
        monitor.onProgress = { [weak self] amount in
            guard let self, finderTrash == nil, !inMenu, NSApp.modalWindow == nil else { return }
            if !inGesture {
                transition.stop()
                inGesture = true
                surface?.confirmation?.cancel()
                prepare()
                panel?.setRefreshActive(true)
            }
            render(amount)
        }
        monitor.onEnd = { [weak self] visible in
            guard let self, inGesture else { return }
            inGesture = false
            setVisible(visible)
        }
        configurePinchMonitor()
        #if OLDPAD_QA
        if !CommandLine.arguments.contains("--startup") {
            runIntegrationTests(icons)
            return
        }
        #endif
        if showPanel { setVisible(true) }
        #if OLDPAD_QA
        verifyStartup()
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !LaunchPolicy.isBackgroundEvent(NSAppleEventManager.shared().currentAppleEvent) else { return false }
        guard ready else { blockWindow?.show(); return false }
        setVisible(true)
        return true
    }

    func applicationDidResignActive(_ notification: Notification) {
        // Nonactivating panels track their own key status independently of the app.
        guard panel?.opensWithoutActivation != true else { return }
        closeOnFocusLoss()
    }

    @objc private func activeSpaceChanged(_ notification: Notification) {
        dismissIfOffSpace()
    }

    private func dismissIfOffSpace() {
        // Another display can switch independently. Also recheck before
        // reopening, since an input event can arrive before the notification.
        guard let panel, !panel.isOnActiveSpace else { return }
        dismissDepartedPanel(panel)
    }

    func dismissDepartedPanel(_ window: LauncherPanel) {
        guard window === panel else { return }
        inGesture = false  // Cancelling a stroke can synchronously call onEnd.
        monitor.cancelUntilLift()
        trackingMenu?.cancelTracking()
        surface?.appMenu.finishEditing(commit: true)
        // A fade can stall once the old Space stops refreshing. Do not hide
        // the entire app or disturb the foreground app on the new desktop.
        dismiss(hideApp: false)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !inMenu, let window = notification.object as? LauncherPanel, window === panel else { return }
        // Menus can borrow focus. Wait until AppKit leaves menu tracking before checking.
        perform(#selector(checkPanelFocus(_:)), with: window, afterDelay: 0, inModes: [.default])
    }

    @objc private func checkPanelFocus(_ window: LauncherPanel) {
        guard window === panel, !window.isKeyWindow else { return }
        closeOnFocusLoss()
    }

    private func closeOnFocusLoss() {
        guard !hidingAfterDismissal, !inMenu, NSApp.modalWindow == nil,
              panel != nil, presenting || inGesture else { return }
        inGesture = false
        monitor.cancelUntilLift()
        setVisible(false)
    }

    func applicationDidHide(_ notification: Notification) {
        guard hidingAfterDismissal else { return }
        // A regular app can finish hiding after a new open request has already
        // created its window. Only undo our own dismissal, never a user's Hide.
        if let panel, panel.opensWithoutActivation, presenting || inGesture {
            // Keep ignoring focus loss until the unhide actually completes.
            NSApp.unhideWithoutActivation()
            return
        }
        hidingAfterDismissal = false
        if presenting || inGesture || settings.window != nil { NSApp.unhide(nil) }
    }

    func applicationDidUnhide(_ notification: Notification) {
        hidingAfterDismissal = false
        dismissIfOffSpace()
        guard let panel, panel.opensWithoutActivation, !panel.isKeyWindow,
              presenting || inGesture else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        guard let panel else { return }
        guard let screen = panel.screen, screen.frame == panel.frame,
              panel.menuBarCover.frame == MenuBarCover.stripFrame(on: screen) else {
            dismiss()
            return
        }
        panel.updateRefreshPolicy()
    }

    @objc nonisolated private func powerChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.panel?.updateRefreshPolicy() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard ready else { return }
        groupLauncher.cancelAll()
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.activeSpaceDidChangeNotification,
                                                            object: nil)
        finderTrash = nil
        settings.window?.close()
        dismiss()
        monitor.stop()
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let listener { RemoveEventHandler(listener) }
        watchers.forEach { $0.cancel() }
    }

    private func registerShortcut() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotID = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotID) == noErr,
                  hotID.signature == 0x4F506164, hotID.id == 1 else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.toggle() }
            return noErr
        }, 1, &kind, nil, &listener)
        guard result == noErr else { return }
        let id = EventHotKeyID(signature: 0x4F506164, id: 1)
        for (mask, label) in [(optionKey, "⌥ 空格"), (controlKey | optionKey, "⌃⌥ 空格")] {
            if RegisterEventHotKey(UInt32(kVK_Space), UInt32(mask), id, GetApplicationEventTarget(),
                                   0, &hotkey) == noErr {
                shortcut = label
                break
            }
        }
    }

    private func setDockIcon(visible: Bool) -> Bool {
        let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return true }
        let window = settings.window?.isKeyWindow == true ? settings.window : nil
        guard NSApp.setActivationPolicy(policy) else { return false }
        // On macOS 26 and later, leave the user's independent icon style to the system.
        if #unavailable(macOS 26) {
            legacyDockAppearance = visible ? NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { _, _ in
                Task { @MainActor in
                    guard NSApp.activationPolicy() == .regular else { return }
                    let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                    NSApp.applicationIconImage = dark ? OldPadIcon.dark : nil
                }
            } : nil
        }
        // Removing the Dock tile can activate the previous app a few run-loop
        // turns later. Restore just the window that initiated this transition.
        if let window {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak window] in
                guard let self, let window, settings.window === window,
                      NSApp.activationPolicy() == policy, !window.isKeyWindow else { return }
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }

    private func setMenuBarIcon(visible: Bool) -> Bool {
        if !visible {
            if let status { NSStatusBar.system.removeStatusItem(status) }
            status = nil
            return true
        }
        guard status == nil else { return true }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else {
            NSStatusBar.system.removeStatusItem(item)
            return false
        }
        status = item
        let image = NSImage(systemSymbolName: "square.grid.3x3.fill", accessibilityDescription: "OldPad")
        image?.isTemplate = true
        button.image = image
        button.toolTip = "OldPad  \(shortcut)    右键显示菜单"
        button.target = self
        button.action = #selector(statusClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        return true
    }

    @objc private func statusClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            showMenu(sender)
        } else { toggle() }
    }

    private func showMenu(_ anchor: NSView) {
        let point = CGPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.maxY+3 : -3)
        presentMenu(makeMenu(), at: point, in: anchor)
    }

    private func presentMenu(_ menu: NSMenu, at point: NSPoint, in anchor: NSView) {
        guard !inMenu, let window = anchor.window, window.isVisible else { return }
        let launcher = window as? LauncherPanel
        let host = launcher.flatMap { $0.opensWithoutActivation ? LauncherMenuHost(panel: $0) : nil }
        trackingMenu = menu
        defer {
            host?.detach()
            trackingMenu = nil
            // The menu may have borrowed focus or replaced the launcher with Settings.
            if let launcher, launcher === panel, launcher.opensWithoutActivation, !launcher.isKeyWindow {
                perform(#selector(checkPanelFocus(_:)), with: launcher, afterDelay: 0, inModes: [.default])
            }
        }
        if let host { menu.delegate = host }
        menu.popUp(positioning: nil, at: point, in: anchor)
    }

    private var canShowSettings: Bool {
        finderTrash == nil && !inGesture && (surface == nil || presenting) &&
            surface?.confirmation == nil && surface?.folderPanel == nil &&
            surface?.appMenu.editor == nil && surface?.organizer.dragging != true &&
            (surface?.field.currentEditor() as? NSTextView)?.hasMarkedText() != true
    }

    private func configureSettings() {
        settings.shortcut = shortcut
        settings.applyIcon = { [weak self] icon, visible in
            guard let self else { return false }
            switch icon {
            case .dock: return self.setDockIcon(visible: visible)
            case .menuBar: return self.setMenuBarIcon(visible: visible)
            }
        }
        settings.restoreIcons()
        settings.readMonitor = { [weak self] in
            (PinchGesture.enabled(in: .standard), self?.gestureReady == true)
        }
        settings.setMonitor = { [weak self] gesture, on in
            gesture.setEnabled(on, in: .standard)
            self?.refreshPinchMonitor()
        }
        settings.retryMonitor = { [weak self] in self?.refreshPinchMonitor() }
        settings.manageHidden = { [weak self] in self?.manageHiddenApps() }
        settings.scan = { [weak self] in self?.manualScan() }
    }

    @objc private func openSettings() { presentSettings(guide: false) }

    private func presentSettings(guide: Bool) {
        guard canShowSettings else { return }
        let screen = panel?.screen ?? targetScreen()
        let stayInSpace = panel?.opensWithoutActivation == true
        // Retire both full-screen windows before showing the settings window.
        // Hiding the entire app here would also hide the window we're about to open.
        if panel != nil { dismiss(hideApp: false) }
        settings.hasHiddenApps = canManageHiddenApps
        settings.scanning = scanInFlight
        settings.show(guide: guide, on: screen, stayInSpace: stayInSpace)
    }

    private var canManageHiddenApps: Bool {
        guard finderTrash == nil, !inGesture, surface == nil || presenting,
              surface?.confirmation == nil, surface?.folderPanel == nil,
              surface?.appMenu.editor == nil, surface?.organizer.dragging != true else { return false }
        return collections.hasHiddenApps(in: surface?.catalog ?? catalog ?? [])
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "OldPad")
        @discardableResult
        func entry(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        let key = shortcut.isEmpty ? "快捷键已占用" : shortcut
        if finderTrash != nil {
            menu.addItem(withTitle: "正在等待访达处理卸载…", action: nil, keyEquivalent: "")
        } else {
            entry((presenting ? "收起" : "打开") + " OldPad      \(key)", #selector(toggle))
        }
        menu.addItem(.separator())
        let preferences = entry("设置…", #selector(openSettings))
        preferences.keyEquivalent = ","
        preferences.keyEquivalentModifierMask = .command
        if !canShowSettings {
            preferences.action = nil
            preferences.isEnabled = false
        }
        if canManageHiddenApps {
            entry("管理隐藏的应用", #selector(manageHiddenApps))
        } else {
            menu.addItem(withTitle: "管理隐藏的应用", action: nil, keyEquivalent: "").isEnabled = false
        }
        if let recovery = collections.recovery, recovery != .conflict {
            let item = entry("保存当前临时布局…", #selector(saveRecoveredLayout))
            if !canShowSettings || catalog?.isEmpty != false || scanInFlight {
                item.action = nil
                item.isEnabled = false
            }
        }
        entry("重新扫描应用", #selector(manualScan))
        menu.addItem(.separator())
        entry("退出 OldPad", #selector(quit))
        return menu
    }

    @objc private func saveRecoveredLayout() {
        guard let recovery = collections.recovery, recovery != .conflict, canShowSettings,
              catalog?.isEmpty == false, !scanInFlight else { return }
        if !presenting { setVisible(true) }
        guard let view = surface, presenting, !inGesture else { return }
        view.confirm(icon: NSApp.applicationIconImage ?? NSImage(), title: "保存当前临时布局？",
                     detail: "将当前布局和本次调整设为正式布局。未能恢复的分组、隐藏状态或别名可能缺失。",
                     context: "保存前会另存原始记录。取消后仍可临时使用。",
                     action: "保存布局", destructive: true) { [weak self, weak view] confirmed in
            guard confirmed, let self, let view, surface === view, presenting, !inGesture,
                  collections.recovery == recovery, finderTrash == nil else { return }
            guard !scanInFlight, catalog?.isEmpty == false else {
                reportFailure("应用列表正在更新，请稍后重试。")
                return
            }
            if collections.confirmRecovery() {
                view.showNotice("已保存当前布局，原始记录已保留。")
                scan(force: true)
            }
        }
    }

    @objc private func manageHiddenApps() {
        // The catalog can change while AppKit is tracking the menu.
        guard canManageHiddenApps else { return }
        if !presenting { setVisible(true) }
        surface?.organizer.showHiddenApps()
    }

    private func configurePinchMonitor() {
        let enabled = PinchGesture.enabled(in: .standard)
        monitor.setEnabledFingers(four: enabled.contains(.four), five: enabled.contains(.five))
        if enabled.isEmpty { monitor.stop() } else { monitor.start() }
    }

    private func refreshPinchMonitor() {
        configurePinchMonitor()
        settings.refresh()
        surface?.setGestureBanner(visible: settings.needsBanner)
    }

    @objc private func manualScan() {
        icons.stop(clear: true)
        scan(force: true)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func watchDirectories() {
        for url in AppCatalog.roots {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .delete, .rename], queue: .main)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                refreshTask?.cancel()
                let task = DispatchWorkItem { [weak self] in self?.scan(force: true) }
                refreshTask = task
                DispatchQueue.main.asyncAfter(deadline: .now()+0.55, execute: task)
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers.append(source)
        }
    }

    private func scan(force: Bool = false) {
        guard ready else { return }
        guard !scanInFlight else {
            needsRescan = needsRescan || force
            return
        }
        scanInFlight = true
        if settings.window != nil { settings.scanning = true }
        #if !OLDPAD_QA
        let persistHistory = collections.recovery == nil
        #endif
        scanQueue.async { [weak self] in
            #if OLDPAD_QA
            let results = autoreleasepool { AppCatalog.scan() }
            #else
            let results = autoreleasepool { AppCatalog.scan(defaults: .standard, persistHistory: persistHistory) }
            #endif
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scanInFlight = false
                // A snapshot begun before Finder confirmed removal could add
                // a deleted icon back to the layout on an immediate reopen.
                if scanPredatesRemoval {
                    scanPredatesRemoval = false
                    needsRescan = false
                    scan(force: true)
                    return
                }
                lastScan = CACurrentMediaTime()
                let changed = catalog?.elementsEqual(results) {
                    $0.url == $1.url && $0.name == $1.name &&
                    $0.layoutID == $1.layoutID && $0.version == $1.version
                } != true
                catalog = results
                if settings.window != nil {
                    settings.scanning = false
                    settings.hasHiddenApps = collections.hasHiddenApps(in: results)
                }
                if force || changed {
                    if force { icons.stop(clear: true) }
                    surface?.refresh(results)
                }
                if needsRescan {
                    needsRescan = false
                    scan(force: true)
                }
            }
        }
    }

    private func loadWallpaper(for screen: NSScreen) {
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        guard url != wallpaperURL else { return }
        wallpaperURL = url
        wallpaper = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = autoreleasepool { Wallpaper.load(url) }
            DispatchQueue.main.async { [weak self] in
                guard let self, url == wallpaperURL else { return }
                wallpaper = image
                surface?.setWallpaper(image ?? fallback, dim: image != nil)
            }
        }
    }

    private func targetScreen() -> NSScreen? {
        #if OLDPAD_QA
        let builtIn = CommandLine.arguments.contains("--internal")
        if builtIn || CommandLine.arguments.contains("--external") {
            return NSScreen.screens.first { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return false
                }
                return (CGDisplayIsBuiltin(id.uint32Value) != 0) == builtIn
            }
        }
        #endif
        return NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
    }

    private func prepare() {
        if let panel {
            // A new open request can reverse a fade triggered by focus loss.
            if panel.opensWithoutActivation && !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
            return
        }
        guard let screen = targetScreen() else { return }
        if !scanInFlight && CACurrentMediaTime() - lastScan > 60 { scan() }
        settings.window?.close()
        settings.refresh()
        loadWallpaper(for: screen)
        let bottom = screen.visibleFrame.minY - screen.frame.minY
        let geo = GridGeometry(size: screen.frame.size, safeTop: MenuBarCover.stripFrame(on: screen).height,
                               dockHeight: bottom > 12 ? bottom : 0)
        let view = Surface(geo: geo, icons: icons, page: page, backdrop: wallpaper ?? fallback,
                           dim: wallpaper != nil, collections: collections)
        view.setGestureBanner(visible: settings.needsBanner)
        monitor.setDragDetection(true)
        view.hasThreeFingerContact = { [weak monitor] in monitor?.hasThreeFingerContact == true }
        view.onMenu = { [weak self] anchor in self?.showMenu(anchor) }
        view.onContextMenu = { [weak self, weak view] menu, point in
            guard let self, let view, surface === view, presenting, !inGesture else { return }
            presentMenu(menu, at: point, in: view)
        }
        view.onSettings = { [weak self, weak view] in
            guard let self, let view, surface === view else { return }
            presentSettings(guide: false)
        }
        view.onGestureGuide = { [weak self, weak view] in
            guard let self, let view, surface === view else { return }
            presentSettings(guide: true)
        }
        view.onDismissGestureBanner = { [weak self, weak view] in
            guard let self, let view, surface === view else { return }
            settings.dismissBanner()
        }
        view.onClose = { [weak self] in self?.setVisible(false) }
        view.onUninstall = { [weak self, weak view] removal in
            guard let self, let view, surface === view, presenting, finderTrash == nil else { return }
            uninstall(removal)
        }
        view.onFailure = { [weak self] message in self?.reportFailure(message) }
        view.onLaunchGroup = { [weak self, weak view] tile in
            guard let self, let view, surface === view else { return }
            if inMenu {
                // Let the popup release its host window and return key status first.
                RunLoop.main.perform(inModes: [.default]) { [weak self, weak tile] in
                    MainActor.assumeIsolated {
                        if let tile { self?.launchGroup(tile) }
                    }
                }
            } else {
                launchGroup(tile)
            }
        }
        view.deck.onPress = { [weak self] app in self?.launch(app) }
        view.refresh(catalog)
        let window = LauncherPanel(screen: screen, surface: view)
        surface = view
        panel = window
        render(0)
        if window.opensWithoutActivation {
            window.delegate = self
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
        guard panel === window, window.isVisible else { return }
        window.menuBarCover.orderFront(nil)
        window.makeFirstResponder(view.field)
    }

    private func render(_ amount: CGFloat) {
        visibility = min(1, max(0, amount))
        panel?.alphaValue = visibility
        panel?.menuBarCover.alphaValue = visibility
        surface?.zoom(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : visibility)
    }

    @objc func toggle() {
        dismissIfOffSpace()
        guard !inGesture, NSApp.modalWindow == nil else { return }
        setVisible(!presenting)
    }

    func setVisible(_ show: Bool) {
        guard ready, !show || finderTrash == nil else { return }
        dismissIfOffSpace()
        inGesture = false
        if show { prepare() }
        guard let surface else { return }
        presenting = show
        panel?.setRefreshActive(show)
        if !show {
            surface.confirmation?.cancel()
            surface.appMenu.finishEditing(commit: true)
            surface.organizer.cancel()
        } else if let message = pendingFailure {
            pendingFailure = nil
            surface.showNotice(message)
        } else if let recovery = collections.recovery {
            surface.showNotice(recovery.message)
        }
        panel?.ignoresMouseEvents = !show
        let start = visibility
        let end: CGFloat = show ? 1 : 0
        let duration = (show ? 0.19 : 0.15) * Double(abs(end-start))
        transition.animate(in: surface, duration: duration) { [weak self] t in
            guard let self else { return }
            render(start+(end-start)*(1-(1-t)*(1-t)*(1-t)))
            if t == 1 && !show { dismiss() }
        }
    }

    private func dismiss(hideApp: Bool = true) {
        panel?.setRefreshActive(false)
        transition.stop()
        monitor.setDragDetection(false)
        presenting = false
        inGesture = false
        visibility = 0
        if let view = surface {
            view.confirmation?.cancel()
            view.organizer.reset()
            if collections.recovery == nil, page != view.lastPage {
                page = view.lastPage
                UserDefaults.standard.set(page, forKey: "LastPage")
            }
            view.deck.clear()
            icons.discardAfterDismissal()
        }
        panel?.delegate = nil
        panel?.menuBarCover.orderOut(nil)
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        surface = nil
        if hideApp && NSApp.isActive && !NSApp.isHidden {
            hidingAfterDismissal = true
            NSApp.hide(nil)
        }
    }

    private func uninstall(_ removal: ApplicationActions.Removal) {
        // Order out immediately. Starting a fade would leave the panel over
        // the system's Automation prompt or Finder's authentication sheet.
        let operation = FinderTrash(removal) { [weak self] result in
            guard let self else { return }
            finderTrash = nil
            switch result {
            case .moved:
                collections.didUninstall(removal.appID)
                catalog?.removeAll { $0.appID == removal.appID }
                scanPredatesRemoval = scanInFlight
                scan(force: true)
            case .cancelled: break
            case .failed(let message):
                scan()
                reportFailure(message)
            }
        }
        finderTrash = operation
        dismiss()
        operation.start()
    }

    private func launchGroup(_ tile: Tile, confirmed: [AppEntry]? = nil) {
        guard let folder = tile.item.folder, let view = surface, let panel, tile.window === panel,
              panel.isVisible, panel.isKeyWindow, !panel.ignoresMouseEvents, !tile.isHiddenOrHasHiddenAncestor,
              presenting, !inMenu, !inGesture, finderTrash == nil, view.confirmation == nil,
              view.folderPanel == nil, view.appMenu.editor == nil, !view.organizer.dragging,
              let current = view.collections.grid(view.catalog ?? []).compactMap(\.folder).first(where: { $0.id == folder.id }),
              current.title == folder.title, current.isLarge == folder.isLarge,
              current.apps.elementsEqual(folder.apps, by: {
                  $0.iconID == $1.iconID && $0.url == $1.url && $0.version == $1.version
              }) else { return }

        // A previously running app might have quit while the prompt was open.
        // Never add it to the set the user has just approved.
        let plan = groupLauncher.plan(confirmed ?? current.apps)
        if plan.missing > 0 { scan() }
        guard !plan.apps.isEmpty else {
            if plan.missing > 0 { reportFailure("分组中的部分应用已不可用，正在刷新应用列表。") }
            else if plan.pending > 0 { reportFailure("该分组中的应用已在运行或正在启动。") }
            else { reportFailure("该分组中的应用均已运行。") }
            return
        }
        if confirmed == nil && plan.requiresConfirmation {
            let icon = tile.dragImage.map { NSImage(cgImage: $0, size: NSSize(width: 80, height: 80)) }
            // Keep the count visible even for a very long custom group name.
            let name = folder.title.count > 22 ? String(folder.title.prefix(22)) + "…" : folder.title
            view.confirm(icon: icon ?? NSApp.applicationIconImage ?? NSImage(),
                         title: "确定要启动“\(name)”中的 \(plan.apps.count) 个应用吗？",
                         detail: plan.detail, action: "全部启动", destructive: false) { [weak self, weak tile] accepted in
                if accepted, let tile { self?.launchGroup(tile, confirmed: plan.apps) }
            }
            return
        }

        noticeGeneration += 1
        let generation = noticeGeneration
        dismiss()
        groupLauncher.start(plan) { [weak self] failures in
            guard let self, !failures.isEmpty else { return }
            scan()
            guard generation == noticeGeneration else { return }
            let names = failures.prefix(3).map { "“\($0.name)”" }.joined(separator: "、")
            let suffix = failures.count > 3 ? "等 \(failures.count) 个应用" : ""
            reportFailure("无法启动\(names)\(suffix)。")
        }
    }

    private func launch(_ app: AppEntry) {
        guard presenting, surface?.confirmation == nil else { return }
        setVisible(false)
        NSWorkspace.shared.openApplication(at: app.url, configuration: ApplicationActions.launchConfiguration()) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async { self?.launchFailed(app, error: error) }
        }
    }

    func launchFailed(_ app: AppEntry, error: Error) {
        // A delayed failure may arrive during a newer interaction. Refresh
        // the grid only if the scan actually found a changed catalog.
        scan()
        reportFailure("无法打开“\(app.name)”。\(error.localizedDescription)")
    }

    // An asynchronous failure can outlive its panel. Never bring the launcher
    // forward for a message or attach it to a window that is fading out.
    func reportFailure(_ message: String) {
        noticeGeneration += 1
        guard presenting, !inGesture, let surface else {
            pendingFailure = message
            return
        }
        surface.showNotice(message)
    }
}

/// AppKit can order a nonactivating panel's menus on the app's desktop, or
/// under the launcher even when both windows report the same active Space.
@MainActor
private final class LauncherMenuHost: NSObject, NSMenuDelegate {
    private let panel: LauncherPanel
    private let existing: Set<ObjectIdentifier>
    private var attached: [NSWindow] = []

    init(panel: LauncherPanel) {
        self.panel = panel
        existing = Set(NSApp.windows.filter { $0.isVisible && $0.level == .popUpMenu }.map(ObjectIdentifier.init))
    }

    func menuWillOpen(_ menu: NSMenu) {
        for item in menu.items { item.submenu?.delegate = self }
        // AppKit creates the window after this callback, while tracking the menu.
        RunLoop.main.perform(inModes: [.eventTracking, .default]) { [weak self] in
            MainActor.assumeIsolated { self?.attachPopups() }
        }
    }

    private func attachPopups() {
        guard panel.isVisible, panel.isOnActiveSpace else { return }
        for window in NSApp.windows where window.level == .popUpMenu && window.isVisible &&
            window.parent == nil && !window.ignoresMouseEvents &&
            !existing.contains(ObjectIdentifier(window)) && window.frame.intersects(panel.frame) {
            panel.addChildWindow(window, ordered: .above)
            attached.append(window)
        }
    }

    func detach() {
        for window in attached where window.parent === panel { panel.removeChildWindow(window) }
    }
}
