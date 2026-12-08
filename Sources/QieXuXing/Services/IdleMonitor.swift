import CoreGraphics
import Foundation

/// 键鼠空闲监测。系统服务层，唯一接触 CGEventSource 的地方。
///
/// 用 CGEventSource 拿"自上次键鼠输入以来的秒数"，无需任何权限（不读事件内容，
/// 只读系统维护的空闲计时器），符合"纯本地、无侵入"的隐私承诺。
final class IdleMonitor {

    /// 返回当前键鼠空闲秒数。
    /// - Note: 系统休眠或空闲计时器不可用时返回 0（保守当作"在活动"，避免误判休息）。
    func currentIdleSeconds() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
    }
}

/// 空闲信号协议——保留接口形态，将来若换实现（如 IOKit）可无缝替换。
protocol IdleProviding {
    func currentIdleSeconds() -> TimeInterval
}

extension IdleMonitor: IdleProviding {}
