import AppKit
import Foundation
import SwiftUI

/// 等宽数字字体工厂——全 app 所有倒计时文字统一走这里。
/// 关键：不用 SwiftUI 的 `.monospacedDigit()`。前面菜单栏反复翻车已证实，
/// 该 modifier 在宿主渲染管线里会被系统字体覆盖，数字宽度仍会跳。这里在
/// AppKit 层直接构造 NSFont.monospacedDigitSystemFont，数字严格等宽、宽度恒定，
/// 中文等非数字字符仍用系统正常字形（不会被拉成等宽），显示效果自然。
enum MonoFont {
    static func system(size: CGFloat, weight: NSFont.Weight = .regular) -> Font {
        Font(NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight))
    }
}

/// UI 共享的时间格式化。
enum Formatters {
    /// mm:ss（用于菜单栏图标与倒计时），超过 59 分钟显示 h:mm:ss 由调用方决定。
    static func mmss(_ totalSeconds: Int) -> String {
        let s = max(0, totalSeconds)
        let minutes = s / 60
        let seconds = s % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// 可读时长，如"8 分 12 秒" / "8 min 12 s"（用于完成态"已休息 X"）。
    /// 格式串本身走翻译表，避免英文界面残留中文单位。
    static func localizedDuration(_ totalSeconds: Int) -> String {
        let s = max(0, totalSeconds)
        let minutes = s / 60
        let seconds = s % 60
        if minutes == 0 {
            return String(format: String(localized: "%lld 秒"), Int64(seconds))
        }
        return String(
            format: String(localized: "%lld 分 %lld 秒"),
            Int64(minutes), Int64(seconds)
        )
    }
}
