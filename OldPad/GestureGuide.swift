import SwiftUI

/// A native illustration, not a screenshot of the user's System Settings.
/// Neither the highlighted switch nor the tabs can change system preferences.
struct GestureGuide: View {
    let spreadEnabled: Bool
    let openSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private final class PreviewState: ObservableObject {
        @Published var active = false
        @Published var replay = 0
    }
    @StateObject private var preview = PreviewState()
    private let target = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? "App" : "启动台"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("系统设置").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                Text("触控板")
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                Text("更多手势").fontWeight(.semibold)
                Spacer()
                if !reduceMotion {
                    Button { preview.replay += 1 } label: {
                        Label("重播示意", systemImage: "arrow.counterclockwise")
                    }.buttonStyle(.link).font(.caption)
                } else {
                    Text("操作示意").font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 5) {
                HStack(spacing: 0) {
                    ForEach(["光标与点按", "滚动与缩放", "更多手势"], id: \.self) { tab in
                        Text(tab).font(.caption).frame(maxWidth: .infinity).padding(.vertical, 4)
                            .foregroundStyle(tab == "更多手势" ? Color.white : .primary)
                            .background(tab == "更多手势" ? Color.accentColor : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                    }
                }.padding(2).background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6)).padding(.horizontal, 14)
                row(target, action: "捏拢拇指和其他三指", highlight: true, on: preview.active)
                row("显示桌面", action: "张开拇指和其他三指", highlight: false, on: spreadEnabled)
            }
            .padding(10)
            .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            .allowsHitTesting(false).accessibilityHidden(true)
            .task(id: preview.replay) {
                guard !reduceMotion else { preview.active = false; return }
                preview.active = true
                do { try await Task.sleep(for: .milliseconds(1050)) } catch { return }
                withAnimation(.easeInOut(duration: 0.27)) { preview.active = false }
            }
            Text("关闭「\(target)」下的「捏拢拇指和其他三指」，保留「显示桌面」原有设置。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(action: openSettings) {
                    Label("前往系统设置", systemImage: "arrow.up.forward")
                }.buttonStyle(.borderedProminent).controlSize(.regular)
            }
        }
    }

    private func row(_ title: String, action: String, highlight: Bool, on: Bool) -> some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(action).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Spacer()
            if highlight {
                Text(preview.active ? "关闭这里" : "保持关闭").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                Image(systemName: "arrow.right").foregroundStyle(.tint)
                    .offset(x: preview.active ? -4 : 1)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: preview.active)
            }
            Capsule().fill(on ? Color.accentColor : Color.secondary.opacity(0.35))
                .frame(width: 31, height: 18)
                .overlay {
                    Circle().fill(.white).frame(width: 15, height: 15)
                        .shadow(radius: 0.8, y: 0.5).offset(x: on ? 6.5 : -6.5)
                }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(highlight ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(highlight ? Color.accentColor : .clear, lineWidth: 1.4))
    }
}
