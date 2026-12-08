import Foundation

/// 休息调度器的三个阶段。
///
/// - working：累计真实活动时长，检测 AFK（自然休息清零）。
/// - resting：遮罩已弹出，休息倒计时中；不检测任何键鼠输入，倒计时确定性走完。
/// - restCompleted：倒计时归零，显示"已休息 X 分 Y 秒"，等待键鼠活动才回到 working。
public enum BreakPhase: Equatable, Sendable {
    case working
    case resting
    case restCompleted
}

/// 当前休息的触发来源。连续工作触发与时段强制触发使用不同的摩擦规则。
public enum BreakTrigger: Equatable, Sendable {
    case workInterval   // 累计活动到工作区间阈值
    case schedule       // 时段强制（午休/夜间）
}

/// 状态机对外暴露的完整状态。UI 只读它，不直接修改。
public struct BreakState: Equatable, Sendable {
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

    public init() {}

    /// 距下次休息还有多少秒（working 时有意义）。
    public var secondsUntilBreak: Int {
        max(0, workIntervalSeconds - activeSeconds)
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
