import AppKit
import Combine
import Foundation
import QieXuXingCore

/// 左下角预告卡片的统一内容。工作区间与时段强制共用一张卡片，只按 trigger 切文案。
struct PrebreakNotice: Equatable {
    var trigger: BreakTrigger
    /// 距休息/时段开始的秒数（每秒递减）。
    var seconds: Int
    /// 预告窗口总时长（秒），进度条的分母：seconds / totalSeconds。
    var totalSeconds: Int
    /// 工作区间：休息时长（秒）。
    var restSeconds: Int
    /// 时段强制：时段结束时刻（HH:mm）。
    var endTimeText: String
}

/// 应用胶水层：持有状态机与系统服务，驱动定时器，把状态桥接给 SwiftUI。
///
/// 职责：
/// 1. 每秒 tick 状态机，传入真实 elapsed 与键鼠空闲秒数。
/// 2. 完成态（restCompleted）检测键鼠活动 → 结束休息。
/// 3. 时段强制：按时间点触发，每天每窗口只触发一次。
/// 4. 桥接 BreakEngine.state → @Published state（SwiftUI 观察）。
@MainActor
final class AppModel: ObservableObject {

    /// 对外暴露的状态（UI 只读）。
    @Published private(set) var state: BreakState
    /// 配置（设置页绑定；修改后调用 saveConfig）。
    @Published var config: BreakConfig

    private var engine: BreakEngine
    private let idleMonitor: IdleProviding

    private var timer: Timer?
    private var lastTickDate: Date?
    /// 状态写盘节流：每 5 秒一次 + 关键状态变化立即写，避免每秒 IO。
    private var persistCounter = 0
    private let persistInterval = 2
    /// 时段强制：当天已触发过的窗口 id（跨天自动清空）。
    private var triggeredWindowsToday: Set<UUID> = []
    private var lastTriggerDate: Date?

    /// 用户回到电脑前的空闲阈值（秒）：完成态下空闲低于此值视为"已回来"。
    private let returnIdleThreshold: TimeInterval = 2.0

    /// 阶段变化回调，供 App 入口驱动全屏遮罩显示/隐藏。
    var onPhaseChanged: ((BreakPhase) -> Void)?

    /// 左下角预告卡片内容；nil = 不显示。
    /// 工作区间与时段强制各有预告窗口，统一在这里派生，UI 只看这一个值。
    @Published private(set) var prebreak: PrebreakNotice?

    /// 休息期尝试 Cmd+Q 被拒时的短暂提示（2 秒后自动消失）。
    @Published private(set) var showTerminationHint = false
    private var terminationHintWork: DispatchWorkItem?

