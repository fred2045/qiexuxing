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

    // MARK: - 规则 1：空闲 ≥ naturalBreak → 归零重记（不误报的灵魂）

    func testIdleBeyondNaturalBreakResetsWorkInterval() {
        let engine = BreakEngine()
        work(engine, seconds: 20 * 60)              // 已工作 20 分钟
        XCTAssertEqual(engine.state.activeSeconds, 20 * 60)

        engine.handle(.tick(elapsed: 1, idleSeconds: 5 * 60))  // 空闲满 5 分钟
        XCTAssertEqual(engine.state.activeSeconds, 0, "空闲超阈值必须归零重记")
        XCTAssertEqual(engine.state.phase, .working)
    }

    func testIdleExactlyAtNaturalBreakResets() {
        let engine = BreakEngine()
        work(engine, seconds: 10 * 60)
        engine.handle(.tick(elapsed: 1, idleSeconds: 5 * 60))  // 恰好等于阈值
        XCTAssertEqual(engine.state.activeSeconds, 0, "边界值应归零")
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

    // MARK: - 规则 3：中间地带（90 秒 ~ 5 分钟）冻结

    func testMiddleGroundDoesNotReset() {
        let engine = BreakEngine()
        work(engine, seconds: 10 * 60)
        let before = engine.state.activeSeconds
        engine.handle(.tick(elapsed: 1, idleSeconds: 3 * 60)) // 3 分钟，中间地带
        XCTAssertEqual(engine.state.activeSeconds, before, "中间地带不累计也不清零")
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

    // MARK: - 规则 9：限额 + 封顶 90 分钟

    func testSkipCapsWorkAt90Minutes() {
        let engine = BreakEngine()
        workUntilBreak(engine)                      // 工作 45 分钟，第 1 次触发
        passButtonDelay(engine)
        engine.handle(.skip)                        // 跳过（唯一一次）
        XCTAssertEqual(engine.state.phase, .working)
        XCTAssertEqual(engine.state.skipRemaining, 0, "跳过后 skip 归零")
        XCTAssertEqual(engine.state.postponeRemaining, 0, "跳过后 postpone 互斥归零")

        // 再工作一整轮（累计 90 分钟），第 2 次触发
        work(engine, seconds: engine.config.workIntervalSeconds)
        XCTAssertEqual(engine.state.phase, .resting)
        passButtonDelay(engine)
        engine.handle(.skip)
        engine.handle(.postpone)
        XCTAssertEqual(engine.state.phase, .resting, "90 分钟后无出口，必须休息")
        XCTAssertEqual(engine.state.skipRemaining, 0)
        XCTAssertEqual(engine.state.postponeRemaining, 0)
    }

    func testPostponeCapBelow90Minutes() {
        let engine = BreakEngine()
        workUntilBreak(engine)                      // 45 分钟
        var totalWork = engine.config.workIntervalSeconds

        // 用完 4 次推迟，每次后重新工作 10 分钟到再次触发
        for _ in 0..<4 {
            passButtonDelay(engine)
            engine.handle(.postpone)
            XCTAssertEqual(engine.state.phase, .working)
            work(engine, seconds: engine.config.friction.postponeDurationSeconds)
            totalWork += engine.config.friction.postponeDurationSeconds
        }
        XCTAssertEqual(engine.state.phase, .resting, "4 次推迟用完后，第 5 次触发必须休息")
        XCTAssertLessThanOrEqual(totalWork, 90 * 60, "连续工作封顶 90 分钟")
        XCTAssertEqual(engine.state.skipRemaining, 0, "推迟后 skip 永远为 0，无逃逸出口")
    }

    // MARK: - 时段强制（更强约束）

    func testScheduleCannotSkip() {
        let engine = BreakEngine()
        work(engine, seconds: 100)
        engine.handle(.triggerSchedule)
        XCTAssertEqual(engine.state.phase, .resting)
        XCTAssertEqual(engine.state.trigger, .schedule)
        passButtonDelay(engine)
        engine.handle(.skip)
        XCTAssertEqual(engine.state.phase, .resting, "时段强制不可跳过")
        XCTAssertEqual(engine.state.skipRemaining, 0)
    }

    func testSchedulePostponeLimitIsTwo() {
        let engine = BreakEngine()
        engine.handle(.triggerSchedule)
        XCTAssertEqual(engine.state.postponeRemaining, 2, "时段强制只推迟 2 次")
    }

    func testScheduleIgnoredWhileResting() {
        let engine = BreakEngine()
        workUntilBreak(engine)
        engine.handle(.triggerSchedule)
        XCTAssertEqual(engine.state.trigger, .workInterval, "已在休息中不重复触发")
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
}
