import AppKit
import QieXuXingCore
import SwiftUI

/// 菜单栏面板：信息展示 + 少数关键交互。用户主动点开，可承载稍多信息，但仍"扫一眼就懂"。
struct MenuBarView: View {
    @ObservedObject var model: AppModel
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    var body: some View {
        let state = model.state
        VStack(spacing: 14) {
            // 品牌露出：点开菜单栏图标的人一眼知道这是哪个 app。
            // 用真实 app 图标（与 Finder/Dock 一致），比抽象符号更能对应上。
            BrandHeader()

            Divider()

            // 大进度环 + 中心倒计时
            ProgressRing(
                progress: state.progress,
                countdownText: Self.countdownText(for: state),
                phase: state.phase
            )
            .frame(width: 130, height: 130)

            // 工作态不显示状态文字（进度环 + 中心"后休息"已足够，避免冗余）；
            // 休息/完成态才显示，用于和"距休息"区分开。
            if state.phase != .working {
                Text(Self.statusText(for: state.phase))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Divider()

            // 设置靠左，退出靠右（分散到两边）。
            HStack {
                Button {
                    onOpenSettings()
                } label: {
                    Label("设置", systemImage: "gearshape")
                }

                Spacer()

                Button(role: .destructive) {
                    onQuit()
                } label: {
                    Label("退出", systemImage: "power")
                }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
        }
        .padding(20)
        .frame(width: 240)
    }

    /// 中心倒计时：工作阶段显示"距休息"，休息/完成态显示"已休息"。
    private static func countdownText(for state: BreakState) -> String {
        switch state.phase {
        case .working:
            return Formatters.mmss(state.secondsUntilBreak)
        case .resting:
            return Formatters.mmss(state.restRemainingSeconds)
        case .restCompleted:
            return Formatters.mmss(state.restElapsedSeconds)
        }
    }

    /// 返回 LocalizedStringKey 而非 String：Text(变量) 会走非本地化重载，
    /// 只有 LocalizedStringKey 才查翻译表。
    private static func statusText(for phase: BreakPhase) -> LocalizedStringKey {
        switch phase {
        case .working:
            return "距下次休息"
        case .resting:
            return "休息中 · 离开屏幕"
        case .restCompleted:
            return "已休息 · 动动键鼠继续"
        }
    }
}

/// 面板品牌条：真实 app 图标 + 名字。让人一眼认出这是"且徐行"，
/// 而不是一个匿名的倒计时工具。图标保留原色（非模板），与 Finder/Dock 一致。
private struct BrandHeader: View {
    var body: some View {
        HStack(spacing: 8) {
            appIcon
            Text("且徐行")
                .font(.system(size: 13, weight: .semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var appIcon: some View {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .frame(width: 20, height: 20)
        }
    }
}

/// 进度环：环填充 = 工作进度；中心显示倒计时。
private struct ProgressRing: View {
    let progress: Double
    let countdownText: String
    let phase: BreakPhase

    private var ringColor: Color {
        switch phase {
        case .working: return .accentColor
        case .resting, .restCompleted: return .green
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(ringColor.opacity(0.18), lineWidth: 10)
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(ringColor, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.5), value: progress)

            VStack(spacing: 2) {
                Text(countdownText)
                    .font(MonoFont.system(size: 30, weight: .light))
                    .lineLimit(1)
                Text(phase == .working ? LocalizedStringKey("后休息") : LocalizedStringKey("休息"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
