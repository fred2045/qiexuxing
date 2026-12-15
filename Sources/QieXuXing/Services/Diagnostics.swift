import Foundation
import os
import QieXuXingCore

/// 应用诊断日志，走 macOS 统一日志系统（Unified Logging），不写自定义文件、不联网。
///
/// 查看方式（终端）：
///   /usr/bin/log show --last 1h --predicate 'subsystem == "dev.fred.qiexuxing"' --info
/// 或在「控制台 / Console.app」里按子系统 `dev.fred.qiexuxing` 过滤。
///
/// 级别约定：
/// - `.notice`（默认级别，会落盘）：启动、配置读取结果、阶段/来源切换、用户命令、
///   时段触发、休眠唤醒校准等关键节点，每秒 tick 不记录，避免刷屏。
/// - `.error`：解码失败、编码失败、重启拉起失败等需要关注的异常。
enum Diagnostics {
    static let subsystem = "dev.fred.qiexuxing"

    static let lifecycle = Logger(subsystem: subsystem, category: "lifecycle")
    static let state = Logger(subsystem: subsystem, category: "state")
    static let persistence = Logger(subsystem: subsystem, category: "persistence")
    static let schedule = Logger(subsystem: subsystem, category: "schedule")
    static let ui = Logger(subsystem: subsystem, category: "ui")

    /// 状态机状态的一行摘要，字段覆盖排障最关心的量。
    static func summary(_ s: BreakState) -> String {
        var parts = [
            "phase=\(s.phase)",
            "trigger=\(s.trigger)",
            "active=\(s.activeSeconds)/\(s.workIntervalSeconds)",
            "rest=\(s.restRemainingSeconds)",
            "postponeCountdown=\(s.postponeCountdownSeconds)",
            "quota(postpone=\(s.postponeRemaining),skip=\(s.skipRemaining))",
            "recharge=\(s.postponeRechargeRemainingSeconds)",
            "fromRecharge=\(s.postponeFromRecharge)",
            "fragment=\(s.fragmentRestSeconds)",
            "schedRemain=\(s.scheduleRemainingSeconds)"
        ]
        if !s.scheduleEndTimeText.isEmpty { parts.append("schedEnd=\(s.scheduleEndTimeText)") }
        if let d = s.scheduleDeadline { parts.append("schedDeadline=\(d)") }
        if let d = s.postponeDeadline { parts.append("postponeDeadline=\(d)") }
        return parts.joined(separator: " ")
    }

    /// 配置摘要，重点体现会影响状态机判断的开关与窗口。
    static func summary(_ c: BreakConfig) -> String {
        let windows = c.scheduleWindows
            .map { "\($0.isEnabled ? "on" : "off"):\($0.startText)-\($0.endText)" }
            .joined(separator: ",")
        let parts: [String] = [
            "work=\(c.workIntervalSeconds)s",
            "rest=\(c.restDurationSeconds)s",
            "natural=\(c.naturalBreakSeconds)s",
            "afk=\(c.afkThresholdSeconds)s",
            "warn=\(c.warningLeadSeconds)s",
            "scheduleEnabled=\(c.scheduleEnabled)",
            "windows=[\(windows)]",
            "recharge=\(c.scheduleRechargeSeconds)s",
            "rechargePostpone=\(c.scheduleRechargePostponeSeconds)s",
            "workFriction(skip=\(c.friction.skipLimit),postpone=\(c.friction.postponeLimit))",
            "schedFriction(skip=\(c.scheduleFriction.skipLimit),postpone=\(c.scheduleFriction.postponeLimit))"
        ]
        return parts.joined(separator: " ")
    }

    static var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short)(\(build))"
    }
}
