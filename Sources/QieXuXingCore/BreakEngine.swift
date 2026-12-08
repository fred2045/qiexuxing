import Foundation

/// 休息调度状态机（Foundation-only，不依赖 AppKit / SwiftUI，可单元测试）。
///
/// 三条铁律（来自需求 §10）：
/// 1. 工作阶段检测 AFK：空闲 ≥ naturalBreak → 判定"已休息"，归零重记。
/// 2. 休息阶段不检测 AFK：遮罩弹出即休息，倒计时确定性走完，键鼠活动不影响。
/// 3. 完成态等键鼠：倒计时归零后显示超时，检测到键鼠活动才回到工作。
///
/// 状态只能通过 `handle(_:)` 流转，外部只读 `state`。
public final class BreakEngine {

    /// 当前状态（外部只读）。
    public private(set) var state: BreakState

    /// 配置。仅在 init 时注入；运行期修改配置请重建 engine（MVP 阶段）。
    public let config: BreakConfig

    /// 状态变化回调（每次 handle 后触发），供 App 层桥接到 UI 观察。
    public var onStateChange: ((BreakState) -> Void)?

    public init(config: BreakConfig = BreakConfig()) {
        self.config = config
        var state = BreakState()
        state.workIntervalSeconds = config.workIntervalSeconds
        state.warningLeadSeconds = config.warningLeadSeconds
        state.postponeRemaining = config.friction.postponeLimit
        state.skipRemaining = config.friction.skipLimit
        self.state = state
    }

    /// 唯一的写入口。
    public func handle(_ command: BreakCommand) {
        switch command {
        case .tick(let elapsed, let idleSeconds):
            tick(elapsed: elapsed, idleSeconds: idleSeconds)
        case .postpone:
            postpone()
        case .skip:
            skip()
        case .userActivityDetected:
            userActivityDetected()
        case .triggerSchedule:
            triggerSchedule()
        }
        onStateChange?(state)
    }

    // MARK: - 心跳

    private func tick(elapsed: TimeInterval, idleSeconds: TimeInterval) {
        // 防御：异常 elapsed（如系统休眠唤醒后的大跳变）钳制上限，避免工作时长暴涨。
        // 单测喂正常值不受影响；真实 tick 每秒一次，1 秒的 3 倍留足抖动余量。
        let delta = min(max(Int(elapsed), 0), 3)

        switch state.phase {
        case .working:
            tickWorking(delta: delta, idleSeconds: idleSeconds)

        case .resting:
            // 休息倒计时确定性走完，完全不看 idleSeconds。
            state.restRemainingSeconds = max(0, state.restRemainingSeconds - delta)
            state.restElapsedSeconds += delta
            if !state.buttonsEnabled,
               state.restElapsedSeconds >= config.friction(for: state.trigger).buttonDelaySeconds {
                state.buttonsEnabled = true
            }
            if state.restRemainingSeconds == 0 {
                state.phase = .restCompleted
            }

        case .restCompleted:
            // 超时继续累计，等待 userActivityDetected。
            state.restElapsedSeconds += delta
        }
    }

    /// 工作阶段：AFK 判定与活动累计。
    private func tickWorking(delta: Int, idleSeconds: TimeInterval) {
        let naturalBreak = config.naturalBreakSeconds

        // 规则 1：空闲超过自然休息阈值 → 已休息，归零重记 + 撤回待处理提醒。
        if naturalBreak > 0, idleSeconds >= TimeInterval(naturalBreak) {
            resetWorkInterval()
            return
        }

        // 规则 2：空闲 ≤ AFK 阈值 → 算真实活动，累计。
        if idleSeconds <= TimeInterval(config.afkThresholdSeconds) {
            state.activeSeconds += delta
            if state.activeSeconds >= state.workIntervalSeconds {
                enterResting(trigger: .workInterval)
            }
            return
        }

        // 规则 3：中间地带（90 秒 ~ naturalBreak）→ 短停顿，不累计、不清零。
        // 保持现状，等后续输入确认（Kıpır 的"事后确认"语义）。
    }

    // MARK: - 状态转移

    private func enterResting(trigger: BreakTrigger) {
        state.phase = .resting
        state.trigger = trigger
        state.restRemainingSeconds = config.restDurationSeconds
        state.restElapsedSeconds = 0
        state.buttonsEnabled = false
        // 关键：workInterval 触发时保留当前 episode 的计数——跳过/推迟是在一个
        // "连续工作 episode"内累计消耗的，不因再次触发而回血，否则用户可无限跳过/推迟，
        // 破坏"连续工作封顶 90 分钟"的硬约束。只有 episode 真正结束（休息完成 / AFK
        // 自然休息）才由 resetWorkInterval 重置。
        // 时段强制是独立事件，使用自己独立的计数（skip=0, postpone=2）。
        if trigger == .schedule {
            state.postponeRemaining = config.scheduleFriction.postponeLimit
            state.skipRemaining = config.scheduleFriction.skipLimit
        }
    }

    /// 推迟：回到工作阶段，activeSeconds 回退一个推迟时长，使再工作 N 分钟后重新触发。
    /// 互斥：推迟后跳过按钮消失（skipRemaining = 0）。
    private func postpone() {
        guard state.phase == .resting,
              state.buttonsEnabled,
              state.postponeRemaining > 0 else { return }

        let friction = config.friction(for: state.trigger)
        state.postponeRemaining -= 1
        state.skipRemaining = 0                    // 互斥
        state.activeSeconds = max(0, state.activeSeconds - friction.postponeDurationSeconds)
        state.phase = .working
    }

    /// 跳过：进入下一轮工作区间（activeSeconds 归零），本轮 skip 用尽。
    /// 互斥：跳过后推迟按钮消失（postponeRemaining = 0）。
    private func skip() {
        guard state.phase == .resting,
              state.buttonsEnabled,
              state.skipRemaining > 0 else { return }

        state.skipRemaining -= 1
        state.postponeRemaining = 0                // 互斥
        state.activeSeconds = 0
        state.phase = .working
    }

    /// 休息完成态检测到键鼠活动 → 结束休息，进入下一轮工作。
    private func userActivityDetected() {
        guard state.phase == .restCompleted else { return }
        resetWorkInterval()
        state.phase = .working
    }

    /// 时段强制触发（午休/夜间到点）。
    private func triggerSchedule() {
        // 已在休息中则不重复触发。
        guard state.phase == .working else { return }
        enterResting(trigger: .schedule)
    }

    /// 一个连续工作 episode 结束（休息完成 / AFK 自然休息）：归零重记，摩擦计数回满。
    private func resetWorkInterval() {
        state.activeSeconds = 0
        state.postponeRemaining = config.friction.postponeLimit
        state.skipRemaining = config.friction.skipLimit
    }
}
