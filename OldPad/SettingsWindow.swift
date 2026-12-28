import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum LauncherIcon: String, CaseIterable {
    case dock = "ShowInDock"
    case menuBar = "ShowInMenuBar"

    var title: String { self == .dock ? "在程序坞显示图标" : "在菜单栏显示图标" }
    var detail: String {
        self == .dock ? "点按图标打开启动台。" : "点按打开或收起启动台，右键点按显示菜单。"
    }
}

enum PinchGesture: String, CaseIterable {
    // Retain the original four-finger preference. An absent key enables either gesture.
    case four = "DisablePinch"
    case five = "DisableFiveFingerPinch"

    var title: String { self == .four ? "四指捏合" : "五指捏合" }

    static func enabled(in defaults: UserDefaults) -> Set<PinchGesture> {
        Set(allCases.filter { !defaults.bool(forKey: $0.rawValue) })
    }

    func setEnabled(_ enabled: Bool, in defaults: UserDefaults) {
        defaults.set(!enabled, forKey: rawValue)
    }
}

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate, NSMenuDelegate, ObservableObject {
    enum Page: String, CaseIterable {
        case general = "通用"
        case gestures = "快捷键与手势"
        case support = "反馈与支持"
        case about = "关于"
        #if DEBUG || OLDPAD_QA
        case eggDebug = "彩蛋调试"
        #endif

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .gestures: return "hand.pinch"
            case .support: return "bubble.left.and.bubble.right"
            case .about: return "info.circle"
            #if DEBUG || OLDPAD_QA
            case .eggDebug: return "calendar.badge.clock"
            #endif
            }
        }
    }

    #if canImport(Sparkle)
    let updates = AppUpdater()
    #endif
    @Published var page = Page.general {
        didSet {
            guard oldValue != page else { return }
            if oldValue == .general { closeCustomSources() }
            if oldValue == .gestures {
                hotKey.cancel()
                closeGuide()
            }
            #if canImport(Sparkle)
            if window != nil && oldValue == .about { updates.leaveAbout() }
            #endif
        }
    }
    @Published var showGuide = false
    #if DEBUG || OLDPAD_QA
    @Published private(set) var debugVisible = false
    @Published private(set) var lockedDate: Date?
    @Published var draftDate = Date()
    var visiblePages: [Page] { Page.allCases.filter { $0 != .eggDebug || debugVisible } }
    var selectedFestival: Festival? { Festival.active(at: draftDate) }
    var onClockChange: (() -> Void)?
    #else
    var visiblePages: [Page] { Page.allCases }
    #endif
    let eggDefaults: UserDefaults
    @Published var hasHiddenApps = false
    @Published var scanning = false
    @Published var customSources: [CustomAppSource] = []
    @Published var customIssues: [String: String] = [:]
    @Published var customSourceError: String?
    @Published var customExpanded = false
    @Published fileprivate private(set) var customNotice: String?
    @Published fileprivate private(set) var resolvingCustomSources = false
    @Published private var customPicker: NSOpenPanel?
    private weak var customMenu: NSMenu?
    private var customMenuHost: PanelMenuHost?
    @Published var linkFailed = false
    @Published private(set) var detection = GestureDetection(pinch: nil, spread: nil)
    @Published private(set) var enabled = Set<PinchGesture>()
    @Published private(set) var connected = false
    @Published private(set) var visibleIcons = Set<LauncherIcon>()
    @Published private(set) var failedIcons = Set<LauncherIcon>()

    private(set) var window: NSWindow?
    private let defaults: UserDefaults
    private var dismissedForThisRun = false
    private var followUp: Task<Void, Never>?
    let loginItem = LoginItem()
    let hotKey: LauncherHotKey
    var readSystem = GestureDetection.read as () -> GestureDetection
    var readMonitor: () -> (enabled: Set<PinchGesture>, connected: Bool) = { ([], false) }
    var setMonitor: (PinchGesture, Bool) -> Void = { _, _ in }
    var retryMonitor: () -> Void = {}
    var applyIcon: (LauncherIcon, Bool) -> Bool = { _, _ in false }
    var manageHidden: () -> Void = {}
    var scan: () -> Void = {}
    var addCustomSources: ([CustomAppSource]) -> Void = { _ in }
    var removeCustomSource: (CustomAppSource) -> Void = { _ in }
    var presentCustomPicker: (NSOpenPanel, NSWindow, @escaping ([URL]) -> Void) -> Void = { panel, host, finish in
        panel.beginSheetModal(for: host) { [weak panel] result in
            finish(result == .OK ? panel?.urls ?? [] : [])
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hotKey = LauncherHotKey(defaults: defaults)
        #if DEBUG && !OLDPAD_QA
        // Debug and Release share a bundle ID. QA already injects a per-run suite.
        eggDefaults = UserDefaults(suiteName: "local.lightpad.launcher.debug.eggs")!
        #else
        eggDefaults = defaults
        #endif
        #if DEBUG || OLDPAD_QA
        lockedDate = FestivalClock.locked(in: eggDefaults)
        #endif
        super.init()
        loginItem.canChange = { [weak self] in self?.isActive(.general) == true }
        #if canImport(Sparkle)
        updates.canInteract = { [weak self] in self?.isActive(.about) == true }
        updates.canChangeAutomatic = { [weak self] in self?.isActive(.general) == true }
        #endif
    }

    private func isActive(_ target: Page) -> Bool {
        page == target && window?.isVisible == true && window?.isKeyWindow == true
    }

    // A slow volume may keep resolving after the sheet closes. Never let that
    // background work block the launcher's shortcut or gesture.
    var isChoosingCustomSource: Bool { customMenu != nil || (customPicker != nil && !resolvingCustomSources) }
    fileprivate var customSourceBusy: Bool { customPicker != nil }

    func menuWillOpen(_ menu: NSMenu) {
        guard page == .general, let window, window.isVisible, window.isOnActiveSpace, customPicker == nil,
              customMenu == nil else { menu.cancelTrackingWithoutAnimation(); return }
        customMenu = menu
        customMenuHost = PanelMenuHost(panel: window)
        customMenuHost?.menuWillOpen(menu)
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === customMenu else { return }
        customMenuHost?.detach()
        customMenuHost = nil
        customMenu = nil
    }

    @objc fileprivate func didSelectSource(_ sender: NSPopUpButton) {
        guard let kind = sender.selectedItem?.representedObject as? CustomAppSource.Kind,
              let owner = sender.window, owner === window else { return }
        // Let the pull-down finish tracking and return key focus before attaching the sheet.
        RunLoop.main.perform(inModes: [.default]) { [weak self, weak owner] in
            MainActor.assumeIsolated {
                guard let self, let owner, owner === self.window, owner.isOnActiveSpace,
                      self.customMenu == nil else { return }
                self.chooseCustomSource(kind)
            }
        }
    }

    func chooseCustomSource(_ kind: CustomAppSource.Kind) {
        guard isActive(.general), let host = window, host.attachedSheet == nil, customPicker == nil else { return }
        customNotice = nil
        let panel = NSOpenPanel()
        panel.title = kind == .app ? "添加应用" : "添加文件夹"
        panel.prompt = "添加"
        panel.canChooseFiles = kind == .app
        panel.canChooseDirectories = kind == .folder
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.resolvesAliases = true
        panel.treatsFilePackagesAsDirectories = false
        if kind == .app {
            panel.allowedContentTypes = [.applicationBundle]
        } else {
            panel.message = "只扫描所选文件夹内的应用，不包含子文件夹。"
        }
        customPicker = panel
        presentCustomPicker(panel, host) { [weak self, weak panel, weak host] urls in
            guard let self, let panel, customPicker === panel, !resolvingCustomSources else { return }
            guard let host, host === window, host.isVisible, page == .general, !urls.isEmpty else {
                customPicker = nil
                return
            }
            resolvingCustomSources = true
            Task { [weak self, weak panel, weak host] in
                let sources = await Self.resolveSources(urls, kind: kind)
                guard let self, let panel, customPicker === panel else { return }
                customPicker = nil
                resolvingCustomSources = false
                guard let host, host === window, host.isVisible, page == .general else { return }
                guard !sources.isEmpty else {
                    customNotice = kind == .app ? "请选择 .app 应用。" : "请选择文件夹。"
                    return
                }
                var known = Set(customSources.map(\.id))
                known.formUnion(AppCatalog.roots.map(\.path))
                let additions = sources.filter { known.insert($0.id).inserted }
                if additions.isEmpty {
                    customNotice = "所选项目已在扫描列表中。"
                } else {
                    addCustomSources(additions)
                }
                customExpanded = !customSources.isEmpty
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak panel] in
                guard let self, let panel, customPicker === panel else { return }
                customPicker = nil
                resolvingCustomSources = false
                customNotice = "访问所选项目超时，请检查磁盘连接后重试。"
            }
        }
    }

    private nonisolated static func resolveSources(_ urls: [URL], kind: CustomAppSource.Kind) async -> [CustomAppSource] {
        urls.compactMap { url in
            guard url.isFileURL else { return nil }
            let target = url.resolvingSymlinksInPath()
            guard (target.pathExtension.lowercased() == "app") == (kind == .app) else { return nil }
            return CustomAppSource(url: target, kind: kind)
        }
    }

    func removeCustomItem(_ source: CustomAppSource) {
        guard isActive(.general), customPicker == nil, customExpanded, customSources.contains(source) else { return }
        customNotice = nil
        removeCustomSource(source)
        if customSources.isEmpty { customExpanded = false }
    }

    private func closeCustomSources() {
        customMenu?.cancelTrackingWithoutAnimation()
        let panel = customPicker
        customPicker = nil
        resolvingCustomSources = false
        if panel?.sheetParent != nil { panel?.cancel(nil) }
        customExpanded = false
        customNotice = nil
    }

    func restoreIcons() {
        for icon in LauncherIcon.allCases {
            let visible = defaults.object(forKey: icon.rawValue) as? Bool ?? (icon == .dock)
            setIcon(icon, visible: visible, persist: false)
        }
    }

    func setIcon(_ icon: LauncherIcon, visible: Bool, persist: Bool = true) {
        guard applyIcon(icon, visible) else {
            failedIcons.insert(icon)
            return
        }
        failedIcons.remove(icon)
        if visible { visibleIcons.insert(icon) } else { visibleIcons.remove(icon) }
        if persist { defaults.set(visible, forKey: icon.rawValue) }
    }

    var needsConnection: Bool { !enabled.isEmpty && !connected }
    var conflict: Bool { enabled.contains(.four) && connected && detection.pinch == true }
    var needsBanner: Bool { conflict && !dismissedForThisRun }

    func dismissBanner() {
        dismissedForThisRun = true
    }

    func refresh() {
        let state = readMonitor()
        let system = readSystem()
        if enabled != state.enabled { enabled = state.enabled }
        if connected != state.connected { connected = state.connected }
        if detection != system { detection = system }
        if !conflict && showGuide { closeGuide() }
    }

    func closeGuide() {
        followUp?.cancel()
        followUp = nil
        showGuide = false
        linkFailed = false
    }

    #if DEBUG || OLDPAD_QA
    func setEggTime(_ date: Date?) {
        guard debugVisible, isActive(.eggDebug) else { return }
        FestivalClock.set(date, in: eggDefaults)
        lockedDate = FestivalClock.locked(in: eggDefaults)
        draftDate = lockedDate ?? Date()
        onClockChange?()
    }
    #endif

    func show(page destination: Page?, on screen: NSScreen?, stayInSpace: Bool = false) {
        refresh()
        #if DEBUG || OLDPAD_QA
        if window == nil || destination == .eggDebug {
            debugVisible = destination == .eggDebug || lockedDate != nil
            draftDate = lockedDate ?? Date()
        }
        #endif
        if destination != nil || window == nil {
            page = destination ?? .general
            showGuide = destination == .gestures && conflict
            linkFailed = false
        }
        if window == nil {
            let frame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 700)
            let size = NSSize(width: min(750, frame.width - 20), height: min(460, frame.height - 20))
            var style: NSWindow.StyleMask = [.titled, .closable, .fullSizeContentView]
            if stayInSpace { style.insert(.nonactivatingPanel) }
            let win = PreferencesPanel(contentRect: NSRect(origin: .zero, size: size),
                                       styleMask: style, backing: .buffered, defer: false)
            win.title = "OldPad 设置"
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isOpaque = false
            win.backgroundColor = .clear
            win.isReleasedWhenClosed = false
            win.hidesOnDeactivate = false
            win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            if stayInSpace { win.collectionBehavior.insert(.canJoinAllApplications) }
            win.delegate = self
            win.hotKey = hotKey
            let hosting = NSHostingView(rootView: SettingsContent(model: self))
            hosting.sizingOptions = []
            hosting.safeAreaRegions = []
            win.contentView = hosting
            win.setContentSize(size)
            win.setFrameOrigin(NSPoint(x: round(frame.midX - win.frame.width / 2),
                                       y: round(frame.midY - win.frame.height / 2)))
            window = win
        }
        guard let window else { return }
        let nonactivating = window.styleMask.contains(.nonactivatingPanel)
        if !nonactivating { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        // A nonactivating panel can be key but still sit behind the active app.
        // Order it once at its normal level, keeping the current full-screen Space.
        if nonactivating { window.orderFrontRegardless() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refresh()
        if page == .general { loginItem.refresh() }
    }

    func windowDidResignKey(_ notification: Notification) {
        hotKey.cancel()
    }

    func windowWillClose(_ notification: Notification) {
        hotKey.cancel()
        (window as? PreferencesPanel)?.hotKey = nil
        closeCustomSources()
        #if canImport(Sparkle)
        if page == .about { updates.leaveAbout() }
        #endif
        closeGuide()
        window = nil
    }

    // Keep the guide visible while Settings is in front. Only check temporarily
    // after a jump, never poll while the launcher is idle in the menu bar.
    func openTrackpad() {
        guard let current = window, isActive(.gestures), conflict, showGuide else { return }
        linkFailed = false
        let locations = ["com.apple.Trackpad-Settings.extension?MoreGestures",
                         "com.apple.Trackpad-Settings.extension", "com.apple.preference.trackpad"]
        guard locations.contains(where: { path in
            guard let url = URL(string: "x-apple.systempreferences:" + path) else { return false }
            return NSWorkspace.shared.open(url)
        }) else {
            linkFailed = true
            return
        }
        followUp?.cancel()
        followUp = Task { [weak self, weak current] in
            for _ in 0..<45 {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, let current, current === window, current.isVisible else { return }
                refresh()
                if current.isKeyWindow || detection.pinch == false { return }
            }
        }
    }
}

