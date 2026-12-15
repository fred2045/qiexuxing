import Foundation

/// 时段强制窗口（如午休 12:30–13:30、夜间 23:00–07:00）。
/// 支持跨零点：当 start > end 时表示跨越午夜。
public struct TimeWindow: Equatable, Sendable, Codable, Identifiable {
    public var id: UUID = UUID()
    /// 可选备注（不预设任何用途，由用户自行填写；不影响判定逻辑）。
    public var label: String = ""
    public var startHour: Int = 12
    public var startMinute: Int = 30
    public var endHour: Int = 13
    public var endMinute: Int = 30
    public var isEnabled: Bool = true

    /// 判断某时刻（小时、分钟）是否落在该窗口内，支持跨零点。
    public func contains(hour: Int, minute: Int) -> Bool {
        let now = hour * 60 + minute
        let start = startHour * 60 + startMinute
        let end = endHour * 60 + endMinute
        if start <= end {
            return now >= start && now < end
        } else {
            // 跨零点：如 23:00–07:00
            return now >= start || now < end
        }
    }

    public init(
        id: UUID = UUID(), label: String = "", startHour: Int = 12, startMinute: Int = 30,
        endHour: Int = 13, endMinute: Int = 30, isEnabled: Bool = true
    ) {
        self.id = id; self.label = label; self.startHour = startHour; self.startMinute = startMinute
        self.endHour = endHour; self.endMinute = endMinute; self.isEnabled = isEnabled
    }

    public var startText: String {
        String(format: "%02d:%02d", startHour, startMinute)
    }

    public var endText: String {
        String(format: "%02d:%02d", endHour, endMinute)
    }
}

/// 摩擦规则（值类型，便于单测互斥/限额/封顶）。
public struct FrictionPolicy: Equatable, Sendable, Codable {
    /// 跳过次数上限（每次提醒周期内）。连续工作防护 = 1；时段强制 = 0。
    public var skipLimit: Int = 1
    /// 推迟次数上限（每次提醒周期内）。
    public var postponeLimit: Int = 4
    /// 每次推迟的分钟数（秒）。
    public var postponeDurationSeconds: Int = 10 * 60
    /// 遮罩弹出后按钮禁点秒数（可配 5 / 10）。
    public var buttonDelaySeconds: Int = 10

    public init(skipLimit: Int = 1, postponeLimit: Int = 4, postponeDurationSeconds: Int = 10 * 60, buttonDelaySeconds: Int = 10) {
        self.skipLimit = skipLimit; self.postponeLimit = postponeLimit
        self.postponeDurationSeconds = postponeDurationSeconds; self.buttonDelaySeconds = buttonDelaySeconds
    }
}

/// 可配置参数。默认值来自需求文档 §10，全部可在设置页修改。
public struct BreakConfig: Equatable, Sendable, Codable {
    /// 工作区间（秒），默认 45 分钟（一节课）。
    public var workIntervalSeconds: Int = 45 * 60
    /// 长休息时长（秒），默认 5 分钟。
    public var restDurationSeconds: Int = 5 * 60
    /// 提前提醒提前量（秒）。
    public var warningLeadSeconds: Int = 30

    /// 自然休息阈值（秒）：空闲超过此值判定"已休息"，工作区间归零。
    /// 默认 5 分钟；档位 Off(0)/5/10/15 分钟。
    public var naturalBreakSeconds: Int = 5 * 60
    /// AFK 短停顿阈值（秒）：空闲 ≤ 此值算真实活动，> 此值进入短停顿（不计入、不清零）。
    public var afkThresholdSeconds: Int = 90

    /// 连续工作防护的摩擦规则。
    public var friction = FrictionPolicy()
    /// 时段强制的摩擦规则（更强：不可跳过，只推迟 2 次）。
    public var scheduleFriction = FrictionPolicy(skipLimit: 0, postponeLimit: 2)

    /// 时段强制窗口（午休/夜间，可增删）。
    public var scheduleWindows: [TimeWindow] = []
    /// 时段强制总开关。
    public var scheduleEnabled: Bool = false

    /// 时段强制「推迟充能」时长（秒）：推迟次数用尽后，推迟按钮进入充能倒计时，
    /// 归零即恢复 1 次推迟额度（无限循环）。默认 60 秒。
    /// 这是给"紧急情况"留的软出口——每次想继续推迟都要先付 1 分钟等待。
    public var scheduleRechargeSeconds: Int = 60
    /// 时段强制「充能」换来的单次推迟时长（秒），默认 5 分钟。
    /// 正常 2 次额度内仍是 10 分钟；用尽后的紧急出口只有 5 分钟，避免一次拖得太长。
    public var scheduleRechargePostponeSeconds: Int = 5 * 60

    /// 按触发来源取对应摩擦规则。
    public init() {}

    /// 连续工作封顶（秒）= 2 × 工作区间。这是封顶的单一真相源。
    ///
    /// 一个 episode 内最多"逃"一个周期：跳过后再干满一个工作区间，或把休息推迟
    /// 累计不超过一个工作区间。因此最长连续工作 = 两个工作区间。
    /// 区间改了封顶随之滑动（45 分钟 → 90 分钟，25 分钟 → 50 分钟），不再写死
    /// 默认区间下的 90 分钟——旧文案/测试里的"90 分钟"只是默认值的一个特例。
    public var maxContinuousWorkSeconds: Int {
        2 * workIntervalSeconds
    }

    /// 遮罩倒计时的下限（秒）：碎片抵扣后倒计时不能低于这个值。
    /// 取"按钮禁点时长"与 30 秒的较大者，确保按钮有足够的禁点窗口、遮罩不会一闪而过。
    public var minimumRestSeconds: Int {
        max(30, friction.buttonDelaySeconds)
    }

