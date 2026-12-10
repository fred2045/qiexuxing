import AppKit
import Foundation

extension Notification.Name {
    /// 设置页请求重启（语言切换确认后发出）。
    static let requestAppRestart = Notification.Name("qiexuxing.requestAppRestart")
}

// MARK: - 外观

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }
}

/// 外观偏好：写入后立即作用于 NSApp，无需重启。
enum AppearanceManager {
    private static let key = "qiexuxing.appearance"

    static func current() -> AppAppearance {
        guard let raw = UserDefaults.standard.string(forKey: key),
              let value = AppAppearance(rawValue: raw) else { return .system }
        return value
    }

    static func set(_ value: AppAppearance) {
        UserDefaults.standard.set(value.rawValue, forKey: key)
        apply(value)
    }

    static func apply(_ value: AppAppearance) {
        switch value {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - 语言

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans
    case zhHant
    case english

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .english: return "English"
        }
    }

    /// 对应 AppleLanguages 首选语言列表；nil 表示移除覆盖、跟随系统。
    var preferredLanguages: [String]? {
        switch self {
        case .system: return nil
        case .zhHans: return ["zh-Hans"]
        case .zhHant: return ["zh-Hant"]
        case .english: return ["en"]
        }
    }
}

/// 语言偏好：macOS 上 App 内切换语言的标准做法是写 AppleLanguages 并重启 App。
/// 即时切换需要替换 Bundle 实现，副作用大且易踩坑，不作为 MVP 方案。
enum LanguageManager {
    static func current() -> AppLanguage {
        guard let codes = UserDefaults.standard.stringArray(forKey: "AppleLanguages"),
              let first = codes.first else { return .system }
        switch first {
        case let value where value.hasPrefix("zh-Hant"): return .zhHant
        case let value where value.hasPrefix("zh-Hans"): return .zhHans
        case let value where value.hasPrefix("en"): return .english
        default: return .system
        }
    }

    static func set(_ value: AppLanguage) {
        if let languages = value.preferredLanguages {
            UserDefaults.standard.set(languages, forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        UserDefaults.standard.synchronize()
    }
}
