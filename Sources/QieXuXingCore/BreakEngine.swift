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

    /// 配置。运行期由 updateConfig 原地更新，不再重建 engine。
    public private(set) var config: BreakConfig

    /// 状态变化回调（每次 handle 后触发），供 App 层桥接到 UI 观察。
    public var onStateChange: ((BreakState) -> Void)?

    /// 当前时间源（可注入，便于单测）。默认真实时钟。
    /// 时段/推迟的"剩余"是墙钟语义，必须用绝对时间重算，而非依赖 Timer 连续 tick——
    /// 否则合盖/睡眠导致 Timer 停摆后，递减计数器会卡死（实机 bug）。
    public var now: () -> Date = { Date() }

    /// 小数秒累积器：Timer 的触发间隔通常略大于 1 秒（如 1.02、1.15），
    /// 若每次用 `Int(elapsed)` 截断会永久丢弃小数部分，导致计时越来越慢。
    /// 这里把小数残差攒起来，跨 tick 进位，保证长期不漂移。
    /// 私有、不持久化、不进 state：它只是"秒级取整的精度补偿"，重启后从 0 重新累积无害。
    /// 这是"墙钟"累积器（休息/推迟倒计时用，不钳制，合盖休眠后真实扣减）。
    private var fractionalAccumulator: TimeInterval = 0

    /// "工作"累积器：activeSeconds 专用（钳制后的小数残差）。
    private var workFractionalAccumulator: TimeInterval = 0

    /// 连续空闲累积器：只用于统计「AFK 暂停阶段累积的碎片空闲」。
    /// 自然休息阈值不靠它判断——那要看系统空闲总时长 idleSeconds（含最初 AFK 阈值内的 90 秒），
    /// 否则 5 分钟阈值会被拖成 90 + 300 = 390 秒。
    /// 私有、不持久化——它衡量的是"连续"空闲，重启即中断，无需持久。
    private var idleAccumulator: TimeInterval = 0

    public init(config: BreakConfig = BreakConfig()) {
        self.config = config
        var state = BreakState()
        state.workIntervalSeconds = config.workIntervalSeconds
        state.warningLeadSeconds = config.warningLeadSeconds
        let workFriction = config.friction(for: .workInterval)
        state.postponeRemaining = workFriction.postponeLimit
        state.skipRemaining = workFriction.skipLimit
        self.state = state
    }

    /// 从持久化快照恢复。用于 App 重启（如切换语言）后延续当前进度，
    /// 避免又从 45:00 重新计时。配置以新注入的 config 为准，
    /// 但工作/休息进度、触发来源与摩擦额度沿用快照。
    public init(config: BreakConfig = BreakConfig(), restoring snapshot: BreakState) {
        self.config = config
        var restored = snapshot
        // 阈值以当前配置为准（用户可能在设置里改过），进度字段沿用快照。
        restored.workIntervalSeconds = config.workIntervalSeconds
        restored.warningLeadSeconds = config.warningLeadSeconds
        self.state = restored
        // 快照可能是在合盖/睡眠前写的，恢复时这些"剩余"早已过期。
        // 用绝对 deadline 校正：时段已过则结束 episode，推迟已过则重算归零。
        reconcileAfterRestore()
    }

    /// 恢复快照后，用绝对墙钟校正时段/推迟的剩余，消除合盖/睡眠/重启带来的失真。
    private func reconcileAfterRestore() {
        let current = now()

        // 兼容旧快照：旧版本没有 scheduleDeadline 字段，恢复后为 nil。
        // 而这些旧快照正是"卡住"的 bug 现场（无绝对时刻可校验）。最稳妥的做法是
        // 直接把这个 schedule episode 作废——若当前确实在某时段内，App 层重启后
        // triggeredWindowsToday 为空，会立即重新触发，不会丢失时段强制。
        if state.trigger == .schedule, state.scheduleDeadline == nil {
            resetWorkInterval()
            return
        }

        // 时段强制 episode：一律以绝对 deadline 重算剩余；时段已过则整个 episode 作废，
        // 回到全新工作区间（修复旧逻辑值把已结束时段继续延长的漂移）。
        if state.trigger == .schedule, let deadline = state.scheduleDeadline {
            state.scheduleRemainingSeconds = Self.secondsUntil(deadline, now: current)
            if state.scheduleRemainingSeconds == 0 {
                resetWorkInterval()
                return
            }
            if state.phase == .resting {
                state.restRemainingSeconds = state.scheduleRemainingSeconds
                if state.restRemainingSeconds == 0 {
                    state.phase = .restCompleted
                }
            }
            // 推迟额度为 0 时实际禁点为 0，旧快照可能把 buttonsEnabled 留成 false。
            if state.postponeRemaining == 0 {
                state.buttonsEnabled = true
            }
        }

        // 推迟倒计时已过期（schedule 推迟期间合盖）：重算剩余，让下次 tick 归零并正确收尾。
        if state.trigger == .schedule, let postponeDeadline = state.postponeDeadline {
            state.postponeCountdownSeconds = Self.secondsUntil(postponeDeadline, now: current)
        }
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
        case .triggerSchedule(let remainingSeconds, let endTimeText, let deadline):
            triggerSchedule(remainingSeconds: remainingSeconds, endTimeText: endTimeText, deadline: deadline)
        }
        onStateChange?(state)
    }

    /// 运行期更新配置，保留当前进度（工作累计、休息倒计时、摩擦额度等）。
    ///
    /// 与"重建 engine"的本质区别：重建会把 activeSeconds 清零，导致用户只是在设置里
    /// 改了个无关参数（甚至选回原值）就看到倒计时跳回 45:00（实机 bug）。
    /// 只同步 UI 展示用的两个阈值到 state；其余进度字段原地延续，下次 tick 自然按新规则走。
    public func updateConfig(_ newConfig: BreakConfig) {
        config = newConfig
        state.workIntervalSeconds = newConfig.workIntervalSeconds
        state.warningLeadSeconds = newConfig.warningLeadSeconds
        onStateChange?(state)
    }

    // MARK: - 心跳

    private func tick(elapsed: TimeInterval, idleSeconds: TimeInterval) {
        // 两种时间语义必须分开：
        // - wallDelta（真实墙钟秒数，不钳制）：用于休息倒计时、推迟倒计时。
        //   它们是"墙钟语义"——时段结束/推迟期到了就是到了，合盖休眠后醒来
        //   应该一次性扣掉真实流逝的时间，否则倒计时会卡住（实机 bug：合盖一夜
        //   醒来时段早过了，倒计时还停在 385:00）。
        // - workDelta（钳制后）：仅用于"工作时长累计"（activeSeconds）。
        //   合盖休眠不该算"工作"，故钳制上限，避免醒来工作时长暴涨。
        let raw = max(elapsed, 0)
        let wallDelta = Self.accumulate(&fractionalAccumulator, raw: raw)

        let clamped = min(raw, 3)
        let workDelta = Self.accumulate(&workFractionalAccumulator, raw: clamped)

        // 时段强制：距时段结束的剩余秒数在休息中与推迟中都按墙钟递减（大跳变则按
        // 绝对 deadline 重算）。它是整个 episode 的唯一时间真相，避免"推迟结束才扣
        // postponedSeconds"造成剩余时间漂移、时段越过结束点。
        if state.trigger == .schedule {
            if wallDelta > Self.wallClockJumpThreshold, let deadline = state.scheduleDeadline {
                state.scheduleRemainingSeconds = Self.secondsUntil(deadline, now: now())
            } else {
                state.scheduleRemainingSeconds = max(0, state.scheduleRemainingSeconds - wallDelta)
            }
        }

        switch state.phase {
        case .working:
            tickWorking(wallDelta: wallDelta, workDelta: workDelta, idleSeconds: idleSeconds)

        case .resting:
            // 休息倒计时确定性走完，完全不看 idleSeconds。
            if state.trigger == .schedule {
                // 时段强制：与 scheduleRemainingSeconds 同源（上方已按 deadline 校准）。
                state.restRemainingSeconds = state.scheduleRemainingSeconds
            } else {
                // 正常 tick：用真实墙钟 delta 递减（workInterval）。
                state.restRemainingSeconds = max(0, state.restRemainingSeconds - wallDelta)
            }
            state.restElapsedSeconds += wallDelta
            if !state.buttonsEnabled {
                let delay = config.buttonDelaySeconds(for: state.trigger, postponeRemaining: state.postponeRemaining)
                if state.restElapsedSeconds >= delay {
                    state.buttonsEnabled = true
                }
            }

            // 时段强制「推迟充能」倒计时：归零即恢复 1 次推迟额度。
            // 与休息倒计时同属墙钟语义，用 wallDelta 递减（充能期合盖唤醒后真实扣减）。
            if state.postponeRechargeRemainingSeconds > 0 {
                state.postponeRechargeRemainingSeconds = max(0, state.postponeRechargeRemainingSeconds - wallDelta)
                if state.postponeRechargeRemainingSeconds == 0 {
                    state.postponeRemaining = 1
                    // 标记这次额度来自充能：用它推迟时只延后 5 分钟（而非正常额度的 10 分钟）。
                    state.postponeFromRecharge = true
                }
            }

            if state.restRemainingSeconds == 0 {
                state.phase = .restCompleted
            }

        case .restCompleted:
            // 超时继续累计，等待 userActivityDetected。
            state.restElapsedSeconds += wallDelta
        }
    }

    /// 秒级精度补偿：把小数残差攒起来，跨 tick 进位，避免 Int 截断导致的长期漂移。
    /// 加 epsilon 抵消二进制浮点误差。返回本次应累加的整数秒数。
    private static func accumulate(_ acc: inout TimeInterval, raw: TimeInterval) -> Int {
        let total = raw + acc
        let delta = Int((total + 1e-9).rounded(.down))
        acc = max(0, total - Double(delta))
        return delta
    }

    /// 距某绝对时刻还有多少秒（向上取整，已过则返回 0）。墙钟语义的唯一真相。
    private static func secondsUntil(_ deadline: Date, now: Date) -> Int {
        max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
    }

    /// 判定"时间大跳变"（合盖/睡眠唤醒）的阈值：正常 tick 约 1 秒，
    /// 超过此值说明 Timer 停摆过，需要用绝对 deadline 重算剩余。
    private static let wallClockJumpThreshold = 5

    /// 工作阶段：AFK 判定与活动累计。
    /// - Parameter wallDelta: 真实墙钟秒数，用于推迟倒计时（墙钟语义，合盖后醒来该走完）。
    /// - Parameter workDelta: 钳制后的秒数，用于工作时长/空闲/碎片累积（合盖不算工作）。
    private func tickWorking(wallDelta: Int, workDelta: Int, idleSeconds: TimeInterval) {
        // 推迟倒计时优先：推迟后从 postponeDuration 递减，归零即重新触发休息。
        // 这段期间空闲检测照常（自然休息/碎片累积都仍生效）——但时段强制例外：
        // 时段是墙钟语义的"到点休息到时段结束"，推迟期间离开电脑本身就是休息，
        // 不能被自然休息判定作废整个 episode（见 tickIdle 的 guard）。
        if state.postponeCountdownSeconds > 0 || state.postponeDeadline != nil {
            // schedule + 时间大跳变（合盖唤醒）：用 postponeDeadline 绝对重算，
            // 否则正常 tick 用墙钟 delta 递减。
            if state.trigger == .schedule, let deadline = state.postponeDeadline,
               wallDelta > Self.wallClockJumpThreshold {
                state.postponeCountdownSeconds = Self.secondsUntil(deadline, now: now())
            } else {
                state.postponeCountdownSeconds = max(0, state.postponeCountdownSeconds - wallDelta)
            }

            if state.postponeCountdownSeconds == 0 {
                // 推迟结束，重新触发原类型的休息。
                if state.trigger == .schedule {
                    // 时段已结束（剩余归零 / 墙钟 deadline 已过）→ episode 直接结束，
                    // 回到全新工作区间，不再弹遮罩，也不再要求充能推迟。
                    if state.scheduleRemainingSeconds == 0 ||
                       (state.scheduleDeadline.map { now() >= $0 } ?? false) {
                        state.postponeDeadline = nil
                        resetWorkInterval()
                        return
                    }
                }
                state.postponeDeadline = nil
                enterResting(trigger: state.trigger)
                return
            }
            // 推迟倒计时期间不累计 activeSeconds，但空闲检测（自然休息/碎片）继续。
            tickIdle(workDelta: workDelta, idleSeconds: idleSeconds)
            return
        }

        let naturalBreak = config.naturalBreakSeconds
        let afkThreshold = TimeInterval(config.afkThresholdSeconds)

        // 规则 1：连续空闲 ≥ naturalBreak（系统空闲总时长，含 AFK 阈值内那 90 秒）
        // → 判定"自然休息"，工作区间归零重记，不弹遮罩。
        // 注意不能从超过 AFK 阈值后才重新累计，否则 5 分钟档实际变成 90+300=390 秒。
        if naturalBreak > 0, idleSeconds >= TimeInterval(naturalBreak) {
            resetWorkInterval()
            idleAccumulator = 0
            return
        }

        // 规则 1.5：已进入最后 warningLead 秒预告窗口 → 锁定节奏，不因 AFK 暂停。
        // 遮罩按墙钟节奏照常弹出；否则暂停后恢复时可能只剩几秒就弹遮罩，
        // 预告窗口被撕成两段，卡在「N 秒后进入休息」。
        // 自然休息判定仍在上方优先：休眠/唤醒等触发自然休息时直接清零，
        // App 层随即收起预告卡片。
        if state.secondsUntilBreak <= config.warningLeadSeconds {
            state.activeSeconds += workDelta
            if state.activeSeconds >= state.workIntervalSeconds {
                enterResting(trigger: .workInterval)
            }
            return
        }

        // 规则 2/3：空闲超过 AFK 阈值（但未达自然休息）→ 暂停工作计时，记碎片。
        // 碎片只统计「超过 AFK 阈值之后的连续空闲」，回到活动时清零（紧邻遮罩触发除外）。
        if idleSeconds > afkThreshold {
            idleAccumulator += TimeInterval(workDelta)
            if naturalBreak > 0, idleSeconds < TimeInterval(naturalBreak) {
                // 覆盖而非累加：只记最近一次连续空闲的碎片时长。
                // idleAccumulator 在每次空闲 episode 中从 0 起算、回到活动即清零，
                // 因此它正是"本次空闲超过 afkThreshold 的秒数"。历史碎片不再滚入新一轮。
                state.fragmentRestSeconds = Int(idleAccumulator.rounded(.down))
            }
            return
        }

        // 空闲回到活动（≤ AFK 阈值）：连续空闲累积清零，正常累计工作。
        idleAccumulator = 0

        // 规则 4：空闲 ≤ AFK 阈值 → 算真实活动，累计。
        let projected = state.activeSeconds + workDelta

        // 碎片作废的时机：先看这一 tick 会不会触发遮罩。
        // - 会触发 → 刚结束的那段空闲紧邻遮罩、没被工作隔断，它与遮罩后的休息
        //   连成"同一整段休息"，必须保留用于抵扣（用户 2026-12-14 拍板）。
        // - 不会触发 → 用户真的回去继续工作了，那段空闲已是"更早之前"的，
        //   按用户要求作废，不再抵扣后续遮罩。
        // 上一版无条件清零把紧邻遮罩的空闲也清掉，导致抵扣永久失效（实机反馈）。
        if projected < state.workIntervalSeconds {
            state.fragmentRestSeconds = 0
        }

        state.activeSeconds = projected
        if state.activeSeconds >= state.workIntervalSeconds {
            enterResting(trigger: .workInterval)
        }
    }

    /// 推迟倒计时期间的空闲检测：只处理自然休息清零与碎片累积，不累计工作时长。
    private func tickIdle(workDelta: Int, idleSeconds: TimeInterval) {
        // 时段强制 episode 不受 AFK 影响：时段是墙钟语义的"到点休息到时段结束"，
        // 用户在时段里离开电脑（哪怕超过 naturalBreak）本身就是休息，绝不能因此
        // 调用 resetWorkInterval 作废整个时段、退回 45 分钟工作倒计时。
        // 实机 bug：晚休 21:00 推迟后离开 7 分钟 → trigger 被打回 workInterval，
        // 时段消失且当晚不再重触发（App 层 triggeredWindowsToday 仍标记已触发）。
        // 碎片抵扣对时段无意义（enterResting(.schedule) 不用碎片），故整段跳过。
        guard state.trigger != .schedule else { return }

        let naturalBreak = config.naturalBreakSeconds
        let afkThreshold = TimeInterval(config.afkThresholdSeconds)

        // 与工作阶段同源：自然休息看总空闲时长（含 AFK 阈值内的 90 秒）。
        if naturalBreak > 0, idleSeconds >= TimeInterval(naturalBreak) {
            resetWorkInterval()          // 自然休息：清零一切，含推迟倒计时
            idleAccumulator = 0
            return
        }

        if idleSeconds > afkThreshold {
            idleAccumulator += TimeInterval(workDelta)
            if naturalBreak > 0, idleSeconds < TimeInterval(naturalBreak) {
                // 覆盖而非累加：只记最近一次连续空闲的碎片时长。
                // idleAccumulator 在每次空闲 episode 中从 0 起算、回到活动即清零，
                // 因此它正是"本次空闲超过 afkThreshold 的秒数"。历史碎片不再滚入新一轮。
                state.fragmentRestSeconds = Int(idleAccumulator.rounded(.down))
            }
        } else {
            idleAccumulator = 0
            // 推迟期间回到键鼠前：同样作废碎片，避免旧空闲在新一轮遮罩里抵扣。
            state.fragmentRestSeconds = 0
        }
    }

    // MARK: - 状态转移

    private func enterResting(trigger: BreakTrigger) {
        state.phase = .resting
        state.trigger = trigger
        state.restElapsedSeconds = 0
        // 进入休息即结束任何未走完的推迟倒计时（时段强制可能在推迟期间触发）。
        state.postponeCountdownSeconds = 0
        // 新一轮休息，充能状态归零重来。
        state.postponeRechargeRemainingSeconds = 0
        // 禁点初始状态与 config.buttonDelaySeconds 同源：
        // 时段强制且推迟额度已用尽时实际禁点为 0（唯一入口是自带 60s 等待的充能推迟），
        // 遮罩弹出即可点，不再出现"10 秒后可操作"却看不到按钮的空窗。
        let initialDelay = config.buttonDelaySeconds(for: trigger, postponeRemaining: state.postponeRemaining)
        state.buttonsEnabled = initialDelay == 0

        if trigger == .schedule {
            // 时段强制：倒计时 = 距时段结束的墙钟剩余秒数（每个 tick 都按 wallDelta
            // 递减、大跳变按 deadline 校准；推迟倒计时期间也照常递减）。
            // 不使用碎片抵扣——时段强制是"到点休息"，不是"工作了多久该歇"。
            state.restRemainingSeconds = max(0, state.scheduleRemainingSeconds)
            // 注意：不在此回满 postponeRemaining / skipRemaining——它们在整个时段
            // episode 内累计消耗（首次进入时段时在 triggerSchedule 里初始化），
            // 推迟结束重新触发休息时额度保留，否则"推迟充能"永远无法触发。
            return
        }

        // 工作区间触发：遮罩倒计时 = 预设休息时长 - 已累积的碎片空闲，但保底下限：
        // 不能低于 max(按钮禁点时长, 30s)，否则按钮还没解禁遮罩就结束了。
        // 抵扣掉的碎片被消费，剩余部分（若有）保留到下一轮继续抵扣。
        let full = config.restDurationSeconds
        let minimum = config.minimumRestSeconds
        let credited = min(state.fragmentRestSeconds, max(0, full - minimum))
        state.restRemainingSeconds = full - credited
        state.fragmentRestSeconds -= credited

        // 关键：workInterval 触发时保留当前 episode 的计数——跳过/推迟是在一个
        // "连续工作 episode"内累计消耗的，不因再次触发而回血，否则用户可无限跳过/推迟，
        // 破坏"连续工作封顶 = 2 × 工作区间"的硬约束（见 config.maxContinuousWorkSeconds）。
        // 只有 episode 真正结束（休息完成 / AFK 自然休息）才由 resetWorkInterval 重置。
    }

    /// 推迟：回到工作阶段，启动一个"推迟倒计时"，从 postponeDurationSeconds
    /// 递减到 0 后重新触发休息。互斥：推迟后跳过按钮消失（skipRemaining = 0）。
    ///
    /// 时段强制（schedule）推迟受时段约束：推迟时长 = min(推迟时长, 距时段结束剩余)，
    /// 不能把休息推迟到时段结束之后——时段结束前必须休息。
    ///
    /// 时段强制（schedule）的"推迟充能"：推迟次数用尽（postponeRemaining == 0）后，
    /// 点推迟不再无效，而是启动 60 秒充能倒计时（postponeRechargeRemainingSeconds），
    /// 归零后恢复 1 次推迟额度——无限循环，但每次都要付 1 分钟等待。
    private func postpone() {
        guard state.phase == .resting,
              state.buttonsEnabled else { return }

        // 时段强制 + 次数用尽 → 启动充能（若尚未在充能中）。
        if state.trigger == .schedule, state.postponeRemaining == 0 {
            if state.postponeRechargeRemainingSeconds == 0 {
                state.postponeRechargeRemainingSeconds = config.scheduleRechargeSeconds
            }
            return
        }

        guard state.postponeRemaining > 0 else { return }

        let friction = config.friction(for: state.trigger)
        // 充能换来的 1 次额度只换 5 分钟紧急拖延；正常 2 次额度仍是 10 分钟。
        let fromRecharge = state.trigger == .schedule && state.postponeFromRecharge
        state.postponeRemaining -= 1
        state.skipRemaining = 0                    // 互斥
        state.postponeFromRecharge = false

        // 时段强制：推迟不能越过时段结束点；若时段已结束则直接收尾进新一轮工作。
        let requested = fromRecharge ? config.scheduleRechargePostponeSeconds : friction.postponeDurationSeconds
        let actual = (state.trigger == .schedule)
            ? min(requested, max(0, state.scheduleRemainingSeconds))
            : requested
        if state.trigger == .schedule, actual == 0 {
            resetWorkInterval()
            return
        }

        state.postponedSeconds = actual
        state.postponeCountdownSeconds = actual
        // 记录推迟的绝对结束时刻（schedule 才有意义），合盖/睡眠后用它判断是否已过期。
        state.postponeDeadline = (state.trigger == .schedule)
            ? now().addingTimeInterval(TimeInterval(actual))
            : nil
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
    /// - Parameters:
    ///   - remainingSeconds: 距时段结束的剩余秒数（App 层计算，已处理跨零点）。
    ///   - endTimeText: 时段结束时刻展示文本，供遮罩显示"到 X 结束"锚点。
    ///   - deadline: 时段结束的绝对时刻（唯一真相）。
    private func triggerSchedule(remainingSeconds: Int, endTimeText: String, deadline: Date) {
        // 已经是时段强制（resting / 推迟中的 working / restCompleted）→ 不重复触发，
        // 否则会重置正在进行的时段休息或推迟倒计时。
        guard state.trigger != .schedule else { return }

        state.scheduleRemainingSeconds = max(0, remainingSeconds)
        state.scheduleEndTimeText = endTimeText
        state.scheduleDeadline = deadline

        // 首次进入时段（guard 已保证 trigger != .schedule，即非重复触发）：
        // 在这里初始化时段的推迟/跳过额度，而非 enterResting——因为 enterResting
        // 在"推迟结束重新休息"时也会被调用，若在那里回满额度，会导致每次重新休息
        // 额度都回满、永远用不尽，"推迟充能"机制形同虚设。
        // 时段的额度应在整个时段 episode 内累计消耗、不回血，只有时段结束才重置。
        state.postponeRemaining = config.scheduleFriction.postponeLimit
        state.skipRemaining = config.scheduleFriction.skipLimit
        state.postponeFromRecharge = false

        switch state.phase {
        case .working:
            enterResting(trigger: .schedule)
        case .resting:
            // 工作区间遮罩正在显示时进入了时段 → 无缝切换到时段逻辑：
            // phase 保持 .resting（遮罩窗口不关不重建，UI 经 @ObservedObject 自动换新内容），
            // 只切换触发来源与倒计时语义（预设休息时长 → 距时段结束），摩擦规则换成时段版。
            switchToScheduleWhileResting()
        case .restCompleted:
            // 极窄边界：完成态时进入时段，按新时段重新进入休息。
            enterResting(trigger: .schedule)
        }
    }

    /// 休息进行中（workInterval 触发）切入时段强制：保持 resting phase，
    /// 原地切换触发来源、倒计时与摩擦规则。不重置 restElapsedSeconds ——
    /// 用户已经等待的禁点时间继续累计，按钮状态平滑延续，体验上"无缝"。
    private func switchToScheduleWhileResting() {
        state.trigger = .schedule
        state.restRemainingSeconds = max(0, state.scheduleRemainingSeconds)
        // 时段强制的跳过/推迟额度已在 triggerSchedule 里统一初始化（首次进入时段），
        // 这里不再重复设置。禁点倒计时沿用已等待时间；若原规则禁点更长，稍晚解禁无妨。
        // 进入时段即结束任何未走完的 workInterval 推迟倒计时。
        state.postponeCountdownSeconds = 0
        state.postponeDeadline = nil
        // 切入时段是新一轮 schedule 休息，充能归零。
        state.postponeRechargeRemainingSeconds = 0
        state.postponeFromRecharge = false
    }

    /// 一个连续工作 episode 结束（休息完成 / AFK 自然休息）：归零重记，摩擦计数回满。
    /// 碎片空闲与推迟倒计时也一并清零——用户已经完成了真正的休息（自然休息或休息完成），
    /// 之前累积的"碎片"和未走完的"推迟"都不再需要延续。
    private func resetWorkInterval() {
        state.activeSeconds = 0
        let workFriction = config.friction(for: .workInterval)
        state.postponeRemaining = workFriction.postponeLimit
        state.skipRemaining = workFriction.skipLimit
        state.fragmentRestSeconds = 0
        state.postponeCountdownSeconds = 0
        state.postponedSeconds = 0
        state.postponeRechargeRemainingSeconds = 0
        state.postponeFromRecharge = false
        state.scheduleRemainingSeconds = 0
        state.scheduleEndTimeText = ""
        state.scheduleDeadline = nil
        state.postponeDeadline = nil
        state.trigger = .workInterval
    }
}