    func flashTerminationHint() {
        terminationHintWork?.cancel()
        showTerminationHint = true
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.showTerminationHint = false }
        }
        terminationHintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    init(config: BreakConfig = AppModel.loadConfig(), idleMonitor: IdleProviding = IdleMonitor()) {
        self.config = config
        self.idleMonitor = idleMonitor
        // 有快照则延续进度（如切换语言重启），否则全新开始。
        let restored = AppModel.loadState()
        if let snapshot = restored {
            self.engine = BreakEngine(config: config, restoring: snapshot)
        } else {
            self.engine = BreakEngine(config: config)
        }
        self.state = engine.state
        Diagnostics.lifecycle.notice(
            "启动 version=\(Diagnostics.appVersion, privacy: .public) restored=\(restored != nil, privacy: .public) config={\(Diagnostics.summary(config), privacy: .public)} state={\(Diagnostics.summary(self.state), privacy: .public)}"
        )
        bindEngine()
        observeSleepWake()
    }

    /// 监听系统休眠/唤醒：合盖休眠期间 Timer 停摆，唤醒后 elapsed 会是一个
    /// 巨大的墙钟差（几小时）。休息倒计时是墙钟语义，必须用这个真实差值
    /// 一次性扣减——否则醒来时时段早过了，倒计时还卡在旧值（实机 bug：385:00）。
    private func observeSleepWake() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                Diagnostics.lifecycle.notice("系统唤醒")
                self?.recalibrateAfterWake()
            }
        }
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                Diagnostics.lifecycle.notice("系统休眠，落盘当前状态 {\(Diagnostics.summary(self?.state ?? BreakState()), privacy: .public)}")
                self?.persistState()   // 休眠前落盘，避免丢进度
            }
        }
    }

    /// 唤醒后校准：用真实墙钟差推进一次状态机，让休息倒计时立刻跳变到正确值。
    private func recalibrateAfterWake() {
        let now = Date()
        let elapsed = lastTickDate.map { now.timeIntervalSince($0) } ?? 1.0
        lastTickDate = now
        let idle = idleMonitor.currentIdleSeconds()
        Diagnostics.lifecycle.notice(
            "唤醒校准 elapsed=\(Int(elapsed), privacy: .public)s idle=\(Int(idle), privacy: .public)s phaseBefore=\(String(describing: self.state.phase), privacy: .public)"
        )

        if state.phase == .restCompleted && idle < returnIdleThreshold {
            engine.handle(.userActivityDetected)
            Diagnostics.lifecycle.notice("唤醒后检测到键鼠活动，结束完成态 → {\(Diagnostics.summary(self.state), privacy: .public)}")
            return
        }
        engine.handle(.tick(elapsed: elapsed, idleSeconds: idle))
        persistState()
        Diagnostics.lifecycle.notice("唤醒校准完成 → {\(Diagnostics.summary(self.state), privacy: .public)}")

        // 唤醒后也立即重判时段：若当前已落入某时段（且尚未触发过），立刻触发。
        // 放宽到所有非"时段强制中"的状态：工作态、工作区间休息中（遮罩显示中）
        // 都要检测——遮罩显示时进入时段需无缝切到时段逻辑。
        if config.scheduleEnabled && state.trigger != .schedule {
            checkSchedule(at: now)
        }
    }

    /// 把 engine 的状态变化桥接到 @Published state 与阶段回调。
    private func bindEngine() {
        engine.onStateChange = { [weak self] newState in
            Task { @MainActor in
                guard let self else { return }
                let oldState = self.state
                self.state = newState
                // 仅在关键语义变化时记日志：阶段、触发来源、充能完成。
                // 每秒递减的倒计时不记录，避免刷屏。
                let phaseChanged = newState.phase != oldState.phase
                let triggerChanged = newState.trigger != oldState.trigger
                let rechargeFinished = oldState.postponeRechargeRemainingSeconds > 0
                    && newState.postponeRechargeRemainingSeconds == 0
                if phaseChanged || triggerChanged || rechargeFinished {
                    let reason = rechargeFinished ? "rechargeFinished" : (phaseChanged ? "phase" : "trigger")
                    Diagnostics.state.notice(
                        "状态变化[\(reason, privacy: .public)] old={\(Diagnostics.summary(oldState), privacy: .public)} new={\(Diagnostics.summary(newState), privacy: .public)}"
                    )
                }
                if phaseChanged {
                    self.onPhaseChanged?(newState.phase)
                    // 阶段切换是关键节点，立即落盘。
                    self.persistState()
                }
            }
        }
    }

    // MARK: - 生命周期

    func start() {
        guard timer == nil else { return }
        lastTickDate = Date()
        // 必须注册到 .common 而非默认 .default：遮罩窗口成为 key window 后，
        // run loop 会切到 .eventTracking / .modalPanel 等模式，.default 模式的
        // Timer 不再触发 → 状态栏倒计时与系统时钟一起冻结，点一下才恢复（实机 bug）。
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastTickDate = nil
    }

    // MARK: - 心跳

    private func tick() {
        let now = Date()
        let elapsed = lastTickDate.map { now.timeIntervalSince($0) } ?? 1.0
        lastTickDate = now

        let idle = idleMonitor.currentIdleSeconds()
        // 正常每秒一拍；明显超过 5 秒说明定时器被阻塞/卡顿（非系统休眠，休眠走唤醒校准）。
        if elapsed > 5 {
            Diagnostics.lifecycle.notice(
                "tick 间隔异常 elapsed=\(Int(elapsed), privacy: .public)s idle=\(Int(idle), privacy: .public)s state={\(Diagnostics.summary(self.state), privacy: .public)}"
            )
        }

        // 完成态：检测到键鼠活动 → 结束休息，进入下一轮工作。
        //（resting 阶段不检测，由状态机保证倒计时确定性）
        if state.phase == .restCompleted && idle < returnIdleThreshold {
            engine.handle(.userActivityDetected)
            return
        }

        engine.handle(.tick(elapsed: elapsed, idleSeconds: idle))
        persistCounter += 1
        if persistCounter >= persistInterval {
            persistCounter = 0
            persistState()
        }

        // 时段强制检测：工作态、以及工作区间休息中（遮罩显示中）都要检测，
        // 这样遮罩显示时进入时段能无缝切到时段逻辑；已是时段触发则不重复。
        if config.scheduleEnabled && state.trigger != .schedule {
            checkSchedule(at: now)
        }

        updatePrebreak(at: now)
    }

    /// 派生左下角预告卡片内容。两条路径共用一张卡片：
    /// - 工作区间：用状态机现成的 isApproachingBreak（phase=.working 且剩余 ≤ 提前量）。
    /// - 时段强制：时段是到点直接触发、没有"倒计时"，所以在 App 层单独算
    ///   "距下一个尚未触发的时段开始"的秒数，落在提前量窗口内就预告。
    /// 已经在休息/完成态、或正处时段 episode（含推迟）时不预告——遮罩已经在场。
    private func updatePrebreak(at now: Date) {
        // 直接读 engine.state：引擎可能在本拍刚因自然休息把工作区间清零，
        // @Published state 的桥接是异步的，用旧值会晚一拍才收起预告卡片。
        let s = engine.state
        guard s.phase == .working, s.trigger != .schedule else {
            if prebreak != nil { prebreak = nil }
            return
        }

        if s.isApproachingBreak {
            let notice = PrebreakNotice(
                trigger: .workInterval,
                seconds: s.secondsUntilBreak,
                totalSeconds: config.warningLeadSeconds,
                restSeconds: config.restDurationSeconds,
                endTimeText: ""
            )
            if prebreak != notice { prebreak = notice }
            return
        }

        if config.scheduleEnabled {
            let lead = config.warningLeadSeconds
            var best: (seconds: Int, window: TimeWindow)?
            for window in config.scheduleWindows where window.isEnabled {
                // 今天已触发过的窗口不再预告（当天每窗口只触发一次）。
                if triggeredWindowsToday.contains(window.id) { continue }
                let start = Self.scheduleStartDate(window: window, from: now)
                let seconds = Int(start.timeIntervalSince(now).rounded(.up))
                guard seconds > 0, seconds <= lead else { continue }
                if best == nil || seconds < best!.seconds {
                    best = (seconds, window)
                }
            }
            if let best {
                let notice = PrebreakNotice(
                    trigger: .schedule,
                    seconds: best.seconds,
                    totalSeconds: lead,
                    restSeconds: 0,
                    endTimeText: best.window.endText
                )
                if prebreak != notice { prebreak = notice }
                return
            }
        }

        if prebreak != nil { prebreak = nil }
    }

    /// 距 now 最近的下一次时段开始时刻（今天已过则取明天）。
    nonisolated private static func scheduleStartDate(window: TimeWindow, from now: Date) -> Date {
        let cal = Calendar.current
        var start = cal.date(bySettingHour: window.startHour, minute: window.startMinute, second: 0, of: now) ?? now
        if start <= now {
            start = cal.date(byAdding: .day, value: 1, to: start) ?? start
        }
        return start
    }

    // MARK: - 命令转发

    func postpone() {
        let before = state
        engine.handle(.postpone)
        persistState()
        Diagnostics.state.notice(
            "命令 postpone before={\(Diagnostics.summary(before), privacy: .public)} after={\(Diagnostics.summary(self.state), privacy: .public)}"
        )
    }

    func skip() {
        let before = state
        engine.handle(.skip)
        persistState()
        Diagnostics.state.notice(
            "命令 skip before={\(Diagnostics.summary(before), privacy: .public)} after={\(Diagnostics.summary(self.state), privacy: .public)}"
        )
    }

    /// 配置变更后原地更新状态机：保留当前工作/休息进度。
    ///
    /// 旧实现 `BreakEngine(config:)` 重建 engine → activeSeconds 归零 → 倒计时跳回 45:00。
    /// 用户只是改了个无关参数（甚至选回原值）也会中招。现在只同步阈值，进度不动；
    /// 值根本没变时连 updateConfig 都跳过。
    func applyConfig() {
        saveConfig()
        guard engine.config != config else {
            Diagnostics.persistence.notice("配置未变化，跳过更新")
            return
        }
        let old = engine.config
        engine.updateConfig(config)
        Diagnostics.persistence.notice(
            "配置已更新 before={\(Diagnostics.summary(old), privacy: .public)} after={\(Diagnostics.summary(self.config), privacy: .public)} state={\(Diagnostics.summary(self.state), privacy: .public)}"
        )
    }

    // MARK: - 时段强制

    private func checkSchedule(at date: Date) {
        // 跨天清空触发记录。
        if let last = lastTriggerDate, !Calendar.current.isDate(last, inSameDayAs: date) {
            triggeredWindowsToday.removeAll()
        }
        lastTriggerDate = date

        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0

        for window in config.scheduleWindows where window.isEnabled {
            guard window.contains(hour: hour, minute: minute) else { continue }
            // 时段是墙钟语义：只要当前时刻落在启用窗口内，就必须处于时段 episode。
            // 触发门槛从"当天是否触发过"放宽为"引擎是否已不在时段态"——
            // 一旦时段态因任何原因丢失（旧 bug 现场 / 快照异常 / 睡过但未到结束），
            // 下一拍立即重新进入，避免永久卡在普通工作区间显示 45:00。
            // triggerSchedule 内部对已是 .schedule 的态有 guard，不会重复重置
            // 正在进行的倒计时/推迟。外层调用点也已保证 trigger != .schedule。
            if !triggeredWindowsToday.contains(window.id) || state.trigger != .schedule {
                // 今天已经触发过该窗口、但引擎已不在时段态：属于自愈重入。
                let rearming = triggeredWindowsToday.contains(window.id)
                triggeredWindowsToday.insert(window.id)
                // 计算距时段结束的剩余秒数（处理跨零点：结束时间可能在次日）。
                let remaining = Self.secondsUntilWindowEnd(window: window, date: date)
                // 时段结束的绝对时刻（唯一真相），供引擎用墙钟重算剩余。
                let deadline = Self.windowEndDate(window: window, date: date)
                // 结束时刻展示文本（HH:mm），供遮罩显示"到 X 结束"锚点。
                let endText = String(format: "%02d:%02d", window.endHour, window.endMinute)
                Diagnostics.schedule.notice(
                    "触发时段 window=\(window.label.isEmpty ? "(未命名)" : window.label, privacy: .public) range=\(window.startText, privacy: .public)-\(window.endText, privacy: .public) remaining=\(remaining, privacy: .public)s deadline=\(deadline, privacy: .public) rearm=\(rearming, privacy: .public) triggerBefore=\(String(describing: self.state.trigger), privacy: .public)"
                )
                engine.handle(.triggerSchedule(remainingSeconds: remaining, endTimeText: endText, deadline: deadline))
                break  // 一次只触发一个窗口
            }
        }
    }

    /// 计算当前时刻距时段结束的剩余秒数。跨零点时段（如 23:00–07:00）结束时点在次日。
    nonisolated private static func secondsUntilWindowEnd(window: TimeWindow, date: Date) -> Int {
        max(0, Int(windowEndDate(window: window, date: date).timeIntervalSince(date).rounded(.up)))
    }

    /// 计算时段结束的绝对时刻（唯一真相）。跨零点时段结束时点在次日。
    nonisolated private static func windowEndDate(window: TimeWindow, date: Date) -> Date {
        let cal = Calendar.current
        let now = date

        // 构建"今天 endHour:endMinute"的结束时间点。
        var end = cal.date(bySettingHour: window.endHour, minute: window.endMinute, second: 0, of: now) ?? now

        // 跨零点：start > end（如 23:00–07:00），结束点在次日。
        if window.startHour > window.endHour || (window.startHour == window.endHour && window.startMinute > window.endMinute) {
            end = cal.date(byAdding: .day, value: 1, to: end) ?? end
        }

        return end
    }

    // MARK: - 配置持久化

    nonisolated     private static let configKey = "qiexuxing.config.v1"
    nonisolated private static let stateKey = "qiexuxing.state.v1"

    nonisolated static func loadState() -> BreakState? {
        guard let data = UserDefaults.standard.data(forKey: stateKey) else {
            Diagnostics.persistence.notice("state: 无快照，全新开始")
            return nil
        }
        do {
            let state = try JSONDecoder().decode(BreakState.self, from: data)
            Diagnostics.persistence.notice("state: 已恢复 {\(Diagnostics.summary(state), privacy: .public)}")
            return state
        } catch {
            Diagnostics.persistence.error("state: 解码失败，丢弃快照全新开始 error=\(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// 重启前可由协调器显式调用，确保最后几秒进度不丢。
    func persistState() {
        do {
            let data = try JSONEncoder().encode(state)
            UserDefaults.standard.set(data, forKey: Self.stateKey)
        } catch {
            Diagnostics.persistence.error("state: 编码失败，本次未落盘 error=\(String(describing: error), privacy: .public)")
        }
    }

    nonisolated static func loadConfig() -> BreakConfig {
        guard let data = UserDefaults.standard.data(forKey: configKey) else {
            let fallback = BreakConfig()
            Diagnostics.persistence.notice("config: 无快照，使用默认配置 {\(Diagnostics.summary(fallback), privacy: .public)}")
            return fallback
        }
        do {
            let config = try JSONDecoder().decode(BreakConfig.self, from: data)
            Diagnostics.persistence.notice("config: 已加载 {\(Diagnostics.summary(config), privacy: .public)}")
            return config
        } catch {
            let fallback = BreakConfig()
            Diagnostics.persistence.error(
                "config: 解码失败，回退默认配置（时段强制等设置会失效）error=\(String(describing: error), privacy: .public) fallback={\(Diagnostics.summary(fallback), privacy: .public)}"
            )
            return fallback
        }
    }

    /// 仅持久化，不重建状态机。用于时段窗口等不影响当前计时循环的改动，
    /// 避免用户编辑设置时把正在进行的 45 分钟进度清零。
    func persistConfig() {
        do {
            let data = try JSONEncoder().encode(config)
            UserDefaults.standard.set(data, forKey: Self.configKey)
        } catch {
            Diagnostics.persistence.error("config: 编码失败，本次未落盘 error=\(String(describing: error), privacy: .public)")
        }
    }

    func saveConfig() { persistConfig() }
}

