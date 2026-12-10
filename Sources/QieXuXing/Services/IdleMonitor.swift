import CoreGraphics
import Foundation

/// 键鼠空闲监测。系统服务层，唯一接触 CGEventSource 的地方。
///
/// 用 CGEventSource 拿"自上次键鼠输入以来的秒数"，无需任何权限（不读事件内容，
/// 只读系统维护的空闲计时器），符合"纯本地、无侵入"的隐私承诺。
final class IdleMonitor {

    /// 返回当前键鼠空闲秒数 = 距**最近一次任一输入**的秒数（各事件类型的空闲计时器
    /// 由系统独立维护，键盘按键不会重置 mouseMoved 的计时器，反之亦然）。
    ///
    /// 因此必须分别查询后取最小值：只查 mouseMoved 会导致"完成态只敲键盘，遮罩不消失"
    /// （实机 bug）。滚动、左右键点击同样独立计时，一并纳入，覆盖触控板轻点/滚动。
    /// - Note: 系统休眠或空闲计时器不可用时返回 0（保守当作"在活动"，避免误判休息）。
    func currentIdleSeconds() -> TimeInterval {
        let eventTypes: [CGEventType] = [
            .keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel
        ]
        return eventTypes.reduce(TimeInterval.infinity) { min($0, Self.idleSeconds(for: $1)) }
    }

    private static func idleSeconds(for type: CGEventType) -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
    }
}

/// 空闲信号协议——保留接口形态，将来若换实现（如 IOKit）可无缝替换。
protocol IdleProviding {
    func currentIdleSeconds() -> TimeInterval
}

extension IdleMonitor: IdleProviding {}
