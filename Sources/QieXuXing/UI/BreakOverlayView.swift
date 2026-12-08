import QieXuXingCore
import SwiftUI

/// 全屏遮罩内容：核心强提醒界面。"一眼看懂、零文字说明"。
///
/// 三种形态：
/// 1. resting + 禁点期：按钮可见但置灰 + "N 秒后可操作"。
/// 2. resting + 可操作：推迟/跳过互斥按钮，标注剩余次数。
/// 3. restCompleted：只显示"已休息 X 分 Y 秒" + "动动键鼠继续"，按钮消失。
struct BreakOverlayView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let state = model.state
        let config = model.config
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            VStack(spacing: 28) {
                // 情绪锚点（诗句）
                VStack(spacing: 8) {
                    Text("莫听穿林打叶声")
                    Text("何妨吟啸且徐行")
                }
                .font(.system(size: 34, weight: .light, design: .serif))
                .foregroundStyle(.primary)

                switch state.phase {
                case .resting:
                    restingContent(state: state, config: config)
                case .restCompleted:
                    completedContent(state: state, config: config)
                case .working:
                    EmptyView()
                }
            }
            .padding(48)
        }
    }

    // MARK: - 休息中

    private func restingContent(state: BreakState, config: BreakConfig) -> some View {
        VStack(spacing: 24) {
            Text("休息 \(config.restDurationSeconds / 60) 分钟 · 离开屏幕")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)

            // 大倒计时 + 进度条
            VStack(spacing: 12) {
                Text(Formatters.mmss(state.restRemainingSeconds))
                    .font(.system(size: 84, weight: .ultraLight, design: .monospaced))
                    .monospacedDigit()

                ProgressView(value: Self.restProgress(state: state, config: config))
                    .progressViewStyle(.linear)
                    .frame(width: 320)
                    .tint(.green)
            }

            // 操作区：禁点期置灰 + 倒计时；之后互斥按钮
            actionArea(state: state, config: config)
        }
    }

    @ViewBuilder
    private func actionArea(state: BreakState, config: BreakConfig) -> some View {
        let delay = config.friction.buttonDelaySeconds
        let elapsed = state.restElapsedSeconds
        let wait = max(0, delay - elapsed)

        VStack(spacing: 10) {
            HStack(spacing: 16) {
                // 推迟（琥珀）：次数为 0 则隐藏（推迟后 skip 归零 → 跳过按钮消失）
                if state.postponeRemaining > 0 {
                    Button {
                        model.postpone()
                    } label: {
                        Text("推迟 10 分钟  \(state.postponeRemaining)/\(config.friction.postponeLimit)")
                            .frame(minWidth: 180)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(!state.buttonsEnabled)
                }

                // 跳过（灰，互斥）：次数为 0 则隐藏
                if state.skipRemaining > 0 {
                    Button {
                        model.skip()
                    } label: {
                        Text("跳过  \(state.skipRemaining)/\(config.friction.skipLimit)")
                            .frame(minWidth: 100)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!state.buttonsEnabled)
                }
            }
            .controlSize(.large)
            .frame(minHeight: 44)

            // 禁点倒计时提示：按钮可见但不可点时，明确告知还要等多久
            if wait > 0 {
                Text("\(wait) 秒后可操作")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: state.buttonsEnabled)
    }

    // MARK: - 休息完成态

    private func completedContent(state: BreakState, config: BreakConfig) -> some View {
        VStack(spacing: 20) {
            Text("已休息 \(Formatters.zhDuration(state.restElapsedSeconds))")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.green)

            Text("（预设 \(config.restDurationSeconds / 60) 分钟）")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            Text("动动键盘或鼠标，继续")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private static func restProgress(state: BreakState, config: BreakConfig) -> Double {
        let total = config.restDurationSeconds
        guard total > 0 else { return 0 }
        return 1.0 - Double(state.restRemainingSeconds) / Double(total)
    }
}