private final class PreferencesPanel: NSPanel {
    weak var hotKey: LauncherHotKey?
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func sendEvent(_ event: NSEvent) {
        if isKeyWindow, hotKey?.capture(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        if isKeyWindow, hotKey?.capture(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// Settings follow the window, even when the user has pinned the system icon style.
@MainActor
enum OldPadIcon {
    private static let light = Bundle.main.url(forResource: "OldPad", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }
    static let dark = Bundle.main.url(forResource: "OldPadDark", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    static func image(for scheme: ColorScheme) -> NSImage {
        if scheme == .dark, let dark { return dark }
        return light ?? NSApplication.shared.applicationIconImage ?? NSImage()
    }
}

// Sample the desktop behind this panel, including in a full-screen Space.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// Keep the native pull-down appearance while giving the settings panel access
// to the menu's tracking lifetime in another application's full-screen Space.
private struct CustomSourceButton: NSViewRepresentable {
    let model: SettingsWindow

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.addItem(withTitle: "添加")
        button.item(at: 0)?.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        button.addItem(withTitle: "添加应用…")
        button.lastItem?.representedObject = CustomAppSource.Kind.app
        button.addItem(withTitle: "添加文件夹…")
        button.lastItem?.representedObject = CustomAppSource.Kind.folder
        button.menu?.delegate = model
        button.target = model
        button.action = #selector(SettingsWindow.didSelectSource(_:))
        button.setAccessibilityLabel("添加自定义应用或文件夹")
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        button.isEnabled = context.environment.isEnabled
    }
}

#if DEBUG || OLDPAD_QA
// The macOS SwiftUI time field exposes minutes only. Use the native stepper
// so a preview can also exercise the last second of an activity window.
private struct EggTimeField: NSViewRepresentable {
    @Binding var date: Date

    final class Coordinator: NSObject {
        let value: Binding<Date>
        init(_ value: Binding<Date>) { self.value = value }
        @MainActor @objc func changed(_ field: NSDatePicker) { value.wrappedValue = field.dateValue }
    }

    func makeCoordinator() -> Coordinator { Coordinator($date) }
    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .hourMinuteSecond
        picker.locale = Locale(identifier: "zh_CN")
        picker.calendar = Calendar(identifier: .gregorian)
        picker.dateValue = date
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        picker.setAccessibilityLabel("模拟时间")
        return picker
    }
    func updateNSView(_ picker: NSDatePicker, context: Context) {
        if picker.dateValue != date { picker.dateValue = date }
    }
}
#endif

private struct SettingsContent: View {
    @ObservedObject var model: SettingsWindow
    private let sourceIcons = IconBank()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var appIcon: NSImage { OldPadIcon.image(for: scheme) }
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            ScrollView {
                VStack(alignment: .leading, spacing: model.page == .general ? 15 : 20) {
                    Text(model.page.rawValue)
                        .font(.system(size: 22, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    switch model.page {
                    case .general: general
                    case .gestures: gestures
                    case .support: support
                    case .about: about
                    #if DEBUG || OLDPAD_QA
                    case .eggDebug: eggDebug
                    #endif
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 26).padding(.vertical, 22)
            }
            .id(model.page)
            .scrollBounceBehavior(.basedOnSize)
            .background {
                Color(nsColor: .windowBackgroundColor)
                    .overlay(Color.primary.opacity(scheme == .light ? 0.025 : 0))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(nsImage: appIcon).resizable().frame(width: 54, height: 54)
                    .accessibilityHidden(true)
                Text("OldPad").font(.system(size: 19, weight: .semibold))
            }
            .padding(.leading, 6).padding(.bottom, 13)
            sidebarItems
            Spacer(minLength: 0)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12).padding(.top, 44)
        .frame(width: 200, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { SidebarMaterial().allowsHitTesting(false) }
    }

    private var sidebarItems: some View {
        let pages = model.visiblePages
        let rowHeight: CGFloat = 38
        let spacing: CGFloat = 5
        let index = pages.firstIndex(of: model.page) ?? 0
        return VStack(spacing: spacing) {
            ForEach(pages, id: \.self) { item in
                let selected = item == model.page
                Button { model.page = item } label: {
                    HStack(spacing: 11) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 18)).frame(width: 22)
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        Text(item.rawValue)
                            .fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(selected && contrast == .standard ? Color.accentColor : .primary)
                        Spacer(minLength: 0)
                        #if canImport(Sparkle)
                        if item == .about { UpdateBadge(updates: model.updates) }
                        #endif
                    }
                    .padding(.horizontal, 13).frame(height: rowHeight)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(alignment: .top) {
            selection
                .frame(height: rowHeight)
                .offset(y: CGFloat(index) * (rowHeight + spacing))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: model.page)
    }

    @ViewBuilder private var selection: some View {
        if #available(macOS 26, *), !reduceTransparency, contrast == .standard {
            Capsule().fill(Color.accentColor.opacity(0.08))
                .glassEffect(.regular, in: Capsule())
        } else {
            Capsule().fill(Color.accentColor.opacity(scheme == .dark ? 0.25 : 0.14))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.6 : 0.08)))
        }
    }

    #if DEBUG || OLDPAD_QA
    @ViewBuilder private var eggDebug: some View {
        group("模拟时间") {
            DatePicker("日期", selection: $model.draftDate, displayedComponents: .date)
                .datePickerStyle(.field).frame(minHeight: 42)
            Divider()
            LabeledContent("时间") { EggTimeField(date: $model.draftDate).fixedSize() }
                .frame(minHeight: 42)
            Divider()
            LabeledContent("命中节日", value: model.selectedFestival?.title(at: model.draftDate) ?? "无")
                .frame(minHeight: 42)
        }
        .environment(\.calendar, Calendar(identifier: .gregorian))
        .environment(\.locale, Locale(identifier: "zh_CN"))
        group {
            HStack {
                if let date = model.lockedDate {
                    Label("已锁定", systemImage: "lock.fill").foregroundStyle(Color.accentColor)
                    Spacer()
                    Text(date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)
                        .hour().minute().second().locale(Locale(identifier: "zh_CN"))))
                        .monospacedDigit()
                } else {
                    Label("使用正常时间", systemImage: "clock")
                }
            }.frame(minHeight: 44)
            Divider()
            HStack {
                Button("清除") { model.setEggTime(nil) }
                    .disabled(model.lockedDate == nil)
                Spacer()
                Button("锁定时间") { model.setEggTime(model.draftDate) }
                    .buttonStyle(.borderedProminent)
            }.padding(.vertical, 10)
        }
        hint("下次打开启动台时生效。锁定只影响彩蛋，重启后仍有效。重新锁定会重置调试次数，清除后恢复正常时间。")
    }
    #endif

    @ViewBuilder private var general: some View {
        group("启动") {
            LoginItemRow(model: model.loginItem)
        }
        group("图标显示") {
            ForEach(LauncherIcon.allCases, id: \.self) { icon in
                if icon == .menuBar { Divider() }
                settingToggle(icon.title, isOn: Binding(
                    get: { model.visibleIcons.contains(icon) },
                    set: { model.setIcon(icon, visible: $0) }
                )).help(icon.detail)
                if model.failedIcons.contains(icon) {
                    hint("暂时无法更改图标显示，请重试。")
                }
            }
            if model.visibleIcons.isEmpty {
                hint("两个图标均已隐藏。可在访达中打开 OldPad，再按 ⌘ , 进入设置。")
            }
        }
        group("应用管理") {
            HStack {
                Text("隐藏的应用")
                Spacer()
                Button("管理…", action: model.manageHidden)
                    .accessibilityLabel("管理隐藏的应用")
                    .disabled(!model.hasHiddenApps)
                    .help(model.hasHiddenApps ? "查看或恢复隐藏的应用" : "没有隐藏的应用")
            }.frame(minHeight: 40)
            Divider()
            HStack {
                Text("应用列表")
                Spacer()
                Button(model.scanning ? "扫描中…" : "重新扫描", action: model.scan)
                    .accessibilityLabel(model.scanning ? "扫描中" : "重新扫描应用")
                    .disabled(model.scanning)
            }.frame(minHeight: 40)
            Divider()
            customSources
        }
        #if canImport(Sparkle)
        group("软件更新") {
            AutomaticUpdateSetting(updates: model.updates)
        }
        #endif
    }

    @ViewBuilder private var customSources: some View {
        let count = model.customSources.count
        let unavailable = model.customSources.filter { model.customIssues[$0.id] != nil }.count
        HStack {
            if count == 0 {
                Text("自定义应用")
            } else {
                Button { model.customExpanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(model.customExpanded ? 90 : 0))
                        Text("自定义应用（\(count)）")
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(model.customExpanded ? "已展开" : "已收起")
                if unavailable > 0 && !model.customExpanded {
                    Label {
                        Text("\(unavailable) 项不可用").foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout)
                }
            }
            Spacer()
            if model.resolvingCustomSources { ProgressView().controlSize(.small) }
            CustomSourceButton(model: model)
                .fixedSize()
                .disabled(model.customSourceBusy)
        }
        .frame(minHeight: 40)
        if let message = model.customSourceError ?? model.customNotice { hint(message) }
        if model.customExpanded {
            VStack(spacing: 0) {
                ForEach(model.customSources) { source in
                    Divider()
                    CustomSourceRow(source: source, issue: model.customIssues[source.id], icons: sourceIcons) {
                        model.removeCustomItem(source)
                    }
                }
            }
            .disabled(model.customSourceBusy)
            .onDisappear { sourceIcons.stop(clear: true) }
        }
    }

    @ViewBuilder private var gestures: some View {
        group("快捷键") {
            LauncherHotKeyRow(model: model.hotKey)
        }
        group("触控板") {
            ForEach(PinchGesture.allCases, id: \.self) { gesture in
                if gesture == .five { Divider() }
                settingToggle(gesture.title, isOn: Binding(
                    get: { model.enabled.contains(gesture) },
                    set: { model.setMonitor(gesture, $0) }
                )).help("捏合打开，张开收起。")
            }
            if model.needsConnection {
                Divider()
                HStack {
                    Label("未连接触控板", systemImage: "trackpad").foregroundStyle(.secondary)
                    Spacer()
                    Button("重试连接", action: model.retryMonitor)
                }.frame(minHeight: 44)
            }
        }
        if model.conflict {
            group {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("四指捏合与系统手势冲突").fontWeight(.medium)
                    Spacer()
                    Button(model.showGuide ? "收起指引" : "查看指引") {
                        if model.showGuide { model.closeGuide() } else { model.showGuide = true }
                    }
                }.frame(minHeight: 44)
                if model.showGuide {
                    Divider()
                    GestureGuide(spreadEnabled: model.detection.spread == true, openSettings: model.openTrackpad)
                        .padding(.vertical, 14)
                    if model.linkFailed {
                        hint("无法打开系统设置，请手动前往「触控板」→「更多手势」。")
                    }
                }
            }
        }
    }

    @ViewBuilder private var support: some View {
        group("意见反馈") {
            GitHubRow(title: "提交反馈", path: "/issues")
            Divider()
            HStack(alignment: .top, spacing: 0) {
                Text("联系方式").frame(minHeight: 44)
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 0) {
                    ContactRow(name: "邮箱", symbol: "envelope", value: "shuai9747@gmail.com")
                    ContactRow(name: "QQ群号", symbol: "person.2", value: "462356327")
                }
            }
        }
        group("支持作者") {
            GitHubRow(title: "为项目加星", path: "")
        }
        Text("OldPad 永久免费、完全开源。感谢你的使用与支持。")
            .font(.callout).foregroundStyle(.secondary)
    }

    private var about: some View {
        VStack(spacing: 8) {
            Image(nsImage: appIcon).resizable().frame(width: 82, height: 82)
            Text("OldPad").font(.title.bold())
            Text("版本 " + version).foregroundStyle(.secondary)
            Text("全屏应用启动台")
            #if canImport(Sparkle)
            group { UpdateView(updates: model.updates).padding(.vertical, 15) }
                .padding(.top, 12)
            #endif
        }.frame(maxWidth: .infinity)
    }

    private func settingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack { Text(title); Spacer() }
        }
        .toggleStyle(.switch)
        .accessibilityLabel(title)
        .frame(minHeight: 40)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 10)
    }

    private func group<Content: View>(_ title: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let title {
                Text(title).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary).padding(.leading, 3)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                    shape.fill(scheme == .dark ? Color.white.opacity(0.065) : Color.white.opacity(0.84))
                        .shadow(color: .black.opacity(0.035), radius: 4, y: 1)
                        .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.40 : 0.04)))
                }
                .buttonBorderShape(.capsule)
        }
    }
}

