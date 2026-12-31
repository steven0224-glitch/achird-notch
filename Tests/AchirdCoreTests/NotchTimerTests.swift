import XCTest
@testable import AchirdCore

@MainActor
final class NotchTimerTests: XCTestCase {
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }

    func testFinishesOnceWhenDueAndNotBefore() {
        let clock = Clock(), timer = NotchTimer(now: { clock.now })
        var finished: [TimeInterval] = []
        timer.onFinish = { finished.append($0) }
        timer.start(300)
        XCTAssertEqual(timer.run?.statusText(at: clock.now), "5분 남음")
        clock.now += 299
        timer.finishIfDue()
        XCTAssertEqual(finished, [])
        clock.now += 1
        timer.finishIfDue()
        timer.finishIfDue()
        XCTAssertEqual(finished, [300])
        XCTAssertNil(timer.run)
    }

    func testReadsTypedDurations() {
        for (text, minutes) in [("40", 40), (" 7분 ", 7), ("1시간", 60), ("1시간 30분", 90), ("1:05", 65), ("24:00", 1440)] {
            XCTAssertEqual(NotchTimer.duration(from: text), TimeInterval(minutes * 60), text)
        }
        for (text, minutes) in [("40m", 40), ("40 min", 40), ("1h", 60), ("1h 30m", 90), ("2 hours", 120), ("1H30", 90)] {
            XCTAssertEqual(NotchTimer.duration(from: text), TimeInterval(minutes * 60), text)
        }
        for text in ["25h", "h", "10 s"] { XCTAssertNil(NotchTimer.duration(from: text), text) }
        for text in ["", "0", "-5", "1441", "25시간", "1:75", "열 분", "3.5"] { XCTAssertNil(NotchTimer.duration(from: text), text) }
    }

    func testShortTextAndItsTicks() {
        for (left, text, compact) in [(0.0, "0초", "0"), (59.6, "60초", "60"), (60, "60초", "60"), (61, "2분", "2"), (300, "5분", "5"),
                                      (3600, "1시간", "60"), (5400, "1시간 30분", "90"), (6000, "1시간 40분", "2h"), (86_400, "24시간", "24h")] {
            XCTAssertEqual(NotchTimer.shortText(left), text)
            XCTAssertEqual(NotchTimer.shortText(left, compact: true), compact)
        }
        let start = Date(timeIntervalSince1970: 0), run = NotchTimer.Run(start: start, end: start + 300)
        let ticks = NotchTimer.ticks(for: run, from: start + 90)
        XCTAssertEqual(ticks, ticks.sorted())
        XCTAssertEqual(ticks.prefix(5).map(\.timeIntervalSince1970), [90, 120, 180, 240, 241])
        XCTAssertEqual(ticks.count, 64)
        XCTAssertEqual(ticks.last, run.end)
        // 깨어날 때마다 글자가 바뀐다.
        let texts = ticks.map { NotchTimer.shortText(run.end.timeIntervalSince($0)) }
        XCTAssertEqual(Set(texts).count, texts.count)
        XCTAssertEqual(NotchTimer.ticks(for: run, from: start + 280.5).count, 21)
    }

    func testStartAgainReplacesAndStopIsSilent() {
        let clock = Clock(), timer = NotchTimer(now: { clock.now })
        timer.onFinish = { _ in XCTFail("끄거나 바꾼 타이머는 알리지 않는다") }
        timer.start(300)
        clock.now += 200
        timer.start(600)
        XCTAssertEqual(timer.run?.end, clock.now + 600)
        clock.now += 200
        timer.finishIfDue()
        timer.stop()
        clock.now += 1000
        timer.finishIfDue()
        XCTAssertNil(timer.run)
    }

    func testExtendKeepsStartAndMovesEnd() {
        let clock = Clock(), timer = NotchTimer(now: { clock.now })
        var finished: [TimeInterval] = []
        timer.onFinish = { finished.append($0) }
        timer.extend(by: 300)
        XCTAssertNil(timer.run, "멈춘 타이머는 늘려도 켜지지 않는다")
        timer.start(300)
        clock.now += 200
        timer.extend(by: 300)
        clock.now += 200
        timer.finishIfDue()
        XCTAssertEqual(finished, [])
        clock.now += 200
        timer.finishIfDue()
        XCTAssertEqual(finished, [600])
    }
}
