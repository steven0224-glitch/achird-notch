import XCTest
@testable import AchirdCore

/// 잡은 assertion 을 세는 가짜. 실제 IOKit 을 부르지 않는다.
private final class FakeSleepAssertion: SleepAssertion, @unchecked Sendable {
    private let lock = NSLock()
    private var _created: [UInt32] = []
    private var _released: [UInt32] = []
    private var _fails = false
    private var next: UInt32 = 41

    var created: [UInt32] { lock.withLock { _created } }
    var released: [UInt32] { lock.withLock { _released } }
    func setFails(_ v: Bool) { lock.withLock { _fails = v } }

    func create() -> UInt32? {
        lock.withLock {
            guard !_fails else { return nil }
            next += 1
            _created.append(next)
            return next
        }
    }

    func release(_ id: UInt32) { lock.withLock { _released.append(id) } }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now = Date(timeIntervalSince1970: 1_000_000)
    var now: Date { lock.withLock { _now } }
    func advance(_ s: TimeInterval) { lock.withLock { _now = _now.addingTimeInterval(s) } }
}

final class KeepAwakeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testChoicesAreFifteenMinutesToFourHoursAndIndefinite() {
        let expected: [TimeInterval?] = [900, 1800, 3600, 7200, 14_400, nil]
        XCTAssertEqual(KeepAwake.choices, expected)
    }

    /// 무기한을 고르면 무기한. 시한이 남아 있으면 그 끝에 더하고, 꺼졌거나 지났거나 무기한이면 지금부터.
    func testChoosingExtendsOnlyARunningTimedSession() {
        let end = now.addingTimeInterval(600)
        XCTAssertEqual(KeepAwake.off.choosing(900, now: now), .until(now.addingTimeInterval(900)))
        XCTAssertEqual(KeepAwake.until(end).choosing(1800, now: now), .until(end.addingTimeInterval(1800)))
        XCTAssertEqual(KeepAwake.until(now.addingTimeInterval(-1)).choosing(900, now: now), .until(now.addingTimeInterval(900)))
        XCTAssertEqual(KeepAwake.until(now).choosing(900, now: now), .until(now.addingTimeInterval(900)))
        XCTAssertEqual(KeepAwake.indefinitely.choosing(3600, now: now), .until(now.addingTimeInterval(3600)))
        XCTAssertEqual(KeepAwake.until(end).choosing(nil, now: now), .indefinitely)
        XCTAssertEqual(KeepAwake.off.choosing(nil, now: now), .indefinitely)
    }

    func testIsOnAndRemaining() {
        XCTAssertFalse(KeepAwake.off.isOn(at: now))
        XCTAssertTrue(KeepAwake.indefinitely.isOn(at: now))
        XCTAssertTrue(KeepAwake.until(now.addingTimeInterval(1)).isOn(at: now))
        XCTAssertFalse(KeepAwake.until(now).isOn(at: now))
        XCTAssertEqual(KeepAwake.until(now.addingTimeInterval(90)).remaining(at: now), 90)
        XCTAssertNil(KeepAwake.until(now.addingTimeInterval(-5)).remaining(at: now))
        XCTAssertNil(KeepAwake.indefinitely.remaining(at: now))
        XCTAssertNil(KeepAwake.off.remaining(at: now))
    }

    /// 분은 올림이라 끝나기 직전까지 "1분". 경계의 부동소수 오차로 한 칸 뛰지 않게 초를 먼저 반올림한다.
    func testDurationText() {
        XCTAssertEqual(KeepAwake.durationText(1), "1분")
        XCTAssertEqual(KeepAwake.durationText(60), "1분")
        XCTAssertEqual(KeepAwake.durationText(61), "2분")
        XCTAssertEqual(KeepAwake.durationText(120.000_001), "2분")
        XCTAssertEqual(KeepAwake.durationText(15 * 60), "15분")
        XCTAssertEqual(KeepAwake.durationText(3599), "1시간")
        XCTAssertEqual(KeepAwake.durationText(3600), "1시간")
        XCTAssertEqual(KeepAwake.durationText(3660), "1시간 1분")
        XCTAssertEqual(KeepAwake.durationText(4 * 3600), "4시간")
        XCTAssertEqual(KeepAwake.durationText(0), "0분")
    }

    func testStatusText() {
        XCTAssertNil(KeepAwake.off.statusText(at: now))
        XCTAssertNil(KeepAwake.until(now.addingTimeInterval(-1)).statusText(at: now))
        XCTAssertEqual(KeepAwake.indefinitely.statusText(at: now), "무기한")
        XCTAssertEqual(KeepAwake.until(now.addingTimeInterval(42 * 60)).statusText(at: now), "42분 남음")
    }

    /// 시한이 도는 동안의 기간 항목은 연장("+15분"). 그 밖에는 그 기간, 무기한은 늘 "무기한".
    func testChoiceTitle() {
        let running = KeepAwake.until(now.addingTimeInterval(600))
        XCTAssertEqual(KeepAwake.off.choiceTitle(900, now: now), "15분")
        XCTAssertEqual(running.choiceTitle(900, now: now), "+15분")
        XCTAssertEqual(running.choiceTitle(3600, now: now), "+1시간")
        XCTAssertEqual(KeepAwake.indefinitely.choiceTitle(7200, now: now), "2시간")
        XCTAssertEqual(KeepAwake.until(now).choiceTitle(900, now: now), "15분")
        XCTAssertEqual(running.choiceTitle(nil, now: now), "무기한")
    }

    /// 켜져 있는 동안 활동 하나. 시한이면 끝나는 시각에 만료된다.
    func testActivity() {
        let end = now.addingTimeInterval(600)
        XCTAssertNil(KeepAwake.off.activity)
        XCTAssertEqual(KeepAwake.until(end).activity, LiveActivity(kind: .caffeine, id: "caffeine", expiresAt: end))
        XCTAssertEqual(KeepAwake.indefinitely.activity, LiveActivity(kind: .caffeine, id: "caffeine"))
    }
}

