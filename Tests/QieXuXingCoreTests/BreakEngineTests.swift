import XCTest
@testable import QieXuXingCore

/// 状态机核心规则测试。
///
/// 每一条对应需求文档 §10 的一个决策。"不误报、治无视"两个产品灵魂
/// 全靠这些规则守住，所以它们必须被测试锁定。
final class BreakEngineTests: XCTestCase {

    // MARK: - Helpers

    /// 模拟"用户在活动"地工作 N 秒（每次 tick 1 秒，idle = 0）。
    private func work(_ engine: BreakEngine, seconds: Int) {
        for _ in 0..<seconds {
            engine.handle(.tick(elapsed: 1, idleSeconds: 0))
        }
    }

    /// 工作到刚好触发遮罩（45 分钟）。
    private func workUntilBreak(_ engine: BreakEngine) {
        work(engine, seconds: engine.config.workIntervalSeconds)
    }

    /// 等待禁点期结束（按钮可点）。
    private func passButtonDelay(_ engine: BreakEngine) {
        let delay = engine.config.friction.buttonDelaySeconds
        for _ in 0..<delay {
            engine.handle(.tick(elapsed: 1, idleSeconds: 0))
        }
    }

    /// 触发时段强制（deadline 与 remaining 一致，正常 tick 不触发墙钟校准）。
    private func triggerSchedule(_ engine: BreakEngine, remainingSeconds: Int, endTimeText: String = "13:00") {
        let deadline = Date().addingTimeInterval(TimeInterval(remainingSeconds))
        engine.handle(.triggerSchedule(remainingSeconds: remainingSeconds, endTimeText: endTimeText, deadline: deadline))
    }

    // MARK: - 规则 1：连续空闲满 naturalBreak（总空闲时长）→ 归零重记

    func testIdleBeyondNaturalBreakResetsWorkInterval() {
        let engine = BreakEngine()
        work(engine, seconds: 20 * 60)              // 已工作 20 分钟

        // 连续空闲按墙钟递增到 299 秒：未满 5 分钟总空闲，不清零
        for i in 1...(5 * 60 - 1) {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertGreaterThan(engine.state.activeSeconds, 0, "299 秒未满 naturalBreak，不清零")

        // 第 300 秒 → 自然休息（5 分钟就是 300 秒总空闲，不是 90+300）
        engine.handle(.tick(elapsed: 1, idleSeconds: 5 * 60))
        XCTAssertEqual(engine.state.activeSeconds, 0, "总空闲满 naturalBreak 必须归零重记")
        XCTAssertEqual(engine.state.phase, .working)
    }

    func testIdleExactlyAtNaturalBreakResets() {
        let engine = BreakEngine()
        work(engine, seconds: 10 * 60)
        // 恰好连续空闲满 5 分钟（总空闲 300 秒）
        for i in 1...(5 * 60) {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.activeSeconds, 0, "恰好满 naturalBreak 应归零")
    }

    func testNaturalBreakOffNeverResets() {
        var config = BreakConfig()
        config.naturalBreakSeconds = 0            // Off
        let engine = BreakEngine(config: config)
        work(engine, seconds: 10 * 60)
        engine.handle(.tick(elapsed: 1, idleSeconds: 30 * 60)) // 空闲 30 分钟
        XCTAssertEqual(engine.state.activeSeconds, 10 * 60, "关闭后空闲不归零")
    }

    // MARK: - 规则 2：短停顿（≤90 秒）算真实活动

    func testShortPauseCountsAsWork() {
        let engine = BreakEngine()
        work(engine, seconds: 60)
        engine.handle(.tick(elapsed: 1, idleSeconds: 90))     // 恰好 90 秒
        XCTAssertEqual(engine.state.activeSeconds, 61, "≤90 秒应累计")
    }

    // MARK: - 规则 3：中间地带（90 秒 ~ 5 分钟）暂停计时、不立即清零

    func testMiddleGroundAccumulatesTowardNaturalBreak() {
        let engine = BreakEngine()
        work(engine, seconds: 10 * 60)

        // 连续空闲 3 分钟：超过 AFK 阈值后暂停累计，但未满 5 分钟不清零
        for i in 1...(3 * 60) {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertGreaterThan(engine.state.activeSeconds, 0, "未满 naturalBreak 不立即清零")
        XCTAssertEqual(engine.state.phase, .working)

        // 继续空闲到总时长 5 分钟 → 归零重记
        for i in (3 * 60 + 1)...(5 * 60) {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.activeSeconds, 0, "总空闲满 naturalBreak 应归零重记")
    }

    // MARK: - 预告窗口与 AFK / 自然休息的交互

    /// 进入最后 30 秒预告窗口后，AFK 不再暂停倒计时：遮罩按节奏弹出，
    /// 不会卡在预告倒计时上，也不会恢复时只剩不足 30 秒。
    func testPreBreakWindowKeepsRhythmWhenAFK() {
        let engine = BreakEngine()
        work(engine, seconds: engine.config.workIntervalSeconds - 25)
        XCTAssertTrue(engine.state.isApproachingBreak, "应处于预告窗口")

        // 空闲从 85 秒涨到 110 秒（跨过 AFK 阈值 90 秒），墙钟过 25 秒
        for i in 1...25 {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(85 + i)))
        }
        XCTAssertEqual(engine.state.phase, .resting, "预告窗口内 AFK 仍按节奏弹出遮罩")
        XCTAssertEqual(engine.state.trigger, .workInterval)
    }

