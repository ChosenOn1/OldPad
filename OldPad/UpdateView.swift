#if canImport(Sparkle)
import SwiftUI
import Sparkle

struct UpdateBadge: View {
    @ObservedObject var updates: AppUpdater

    var body: some View {
        if updates.backgroundVersion != nil {
            Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel("有新版本")
        }
    }
}

struct AutomaticUpdateSetting: View {
    @ObservedObject var updates: AppUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic)) {
                HStack { Text("自动更新"); Spacer() }
            }
            .toggleStyle(.switch)
            .accessibilityLabel("自动更新")
            .disabled(!updates.isConfigured || updates.phase == .installing)
            Text("自动下载新版本，退出 OldPad 时安装。")
                .font(.callout).foregroundStyle(.secondary).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 11)
    }
}

struct UpdateView: View {
    @ObservedObject var updates: AppUpdater

    var body: some View {
        VStack(spacing: 12) {
            controls(id: updates.actionID)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func controls(id: UUID) -> some View {
        switch updates.phase {
        case .idle, .failure, .result:
            if case .failure(let message) = updates.phase {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            } else if case .result(let message) = updates.phase {
                Text(message).font(.callout).foregroundStyle(.secondary)
            } else if let version = updates.backgroundVersion {
                Text("发现新版本 \(version)，检查更新以查看详情。").font(.callout)
            }
            Button("检查更新", action: updates.check)
                .disabled(!updates.canCheck)
        case .checking, .downloading, .extracting:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                if updates.preparingAutomatically && !updates.automatic {
                    Text("正在取消自动更新…")
                } else {
                    Text(updates.phase == .checking ? "正在检查更新…" :
                         updates.phase == .downloading ? "正在下载更新…" : "正在验证并解压更新…")
                }
                Spacer()
                if updates.phase != .extracting && !updates.preparingAutomatically {
                    Button("取消") { updates.cancel(id: id) }
                }
            }
            if let fraction = updates.progress {
                ProgressView(value: fraction).accessibilityLabel("更新进度")
            }
        case .available(let version, let notes):
            Text("发现新版本 \(version)").font(.headline)
            if !notes.isEmpty {
                Text(verbatim: notes).font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }
            Text("下载并验证完成后，退出 OldPad 时也可能安装更新。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("跳过此版本") { updates.choose(.skip, id: id) }
                Spacer()
                Button("稍后提醒") { updates.choose(.dismiss, id: id) }
                Button("下载并更新") { updates.choose(.install, id: id) }.buttonStyle(.borderedProminent)
            }
        case .ready:
            if updates.preparingAutomatically {
                Text("OldPad \(updates.backgroundVersion ?? "新版本") 已就绪，退出时将自动安装。")
                    .font(.callout)
            } else {
                Text("更新已就绪。关闭此页将取消本次更新。").font(.callout)
            }
            HStack {
                Button(updates.preparingAutomatically ? "跳过此版本" : "取消更新") {
                    updates.choose(.skip, id: id)
                }
                Button("安装并重启") { updates.choose(.install, id: id) }.buttonStyle(.borderedProminent)
            }
        case .installing:
            HStack {
                ProgressView().controlSize(.small)
                Text("正在安装并重启 OldPad…")
            }
        }
    }
}
#endif
