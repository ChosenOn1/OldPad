import AppKit
import SwiftUI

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
final class SettingsWindow: NSObject, NSWindowDelegate, ObservableObject {
    enum Page: String, CaseIterable {
        case gestures = "快捷键与手势"
        case icons = "程序坞与菜单栏"
        case apps = "应用管理"
        case support = "反馈与支持"
        case about = "关于"

        var symbol: String {
            switch self {
            case .gestures: return "hand.pinch"
            case .icons: return "dock.rectangle"
            case .apps: return "square.grid.2x2"
            case .support: return "bubble.left.and.bubble.right"
            case .about: return "info.circle"
            }
        }
    }

    @Published var page = Page.gestures
    @Published var showGuide = false
    @Published var hasHiddenApps = false
    @Published var scanning = false
    @Published var linkFailed = false
    @Published var gitHubNotice: UUID?
    @Published private(set) var detection = GestureDetection(pinch: nil, spread: nil)
    @Published private(set) var enabled = Set<PinchGesture>()
    @Published private(set) var connected = false
    @Published private(set) var visibleIcons = Set<LauncherIcon>()
    @Published private(set) var failedIcons = Set<LauncherIcon>()

    private(set) var window: NSWindow?
    private let defaults: UserDefaults
    private var dismissedForThisRun = false
    private var followUp: Task<Void, Never>?
    var shortcut = ""
    var readSystem = GestureDetection.read as () -> GestureDetection
    var readMonitor: () -> (enabled: Set<PinchGesture>, connected: Bool) = { ([], false) }
    var setMonitor: (PinchGesture, Bool) -> Void = { _, _ in }
    var retryMonitor: () -> Void = {}
    var applyIcon: (LauncherIcon, Bool) -> Bool = { _, _ in false }
    var manageHidden: () -> Void = {}
    var scan: () -> Void = {}

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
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
        let prior = conflict
        let state = readMonitor()
        let system = readSystem()
        if enabled != state.enabled { enabled = state.enabled }
        if connected != state.connected { connected = state.connected }
        if detection != system { detection = system }
        if prior != conflict { showGuide = conflict }
    }

    func show(guide: Bool, on screen: NSScreen?, stayInSpace: Bool = false) {
        refresh()
        if guide || window == nil {
            page = .gestures
            showGuide = guide || conflict
            linkFailed = false
        }
        if window == nil {
            let frame = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 900, height: 700)
            let size = NSSize(width: min(716, frame.width - 20), height: min(570, frame.height - 62))
            var style: NSWindow.StyleMask = [.titled, .closable]
            if stayInSpace { style.insert(.nonactivatingPanel) }
            let win = PreferencesPanel(contentRect: NSRect(origin: .zero, size: size),
                                       styleMask: style, backing: .buffered, defer: false)
            win.title = "OldPad 设置"
            win.isReleasedWhenClosed = false
            win.hidesOnDeactivate = false
            win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            if stayInSpace { win.collectionBehavior.insert(.canJoinAllApplications) }
            win.delegate = self
            let hosting = NSHostingView(rootView: SettingsContent(model: self))
            hosting.sizingOptions = []
            win.contentView = hosting
            win.setContentSize(size)
            win.setFrameOrigin(NSPoint(x: round(frame.midX - win.frame.width / 2),
                                       y: round(frame.midY - win.frame.height / 2)))
            window = win
        }
        if window?.styleMask.contains(.nonactivatingPanel) != true {
            NSApp.activate(ignoringOtherApps: true)
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        refresh()
    }

    func windowWillClose(_ notification: Notification) {
        followUp?.cancel()
        followUp = nil
        gitHubNotice = nil
        window = nil
    }

    // Keep the guide visible while Settings is in front. Only check temporarily
    // after a jump, never poll while the launcher is idle in the menu bar.
    func openTrackpad() {
        guard let current = window, current.isVisible, page == .gestures, showGuide else { return }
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
    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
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

private struct SettingsContent: View {
    @ObservedObject var model: SettingsWindow
    @Environment(\.colorScheme) private var colorScheme
    private var appIcon: NSImage { OldPadIcon.image(for: colorScheme) }
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(model.page.rawValue).font(.title2.bold())
                    switch model.page {
                    case .gestures: gestures
                    case .icons: icons
                    case .apps: apps
                    case .support: support
                    case .about: about
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }.id(model.page).scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var sidebar: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Image(nsImage: appIcon).resizable().frame(width: 37, height: 37)
                Text("OldPad").font(.system(size: 17, weight: .semibold))
                Spacer()
            }.padding(.leading, 5).padding(.bottom, 14)
            ForEach(SettingsWindow.Page.allCases, id: \.self) { item in
                let selected = item == model.page
                Button { model.page = item } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.symbol)
                            .frame(width: 18)
                        Text(item.rawValue)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(selected ? Color.white : .primary)
                    .padding(.horizontal, 10).frame(height: 33)
                    .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 20)
        .frame(width: 171).background(.thinMaterial)
    }

    @ViewBuilder private var gestures: some View {
        box {
            HStack {
                Text("打开或收起启动台")
                Spacer()
                Text(model.shortcut.isEmpty ? "快捷键已被占用" : model.shortcut)
                    .padding(.vertical, 3).padding(.horizontal, 9)
                    .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 5))
            }
            ForEach(PinchGesture.allCases, id: \.self) { gesture in
                Divider()
                Toggle(isOn: Binding(
                    get: { model.enabled.contains(gesture) },
                    set: { model.setMonitor(gesture, $0) }
                )) {
                    HStack {
                        description(gesture.title, "捏合打开，张开收起。")
                        Spacer()
                    }
                }
                .toggleStyle(.switch)
                .accessibilityLabel(gesture.title)
            }
        }
        box {
            HStack {
                Image(systemName: status.icon).foregroundStyle(status.color)
                Text(status.label).fontWeight(.semibold)
                Spacer()
                if model.needsConnection {
                    Button("重试连接", action: model.retryMonitor)
                } else {
                    Button(model.showGuide ? "收起指引" : "查看指引") { model.showGuide.toggle() }
                        .buttonStyle(.link)
                }
            }
            if model.showGuide && !model.needsConnection {
                Divider()
                GestureGuide(detection: model.detection, openSettings: model.openTrackpad)
                if model.linkFailed {
                    Text("无法打开系统设置，请手动前往「触控板」→「更多手势」。")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
        }
        if model.enabled.contains(.four) && model.connected && model.detection.spread == true {
            Text("四指张开也会触发系统的「显示桌面」。可按使用习惯保留。")
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 3)
        }
    }

    private var status: (icon: String, label: String, color: Color) {
        if model.needsConnection { return ("trackpad", "未连接触控板", .secondary) }
        guard model.enabled.contains(.four) else { return ("hand.raised", "OldPad 四指捏合已关闭", .secondary) }
        switch model.detection.pinch {
        case true: return ("exclamationmark.triangle.fill", "四指捏合与系统手势冲突", .orange)
        case false: return ("checkmark.circle.fill", "未检测到四指捏合冲突", .green)
        default: return ("questionmark.circle", "请检查系统的四指捏合设置", .secondary)
        }
    }

    @ViewBuilder private var icons: some View {
        box {
            ForEach(LauncherIcon.allCases, id: \.self) { icon in
                if icon == .menuBar { Divider() }
                Toggle(isOn: Binding(
                    get: { model.visibleIcons.contains(icon) },
                    set: { model.setIcon(icon, visible: $0) }
                )) {
                    HStack {
                        description(icon.title, icon.detail)
                        Spacer()
                    }
                }
                .toggleStyle(.switch)
                .accessibilityLabel(icon.title)
                if model.failedIcons.contains(icon) {
                    Text("暂时无法更改图标显示，请重试。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        if model.visibleIcons.isEmpty {
            Text("两个图标均已隐藏。可在访达中打开 OldPad，再按 ⌘ , 进入设置。")
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 3)
        }
    }

    @ViewBuilder private var apps: some View {
        box {
            HStack {
                description("隐藏的应用", model.hasHiddenApps ? "查看已隐藏的应用，或将它们恢复到启动台。" : "没有隐藏的应用。")
                Spacer()
                Button("管理隐藏的应用", action: model.manageHidden).disabled(!model.hasHiddenApps)
            }
            Divider()
            HStack {
                description("应用列表", "安装或卸载应用后，可以手动刷新列表。")
                Spacer()
                Button(model.scanning ? "扫描中…" : "重新扫描应用", action: model.scan).disabled(model.scanning)
            }
        }
    }

    private var support: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 10) {
                Text("意见反馈").font(.headline)
                box {
                    gitHubRow("提交反馈")
                    Divider()
                    HStack {
                        Text("联系方式")
                        Spacer()
                        Text("待添加").foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("支持作者").font(.headline)
                Text("OldPad 永久免费、永久开源。\n如果你也喜欢的话，欢迎在 GitHub 上为项目加星。")
                    .font(.callout).foregroundStyle(.secondary).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                box { gitHubRow("为项目加星") }
                if let notice = model.gitHubNotice {
                    Text("GitHub 仓库尚未创建")
                        .font(.callout).foregroundStyle(.secondary)
                        .task(id: notice) {
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            if model.gitHubNotice == notice { model.gitHubNotice = nil }
                        }
                }
            }
        }
        .padding(.top, 6)
        .onDisappear { model.gitHubNotice = nil }
    }

    private func gitHubRow(_ action: String) -> some View {
        Button { model.gitHubNotice = UUID() } label: {
            HStack {
                Text("GitHub")
                Spacer()
                Text(action).foregroundStyle(Color(nsColor: .linkColor))
            }
            .contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(.plain)
        .accessibilityHint("GitHub 仓库尚未创建")
    }

    private var about: some View {
        VStack(spacing: 10) {
            Image(nsImage: appIcon).resizable().frame(width: 100, height: 100)
            Text("OldPad").font(.title.bold())
            Text("版本 " + version).foregroundStyle(.secondary)
            Text("全屏应用启动台").padding(.top, 10)
        }.frame(maxWidth: .infinity).padding(.top, 40)
    }

    private func description(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func box<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(.background, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.10), lineWidth: 1))
    }
}
