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
    case triggerSchedule
}
