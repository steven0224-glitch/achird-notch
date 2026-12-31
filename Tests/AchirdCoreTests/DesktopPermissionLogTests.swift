import XCTest
@testable import AchirdCore

// 줄 형식은 데스크탑 앱 main.log 에서 확인한 것이고 id·세션은 지어냈다.
private let emitted = "2026-12-22 18:04:24 [info] Emitted tool permission request aaaa-1 for Bash in session local_demo\n"
private let answered = "2026-12-22 18:04:27 [info] Received permission response for aaaa-1: once (tool: Bash)\n"

final class DesktopPermissionLogTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var expected: DesktopPermissionLog.Answer {
        .init(hostSessionId: "local_demo", tool: "Bash", promptedAt: ISO8601DateFormatter().date(from: "2026-12-22T18:04:24Z")!)
    }

    func testAnswerPairsWithItsPrompt() {
        var log = DesktopPermissionLog(timeZone: utc)
        XCTAssertEqual(log.feed(Data(emitted.utf8)), [])
        XCTAssertEqual(log.feed(Data(answered.utf8)), [expected])
        XCTAssertEqual(log.feed(Data(answered.utf8)), [], "같은 답은 한 번만")
    }

    func testLinesSplitAcrossReadsAndNoise() {
        var log = DesktopPermissionLog(timeZone: utc)
        let bytes = Data(("잘린 앞줄\n" + emitted + "  via: 'x',\n" + answered).utf8)
        var answers: [DesktopPermissionLog.Answer] = []
        for byte in bytes { answers += log.feed(Data([byte])) }
        XCTAssertEqual(answers, [expected])
    }

    func testAbortedPromptAndUnknownIdAreNotAnswers() {
        var log = DesktopPermissionLog(timeZone: utc)
        let aborted = "2026-12-22 18:04:25 [info] Permission request aaaa-1 for Bash aborted\n"
        XCTAssertEqual(log.feed(Data((emitted + aborted + answered).utf8)), [])
    }

    func testAbortedPromptIsTakenOnce() {
        var log = DesktopPermissionLog(timeZone: utc)
        let aborted = "2026-12-22 18:04:25 [info] Permission request aaaa-1 for Bash aborted\n"
        _ = log.feed(Data((aborted + emitted + aborted + aborted).utf8))
        XCTAssertEqual(log.takeAborted(), [expected])
        XCTAssertEqual(log.takeAborted(), [])
    }
}
