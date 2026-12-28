import ServiceManagement
import SwiftUI

// ServiceManagement can block on IPC. Keep reads and writes off the main actor.
protocol LoginItemService: Actor {
    var status: SMAppService.Status { get async }
    func setEnabled(_ enabled: Bool) throws
}

private actor MainAppLoginService: LoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }

    func setEnabled(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }
}

@MainActor
final class LoginItem: ObservableObject {
    private let service: any LoginItemService
    private let noticeDelay: Duration
    private var needsRefresh = false
    var canChange: () -> Bool = { false }
    var openSettings = { SMAppService.openSystemSettingsLoginItems() }
    @Published private(set) var status: SMAppService.Status?
    @Published private(set) var busy = false
    @Published private var delayed = false
    @Published private var failed = false

    init(service: any LoginItemService = MainAppLoginService(), noticeDelay: Duration = .seconds(5)) {
        self.service = service
        self.noticeDelay = noticeDelay
    }

    var enabled: Bool { status == .enabled }
    var editable: Bool { !busy && (enabled || status == .notRegistered) }

    var notice: String? {
        if delayed { return "系统响应较慢，可在系统设置中检查登录项。" }
        if status == .requiresApproval { return "请在系统设置的“登录项”中允许 OldPad 登录时打开。" }
        if status == .notFound { return "系统找不到 OldPad 的登录项，请在系统设置中检查。" }
        if failed { return "未能更改登录项，请重试或在系统设置中检查。" }
        return nil
    }

    func refresh() {
        guard !busy else { needsRefresh = true; return }
        update(nil)
    }

    func setEnabled(_ value: Bool) {
        guard editable, value != enabled, canChange() else { return }
        update(value)
    }

    func showSettings() {
        guard canChange(), notice != nil else { return }
        openSettings()
    }

    private func update(_ target: Bool?) {
        busy = true
        failed = false
        let timeout = Task { [weak self, noticeDelay] in
            do { try await Task.sleep(for: noticeDelay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.delayed = true
        }
        Task {
            // The user may have changed the login item in System Settings.
            // Never unregister and re-register an existing item to refresh it.
            let current = await service.status
            if let target, current == status, !needsRefresh, canChange() {
                // An error can mean another process already made the change.
                // Check the effective state on both success and failure.
                try? await service.setEnabled(target)
                status = await service.status
                failed = status != (target ? .enabled : .notRegistered)
            } else {
                status = current
            }
            timeout.cancel()
            delayed = false
            busy = false
            if needsRefresh {
                needsRefresh = false
                refresh()
            }
        }
    }
}

struct LoginItemRow: View {
    @ObservedObject var model: LoginItem

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: Binding(get: { model.enabled }, set: { model.setEnabled($0) })) {
                HStack { Text("登录时启动"); Spacer() }
            }
            .toggleStyle(.switch)
            .frame(minHeight: 40)
            .accessibilityLabel("登录时启动")
            .help("登录 Mac 时在后台启动 OldPad，不自动打开启动台。")
            .disabled(!model.editable)
            if let notice = model.notice {
                HStack {
                    Text(notice).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("前往系统设置", action: model.showSettings)
                }
                .font(.callout).padding(.bottom, 10)
            }
        }.onAppear { model.refresh() }
    }
}
