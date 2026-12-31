import XCTest
@testable import AchirdCore

/// 로컬 시간대 기준 날짜. 시간대에 따라 날짜가 밀리지 않도록 정오로 둔다.
private func localDate(_ y: Int, _ m: Int, _ d: Int) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    return cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
}

final class EventLogTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("EventLogTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func fileLines(_ name: String) throws -> [String] {
        try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }

    func testWritesJSONLine() throws {
        let now = localDate(2026, 11, 5)
        let log = EventLog(directory: dir, now: { now })
        log.log("music", "track-changed", ["title": "text(len=5)", "player": "pear"])
        _ = log.recentLines   // 큐 비우기

        let lines = try fileLines("events-20261105.jsonl")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasPrefix("{\"ts\":"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: String])
        XCTAssertEqual(obj["cat"], "music")
        XCTAssertEqual(obj["ev"], "track-changed")
        XCTAssertEqual(obj["title"], "text(len=5)")
        XCTAssertEqual(obj["player"], "pear")
        let ts = try XCTUnwrap(obj["ts"])
        XCTAssertNotNil(ts.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}(Z|[+-]\d{2}:\d{2})$"#, options: .regularExpression))
        XCTAssertTrue(ts.hasPrefix("2026-11-05T12:00:00.000"))
    }

    func testLineStaysSingleLineAndReservedKeysWin() throws {
        let log = EventLog(directory: dir, now: { localDate(2026, 11, 5) })
        log.log("c", "e", ["note": "a\nb \"q\" /", "ts": "fake", "cat": "fake", "ev": "fake"])
        _ = log.recentLines

        let lines = try fileLines("events-20261105.jsonl")
        XCTAssertEqual(lines.count, 1)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: String])
        XCTAssertEqual(obj["note"], "a\nb \"q\" /")
        XCTAssertEqual(obj["cat"], "c")
        XCTAssertEqual(obj["ev"], "e")
        XCTAssertNotEqual(obj["ts"], "fake")
    }

    func testFileNamePerDay() throws {
        let day1 = localDate(2026, 11, 5)
        let day2 = localDate(2026, 11, 6)
        let log1 = EventLog(directory: dir, now: { day1 })
        let log2 = EventLog(directory: dir, now: { day2 })
        log1.log("a", "x")
        log2.log("a", "y")
        _ = log1.recentLines
        _ = log2.recentLines

        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names, ["events-20261105.jsonl", "events-20261106.jsonl"])
    }

    func testPruneRemovesOlderThan7Days() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let names = ["events-20261028.jsonl",   // 8일 전
                     "events-20261029.jsonl",   // 7일 전
                     "events-20261030.jsonl",   // 6일 전
                     "events-20261105.jsonl",
                     "notes.txt", "events-old.jsonl", "events-20261001.jsonl.bak"]
        for n in names { try Data("x\n".utf8).write(to: dir.appendingPathComponent(n)) }

        let log = EventLog(directory: dir, now: { localDate(2026, 11, 5) })
        log.prune()

        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(left, ["events-20261029.jsonl", "events-20261030.jsonl", "events-20261105.jsonl",
                              "events-20261001.jsonl.bak", "events-old.jsonl", "notes.txt"].sorted())
    }

    func testDayRolloverPrunesWithoutRelaunch() throws {
        // 오래 켜 둔 에이전트 앱: 시작할 때 한 번만 지우면 그 뒤 7일 넘은 파일이 쌓인다.
        final class Clock: @unchecked Sendable { var now = localDate(2026, 11, 5) }
        let clock = Clock()
        let log = EventLog(directory: dir, now: { clock.now })
        log.log("a", "day1")
        _ = log.recentLines
        clock.now = localDate(2026, 11, 13)
        log.log("a", "day9")
        _ = log.recentLines
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(left, ["events-20261113.jsonl"], "날짜가 바뀌어 새 파일에 쓸 때 7일 넘은 파일을 지운다")
    }

    func testPruneOnMissingDirectoryIsNoOp() {
        EventLog(directory: dir).prune()
    }

    func testRedactText() {
        XCTAssertEqual(Redact.text("비밀"), "text(len=2)")
        XCTAssertEqual(Redact.text(""), "text(len=0)")
    }

    func testRedactData() {
        XCTAssertEqual(Redact.data(Data([1, 2, 3]), kind: "image"), "image(bytes=3)")
    }

    func testRecentLinesCapped() throws {
        let log = EventLog(directory: dir, now: { localDate(2026, 11, 5) })
        for i in 0..<600 { log.log("t", "e\(i)") }

        let recent = log.recentLines
        XCTAssertEqual(recent.count, 500)
        XCTAssertTrue(recent.first!.contains("\"ev\":\"e100\""))
        XCTAssertTrue(recent.last!.contains("\"ev\":\"e599\""))
        XCTAssertEqual(try fileLines("events-20261105.jsonl").count, 600)
    }

    func testConcurrentCallsAllLand() throws {
        let log = EventLog(directory: dir, now: { localDate(2026, 11, 5) })
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            log.log("t", "e", ["i": "\(i)"])
        }
        XCTAssertEqual(log.recentLines.count, 200)
        let lines = try fileLines("events-20261105.jsonl")
        XCTAssertEqual(lines.count, 200)
        for l in lines { XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(l.utf8))) }
    }
}