    /// 预告卡片显示期间若直接满足自然休息阈值（如合盖唤醒后空闲已超 5 分钟），
    /// 工作倒计时归零、退出预告窗口（App 层据此收起预告卡片）。
    func testNaturalBreakDuringPreBreakResetsAndLeavesApproach() {
        let engine = BreakEngine()
        work(engine, seconds: engine.config.workIntervalSeconds - 20)
        XCTAssertTrue(engine.state.isApproachingBreak)

        engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(5 * 60)))
        XCTAssertEqual(engine.state.activeSeconds, 0, "自然休息应清零工作倒计时")
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertFalse(engine.state.isApproachingBreak, "清零后不再处于预告窗口")
    }

    // MARK: - 碎片化空闲抵扣遮罩时长

    /// 紧邻遮罩的那段空闲要抵扣：它与遮罩后的休息连成"同一整段休息"。
    /// 用户 2026-12-14 拍板——"遮罩显示前没有键鼠活动的时间抵扣进去"。
    func testFragmentImmediatelyBeforeMaskIsCredited() {
        let base = BreakEngine()
        work(base, seconds: base.config.workIntervalSeconds - 1)
        var snapshot = base.state
        snapshot.fragmentRestSeconds = 60
        let engine = BreakEngine(restoring: snapshot)

        // 回到键鼠，工作 1 秒即触发遮罩 → 紧邻的空闲保留并抵扣
        engine.handle(.tick(elapsed: 1, idleSeconds: 0))
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.fragmentRestSeconds, 0, "抵扣后碎片应被消费")
        XCTAssertEqual(engine.state.restRemainingSeconds, engine.config.restDurationSeconds - 60,
                       "紧邻遮罩的 60 秒空闲应抵扣，遮罩从 4 分钟开始")
    }

    /// 被工作隔断的更早空闲作废，只剩最近一次空闲的时长。
    /// 用户："再早之前的都不算"。
    func testWorkInterruptClearsOlderFragment() {
        let engine = BreakEngine()
        work(engine, seconds: engine.config.workIntervalSeconds - 260)

        // 第一段空闲：总空闲 210 秒 = 90 秒内算工作 + 120 秒 AFK 碎片
        for i in 1...210 {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.fragmentRestSeconds, 120)

        // 回到键鼠工作，但尚未触发遮罩 → 这段空闲被隔断，作废
        engine.handle(.tick(elapsed: 1, idleSeconds: 0))
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.fragmentRestSeconds, 0, "被工作隔断的更早空闲应作废")

        // 第二段空闲 60 秒（AFK 超出阈值部分）→ 从 0 重新记，不累加第一段
        for i in 1...150 {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.fragmentRestSeconds, 60, "只记最近一次空闲，不累加历史")
    }

    /// 碎片抵扣的保底：倒计时不能低于 max(按钮禁点时长, 30s)。
    /// 若碎片几乎等于整段休息时长，遮罩仍要保留下限时长。
    func testFragmentCreditHasMinimumFloor() {
        var config = BreakConfig()
        config.restDurationSeconds = 5 * 60          // 5 分钟
        config.friction.buttonDelaySeconds = 10     // 禁点 10 秒 → 下限 = max(30,10) = 30
        let base = BreakEngine(config: config)
        work(base, seconds: base.config.workIntervalSeconds - 1)
        var snapshot = base.state
        snapshot.fragmentRestSeconds = 290          // 4 分 50 秒碎片
        let engine = BreakEngine(config: config, restoring: snapshot)

        // 触发遮罩：290 秒碎片抵扣，但倒计时要保底 30 秒
        engine.handle(.tick(elapsed: 1, idleSeconds: 0))
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.restRemainingSeconds, 30, "遮罩倒计时不能低于下限 30 秒")
        // 只消费了 270 秒（5min - 30s），剩余 20 秒保留到下一轮
        XCTAssertEqual(engine.state.fragmentRestSeconds, 20, "超出下限的碎片应保留")
    }

    /// 碎片抵扣跨重启持久化：快照恢复后 fragmentRestSeconds 延续。
    func testFragmentRestSurvivesSnapshotRestore() throws {
        let engine = BreakEngine()
        work(engine, seconds: engine.config.workIntervalSeconds - 260)
        // 总空闲 210 秒：超过 AFK 阈值后的 120 秒记作碎片
        for i in 1...210 {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.fragmentRestSeconds, 120)

        let data = try JSONEncoder().encode(engine.state)
        let decoded = try JSONDecoder().decode(BreakState.self, from: data)
        let restored = BreakEngine(restoring: decoded)

        XCTAssertEqual(restored.state.fragmentRestSeconds, 120, "碎片休息应跨重启延续")
    }

    /// 自然休息（连续空闲满 naturalBreak）应清零碎片：用户已真正休息够，无需再抵扣。
    func testNaturalBreakClearsFragmentRest() {
        let engine = BreakEngine()
        work(engine, seconds: engine.config.workIntervalSeconds - 260)
        for i in 1...210 {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.fragmentRestSeconds, 120)

        // 继续连续空闲直到总时长满 5 分钟（300 秒）
        for i in 211...(5 * 60) {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.activeSeconds, 0, "自然休息归零")
        XCTAssertEqual(engine.state.fragmentRestSeconds, 0, "自然休息应同时清零碎片")
    }

    // MARK: - 规则 4：累计到工作区间 → 进入休息（治无视的触发点）

    func testReachingWorkIntervalEntersResting() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.restRemainingSeconds, engine.config.restDurationSeconds)
        XCTAssertFalse(engine.state.buttonsEnabled, "禁点期应生效")
    }

    // MARK: - 规则 5：休息期间键鼠活动不影响倒计时（确定性）

    func testActivityDuringRestDoesNotResetCountdown() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        let remaining = engine.state.restRemainingSeconds
        // 休息期间"疯狂敲键盘"：idle=0，但倒计时必须照走
        for _ in 0..<60 {
            engine.handle(.tick(elapsed: 1, idleSeconds: 0))
        }
        XCTAssertEqual(engine.state.restRemainingSeconds, remaining - 60,
                       "休息倒计时不受键鼠活动影响")
    }

    // MARK: - 规则 6：倒计时归零 → 完成态，超时继续累计

    func testCountdownZeroEntersRestCompletedAndKeepsCounting() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        work(engine, seconds: engine.config.restDurationSeconds)  // 走完休息
        XCTAssertEqual(engine.state.phase, .restCompleted)

        // 完成态停留（人还没回来），超时继续累计
        for _ in 0..<120 {
            engine.handle(.tick(elapsed: 1, idleSeconds: 30))
        }
        XCTAssertEqual(engine.state.restElapsedSeconds, engine.config.restDurationSeconds + 120)
    }

    // MARK: - 规则 7：完成态检测到键鼠 → 回到工作（精确对齐）

    func testUserActivityEndsRest() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        work(engine, seconds: engine.config.restDurationSeconds)
        XCTAssertEqual(engine.state.phase, .restCompleted)

        engine.handle(.userActivityDetected)
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.activeSeconds, 0, "回到工作时从零累计")
    }

    func testUserActivityIgnoredOutsideRestCompleted() {
        let engine = BreakEngine()
        work(engine, seconds: 100)
        engine.handle(.userActivityDetected)
        XCTAssertEqual(engine.state.activeSeconds, 100, "工作阶段收到该命令应忽略")
        XCTAssertEqual(engine.state.phase, .working)
    }

    // MARK: - 规则 8：跳过/推迟互斥 + 禁点期

    func testButtonsDisabledDuringButtonDelay() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .resting, "禁点期内推迟应无效")
        engine.handle(.skip)
        XCTAssertEqual(engine.state.phase, .resting, "禁点期内跳过应无效")
    }

    func testPostponeDisablesSkip() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        passButtonDelay(engine)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.skipRemaining, 0, "推迟后跳过次数归零")
        XCTAssertEqual(engine.state.postponeRemaining, 3)
        XCTAssertEqual(engine.state.phase, .working)
    }

    func testSkipDisablesPostpone() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        passButtonDelay(engine)
        engine.handle(.skip)
        XCTAssertEqual(engine.state.postponeRemaining, 0, "跳过后推迟次数归零")
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.activeSeconds, 0)
    }

    // MARK: - 规则 9：限额 + 封顶 = 2 × 工作区间

    func testSkipCapsWorkAtTwoIntervals() {
        let engine = BreakEngine()
        workUntilBreak(engine)                      // 工作一个区间，第 1 次触发
        passButtonDelay(engine)
        engine.handle(.skip)                        // 跳过（唯一一次）
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.skipRemaining, 0, "跳过后 skip 归零")
        XCTAssertEqual(engine.state.postponeRemaining, 0, "跳过后 postpone 互斥归零")

        // 再工作一整轮（累计 2 × 工作区间），第 2 次触发
        work(engine, seconds: engine.config.workIntervalSeconds)
        XCTAssertEqual(engine.state.phase, .resting)
        passButtonDelay(engine)
        engine.handle(.skip)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .resting, "累计 2 倍工作区间后无出口，必须休息")
        XCTAssertEqual(engine.state.skipRemaining, 0)
        XCTAssertEqual(engine.state.postponeRemaining, 0)
    }

    /// 封顶口径是"2 × 工作区间"，不是写死的 90 分钟：改区间后封顶必须随之滑动。
    /// 25 分钟区间 → 封顶 50 分钟；跳过一次后再干满一个区间就到顶，无出口。
    func testCapSlidesWithWorkInterval() {
        var config = BreakConfig()
        config.workIntervalSeconds = 25 * 60
        XCTAssertEqual(config.maxContinuousWorkSeconds, 50 * 60, "封顶 = 2 × 25 分钟")

        let engine = BreakEngine(config: config)
        work(engine, seconds: config.workIntervalSeconds)   // 25 分钟 → 第 1 次触发
        passButtonDelay(engine)
        engine.handle(.skip)
        work(engine, seconds: config.workIntervalSeconds)   // 再 25 分钟 → 累计 50 分钟
        XCTAssertEqual(engine.state.phase, .resting, "累计 2 倍区间后必须休息")
        passButtonDelay(engine)
        engine.handle(.skip)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .resting, "50 分钟到顶，无出口，不能突破封顶")
    }

    /// 次数是派生值：跳过恒 1，推迟 = ⌊区间/10⌋，随区间联动；设置页不可改。
    func testFrictionCountsAreDerivedFromInterval() {
        for (minutes, expectedPostpone) in [(25, 2), (45, 4), (50, 5), (60, 6)] {
            var config = BreakConfig()
            config.workIntervalSeconds = minutes * 60
            let work = config.friction(for: .workInterval)
            XCTAssertEqual(work.skipLimit, 1, "\(minutes) 分钟：跳过恒为 1")
            XCTAssertEqual(work.postponeLimit, expectedPostpone, "\(minutes) 分钟：推迟 = ⌊区间/10⌋")
            XCTAssertLessThanOrEqual(work.postponeLimit * work.postponeDurationSeconds,
                                     config.workIntervalSeconds, "推迟总时长不得超过一个工作区间")
        }
        // 时段强制是独立规则：不可跳过、固定推迟 2 次，不受区间联动影响。
        var cfg = BreakConfig(); cfg.workIntervalSeconds = 25 * 60
        XCTAssertEqual(cfg.friction(for: .schedule).skipLimit, 0)
        XCTAssertEqual(cfg.friction(for: .schedule).postponeLimit, 2)
    }

    func testPostponeCapBelowTwoIntervals() {
        let engine = BreakEngine()
        workUntilBreak(engine)                      // 45 分钟

        // 用完 4 次推迟，每次推迟倒计时走完 10 分钟后再次触发
        for _ in 0..<4 {
            passButtonDelay(engine)
            engine.handle(.postpone)
            XCTAssertEqual(engine.state.phase, .working)
            XCTAssertEqual(engine.state.postponeCountdownSeconds,
                           engine.config.friction.postponeDurationSeconds,
                           "推迟后应启动一个 10 分钟倒计时")
            // 倒计时递减 10 分钟 → 归零重新触发
            work(engine, seconds: engine.config.friction.postponeDurationSeconds)
            XCTAssertEqual(engine.state.phase, .resting, "推迟倒计时归零应重新触发休息")
        }
        XCTAssertEqual(engine.state.postponeRemaining, 0, "4 次推迟用完后无剩余")
        XCTAssertEqual(engine.state.skipRemaining, 0, "推迟后 skip 永远为 0，无逃逸出口")
    }

    // MARK: - 推迟倒计时（修正：推迟显示的是"再延后多久"，而非回退工作区间）

    /// 推迟后 `secondsUntilBreak` 应显示推迟倒计时（10 分钟），而不是回到工作区间剩余。
    func testPostponeShowsCountdownNotWorkInterval() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        passButtonDelay(engine)
        engine.handle(.postpone)

        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.secondsUntilBreak,
                       engine.config.friction.postponeDurationSeconds,
                       "推迟后应显示 10 分钟倒计时，而非 45:00")

        // 走 3 分钟后，倒计时显示 7 分钟
        work(engine, seconds: 3 * 60)
        XCTAssertEqual(engine.state.secondsUntilBreak,
                       engine.config.friction.postponeDurationSeconds - 3 * 60,
                       "推迟倒计时应递减")
    }

    /// 时段强制推迟：activeSeconds 很小（如 0），推迟后也应显示推迟倒计时（受时段约束），
    /// 而不是回退到 45:00（这是 bug 现场：21:00 时段强制推迟后显示 44:xx）。
    func testSchedulePostponeShowsCountdown() {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 30 * 60)  // 时段剩余 30 分钟
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.restRemainingSeconds, 30 * 60, "时段强制倒计时 = 距时段结束")
        passButtonDelay(engine)

        engine.handle(.postpone)                    // 时段强制只推迟 2 次，第 1 次
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.secondsUntilBreak,
                       engine.config.scheduleFriction.postponeDurationSeconds,
                       "时段强制推迟后应显示推迟倒计时（10 分钟），而非 45:00")
        XCTAssertEqual(engine.state.postponeCountdownSeconds,
                       engine.config.scheduleFriction.postponeDurationSeconds)
    }

    /// 时段强制倒计时 = 距时段结束剩余秒数（而非预设休息时长）。
    func testScheduleCountdownIsTimeUntilWindowEnd() {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 25 * 60)  // 时段还剩 25 分钟
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.restRemainingSeconds, 25 * 60,
                       "时段强制倒计时应等于距时段结束，而非预设 5 分钟")
    }

    /// 旧配置快照缺少新字段（如 scheduleRechargeSeconds）时必须能解码，
    /// 不能整体失败回退到空默认配置——否则时段强制无声消失、倒计时变回 45:00
    /// （实机 bug：加充能字段后老用户的 scheduleEnabled=true / 2 个窗口全丢）。
    /// 旧状态快照缺新增字段（postponeRechargeRemainingSeconds / 两个 deadline）时
    /// 必须能解码，不能整体失败导致工作进度与摩擦额度丢失。
    func testLegacyStateMissingNewFieldsDecodesWithDefaults() throws {
        var s = BreakState()
        s.activeSeconds = 600
        s.postponeRemaining = 2
        let full = try JSONEncoder().encode(s)
        var obj = try JSONSerialization.jsonObject(with: full) as! [String: Any]
        obj.removeValue(forKey: "postponeRechargeRemainingSeconds")
        obj.removeValue(forKey: "postponeFromRecharge")
        obj.removeValue(forKey: "scheduleDeadline")
        obj.removeValue(forKey: "postponeDeadline")
        let legacy = try JSONSerialization.data(withJSONObject: obj)

        let decoded = try JSONDecoder().decode(BreakState.self, from: legacy)
        XCTAssertEqual(decoded.activeSeconds, 600, "旧快照的工作进度应保留")
        XCTAssertEqual(decoded.postponeRemaining, 2, "摩擦额度应保留")
        XCTAssertEqual(decoded.postponeRechargeRemainingSeconds, 0, "缺失新字段取默认值")
        XCTAssertFalse(decoded.postponeFromRecharge, "缺失新字段取默认值")
        XCTAssertNil(decoded.scheduleDeadline)
    }

    func testLegacyConfigMissingNewFieldDecodesWithDefaults() throws {
        var c = BreakConfig()
        c.scheduleEnabled = true
        c.scheduleWindows = [TimeWindow(label: "晚休", startHour: 21, endHour: 5)]
        let full = try JSONEncoder().encode(c)
        var obj = try JSONSerialization.jsonObject(with: full) as! [String: Any]
        obj.removeValue(forKey: "scheduleRechargeSeconds")     // 模拟旧版本快照缺该字段
        obj.removeValue(forKey: "scheduleRechargePostponeSeconds")
        let legacy = try JSONSerialization.data(withJSONObject: obj)

        let decoded = try JSONDecoder().decode(BreakConfig.self, from: legacy)
        XCTAssertTrue(decoded.scheduleEnabled, "旧配置缺字段不应导致整体解码失败")
        XCTAssertEqual(decoded.scheduleWindows.count, 1, "时段窗口应保留")
        XCTAssertEqual(decoded.scheduleRechargeSeconds, 60, "缺失的新字段应取默认值")
        XCTAssertEqual(decoded.scheduleRechargePostponeSeconds, 5 * 60, "缺失的新字段应取默认值")
    }

    /// 时段强制的结束时刻文本被记录，供遮罩显示"到 13:00 结束"锚点；
    /// 且随状态快照持久化（重启后仍能显示结束时刻）。
    func testScheduleRecordsEndTimeText() {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 25 * 60)
        XCTAssertEqual(engine.state.scheduleEndTimeText, "13:00",
                       "时段结束时刻应被记录")

        // 快照恢复后结束时刻仍在（Codable 持久化）。
        let restored = BreakEngine(config: BreakConfig(), restoring: engine.state)
        XCTAssertEqual(restored.state.scheduleEndTimeText, "13:00")
    }

    /// 合盖休眠场景：时段强制的剩余是墙钟语义，合盖一夜后时段早已结束，
    /// 唤醒时应立即归零进入完成态，而不是卡在旧倒计时（实机 bug：时段早过了还停在 385:00）。
    func testRestCountdownUsesWallClockOnWake() {
        // 注入可控时钟：触发时段时是 21:00，时段到次日 05:00 结束（deadline）。
        var current = Date(timeIntervalSince1970: 1_700_000_000)  // 固定基准
        let engine = BreakEngine()
        engine.now = { current }

        // 触发时段强制：剩余 8 小时到 05:00。
        let deadline = current.addingTimeInterval(8 * 3600)
        engine.handle(.triggerSchedule(remainingSeconds: 8 * 3600, endTimeText: "05:00", deadline: deadline))
        XCTAssertEqual(engine.state.restRemainingSeconds, 8 * 3600)

        // 合盖一夜（时钟前进 9 小时，已过 05:00），唤醒后 tick 携带大墙钟差。
        current = current.addingTimeInterval(9 * 3600)
        engine.handle(.tick(elapsed: 9 * 3600, idleSeconds: 0))

        XCTAssertEqual(engine.state.restRemainingSeconds, 0,
                       "时段早已结束，剩余应归零，而非卡在旧倒计时")
        XCTAssertEqual(engine.state.phase, .restCompleted,
                       "时段已过，应进入休息完成态")
    }

    /// 合盖期间不算"工作"：大 elapsed 下 activeSeconds 仍被钳制，不会暴涨。
    func testWorkSecondsClampedOnWake() {
        let engine = BreakEngine()
        // 合盖 6 小时后唤醒，期间空闲（idleSeconds 很大，但先模拟活动态）。
        engine.handle(.tick(elapsed: 6 * 3600, idleSeconds: 0))
        XCTAssertLessThanOrEqual(engine.state.activeSeconds, 3,
                       "合盖唤醒的 6 小时不应算作工作，activeSeconds 应被钳制")
    }

    /// 时段强制推迟后合盖：唤醒时推迟早已过期，且时段也已结束，应直接结束 episode。
    func testSchedulePostponeThenSleepEndsEpisode() {
        var current = Date(timeIntervalSince1970: 1_700_000_000)
        let engine = BreakEngine()
        engine.now = { current }

        // 触发时段强制（8 小时到结束），推迟 10 分钟。
        let deadline = current.addingTimeInterval(8 * 3600)
        engine.handle(.triggerSchedule(remainingSeconds: 8 * 3600, endTimeText: "05:00", deadline: deadline))
        passButtonDelay(engine)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertGreaterThan(engine.state.postponeCountdownSeconds, 0)

        // 合盖一夜（前进 9 小时），唤醒 tick 大墙钟差：推迟早已过期，时段也已结束。
        current = current.addingTimeInterval(9 * 3600)
        engine.handle(.tick(elapsed: 9 * 3600, idleSeconds: 0))

        // 应直接结束时段 episode，回到全新工作区间，而不是重新弹时段强制遮罩。
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.trigger, .workInterval)
        XCTAssertEqual(engine.state.postponeCountdownSeconds, 0)
        XCTAssertNil(engine.state.scheduleDeadline)
    }

    /// 时段强制推迟受时段约束：推迟不能越过时段结束点。
    func testSchedulePostponeCappedByWindowEnd() {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 3 * 60)  // 时段只剩 3 分钟
        XCTAssertEqual(engine.state.restRemainingSeconds, 3 * 60)
        passButtonDelay(engine)                     // 禁点 10 秒也消耗墙钟

        engine.handle(.postpone)                    // 想推迟 10 分钟，但时段只剩 2 分 50 秒
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.postponeCountdownSeconds, 3 * 60 - 10,
                       "推迟时长应被时段真实剩余截断，不能越过时段结束")
    }

    /// 时段强制推迟倒计时归零后，重新触发的倒计时 = 距时段结束的墙钟剩余。
    /// 禁点等待与推迟时长都消耗同一个时段窗口，不会把已休息过的时间再加回来。
    func testSchedulePostponeRetriggerWithReducedWindow() {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 30 * 60)  // 时段剩余 30 分钟
        passButtonDelay(engine)
        engine.handle(.postpone)                    // 推迟 10 分钟
        XCTAssertEqual(engine.state.postponeCountdownSeconds, 10 * 60)

        // 走完 10 分钟推迟倒计时
        work(engine, seconds: 10 * 60)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.restRemainingSeconds, 30 * 60 - 10 - 10 * 60,
                       "重新触发时倒计时应 = 距时段结束的真实墙钟剩余")
        XCTAssertEqual(engine.state.trigger, .schedule)
    }

    /// 推迟倒计时归零后重新触发休息，且 activeSeconds 不被推迟污染。
    func testPostponeCountdownZeroRetriggersRest() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        passButtonDelay(engine)
        engine.handle(.postpone)

        // 走完 10 分钟推迟倒计时
        work(engine, seconds: engine.config.friction.postponeDurationSeconds)
        XCTAssertEqual(engine.state.phase, .resting, "推迟倒计时归零应重新触发休息")
        XCTAssertEqual(engine.state.postponeCountdownSeconds, 0)
    }

    /// 推迟倒计时期间的自然休息：空闲满 naturalBreak 应清零推迟倒计时。
    func testNaturalBreakDuringPostponeClearsCountdown() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        passButtonDelay(engine)
        engine.handle(.postpone)
        XCTAssertGreaterThan(engine.state.postponeCountdownSeconds, 0)

        // 推迟期间连续空闲满 5 分钟（总空闲 300 秒）→ 自然休息，推迟倒计时清零
        for i in 1...(5 * 60) {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.postponeCountdownSeconds, 0, "自然休息应清零推迟倒计时")
        XCTAssertEqual(engine.state.activeSeconds, 0)
        XCTAssertEqual(engine.state.phase, .working)
    }

    /// 工作区间推迟期间自然休息仍照常清零（上面那条规则不能被时段例外误伤）。
    func testNaturalBreakDuringWorkIntervalPostponeStillClears() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        passButtonDelay(engine)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.trigger, .workInterval)
        for i in 1...(5 * 60) {
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i)))
        }
        XCTAssertEqual(engine.state.postponeCountdownSeconds, 0,
                       "工作区间推迟不受时段例外影响，自然休息应清零")
    }

    /// 时段强制推迟期间长时间离开电脑（AFK 满 naturalBreak）不得作废时段 episode。
    /// 实机 bug：晚休 21:00 点推迟后离开 7 分钟 → tickIdle 按自然休息调
    /// resetWorkInterval()，trigger 被打回 workInterval、倒计时跳成 45:00。
    func testSchedulePostponeLongIdleKeepsScheduleEpisode() {
        var current = Date(timeIntervalSince1970: 1_700_000_000)
        let engine = BreakEngine()
        engine.now = { current }
        let deadline = current.addingTimeInterval(8 * 3600)
        engine.handle(.triggerSchedule(remainingSeconds: 8 * 3600, endTimeText: "05:00", deadline: deadline))
        passButtonDelay(engine)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.trigger, .schedule)
        XCTAssertEqual(engine.state.scheduleDeadline, deadline)

        // 离开 7 分钟，idleSeconds 一路递增超过 afk(90)+naturalBreak(300)。
        for i in 0..<420 {
            current = current.addingTimeInterval(1)
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i + 1)))
        }
        XCTAssertEqual(engine.state.trigger, .schedule, "时段强制不得被 AFK 作废")
        XCTAssertNotNil(engine.state.scheduleDeadline, "时段绝对结束时刻必须保留")
        XCTAssertEqual(engine.state.phase, .working, "仍处于推迟倒计时中")
    }

    /// 时段强制「休息中」（非推迟）本就不检测 AFK —— 再补一条长时间离开不打断。
    func testScheduleRestingLongIdleKeepsScheduleEpisode() {
        var current = Date(timeIntervalSince1970: 1_700_000_000)
        let engine = BreakEngine()
        engine.now = { current }
        let deadline = current.addingTimeInterval(8 * 3600)
        engine.handle(.triggerSchedule(remainingSeconds: 8 * 3600, endTimeText: "05:00", deadline: deadline))

        for i in 0..<600 {
            current = current.addingTimeInterval(1)
            engine.handle(.tick(elapsed: 1, idleSeconds: TimeInterval(i + 1)))
        }
        XCTAssertEqual(engine.state.trigger, .schedule, "休息中长时间离开不得作废时段")
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.restRemainingSeconds, 8 * 3600 - 600)
    }

    // MARK: - 时段强制（更强约束）

    /// 禁点时长是全局单一设置：时段强制与工作区间共用用户设置的 buttonDelaySeconds，
    /// 不能各用一套（否则 UI 按 5 秒提示、引擎按 10 秒解禁，出现提示消失后按钮仍灰）。
    func testScheduleButtonDelayUsesSharedConfig() {
        var config = BreakConfig()
        config.friction.buttonDelaySeconds = 5          // 用户在设置页改的值
        config.scheduleFriction.buttonDelaySeconds = 10  // 内部默认值，不应生效
        XCTAssertEqual(config.friction(for: .schedule).buttonDelaySeconds, 5,
                       "时段强制的禁点时长必须跟随用户设置")
        XCTAssertEqual(config.friction(for: .workInterval).buttonDelaySeconds, 5)
        // 时段强制的其他约束（不可跳过、推迟次数）不受影响
        XCTAssertEqual(config.friction(for: .schedule).skipLimit, 0)
        XCTAssertEqual(config.friction(for: .schedule).postponeLimit, 2)
    }

    /// 时段遮罩：按钮在第 5 秒解禁（不是内部默认的第 10 秒）。
    func testScheduleButtonEnablesAtConfiguredDelay() {
        var config = BreakConfig()
        config.friction.buttonDelaySeconds = 5
        let engine = BreakEngine(config: config)
        triggerSchedule(engine, remainingSeconds: 30 * 60)
        XCTAssertFalse(engine.state.buttonsEnabled, "刚弹出应在禁点期")

        for _ in 0..<5 {
            engine.handle(.tick(elapsed: 1, idleSeconds: 0))
        }
        XCTAssertTrue(engine.state.buttonsEnabled, "第 5 秒应解禁，与 UI 提示一致")
    }

    func testScheduleCannotSkip() {
        let engine = BreakEngine()
        work(engine, seconds: 100)
        triggerSchedule(engine, remainingSeconds: 30 * 60)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.trigger, .schedule)
        passButtonDelay(engine)
        engine.handle(.skip)
        XCTAssertEqual(engine.state.phase, .resting, "时段强制不可跳过")
        XCTAssertEqual(engine.state.skipRemaining, 0)
    }

    func testSchedulePostponeLimitIsTwo() {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 30 * 60)
        XCTAssertEqual(engine.state.postponeRemaining, 2, "时段强制只推迟 2 次")
    }

    /// 时段强制推迟额度用尽后：
    /// - 遮罩立即解禁（不再叠 10 秒禁点，唯一入口是自带等待的充能推迟）
    /// - 推迟按钮的充能操作能启动 60 秒充能
    /// - 充能换来的 1 次推迟只延后 5 分钟（正常 2 次额度仍为 10 分钟）
    func testScheduleRechargePostponeIsFiveMinutesAndUnlocksImmediately() {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 30 * 60)

        // 第 1 次正常推迟（10 分钟）
        passButtonDelay(engine)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.postponeCountdownSeconds, 10 * 60)
        work(engine, seconds: 10 * 60)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertFalse(engine.state.buttonsEnabled, "仍有额度时照常走 10 秒禁点")

        // 第 2 次正常推迟（10 分钟），额度用尽
        passButtonDelay(engine)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.postponeRemaining, 0)
        work(engine, seconds: 10 * 60)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.postponeRemaining, 0)
        XCTAssertTrue(engine.state.buttonsEnabled, "额度用尽后不应再有 10 秒禁点")
        XCTAssertEqual(engine.state.restElapsedSeconds, 0)

        // 点推迟 → 启动 60 秒充能，仍停留在休息中
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.postponeRechargeRemainingSeconds, 60)
        for _ in 0..<60 {
            engine.handle(.tick(elapsed: 1, idleSeconds: 0))
        }
        XCTAssertEqual(engine.state.postponeRemaining, 1)
        XCTAssertEqual(engine.state.postponeRechargeRemainingSeconds, 0)
        XCTAssertTrue(engine.state.postponeFromRecharge)
        XCTAssertTrue(engine.state.buttonsEnabled)

        // 用掉充能换来的额度 → 只推迟 5 分钟
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.postponeCountdownSeconds, 5 * 60,
                       "充能换来的推迟应为 5 分钟，而非 10 分钟")
        XCTAssertEqual(engine.state.postponedSeconds, 5 * 60)
        XCTAssertFalse(engine.state.postponeFromRecharge)
        XCTAssertEqual(engine.state.postponeRemaining, 0)

        // 5 分钟后重新弹遮罩：额度仍为 0，且无需再等禁点
        work(engine, seconds: 5 * 60)
        XCTAssertEqual(engine.state.phase, .resting)
        // 30 分钟窗口内已消耗 10 + 600 + 10 + 600 + 60 + 300 = 1580 秒
        XCTAssertEqual(engine.state.restRemainingSeconds, 30 * 60 - 1580)
        XCTAssertTrue(engine.state.buttonsEnabled)
    }

    /// 实机 bug：中午时段 14:00 结束，却仍弹出「等 60 秒充能才能推迟 5 分钟」。
    /// 根因是旧实现的 scheduleRemainingSeconds 只在推迟结束时扣 postponedSeconds，
    /// 休息期间不递减；推迟结束重新进入休息时，把已经休息过的墙钟时间又加了回来，
    /// 时段被一次次延长越过 14:00。现在时段剩余按墙钟单调递减，到点即结束 episode。
    func testScheduleEndsAtDeadlineAfterMultiplePostpones() {
        let engine = BreakEngine()
        let window = 20 * 60
        triggerSchedule(engine, remainingSeconds: window)

        passButtonDelay(engine)                     // 10s
        work(engine, seconds: 2 * 60)               // 休息 2 分钟
        engine.handle(.postpone)                    // 第 1 次正常推迟 10 分钟
        work(engine, seconds: 10 * 60)              // 推迟结束，已过 730s

        passButtonDelay(engine)                     // 10s
        engine.handle(.postpone)                    // 第 2 次推迟被时段剩余截断
        let capped = window - 740
        XCTAssertEqual(engine.state.postponeCountdownSeconds, capped)
        work(engine, seconds: capped)               // 推迟走完 → 时段恰好结束

        XCTAssertEqual(engine.state.scheduleRemainingSeconds, 0)
        XCTAssertEqual(engine.state.trigger, .workInterval)
        XCTAssertNil(engine.state.scheduleDeadline)
        XCTAssertEqual(engine.state.postponeRechargeRemainingSeconds, 0)
        XCTAssertEqual(engine.state.secondsUntilBreak, engine.config.workIntervalSeconds,
                       "时段结束应直接开始新的 45 分钟工作区间，不再要求充能推迟")
        engine.handle(.userActivityDetected)
        XCTAssertEqual(engine.state.phase, .working)
    }

    /// 恢复快照时若 scheduleDeadline 已过，即使逻辑剩余被旧版本写成了正数，
    /// 也必须以绝对 deadline 为准结束 episode，回到全新工作区间。
    func testRestoreWithExpiredScheduleDeadlineEndsEpisode() throws {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 30 * 60)
        var snapshot = engine.state
        snapshot.scheduleRemainingSeconds = 1800  // 模拟旧版漂移后的陈旧值
        let data = try JSONEncoder().encode(snapshot)
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj["scheduleDeadline"] = Date().addingTimeInterval(-60).timeIntervalSinceReferenceDate
        let restoredData = try JSONSerialization.data(withJSONObject: obj)
        snapshot = try JSONDecoder().decode(BreakState.self, from: restoredData)

        let restored = BreakEngine(config: BreakConfig(), restoring: snapshot)
        XCTAssertEqual(restored.state.trigger, .workInterval)
        XCTAssertNil(restored.state.scheduleDeadline)
        XCTAssertEqual(restored.state.secondsUntilBreak, restored.config.workIntervalSeconds)
    }

    /// 禁点时长真相源：仅"时段 + 推迟额度为 0"时归零，其余照旧。
    func testButtonDelayZeroOnlyWhenSchedulePostponeExhausted() {
        var c = BreakConfig()
        c.friction.buttonDelaySeconds = 10
        XCTAssertEqual(c.buttonDelaySeconds(for: .schedule, postponeRemaining: 0), 0)
        XCTAssertEqual(c.buttonDelaySeconds(for: .schedule, postponeRemaining: 2), 10)
        XCTAssertEqual(c.buttonDelaySeconds(for: .workInterval, postponeRemaining: 0), 10)
    }

    /// 工作区间遮罩显示中进入时段 → 无缝切换到时段逻辑：
    /// phase 保持 .resting（遮罩不关不重建），但 trigger、倒计时、摩擦规则切成时段版。
    func testScheduleSeamlesslyTakesOverRestingOverlay() {
        let engine = BreakEngine()
        workUntilBreak(engine)                      // 工作区间归零 → resting(workInterval)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.trigger, .workInterval)
        XCTAssertEqual(engine.state.restRemainingSeconds, engine.config.restDurationSeconds)

        let waited = engine.state.restElapsedSeconds
        triggerSchedule(engine, remainingSeconds: 30 * 60)

        XCTAssertEqual(engine.state.phase, .resting, "phase 不变，遮罩不关不重建（无缝）")
        XCTAssertEqual(engine.state.trigger, .schedule, "触发来源切成时段强制")
        XCTAssertEqual(engine.state.restRemainingSeconds, 30 * 60, "倒计时从预设休息时长切成距时段结束")
        XCTAssertEqual(engine.state.restElapsedSeconds, waited, "已等待的禁点时间延续，不重置")
        XCTAssertEqual(engine.state.postponeRemaining, engine.config.scheduleFriction.postponeLimit,
                       "摩擦规则切成时段版（推迟 2 次）")
        XCTAssertEqual(engine.state.skipRemaining, 0, "时段强制不可跳过")
    }

    /// 已是时段强制时再收到时段触发 → 忽略，不重置正在进行的倒计时/推迟。
    func testScheduleNotRetriggeredWhenAlreadySchedule() {
        let engine = BreakEngine()
        triggerSchedule(engine, remainingSeconds: 30 * 60)
        passButtonDelay(engine)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .working)  // 时段推迟倒计时中

        // 又来一次时段触发（重复检测）→ 应忽略，推迟倒计时不受影响。
        let before = engine.state.postponeCountdownSeconds
        triggerSchedule(engine, remainingSeconds: 20 * 60)
        XCTAssertEqual(engine.state.postponeCountdownSeconds, before, "推迟倒计时不应被重置")
        XCTAssertEqual(engine.state.trigger, .schedule)
    }

    // MARK: - 提前提醒窗口

    func testApproachingBreakWindow() {
        let engine = BreakEngine()
        work(engine, seconds: engine.config.workIntervalSeconds - 10)
        XCTAssertTrue(engine.state.isApproachingBreak, "进入提前提醒窗口")
        XCTAssertEqual(engine.state.secondsUntilBreak, 10)
    }

    // MARK: - 进度环

    func testProgress() {
        let engine = BreakEngine()
        work(engine, seconds: engine.config.workIntervalSeconds / 2)
        XCTAssertEqual(engine.state.progress, 0.5, accuracy: 0.01)
    }

    // MARK: - 快照恢复（切换语言重启后延续进度）

    func testRestoreSnapshotContinuesWorkProgress() throws {
        let engine = BreakEngine()
        work(engine, seconds: 20 * 60)
        let snapshot = engine.state

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(BreakState.self, from: data)
        let restored = BreakEngine(restoring: decoded)

        XCTAssertEqual(restored.state.activeSeconds, 20 * 60, "重启后延续已工作时长")
        XCTAssertEqual(restored.state.secondsUntilBreak, 25 * 60, "倒计时不应回到 45:00")
    }

    func testRestoreSnapshotContinuesResting() throws {
        let engine = BreakEngine()
        workUntilBreak(engine)
        work(engine, seconds: 60)                   // 已休息 60 秒
        let snapshot = engine.state

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(BreakState.self, from: data)
        let restored = BreakEngine(restoring: decoded)

        XCTAssertEqual(restored.state.phase, .resting)
        XCTAssertEqual(restored.state.restElapsedSeconds, 60)
        XCTAssertEqual(restored.state.restRemainingSeconds, engine.config.restDurationSeconds - 60)
    }

    func testRestoreSnapshotKeepsFrictionQuota() throws {
        let engine = BreakEngine()
        workUntilBreak(engine)
        passButtonDelay(engine)
        engine.handle(.skip)                        // skip 用尽，postpone 归零
        let snapshot = engine.state

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(BreakState.self, from: data)
        let restored = BreakEngine(restoring: decoded)

        XCTAssertEqual(restored.state.skipRemaining, 0, "重启不能让摩擦额度回血")
        XCTAssertEqual(restored.state.postponeRemaining, 0)
    }

    // MARK: - 计时精度：小数秒累积不漂移

    /// Timer 触发间隔通常略大于 1 秒（如 1.15），旧实现用 Int(elapsed) 截断会
    /// 永久丢弃小数，导致计时越来越慢。验证小数残差跨 tick 累积进位。
    func testFractionalElapsedAccumulatesWithoutDrift() {
        let engine = BreakEngine()

        // 连续 10 次，每次 elapsed=1.5 秒：真实累计 15 秒。
        for _ in 0..<10 {
            engine.handle(.tick(elapsed: 1.5, idleSeconds: 0))
        }

        // 1.5 × 10 = 15，不应因截断而少计。
        XCTAssertEqual(engine.state.activeSeconds, 15, "小数秒应累积进位，不得漂移变慢")
    }

    /// 边界：单次 elapsed 不足 1 秒（如 0.6）也不应丢弃，应累积到满 1 秒后计入。
    func testSubSecondElapsedAccumulatesToFullSecond() {
        let engine = BreakEngine()

        // 0.6 × 5 = 3.0 秒。
        for _ in 0..<5 {
            engine.handle(.tick(elapsed: 0.6, idleSeconds: 0))
        }

        XCTAssertEqual(engine.state.activeSeconds, 3, "不足 1 秒的残差应累积，不该被吞掉")
    }

    // MARK: - 运行期改配置：进度必须保留

    /// 设置页改任何参数（包括选回原值）都不该把已累计的工作进度清零。
    func testUpdateConfigPreservesWorkProgress() {
        let engine = BreakEngine()
        work(engine, seconds: 600)
        XCTAssertEqual(engine.state.activeSeconds, 600)
        XCTAssertEqual(engine.state.secondsUntilBreak, 45 * 60 - 600)

        var newConfig = BreakConfig()
        newConfig.naturalBreakSeconds = 10 * 60  // 与当前进度无关的参数
        engine.updateConfig(newConfig)

        XCTAssertEqual(engine.state.activeSeconds, 600, "改配置不得清零工作进度")
        XCTAssertEqual(engine.state.secondsUntilBreak, 45 * 60 - 600, "倒计时不得跳回 45:00")
    }

    /// 工作中改工作区间阈值：已工作秒数保留，剩余按新阈值重算。
    func testUpdateConfigWorkIntervalRecalculatesRemaining() {
        let engine = BreakEngine()
        work(engine, seconds: 600)
        var newConfig = BreakConfig()
        newConfig.workIntervalSeconds = 25 * 60
        engine.updateConfig(newConfig)
        XCTAssertEqual(engine.state.activeSeconds, 600)
        XCTAssertEqual(engine.state.secondsUntilBreak, 25 * 60 - 600)
    }

    /// 休息中改配置：休息倒计时与当前 episode 的摩擦额度原地保留。
    func testUpdateConfigPreservesRestingEpisode() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        XCTAssertEqual(engine.state.phase, .resting)
        let remaining = engine.state.restRemainingSeconds
        let postpone = engine.state.postponeRemaining
        var newConfig = BreakConfig()
        newConfig.workIntervalSeconds = 25 * 60   // 次数已派生、不可配；用区间变化触发 updateConfig
        engine.updateConfig(newConfig)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.restRemainingSeconds, remaining)
        XCTAssertEqual(engine.state.postponeRemaining, postpone, "当前 episode 的额度不应被新配置回血")
    }
}
