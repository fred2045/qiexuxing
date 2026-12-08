import Combine
import Foundation
import QieXuXingCore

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
    /// 时段强制：当天已触发过的窗口 id（跨天自动清空）。
    private var triggeredWindowsToday: Set<UUID> = []
    private var lastTriggerDate: Date?

    /// 用户回到电脑前的空闲阈值（秒）：完成态下空闲低于此值视为"已回来"。
    private let returnIdleThreshold: TimeInterval = 2.0

    /// 阶段变化回调，供 App 入口驱动全屏遮罩显示/隐藏。
    var onPhaseChanged: ((BreakPhase) -> Void)?

    init(config: BreakConfig = AppModel.loadConfig(), idleMonitor: IdleProviding = IdleMonitor()) {
        self.config = config
        self.idleMonitor = idleMonitor
        self.engine = BreakEngine(config: config)
        self.state = engine.state
        bindEngine()
    }

    /// 把 engine 的状态变化桥接到 @Published state 与阶段回调。
    private func bindEngine() {
        engine.onStateChange = { [weak self] newState in
            Task { @MainActor in
                guard let self else { return }
                let oldPhase = self.state.phase
                self.state = newState
                if newState.phase != oldPhase {
                    self.onPhaseChanged?(newState.phase)
                }
            }
        }
    }

    // MARK: - 生命周期

    func start() {
        guard timer == nil else { return }
        lastTickDate = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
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

        // 完成态：检测到键鼠活动 → 结束休息，进入下一轮工作。
        //（resting 阶段不检测，由状态机保证倒计时确定性）
        if state.phase == .restCompleted && idle < returnIdleThreshold {
            engine.handle(.userActivityDetected)
            return
        }

        engine.handle(.tick(elapsed: elapsed, idleSeconds: idle))

        // 时段强制检测（工作阶段才触发）。
        if config.scheduleEnabled && state.phase == .working {
            checkSchedule(at: now)
        }
    }

    // MARK: - 命令转发

    func postpone() { engine.handle(.postpone) }
    func skip() { engine.handle(.skip) }

    /// 配置变更后重建状态机（MVP：运行期改配置以重启调度器生效）。
    func applyConfig() {
        saveConfig()
        let wasRunning = timer != nil
        stop()
        engine.onStateChange = nil

        let newEngine = BreakEngine(config: config)
        self.engine = newEngine
        self.state = newEngine.state
        self.triggeredWindowsToday.removeAll()
        bindEngine()

        if wasRunning { start() }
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
            if !triggeredWindowsToday.contains(window.id) {
                triggeredWindowsToday.insert(window.id)
                engine.handle(.triggerSchedule)
                break  // 一次只触发一个窗口
            }
        }
    }

    // MARK: - 配置持久化

    private static let configKey = "qiexuxing.config.v1"

    nonisolated static func loadConfig() -> BreakConfig {
        guard let data = UserDefaults.standard.data(forKey: configKey),
              let decoded = try? JSONDecoder().decode(BreakConfig.self, from: data) else {
            return BreakConfig()
        }
        return decoded
    }

    func saveConfig() {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: Self.configKey)
    }
}