@MainActor
final class CaffeinateTests: XCTestCase {
    private let assertion = FakeSleepAssertion()
    private let clock = Clock()

    private func make() -> Caffeinate {
        let clock = clock
        return Caffeinate(assertion: assertion, now: { clock.now })
    }

    /// `pmset -g assertions` 는 ASCII 가 아닌 이름을 `named: ""` 로 찍는다. 진단 식별자는 ASCII 로 둔다.
    func testAssertionNameIsASCII() {
        XCTAssertFalse(HostSleepAssertion.name.isEmpty)
        XCTAssertTrue(HostSleepAssertion.name.allSatisfy(\.isASCII))
    }

    func testChoosingFromOffHoldsOneAssertion() {
        let c = make()
        XCTAssertTrue(c.choose(900))
        XCTAssertEqual(c.state, .until(clock.now.addingTimeInterval(900)))
        XCTAssertEqual(assertion.created.count, 1)
        XCTAssertEqual(assertion.released, [])
    }

    /// 다시 고르면 남은 시간에 더한다. assertion 은 하나만 잡는다.
    func testChoosingAgainExtendsWithoutSecondAssertion() {
        let c = make()
        let start = clock.now
        c.choose(900)
        clock.advance(300)
        c.choose(1800)
        XCTAssertEqual(c.state, .until(start.addingTimeInterval(2700)))
        c.choose(nil)
        XCTAssertEqual(c.state, .indefinitely)
        c.choose(3600)
        XCTAssertEqual(c.state, .until(clock.now.addingTimeInterval(3600)))
        XCTAssertEqual(assertion.created.count, 1)
    }

    func testStopReleasesTheHeldAssertionOnce() {
        let c = make()
        c.choose(nil)
        let id = assertion.created.first
        c.stop()
        c.stop()
        XCTAssertEqual(c.state, .off)
        XCTAssertEqual(assertion.released, id.map { [$0] })
        // 끈 뒤 다시 켜면 새 assertion.
        c.choose(900)
        XCTAssertEqual(assertion.created.count, 2)
    }

    func testFailedAssertionStaysOff() {
        assertion.setFails(true)
        let c = make()
        XCTAssertFalse(c.choose(900))
        XCTAssertEqual(c.state, .off)
        XCTAssertEqual(assertion.released, [])
    }

    func testExpireIfNeededStopsOnlyAfterTheEnd() {
        let c = make()
        c.choose(900)
        clock.advance(899)
        c.expireIfNeeded()
        XCTAssertTrue(c.state.isOn(at: clock.now))
        XCTAssertEqual(assertion.released, [])
        clock.advance(1)
        c.expireIfNeeded()
        XCTAssertEqual(c.state, .off)
        XCTAssertEqual(assertion.released.count, 1)
    }

    func testIndefiniteNeverExpires() {
        let c = make()
        c.choose(nil)
        clock.advance(100 * 3600)
        c.expireIfNeeded()
        XCTAssertEqual(c.state, .indefinitely)
    }

    /// 시한 타이머가 스스로 끈다(실제 시계, 짧은 기간).
    func testTimerTurnsItselfOff() async throws {
        let c = Caffeinate(assertion: assertion)
        c.choose(0.05)
        XCTAssertTrue(c.state.isOn(at: Date()))
        let deadline = Date().addingTimeInterval(3)
        while c.state != .off, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(c.state, .off)
        XCTAssertEqual(assertion.released.count, 1)
    }
}
