import Foundation

/// UI / App 层能发给状态机的全部命令。
///
/// 这是写入状态机的唯一入口——UI 不能直接改 `BreakState` 的任何字段，
/// 所有状态流转都必须经过这里，保证规则不被绕过。
public enum BreakCommand: Equatable, Sendable {
    /// 心跳：由 App 层定时器调用。
    /// - Parameters:
    ///   - elapsed: 距上次 tick 的真实经过秒数（墙钟时间，休息倒计时用）。
    ///   - idleSeconds: 当前键鼠空闲秒数（来自 CGEventSource）。
    case tick(elapsed: TimeInterval, idleSeconds: TimeInterval)

    /// 推迟休息（互斥：推迟后跳过按钮消失）。
    case postpone
    /// 跳过休息（互斥：跳过后推迟按钮消失）。
    case skip
    /// 休息完成态下检测到键鼠活动 → 结束休息，进入下一轮工作。
    case userActivityDetected
    /// 时段强制触发（午休/夜间到点），由 App 层按时间点调用。
    /// - Parameters:
    ///   - remainingSeconds: 距时段结束的剩余秒数（App 层根据时段窗口计算，
    ///     已处理跨零点）。时段强制的遮罩倒计时用它，而非预设休息时长。
    ///   - endTimeText: 时段结束时刻的展示文本（如 "13:00"），供遮罩显示
    ///     "到 13:00 结束" 这类明确锚点——否则单看倒计时不知道在等什么。
    ///   - deadline: 时段结束的绝对时刻。这是"剩余"的唯一真相——合盖/睡眠后
    ///     Timer 停摆，只有用绝对 deadline 才能正确推算"时段是否已过"。
    case triggerSchedule(remainingSeconds: Int, endTimeText: String, deadline: Date)
}
