import Foundation

/// 休息调度器的三个阶段。
///
/// - working：累计真实活动时长，检测 AFK（自然休息清零）。
/// - resting：遮罩已弹出，休息倒计时中；不检测任何键鼠输入，倒计时确定性走完。
/// - restCompleted：倒计时归零，显示"已休息 X 分 Y 秒"，等待键鼠活动才回到 working。
public enum BreakPhase: Equatable, Sendable, Codable {
    case working
    case resting
    case restCompleted
}

/// 当前休息的触发来源。连续工作触发与时段强制触发使用不同的摩擦规则。
public enum BreakTrigger: Equatable, Sendable, Codable {
    case workInterval   // 累计活动到工作区间阈值
    case schedule       // 时段强制（午休/夜间）
}

/// 状态机对外暴露的完整状态。UI 只读它，不直接修改。
public struct BreakState: Equatable, Sendable, Codable {
    public var phase: BreakPhase = .working
    public var trigger: BreakTrigger = .workInterval

    /// 当前工作区间内已确认的活动秒数。
    public var activeSeconds: Int = 0
    /// 工作区间阈值（秒），默认 45 分钟。
    public var workIntervalSeconds: Int = 45 * 60
    /// 提前提醒的提前量（秒）。
    public var warningLeadSeconds: Int = 30

    /// 休息阶段剩余秒数（resting 时有意义）。
    public var restRemainingSeconds: Int = 0
    /// 本次已休息秒数，含超时部分（resting / restCompleted 时有意义）。
    public var restElapsedSeconds: Int = 0

    /// 本轮剩余推迟次数。
    public var postponeRemaining: Int = 0
    /// 本轮剩余跳过次数。
    public var skipRemaining: Int = 0
    /// 禁点期是否已结束（遮罩弹出后按钮是否可点）。
    public var buttonsEnabled: Bool = false

    /// 碎片化空闲累积的"已休息"秒数（90s < 空闲 < naturalBreak 时累积）。
    /// 触发遮罩时用它抵扣休息倒计时，并保底一个下限（见 BreakConfig.minimumRestSeconds）。
    /// 跨重启持久化：真实发生过的休息不应因重启丢失。
    public var fragmentRestSeconds: Int = 0

    /// 推迟倒计时（秒）：用户点"推迟"后，从 postponeDurationSeconds 递减到 0 再重新触发休息。
    /// working 阶段有意义；> 0 时 `secondsUntilBreak` 优先返回它，而非工作区间剩余。
    public var postponeCountdownSeconds: Int = 0

    /// 时段强制的"距时段结束"剩余秒数（schedule 触发时有意义）。
    /// 时段强制的遮罩倒计时用它，而非预设休息时长——语义是"这个时段还剩多久"。
    /// 注意：这是"剩余"的缓存值，运行时以 `scheduleDeadline` 绝对时刻重算为准，
    /// 以避免合盖/睡眠导致 Timer 停摆后递减计数器卡死。
    public var scheduleRemainingSeconds: Int = 0

    /// 时段强制的结束时刻展示文本（如 "13:00"），schedule 触发时由 App 层写入。
    /// 递减的剩余秒数无法反推结束时刻，故单独持久化，供遮罩显示"到 13:00 结束"。
    public var scheduleEndTimeText: String = ""

    /// 时段强制的绝对结束时刻（唯一真相）。合盖/睡眠/重启后，用它实时推算
    /// "时段是否已过"，而不是依赖递减计数器。
    public var scheduleDeadline: Date?

    /// 推迟的绝对结束时刻（schedule 触发时推迟才有意义）。合盖后醒来，
    /// 用它判断"推迟是否已过期"，从而正确重新触发或结束时段强制 episode。
    public var postponeDeadline: Date?

    /// 本次推迟实际延后的秒数（推迟时记录，重新触发时段强制时用它扣减时段剩余）。
    public var postponedSeconds: Int = 0

    /// 时段强制「推迟充能」剩余秒数（schedule 触发且推迟次数用尽后有意义）。
    /// 推迟 2 次用完后，推迟按钮进入 60 秒充能倒计时，归零即恢复可再次推迟。
    /// 无限循环：每次推迟都要先付这 1 分钟的等待，既给紧急情况留出口，又守住摩擦。
    public var postponeRechargeRemainingSeconds: Int = 0

