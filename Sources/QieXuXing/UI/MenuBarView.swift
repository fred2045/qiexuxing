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
            // 大进度环 + 中心倒计时
            ProgressRing(
                progress: state.progress,
                countdownText: Self.countdownText(for: state),
                phase: state.phase
            )
            .frame(width: 130, height: 130)

            Text(Self.statusText(for: state.phase))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            Divider()

            HStack(spacing: 12) {
                Button {
                    onOpenSettings()
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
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

    private static func statusText(for phase: BreakPhase) -> String {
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
                    .font(.system(size: 30, weight: .light, design: .monospaced))
                    .monospacedDigit()
                Text(phase == .working ? "后休息" : "休息")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
