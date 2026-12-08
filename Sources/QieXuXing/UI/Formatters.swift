import Foundation

/// UI 共享的时间格式化。
enum Formatters {
    /// mm:ss（用于菜单栏图标与倒计时），超过 59 分钟显示 h:mm:ss 由调用方决定。
    static func mmss(_ totalSeconds: Int) -> String {
        let s = max(0, totalSeconds)
        let minutes = s / 60
        let seconds = s % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// 中文可读时长，如"8 分 12 秒"（用于完成态"已休息 X"）。
    static func zhDuration(_ totalSeconds: Int) -> String {
        let s = max(0, totalSeconds)
        let minutes = s / 60
        let seconds = s % 60
        if minutes == 0 {
            return "\(seconds) 秒"
        }
        return "\(minutes) 分 \(seconds) 秒"
    }
}
