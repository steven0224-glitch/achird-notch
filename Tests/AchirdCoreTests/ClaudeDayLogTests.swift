import XCTest
@testable import AchirdCore

final class ClaudeDayLogTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return c
    }
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 22) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testOverlappingSessionsCountOnce() {
        var log = ClaudeDayLog()
        log.addWork(from: at(9), to: at(10), finished: true, calendar: calendar)
        log.addWork(from: at(9, 30), to: at(10, 30), finished: true, calendar: calendar)
        log.addWork(from: at(13), to: at(13, 10), finished: false, calendar: calendar)
        let s = log.summary(now: at(14), running: [at(13, 50)], calendar: calendar)
        XCTAssertEqual(s.finished, 2, "멈춘 일은 끝난 작업이 아니다")
        XCTAssertEqual(s.busy, [at(9)...at(10, 30), at(13)...at(13, 10), at(13, 50)...at(14)])
        XCTAssertEqual(s.busySeconds, 110 * 60)
        XCTAssertEqual(s.span, at(9)...at(14))
    }

    func testMidnightDropsYesterdayAndClipsWorkAcrossIt() {
        var log = ClaudeDayLog()
        log.addWork(from: at(20, day: 22), to: at(21, day: 22), finished: true, calendar: calendar)
        log.addLimit(90, at: at(21, day: 22), calendar: calendar)
        log.addWork(from: at(23, 40, day: 22), to: at(0, 20, day: 23), finished: true, calendar: calendar)
        XCTAssertEqual(log.works.count, 1)
        XCTAssertEqual(log.limits, [])
        let s = log.summary(now: at(0, 30, day: 23), calendar: calendar)
        XCTAssertEqual(s.finished, 1)
        XCTAssertEqual(s.busySeconds, 20 * 60)
        XCTAssertEqual(s.span.lowerBound, at(0, day: 23))
        // 기록이 없던 날에 열어도 어제 값이 보이지 않는다.
        XCTAssertTrue(log.summary(now: at(9, day: 24), calendar: calendar).isEmpty)
    }

    func testLimitsKeepChangesAndThinRepeats() {
        var log = ClaudeDayLog()
        XCTAssertTrue(log.addLimit(10, at: at(9), calendar: calendar))
        XCTAssertFalse(log.addLimit(10, at: at(9, 2), calendar: calendar))
        XCTAssertTrue(log.addLimit(12, at: at(9, 3), calendar: calendar))
        XCTAssertTrue(log.addLimit(12, at: at(9, 8), calendar: calendar))
        XCTAssertTrue(log.addLimit(0, at: at(9, 9), calendar: calendar), "초기화")
        XCTAssertEqual(log.summary(now: at(9, 10), calendar: calendar).peak, 12)
        XCTAssertEqual(log.summary(now: at(9, 10), calendar: calendar).span, at(8, 10)...at(9, 10), "적어도 한 시간")
    }

    func testFileRoundTripAndBrokenFile() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = ClaudeDayFile(url: dir.appending(path: "claude-day.json"))
        XCTAssertEqual(file.load(), ClaudeDayLog())
        var log = ClaudeDayLog()
        log.addWork(from: at(9), to: at(10), finished: true, calendar: calendar)
        log.addLimit(33.5, at: at(10), calendar: calendar)
        file.save(log)
        file.flush()
        XCTAssertEqual(file.load(), log)
        try Data("깨짐".utf8).write(to: dir.appending(path: "claude-day.json"))
        XCTAssertEqual(file.load(), ClaudeDayLog())
    }

    func testWeekSplitsMidnightMergesOverlapAndDropsEighthDay() {
        var log = ClaudeDayLog()
        log.addWork(from: at(9, day: 15), to: at(10, day: 15), finished: true, calendar: calendar)
        log.addWork(from: at(9, day: 16), to: at(10, day: 16), finished: true, calendar: calendar)
        log.addWork(from: at(9, 30, day: 16), to: at(11, day: 16), finished: false, calendar: calendar)
        log.addWork(from: at(23, 40, day: 21), to: at(0, 20, day: 22), finished: true, calendar: calendar)
        let week = log.week(now: at(12), running: [at(11, 30)], calendar: calendar)
        XCTAssertEqual(week.map(\.day), (16 ... 22).map { at(0, day: $0) })
        XCTAssertEqual(week.map(\.finished), [1, 0, 0, 0, 0, 0, 1])
        XCTAssertEqual(week.map { $0.busySeconds / 60 }, [120, 0, 0, 0, 0, 20, 50])
        XCTAssertEqual(log.history.count, 3, "여드레 전 일은 파일에서도 빠진다")
        XCTAssertEqual(log.works.count, 1)
    }

    func testFileWithoutHistoryStartsFromToday() throws {
        var log = ClaudeDayLog()
        log.addWork(from: at(9), to: at(10), finished: true, calendar: calendar)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(log)) as? [String: Any])
        XCTAssertNotNil(json.removeValue(forKey: "history"))
        let old = try JSONDecoder().decode(ClaudeDayLog.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old, log)
    }
}
