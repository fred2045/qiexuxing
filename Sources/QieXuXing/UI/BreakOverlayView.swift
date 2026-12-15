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
        GeometryReader { geo in
            let state = model.state
            let config = model.config
            // 缩放因子：按屏幕短边（高）等比缩放，适配不同分辨率。
            // 基准短边 900pt（典型笔记本）；小屏缩略、大屏（如 5K）放大。
            // 下限 0.75 防小屏过小，上限 1.5 防超大屏失控。
            let shortSide = min(geo.size.width, geo.size.height)
            let scale = min(1.5, max(0.75, shortSide / 900.0))

            ZStack {
                Color(nsColor: .windowBackgroundColor)
                    .ignoresSafeArea()

                // 内容整体居中，并撑满窗口：多显示器下每个屏幕各一个窗口，
                // 内容必须在各自窗口内水平+垂直居中，否则会偏向一侧。
                VStack(spacing: 28 * scale) {
                    Spacer(minLength: 0)

                    // 情绪锚点（诗句）
                    VStack(spacing: 8 * scale) {
                        Text("莫听穿林打叶声")
                        Text("何妨吟啸且徐行")
                    }
                    .font(.system(size: 34 * scale, weight: .light, design: .serif))
                    .foregroundStyle(.primary)

                    switch state.phase {
                    case .resting:
                        restingContent(state: state, config: config, scale: scale)
                    case .restCompleted:
                        completedContent(state: state, config: config, scale: scale)
                    case .working:
                        EmptyView()
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(48 * scale)
            }
            // 左上角品牌露出：图标 + 名字。遮罩是公开场合（办公室）天然的传播位，
            // 全屏一弹别人一眼能看到品牌；淡灰小字不抢主文案焦点，字号随分辨率缩放。
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6 * scale) {
                    Image(systemName: "wind")
                        .font(.system(size: 15 * scale, weight: .medium))
                    Text("且徐行")
                        .font(.system(size: 15 * scale, weight: .medium))
                }
                .foregroundStyle(.tertiary)
                .padding(20 * scale)
            }
            // 休息期按 Cmd+Q 被拒时的短暂提示，居中偏下，2 秒后自动消失。
            .overlay(alignment: .bottom) {
                if model.showTerminationHint {
                    Text("休息中，暂不能退出")
                        .font(.system(size: 15 * scale, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 60 * scale)
                        .transition(.opacity)
                }
            }
        }
    }

    // MARK: - 休息中

    private func restingContent(state: BreakState, config: BreakConfig, scale: CGFloat) -> some View {
        VStack(spacing: 24 * scale) {
            // 时段强制：显示明确的结束时刻锚点（"到 13:00 结束"），
            // 单看倒计时/进度条不知道在等什么，锚点让"还剩多久"有参照。
            // 工作区间：文案是"休息 N 分钟"。
            if state.trigger == .schedule {
                Text(Self.scheduleAnchorText(state: state))
                    .font(.system(size: 18 * scale))
                    .foregroundStyle(.secondary)
            } else {
                Text(String(
                    format: String(localized: "休息 %lld 分钟 · 离开屏幕"),
                    Int64(config.restDurationSeconds / 60)
                ))
                    .font(.system(size: 18 * scale))
                    .foregroundStyle(.secondary)
            }

            // 大倒计时 + 进度条
            VStack(spacing: 12 * scale) {
                Text(Formatters.mmss(state.restRemainingSeconds))
                    .font(MonoFont.system(size: 96 * scale, weight: .ultraLight))

                ProgressView(value: Self.restProgress(state: state, config: config))
                    .progressViewStyle(.linear)
                    .frame(width: 320 * scale)
                    .tint(.green)
            }

            // 操作区：禁点期置灰 + 倒计时；之后互斥按钮
            actionArea(state: state, config: config, scale: scale)
        }
    }

    @ViewBuilder
    private func actionArea(state: BreakState, config: BreakConfig, scale: CGFloat) -> some View {
        // 禁点时长按当前触发来源取，和引擎 buttonsEnabled 的判定同源，
        // 避免 UI 提示已归零但按钮仍灰的错位。
        // 时段强制且推迟额度为 0 时实际禁点为 0：唯一入口是自带 60 秒等待的充能推迟，
        // 不再叠 10 秒倒计时。
        let delay = config.buttonDelaySeconds(for: state.trigger, postponeRemaining: state.postponeRemaining)
        let elapsed = state.restElapsedSeconds
        let wait = max(0, delay - elapsed)

        VStack(spacing: 10 * scale) {
            HStack(spacing: 16 * scale) {
                // 推迟（琥珀）
                // 时段强制：次数用尽后按钮必须保留——它既是"有出口"的告知，也是启动充能的入口。
                // 充能中显示剩余秒数（禁用）；未充能时可点，点击即开始 60 秒充能。
                if state.trigger == .schedule, state.postponeRemaining == 0 {
                    if state.postponeRechargeRemainingSeconds > 0 {
                        // 充能中：按钮禁用 + 显示剩余充能秒数。
                        Button {
                            model.postpone()
                        } label: {
                            Text(String(
                                format: String(localized: "%lld 秒后可再推迟"),
                                Int64(state.postponeRechargeRemainingSeconds)
                            ))
                            .frame(minWidth: 180 * scale)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(true)
                    } else {
                        // 额度用尽但尚未开始充能：按钮可见且可立即点（无 10 秒禁点）。
                        Button {
                            model.postpone()
                        } label: {
                            Text(String(
                                format: String(localized: "推迟 %lld 分钟 · 先等 %lld 秒"),
                                Int64(config.scheduleRechargePostponeSeconds / 60),
                                Int64(config.scheduleRechargeSeconds)
                            ))
                            .frame(minWidth: 180 * scale)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(!state.buttonsEnabled)
                    }
                } else if state.postponeRemaining > 0 {
                    // 时段强制充值换来的 1 次推迟没有"第几次/共几次"的额度语义，
                    // 只显示时长（"推迟 5 分钟"），不再带多余的 1/1。
                    let fromRecharge = state.trigger == .schedule && state.postponeFromRecharge
                    let minutes = (fromRecharge ? config.scheduleRechargePostponeSeconds
                                                 : config.friction(for: state.trigger).postponeDurationSeconds) / 60
                    Button {
                        model.postpone()
                    } label: {
                        Text(fromRecharge
                            ? String(format: String(localized: "推迟 %lld 分钟"), Int64(minutes))
                            : String(
                                format: String(localized: "推迟 %lld 分钟  %lld/%lld"),
                                Int64(minutes),
                                Int64(state.postponeRemaining),
                                Int64(config.friction(for: state.trigger).postponeLimit)
                            ))
                        .frame(minWidth: 180 * scale)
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
                        Text(String(
                            format: String(localized: "跳过  %lld/%lld"),
                            Int64(state.skipRemaining),
                            Int64(config.friction(for: state.trigger).skipLimit)
                        ))
                        .frame(minWidth: 100 * scale)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!state.buttonsEnabled)
                }
            }
            .controlSize(.large)
            .frame(minHeight: 44 * scale)
            .font(.system(size: 15 * scale))

            // 禁点倒计时提示：按钮可见但不可点时，明确告知还要等多久
            if wait > 0 {
                Text(String(format: String(localized: "%lld 秒后可操作"), Int64(wait)))
                    .font(MonoFont.system(size: 13 * scale))
                    .foregroundStyle(.secondary)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: state.buttonsEnabled)
    }

    // MARK: - 休息完成态

    private func completedContent(state: BreakState, config: BreakConfig, scale: CGFloat) -> some View {
        VStack(spacing: 20 * scale) {
            Text(String(
                format: String(localized: "已休息 %@"),
                Formatters.localizedDuration(state.restElapsedSeconds)
            ))
                .font(MonoFont.system(size: 30 * scale, weight: .light))
                .foregroundStyle(.green)

            // 时段强制：完成态不显示"预设 N 分钟"（时段结束即完成，无预设时长语义）。
            if state.trigger != .schedule {
                Text(String(
                    format: String(localized: "（预设 %lld 分钟）"),
                    Int64(config.restDurationSeconds / 60)
                ))
                    .font(.system(size: 14 * scale))
                    .foregroundStyle(.secondary)
            }

            Text("动动键盘或鼠标，继续")
                .font(.system(size: 16 * scale))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    /// 时段强制的锚点文案：把结束时刻讲清楚，如「到 13:00 结束」。
    /// 结束时刻由 App 层在触发时写入 state.scheduleEndTimeText。
    private static func scheduleAnchorText(state: BreakState) -> String {
        let end = state.scheduleEndTimeText.isEmpty ? "—" : state.scheduleEndTimeText
        return String(format: String(localized: "时段内休息 · 到 %@ 结束"), end)
    }

    private static func restProgress(state: BreakState, config: BreakConfig) -> Double {
        // 时段强制：进度基准 = 时段总长度（进入休息时的 scheduleRemainingSeconds 已递减，
        // 这里用 restRemaining + restElapsed 还原总长）。
        let total: Double
        if state.trigger == .schedule {
            total = Double(state.restRemainingSeconds + state.restElapsedSeconds)
        } else {
            total = Double(config.restDurationSeconds)
        }
        guard total > 0 else { return 0 }
        return 1.0 - Double(state.restRemainingSeconds) / total
    }
}
