import XCTest
@testable import AchirdCore

@MainActor
final class GeminiQuotaTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_798_438_200)

    /// 2026-12-28 agy 1.6.4 의 실제 출력 꼴(설명 글만 줄였다).
    private func report(weekly: String = #""remaining_fraction":0.25,"#, weeklyText: String = "25%") -> Data {
        Data("""
        {"status":"SUCCESS","response":"Gemini Models\\tWeekly Limit Remaining\\t\(weeklyText)\\t2027-01-01T16:13:13Z\\nGemini Models\\tFive Hour Limit Remaining\\t50%\\t2026-12-28T06:32:51Z\\nClaude and GPT models\\tWeekly Limit Remaining\\t100%\\t\\n",
        "command":{"name":"usage","data":{"description":"d","groups":[
        {"name":"Gemini Models","buckets":[
        {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly",\(weekly)"reset_time":"2027-01-01T16:13:13Z"},
        {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.5,"reset_time":"2026-12-28T06:32:51Z"}]},
        {"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1},
        {"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1}]}]}}}
        """.utf8)
    }

    func testParsesUsedPercentInFiveHourThenWeeklyOrder() throws {
        let iso = ISO8601DateFormatter()
        XCTAssertEqual(GeminiQuota.parse(report()), [
            RateLimit(kind: "five_hour", percentUsed: 50, resetsAt: iso.date(from: "2026-12-28T06:32:51Z")),
            RateLimit(kind: "seven_day", percentUsed: 75, resetsAt: iso.date(from: "2027-01-01T16:13:13Z")),
        ])
    }

    /// 다 쓴 한도의 칸이 JSON 에서 빠져도 100% 로, 값이 아예 없으면 지어내지 않고 그 칸을 뺀다.
    func testMissingFractionUsesPrintedPercent() {
        XCTAssertEqual(GeminiQuota.parse(report(weekly: "", weeklyText: "0%"))?.last?.percentUsed, 100)
        XCTAssertEqual(GeminiQuota.parse(report(weekly: "", weeklyText: "Quota info unavailable"))?.map(\.kind), ["five_hour"])
    }

    func testUnknownOutputIsNil() {
        for text in ["", "Error: Please sign in", "{}", #"{"command":{"data":{"groups":[]}}}"#] { XCTAssertNil(GeminiQuota.parse(Data(text.utf8)), text) }
    }

    func testDueRules() {
        func due(_ age: TimeInterval, visible: Bool = false, activity: TimeInterval? = nil, reset: TimeInterval? = nil, near: Bool = false) -> Bool {
            GeminiQuota.isDue(lastAttempt: t0, visible: visible, lastActivity: activity.map { t0 + $0 }, resets: reset.map { [t0 + $0] } ?? [], nearLimit: near, now: t0 + age)
        }
        XCTAssertTrue(GeminiQuota.isDue(lastAttempt: nil, visible: false, lastActivity: nil, resets: [], nearLimit: false, now: t0))
        XCTAssertFalse(due(59, visible: true)); XCTAssertTrue(due(60, visible: true))
        XCTAssertFalse(due(599, activity: 10)); XCTAssertTrue(due(600, activity: 10))
        XCTAssertFalse(due(9000, activity: -10), "쓰지 않았으면 다시 읽지 않는다")
        XCTAssertFalse(due(179, activity: 10, near: true)); XCTAssertTrue(due(180, activity: 10, near: true))
        XCTAssertFalse(due(180, near: true), "한도에 가까워도 쓰지 않았으면 읽지 않는다")
        XCTAssertTrue(due(700, reset: 650)); XCTAssertFalse(due(700, reset: 800))
    }

    func testFailedReadKeepsValueThenMarksItOld() {
        var now = t0
        let center = GeminiCenter(now: { now })
        XCTAssertTrue(center.beginQuotaRead())
        XCTAssertFalse(center.beginQuotaRead(), "읽는 중에는 겹쳐 부르지 않는다")
        center.finishQuotaRead([RateLimit(kind: "five_hour", percentUsed: 40, resetsAt: t0 + 3600)])
        XCTAssertEqual(center.limits, [LimitRow(kind: "five_hour", label: "5시간", percent: 40, resetsAt: t0 + 3600, isStale: false)])
        center.pageVisible = true
        now = t0 + 60
        XCTAssertTrue(center.beginQuotaRead())
        center.finishQuotaRead(nil)
        XCTAssertEqual(center.limits.map(\.isStale), [false])
        now = t0 + 601; center.tick()
        XCTAssertEqual(center.limits.map(\.isStale), [true])
        XCTAssertEqual(center.limits.map(\.percent), [40])
    }

    func testPassedResetIsOldValue() {
        var now = t0
        let center = GeminiCenter(now: { now })
        center.finishQuotaRead([RateLimit(kind: "five_hour", percentUsed: 40, resetsAt: t0 + 30)])
        now = t0 + 31; center.tick()
        XCTAssertEqual(center.limits.map(\.isStale), [true])
    }

    func testNoticesNinetyPercentOncePerWindowAndAgainAfterReset() {
        var now = t0
        let center = GeminiCenter(now: { now })
        var seen: [String] = []
        center.onLimitNear = { seen.append("\($0.label) \(Int($0.percent))") }
        func read(_ five: Double, _ week: Double, reset: TimeInterval = 3600) {
            center.finishQuotaRead([RateLimit(kind: "five_hour", percentUsed: five, resetsAt: t0 + reset),
                                    RateLimit(kind: "seven_day", percentUsed: week, resetsAt: t0 + 400_000)])
        }
        read(89, 40); XCTAssertEqual(seen, [])
        read(91, 40); read(95, 41); center.finishQuotaRead(nil); XCTAssertEqual(seen, ["5시간 91"], "같은 창에서는 한 번만")
        read(96, 92); XCTAssertEqual(seen, ["5시간 91", "주간 92"])
        now = t0 + 3700; center.tick(); XCTAssertEqual(seen.count, 2, "초기화가 지난 옛 값으로는 알리지 않는다")
        read(93, 94, reset: 21_600); XCTAssertEqual(seen, ["5시간 91", "주간 92", "5시간 93"], "새 창에서는 다시 알린다")
    }

    func testOldSettingsTurnNoticeOn() throws {
        XCTAssertTrue(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).geminiLimitNotice)
        var s = AppSettings(); s.geminiLimitNotice = false
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).geminiLimitNotice)
    }

    /// 실제 `agy` 대신 시스템 도구로 성공·오류·멈춤을 보고, 읽는 동안 다른 프로그램을 띄우지 못하는지 본다.
    func testReadRunsCommandWithoutChildPrograms() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appending(path: "out.json"), marker = dir.appending(path: "marker")
        try report().write(to: out)
        func bash(_ script: String) async -> [RateLimit]? {
            await GeminiQuota.read("/bin/bash", arguments: ["-c", script, "bash", out.path, marker.path], timeout: 10)
        }
        let ok = await bash(#"/usr/bin/touch "$2"; printf '%s' "$(<"$1")""#)
        XCTAssertEqual(ok?.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        let failed = await bash("echo 'Error: Please sign in' >&2; exit 1")
        XCTAssertNil(failed)
        let hung = await GeminiQuota.read("/bin/sleep", arguments: ["30"], timeout: 0.3)
        XCTAssertNil(hung)
    }
}
