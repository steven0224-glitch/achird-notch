@testable import AchirdCore
import XCTest

@MainActor
final class ClaudeLimitNoticeTests: XCTestCase {
    func testNoticesOncePerWindowAndAgainAfterReset() {
        let center = ClaudeCenter(now: { Date(timeIntervalSince1970: 1_000_000) }, log: { _, _ in }, fileSource: { ([], []) }, transcriptTail: { _ in nil })
        var seen: [String] = []
        center.onLimitNear = { seen.append("\($0.label) \(Int($0.percent))") }
        func measure(_ five: Double, _ week: Double) {
            center.receiveMod(.measure(sessionId: "s", context: nil, limits: [
                RateLimit(kind: "five_hour", percentUsed: five, resetsAt: nil), RateLimit(kind: "seven_day", percentUsed: week, resetsAt: nil)]))
        }
        measure(89, 40); XCTAssertEqual(seen, [])
        measure(91, 40); measure(95, 41); XCTAssertEqual(seen, ["5시간 91"], "같은 창에서는 한 번만")
        measure(96, 92); XCTAssertEqual(seen, ["5시간 91", "주간 92"])
        measure(2, 93); measure(90, 94); XCTAssertEqual(seen, ["5시간 91", "주간 92", "5시간 90"], "초기화된 뒤에는 다시 알린다")
    }

    func testOldSettingsTurnNoticeOn() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(old.claudeLimitNotice)
        var s = AppSettings(); s.claudeLimitNotice = false
        XCTAssertFalse(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).claudeLimitNotice)
    }
}