private struct CustomSourceRow: View {
    let source: CustomAppSource
    let issue: String?
    let icons: IconBank
    let remove: () -> Void
    @State private var icon: CGImage?

    var body: some View {
        let name = (source.kind == .app ? source.url.deletingPathExtension() : source.url).lastPathComponent
        HStack(spacing: 10) {
            Group {
                if let icon, issue == nil {
                    Image(decorative: icon, scale: 2).resizable()
                } else {
                    Image(systemName: source.kind == .app ? "app.dashed" : "folder.fill")
                        .font(.system(size: 22)).foregroundStyle(issue == nil ? Color.accentColor : .secondary)
                }
            }
            .frame(width: 28, height: 28).accessibilityHidden(true)
            .task(id: issue) {
                guard issue == nil, source.kind == .app else { return }
                icons.request(source.url, priority: false) { icon = $0 }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).lineLimit(1)
                Text(verbatim: (source.url.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }.help(source.url.path)
            Spacer(minLength: 0)
            if let issue {
                Label {
                    Text("不可用").foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.callout).fixedSize().help(issue).accessibilityHint(issue)
            }
            Button(action: remove) {
                Image(systemName: "minus").frame(width: 22, height: 22).contentShape(Circle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("移除“\(name)”")
            .help("仅从自定义应用中移除，保留磁盘上的文件。")
        }
        .padding(.vertical, 8)
    }
}

private struct ContactRow: View {
    let name: String
    let symbol: String
    let value: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var feedback: (id: UUID, copied: Bool)?
    @State private var pulse = 0

    var body: some View {
        let canScale = !reduceMotion && feedback?.copied == true
        let failure = "复制失败，请手动选中复制"
        let status = feedback.map { $0.copied ? "已复制" : failure }
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityLabel(name)
            Text(verbatim: value).textSelection(.enabled)
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                let copied = pasteboard.setString(value, forType: .string)
                feedback = (UUID(), copied)
                if copied && !reduceMotion { pulse += 1 }
            } label: {
                Image(systemName: feedback?.copied == false ? "exclamationmark.triangle" : "doc.on.doc")
                    .foregroundStyle(feedback?.copied == true ? Color.orange : Color.secondary)
                    .keyframeAnimator(initialValue: CGFloat(1), trigger: pulse) { icon, scale in
                        icon.scaleEffect(canScale ? scale : 1)
                    } keyframes: { _ in
                        CubicKeyframe(1.15, duration: 0.09, endVelocity: 0)
                        CubicKeyframe(0.98, duration: 0.13, endVelocity: 0)
                        CubicKeyframe(1, duration: 0.08)
                    }
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("复制\(name)")
            .accessibilityValue(status ?? "")
            .help(feedback?.copied == false ? failure : "复制\(name)")
            .task(id: feedback?.id) {
                guard let result = feedback else { return }
                do { try await Task.sleep(for: .milliseconds(result.copied ? 600 : 1500)) } catch { return }
                guard feedback?.id == result.id else { return }
                withAnimation(result.copied ? .easeOut(duration: 0.2) : nil) { feedback = nil }
            }
        }
        .frame(minHeight: 44)
    }
}

private struct GitHubRow: View {
    let title: String
    let path: String
    @Environment(\.openURL) private var openURL
    @State private var failed = false

    var body: some View {
        Button {
            let url = URL(string: "https://github.com/ChosenOn1/OldPad" + path)!
            openURL(url) { accepted in failed = !accepted }
        } label: {
            HStack {
                Text(title)
                Spacer()
                Label("GitHub", systemImage: "arrow.up.right")
                    .labelStyle(.titleAndIcon).foregroundStyle(.tint)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if failed {
            Text("无法打开 GitHub，请检查默认浏览器设置。")
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 10)
        }
    }
}