    /// 跳过次数：固定 1（需求 §10.4）——一个 episode 内最多"逃"一个周期，
    /// 跳过后互斥禁用推迟。不再由用户设置。
    public var workSkipLimit: Int { 1 }

    /// 推迟次数 = ⌊工作区间 / 单次推迟时长⌋（需求 §10.6 联动，2026-12-15 定稿）。
    /// 保证推迟总时长 ≤ 一个工作区间，配合封顶 = 2 × 工作区间。
    /// 默认 45 分钟 → 4 次；25 分钟 → 2 次；60 分钟 → 6 次。不再由用户设置。
    public var workPostponeLimit: Int {
        guard friction.postponeDurationSeconds > 0 else { return 0 }
        return workIntervalSeconds / friction.postponeDurationSeconds
    }

    // MARK: - 旧快照兼容
    //
    // Swift 的 Codable 合成解码对"JSON 里缺失的 key"会直接抛 keyNotFound，
    // 即便属性声明时给了默认值——默认值只在"从头构造"时生效，不参与解码兜底。
    // 新增字段（如 scheduleRechargeSeconds）若不加兼容，老用户磁盘上的旧配置
    // 会因为缺这个 key 整体解码失败 → AppModel.loadConfig() 回退到全默认空配置
    // （scheduleEnabled=false、scheduleWindows=[]）→ 时段强制无声消失，
    // 用户只会看到倒计时变回 45:00（实机 bug）。这里对每个字段用 decodeIfPresent
    // 兜默认值，保证旧快照、缺字段快照都能平滑升级。
    private enum CodingKeys: String, CodingKey {
        case workIntervalSeconds, restDurationSeconds, warningLeadSeconds
        case naturalBreakSeconds, afkThresholdSeconds
        case friction, scheduleFriction
        case scheduleWindows, scheduleEnabled, scheduleRechargeSeconds, scheduleRechargePostponeSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .workIntervalSeconds) ?? 45 * 60
        restDurationSeconds = try c.decodeIfPresent(Int.self, forKey: .restDurationSeconds) ?? 5 * 60
        warningLeadSeconds = try c.decodeIfPresent(Int.self, forKey: .warningLeadSeconds) ?? 30
        naturalBreakSeconds = try c.decodeIfPresent(Int.self, forKey: .naturalBreakSeconds) ?? 5 * 60
        afkThresholdSeconds = try c.decodeIfPresent(Int.self, forKey: .afkThresholdSeconds) ?? 90
        friction = try c.decodeIfPresent(FrictionPolicy.self, forKey: .friction) ?? FrictionPolicy()
        scheduleFriction = try c.decodeIfPresent(FrictionPolicy.self, forKey: .scheduleFriction)
            ?? FrictionPolicy(skipLimit: 0, postponeLimit: 2)
        scheduleWindows = try c.decodeIfPresent([TimeWindow].self, forKey: .scheduleWindows) ?? []
        scheduleEnabled = try c.decodeIfPresent(Bool.self, forKey: .scheduleEnabled) ?? false
        scheduleRechargeSeconds = try c.decodeIfPresent(Int.self, forKey: .scheduleRechargeSeconds) ?? 60
        scheduleRechargePostponeSeconds = try c.decodeIfPresent(Int.self, forKey: .scheduleRechargePostponeSeconds) ?? 5 * 60
    }

    /// 当前休息阶段实际生效的禁点时长（秒）。引擎与 UI 共用这一个真相源。
    /// 时段强制且推迟额度已用尽时，遮罩上只剩「等 60 秒充能换 5 分钟」入口：
    /// 它本身已自带等待，不应再叠加 10 秒禁点，否则遮罩弹出先空等 10 秒。
    public func buttonDelaySeconds(for trigger: BreakTrigger, postponeRemaining: Int) -> Int {
        if trigger == .schedule && postponeRemaining == 0 { return 0 }
        return friction(for: trigger).buttonDelaySeconds
    }

    public func friction(for trigger: BreakTrigger) -> FrictionPolicy {
        switch trigger {
        case .workInterval:
            // 次数是派生值，不读 friction 里可能残留的历史配置（旧版本曾可在设置页改）。
            var policy = friction
            policy.skipLimit = workSkipLimit
            policy.postponeLimit = workPostponeLimit
            return policy
        case .schedule:
            // 禁点时长（防遮罩弹出瞬间误触）是全局单一设置：用户在设置页改一次，
            // 对所有遮罩生效。时段强制的差异只在"不可跳过、推迟次数更少"，
            // 不该另设一套禁点时长。
            // 旧实现让 scheduleFriction 保留自己的 buttonDelaySeconds，导致 UI 按
            // friction(5s) 显示"N 秒后可操作"、引擎却按 scheduleFriction(10s) 解禁，
            // 出现提示消失后按钮仍灰、再过 5 秒才可用的错位（实机 bug）。
            var policy = scheduleFriction
            policy.buttonDelaySeconds = friction.buttonDelaySeconds
            return policy
        }
    }

    /// 自然休息阈值档位（供设置页展示）。
    public static let naturalBreakOptions: [(label: String, seconds: Int)] = [
        ("关闭", 0),
        ("5 分钟", 5 * 60),
        ("10 分钟", 10 * 60),
        ("15 分钟", 15 * 60),
    ]

    /// 禁点时长档位。
    public static let buttonDelayOptions: [(label: String, seconds: Int)] = [
        ("5 秒", 5),
        ("10 秒", 10),
    ]
}
