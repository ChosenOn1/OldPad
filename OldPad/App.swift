import AppKit
import Carbon.HIToolbox
import QuartzCore

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let icons = IconBank()
    let groupLauncher = GroupLauncher()
    #if OLDPAD_QA
    private let eventTime = EventTime(periods: [])
    let settings = SettingsWindow(defaults: UserDefaults(suiteName: "OldPad.QA.settings." + UUID().uuidString)!)
    #else
    private let eventTime = EventTime(periods: [Festival.periods])
    let settings = SettingsWindow()
    #endif
    private var checkedOpening = false
    private var noticeGeneration = 0
    private var collections = CollectionStore(defaults: nil)
    private var blockWindow: LaunchBlockWindow?
    private var ready = false
    private let monitor = PinchMonitor()
    private let transition = Motion()
    private let scanQueue = DispatchQueue(label: "local.oldpad.scan", qos: .userInitiated)
    // A stronger request subsumes any weaker requests waiting for the same scan.
    private enum ScanRequest: Int { case automatic, reload, invalidate }
    private var scanInFlight = false
    private var pendingScan: ScanRequest?
    #if OLDPAD_QA
    var eggPreview: EggPreview?
    private(set) var completedScans = 0
    func simulateScanEvent() { scan() }
    #endif
    private var refreshTask: DispatchWorkItem?
    private var sourceMonitor: AppSourceMonitor?
    private var sources = AppSources(defaults: nil)
    private var checkingLaunch: UUID?
    private var lastScan: TimeInterval = 0
    private(set) var catalog: [AppEntry]?
    private var wallpaperURL: URL?
    private var wallpaper: CGImage?
    private lazy var fallback = Wallpaper.dusk()
    private(set) var status: NSStatusItem?
    private var legacyDockAppearance: NSKeyValueObservation?
    private var listener: EventHandlerRef?
    var shortcut: String { settings.hotKey.active?.label ?? "" }
    private var statusTip: String { "OldPad  \(shortcut)    右键显示菜单" }
    var gestureReady: Bool { monitor.isConnected }
    private(set) var panel: LauncherPanel?
    private(set) var surface: Surface?
    private var visibility: CGFloat = 0
    private var presenting = false
    private var pendingNotice: (message: String, kind: NoticeKind)?
    private var finderTrash: FinderTrash?
    private weak var trackingMenu: NSMenu?
    private var openSettingsAfterMenu = false
    private var inMenu: Bool { trackingMenu != nil }
    private var inGesture = false
    private var hidingAfterDismissal = false
    private var page = 0

    static func main() {
        #if OLDPAD_QA
        _ = WindowTestMode.selected
        #endif
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let showPanel = !UpdateRelaunch.consume() && LaunchPolicy.shouldShowPanel(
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
        sources = AppSources(defaults: .standard)
        #endif
        collections.onStorageFailure = { [weak self] message in self?.reportFailure(message) }
        groupLauncher.isCurrent = { [weak self] app in
            guard let self, sources.includes(app), collections.containsIcon(app, includingHidden: false) else { return false }
            return catalog?.contains { $0.appID == app.appID && $0.url == app.url && $0.version == app.version } == true
        }
        page = UserDefaults.standard.integer(forKey: "LastPage")
        ready = true
        scan()
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(volumesChanged),
                                                               name: name, object: nil)
        }
        registerShortcut()
        configureSettings()
        #if DEBUG || OLDPAD_QA
        settings.onClockChange = { [weak self] in self?.eventTime.cancel() }
        #endif
        #if canImport(Sparkle) && !OLDPAD_QA
        settings.updates.onInstallerLaunch = { [weak self] in
            guard let self, panel != nil else { return }
            inGesture = false
            monitor.cancelUntilLift()
            trackingMenu?.cancelTracking()
            dismiss(hideApp: false)
        }
        settings.updates.start()
        #endif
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
            guard let self, canPresentLauncher, !inMenu, NSApp.modalWindow == nil else { return }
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
        settings.hotKey.cancelTap()
        // Nonactivating panels track their own key status independently of the app.
        guard panel?.opensWithoutActivation != true else { return }
        closeOnFocusLoss()
    }

    @objc private func activeSpaceChanged(_ notification: Notification) {
        settings.hotKey.cancelTap()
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

    #if canImport(Sparkle)
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        settings.updates.applicationShouldTerminate(sender)
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        guard ready else { return }
        #if canImport(Sparkle)
        settings.updates.applicationWillTerminate()
        #endif
        groupLauncher.cancelAll()
        eventTime.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        finderTrash = nil
        settings.window?.close()
        dismiss()
        monitor.stop()
        settings.hotKey.stop()
        if let listener { RemoveEventHandler(listener) }
        sourceMonitor = nil
        refreshTask?.cancel()
    }

    private func registerShortcut() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotID = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotID) == noErr,
                  hotID.signature == LauncherHotKey.signature else { return OSStatus(eventNotHandledErr) }
            let id = hotID.id
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.handleHotKey(id) }
            return noErr
        }, 1, &kind, nil, &listener)
        settings.hotKey.didChange = { [weak self] in
            guard let self else { return }
            status?.button?.toolTip = statusTip
        }
        settings.hotKey.onDoubleOption = { [weak self] in
            guard let self, !inMenu else { return }
            toggle()
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(resetOptionTap),
            name: NSWorkspace.willSleepNotification, object: nil)
        settings.hotKey.start(handlerAvailable: result == noErr)
    }

    @objc private func resetOptionTap() { settings.hotKey.cancelTap() }

    func handleHotKey(_ id: UInt32) {
        guard case .chord(let chord) = settings.hotKey.active, chord.id == id else { return }
        // The current combination goes through Carbon instead of the field recorder.
        if settings.hotKey.recording { settings.hotKey.cancel() }
        else { toggle() }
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
                guard let self, let window, settings.window === window, !settings.isChoosingCustomSource,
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
        button.toolTip = statusTip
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
        let originalPanel = panel
        let originalSettings = settings.window
        let launcher = window as? LauncherPanel
        let host = launcher.flatMap { PanelMenuHost(panel: $0) }
        trackingMenu = menu
        if let host { menu.delegate = host }
        menu.popUp(positioning: nil, at: point, in: anchor)
        host?.detach()
        trackingMenu = nil

        // Let AppKit finish tracking and release the popup before retiring its owner.
        if openSettingsAfterMenu {
            openSettingsAfterMenu = false
            if panel === originalPanel, settings.window === originalSettings,
               window.isVisible, window.isOnActiveSpace, panel?.isOnActiveSpace != false {
                presentSettings()
            }
        }
        if let launcher, launcher === panel, launcher.opensWithoutActivation, !launcher.isKeyWindow {
            perform(#selector(checkPanelFocus(_:)), with: launcher, afterDelay: 0, inModes: [.default])
        }
    }

    private var canOpenManagementMenu: Bool {
        !settings.isChoosingCustomSource && finderTrash == nil && !inGesture && (surface == nil || presenting)
    }

    private var canShowSettings: Bool {
        canOpenManagementMenu && surface?.canOpenSettings != false
    }

    private func configureSettings() {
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
        settings.customSources = sources.items
        settings.customSourceError = sources.error
        settings.addCustomSources = { [weak self] additions in
            guard let self else { return }
            updateSources(sources.items + additions)
        }
        settings.removeCustomSource = { [weak self] source in
            guard let self else { return }
            updateSources(sources.items.filter { $0 != source })
        }
    }

    @objc private func openSettings(_ item: NSMenuItem) {
        if let trackingMenu {
            guard item.menu === trackingMenu else { return }
            openSettingsAfterMenu = true
        } else {
            presentSettings()
        }
    }

    private func presentSettings(page: SettingsWindow.Page? = nil) {
        guard canShowSettings else { return }
        let screen = panel?.screen ?? targetScreen()
        let stayInSpace = panel?.opensWithoutActivation == true
        // Retire both full-screen windows before showing the settings window.
        // Hiding the entire app here would also hide the window we're about to open.
        if panel != nil { dismiss(hideApp: false) }
        settings.hasHiddenApps = canManageHiddenApps
        settings.scanning = scanInFlight
        settings.show(page: page, on: screen, stayInSpace: stayInSpace)
    }

    private var canManageHiddenApps: Bool {
        canOpenManagementMenu && surface?.canManageApps != false &&
            collections.hasHiddenApps(in: surface?.catalog ?? catalog ?? [])
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "OldPad")
        @discardableResult
        func entry(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        if finderTrash != nil {
            menu.addItem(withTitle: "正在等待访达处理卸载…", action: nil, keyEquivalent: "")
            menu.addItem(.separator())
        }
        let preferences = entry("设置…", #selector(openSettings(_:)))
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
                reportNotice("应用列表正在更新，请稍后重试。", kind: .info)
                return
            }
            if collections.confirmRecovery() {
                reportNotice("已保存当前布局，原始记录已保留。", kind: .success)
                scan(.reload)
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
        scan(.reload)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func updateSources(_ entries: [CustomAppSource]) {
        guard settings.page == .general, settings.window?.isVisible == true else { return }
        let changed = sources.update(entries)
        settings.customSourceError = sources.error
        guard changed else { return }
        settings.customSources = sources.items
        settings.customIssues = settings.customIssues.filter { key, _ in sources.items.contains { $0.id == key } }
        // The user can reopen the launcher before the replacement scan finishes.
        catalog?.removeAll { !sources.includes($0) }
        scan(.invalidate)
    }

    @objc private func volumesChanged(_ notification: Notification) {
        if !sources.items.isEmpty { scheduleScan() }
    }

    private func scheduleScan() {
        refreshTask?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.scan() }
        refreshTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: task)
    }

    private func scan(_ request: ScanRequest = .automatic) {
        guard ready else { return }
        guard !scanInFlight else {
            if let pendingScan, pendingScan.rawValue >= request.rawValue { return }
            pendingScan = request
            return
        }
        scanInFlight = true
        if settings.window != nil && !settings.scanning { settings.scanning = true }
        let entries = sources.items
        scanQueue.async { [weak self] in
            let monitor = AppSourceMonitor(sources: entries) { [weak self] in self?.scheduleScan() }
            #if OLDPAD_QA
            let defaults: UserDefaults? = nil
            #else
            let defaults = UserDefaults.standard
            #endif
            let result = autoreleasepool {
                AppCatalog.discover(sources: entries, defaults: defaults, watchInstallation: monitor.watchInstallation)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scanInFlight = false
                let next = pendingScan
                pendingScan = nil
                // A source edit or Finder removal invalidates both the entries
                // and the installation history captured before that change.
                if next == .invalidate {
                    scan(.invalidate)
                    return
                }
                #if OLDPAD_QA
                completedScans += 1
                #endif
                // A write can land between reading a missing file and watching
                // it. Recheck each new stage once, then wait for file events.
                let recheck = !monitor.pendingInstallations.isSubset(of: sourceMonitor?.pendingInstallations ?? [])
                sourceMonitor = monitor
                if collections.recovery == nil { result.persistHistory() }
                if settings.customIssues != result.issues { settings.customIssues = result.issues }
                let results = result.apps
                lastScan = CACurrentMediaTime()
                let changed = catalog?.elementsEqual(results) {
                    $0.url == $1.url && $0.name == $1.name && $0.isCustom == $1.isCustom &&
                    $0.layoutID == $1.layoutID && $0.version == $1.version
                } != true
                catalog = results
                if settings.window != nil {
                    if next == nil { settings.scanning = false }
                    settings.hasHiddenApps = collections.hasHiddenApps(in: results)
                }
                if request != .automatic || changed {
                    if request != .automatic { icons.stop(clear: true) }
                    surface?.refresh(results)
                }
                if let next {
                    scan(next)
                } else if recheck {
                    scheduleScan()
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

    func targetScreen() -> NSScreen? {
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
        // Freeze the schedule once. An asynchronous time sample is for a later opening.
        #if DEBUG || OLDPAD_QA
        let clock = settings.lockedDate ?? eventTime.currentDate
        let localDate = settings.lockedDate ?? Date()
        let counters = FestivalClock.counters(in: settings.eggDefaults)
        #else
        let clock = eventTime.currentDate
        let localDate = Date()
        let counters = settings.eggDefaults
        #endif
        let festival = clock.flatMap { Festival.active(at: $0) }
        let allowed = EggKind.selected(for: festival)
        var daily = allowed.contains(.dailyIcon)
        #if OLDPAD_QA
        if settings.lockedDate == nil {
            view.eggs.preview = eggPreview
            daily = eggPreview?.icon != nil
        }
        #endif
        view.eggs.configure(festival, at: localDate, festivalDate: clock, defaults: counters, daily: daily)
        view.moonNight = allowed.contains(.moon) && EggSchedule.isMoonNight(clock ?? localDate)
        #if OLDPAD_QA
        if settings.lockedDate == nil { view.moonNight = eggPreview?.moon == true }
        #endif
        view.setGestureBanner(visible: settings.needsBanner)
        monitor.setDragDetection(true)
        view.activeDragContact = { [weak monitor] in monitor?.activeDragContact }
        view.onMenu = { [weak self] anchor in self?.showMenu(anchor) }
        view.onContextMenu = { [weak self, weak view] menu, point in
            guard let self, let view, surface === view, presenting, !inGesture else { return }
            presentMenu(menu, at: point, in: view)
        }
        view.onSettings = { [weak self, weak view] in
            guard let self, let view, surface === view else { return }
            presentSettings()
        }
        #if DEBUG || OLDPAD_QA
        view.onEggDebug = { [weak self, weak view] in
            guard let self, let view, surface === view, presenting, !inMenu else { return }
            presentSettings(page: .eggDebug)
        }
        #endif
        view.onGestureGuide = { [weak self, weak view] in
            guard let self, let view, surface === view else { return }
            presentSettings(page: .gestures)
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
        view.onFailure = { [weak self] message in self?.reportNotice(message, kind: .warning) }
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

    func toggle() {
        dismissIfOffSpace()
        guard !inGesture, NSApp.modalWindow == nil else { return }
        setVisible(!presenting)
    }

    private var canPresentLauncher: Bool {
        #if canImport(Sparkle)
        if settings.updates.launchingInstaller { return false }
        #endif
        return finderTrash == nil && !settings.isChoosingCustomSource
    }

    func setVisible(_ show: Bool) {
        guard ready, !show || canPresentLauncher else { return }
        dismissIfOffSpace()
        inGesture = false
        if show { prepare() }
        guard let surface else { return }
        presenting = show
        panel?.setRefreshActive(show)
        // Cancelling a confirmation or drag can immediately refresh the grid.
        // Those callbacks must see a closing window before restoring any art.
        panel?.ignoresMouseEvents = !show
        if !show {
            surface.refreshEggVisibility()
            checkingLaunch = nil
            surface.confirmation?.cancel()
            surface.appMenu.finishEditing(commit: true)
            surface.organizer.cancel()
        } else if let pending = pendingNotice {
            pendingNotice = nil
            surface.showNotice(pending.message, kind: pending.kind)
        } else if let recovery = collections.recovery {
            surface.showNotice(recovery.message, kind: .warning)
        }
        let start = visibility
        let end: CGFloat = show ? 1 : 0
        let duration = (show ? 0.19 : 0.15) * Double(abs(end-start))
        transition.animate(in: surface, duration: duration) { [weak self] t in
            guard let self else { return }
            render(start+(end-start)*(1-(1-t)*(1-t)*(1-t)))
            guard t == 1 else { return }
            if !show { dismiss() }
            else if !checkedOpening {
                checkedOpening = true
                #if DEBUG || OLDPAD_QA
                if settings.lockedDate == nil { eventTime.panelDidOpen() }
                #else
                eventTime.panelDidOpen()
                #endif
                surface.eggs.opened(in: surface)
            } else {
                // A fast reversal can reuse the same window before dismiss() runs.
                surface.refreshEggVisibility()
            }
        }
    }

    private func dismiss(hideApp: Bool = true) {
        checkedOpening = false
        surface?.eggs.dismiss()
        checkingLaunch = nil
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
                scan(.invalidate)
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
            if plan.missing > 0 { reportNotice("分组中的部分应用已不可用，正在刷新应用列表。", kind: .warning) }
            else if plan.pending > 0 { reportNotice("该分组中的应用已在运行或正在启动。", kind: .info) }
            else { reportNotice("该分组中的应用均已运行。", kind: .info) }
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
        guard presenting, let view = surface, view.confirmation == nil else { return }
        checkingLaunch = nil
        guard app.isCustom else { openApplication(app); return }

        // A removable volume can disappear while its icon is still visible.
        // Validate off the main thread before dismissing the launcher.
        let token = UUID()
        checkingLaunch = token
        let query = view.query
        let folder = view.folderPanel.map(ObjectIdentifier.init)
        let finish: (Bool) -> Void = { [weak self, weak view] valid in
            guard let self, checkingLaunch == token else { return }
            checkingLaunch = nil
            guard let view, surface === view, presenting, !inMenu, !inGesture,
                  view.confirmation == nil, !view.organizer.dragging, view.appMenu.editor == nil,
                  view.query == query, view.folderPanel.map(ObjectIdentifier.init) == folder else { return }
            guard valid, sources.includes(app),
                  catalog?.contains(where: { $0.appID == app.appID && $0.url == app.url && $0.version == app.version }) == true
            else {
                reportNotice("“\(app.name)”暂时不可用，请检查应用位置或磁盘连接。", kind: .warning)
                scan(.reload)
                return
            }
            openApplication(app)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let valid = AppCatalog.isCurrentCustomApp(app)
            DispatchQueue.main.async { finish(valid) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish(false) }
    }

    private func openApplication(_ app: AppEntry) {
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

    func reportFailure(_ message: String) {
        reportNotice(message, kind: .error)
    }

    // An asynchronous result can outlive its panel. Keep the latest message
    // and its kind without opening the launcher or interrupting a transition.
    private func reportNotice(_ message: String, kind: NoticeKind) {
        noticeGeneration += 1
        guard presenting, !inGesture, let surface else {
            pendingNotice = (message, kind)
            return
        }
        surface.showNotice(message, kind: kind)
    }
}