    /// 当前持有的 1 次推迟额度是否由「充能」换来（而非时段初始的 2 次正常额度）。
    /// 用于决定推迟时长：充能换来的紧急出口为 5 分钟，正常额度内仍为 10 分钟。
    public var postponeFromRecharge: Bool = false

    public init() {}

    // MARK: - 旧快照兼容
    //
    // 与 BreakConfig 同理：合成解码对缺失 key 直接抛错，属性默认值不参与兜底。
    // 新增字段（如 postponeRechargeRemainingSeconds、scheduleDeadline）若不做兼容，
    // 老用户升级后 loadState() 会失败 → 工作进度与摩擦额度全部丢失。
    // 每个字段用 decodeIfPresent 兜默认值，保证缺字段快照平滑升级。
    private enum CodingKeys: String, CodingKey {
        case phase, trigger, activeSeconds, workIntervalSeconds, warningLeadSeconds
        case restRemainingSeconds, restElapsedSeconds, postponeRemaining, skipRemaining
        case buttonsEnabled, fragmentRestSeconds, postponeCountdownSeconds
        case scheduleRemainingSeconds, scheduleEndTimeText, scheduleDeadline
        case postponeDeadline, postponedSeconds, postponeRechargeRemainingSeconds, postponeFromRecharge
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phase = try c.decodeIfPresent(BreakPhase.self, forKey: .phase) ?? .working
        trigger = try c.decodeIfPresent(BreakTrigger.self, forKey: .trigger) ?? .workInterval
        activeSeconds = try c.decodeIfPresent(Int.self, forKey: .activeSeconds) ?? 0
        workIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .workIntervalSeconds) ?? 45 * 60
        warningLeadSeconds = try c.decodeIfPresent(Int.self, forKey: .warningLeadSeconds) ?? 30
        restRemainingSeconds = try c.decodeIfPresent(Int.self, forKey: .restRemainingSeconds) ?? 0
        restElapsedSeconds = try c.decodeIfPresent(Int.self, forKey: .restElapsedSeconds) ?? 0
        postponeRemaining = try c.decodeIfPresent(Int.self, forKey: .postponeRemaining) ?? 0
        skipRemaining = try c.decodeIfPresent(Int.self, forKey: .skipRemaining) ?? 0
        buttonsEnabled = try c.decodeIfPresent(Bool.self, forKey: .buttonsEnabled) ?? false
        fragmentRestSeconds = try c.decodeIfPresent(Int.self, forKey: .fragmentRestSeconds) ?? 0
        postponeCountdownSeconds = try c.decodeIfPresent(Int.self, forKey: .postponeCountdownSeconds) ?? 0
        scheduleRemainingSeconds = try c.decodeIfPresent(Int.self, forKey: .scheduleRemainingSeconds) ?? 0
        scheduleEndTimeText = try c.decodeIfPresent(String.self, forKey: .scheduleEndTimeText) ?? ""
        scheduleDeadline = try c.decodeIfPresent(Date.self, forKey: .scheduleDeadline)
        postponeDeadline = try c.decodeIfPresent(Date.self, forKey: .postponeDeadline)
        postponedSeconds = try c.decodeIfPresent(Int.self, forKey: .postponedSeconds) ?? 0
        postponeRechargeRemainingSeconds = try c.decodeIfPresent(Int.self, forKey: .postponeRechargeRemainingSeconds) ?? 0
        postponeFromRecharge = try c.decodeIfPresent(Bool.self, forKey: .postponeFromRecharge) ?? false
    }

    /// 距下次休息还有多少秒（working 时有意义）。
    /// 推迟倒计时优先：推迟后显示的是"还剩多久再弹"，而不是工作区间剩余。
    public var secondsUntilBreak: Int {
        if postponeCountdownSeconds > 0 {
            return postponeCountdownSeconds
        }
        return max(0, workIntervalSeconds - activeSeconds)
    }

    /// 是否进入"即将休息"的提前提醒窗口。
    public var isApproachingBreak: Bool {
        phase == .working && secondsUntilBreak <= warningLeadSeconds
    }

    /// 工作进度（0.0 ~ 1.0），供菜单栏进度环使用。
    public var progress: Double {
        guard workIntervalSeconds > 0 else { return 0 }
        return min(1.0, Double(activeSeconds) / Double(workIntervalSeconds))
    }
}
