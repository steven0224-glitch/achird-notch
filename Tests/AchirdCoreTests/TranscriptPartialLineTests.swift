@testable import AchirdCore
import XCTest

/// Claude 가 대화 기록을 쓰는 중에 읽으면 마지막 줄이 반만 있다.
final class TranscriptPartialLineTests: XCTestCase {
    private let lines = """
    {"type":"user","sessionId":"demo","timestamp":"2026-12-26T00:00:01Z","message":{"role":"user","content":"골라 줘"}}
    {"type":"assistant","sessionId":"demo","timestamp":"2026-12-26T00:00:02Z","message":{"role":"assistant","content":"둘 다 됩니다.\\n\\n어느 쪽인가요?"}}

    """

    private func pair(_ text: String) throws -> ClaudeConversationPair? {
        let since = try Date("2026-12-26T00:00:02Z", strategy: .iso8601)
        return TranscriptTail.conversation(in: Data(text.utf8), sessionID: "demo",
                                           question: .reply(since: since, preview: "어느 쪽인가요?"), turnStart: nil)
    }

    func testHalfWrittenLastLineKeepsEarlierConversation() throws {
        XCTAssertEqual(try pair(lines)?.user, "골라 줘")
        XCTAssertEqual(try pair(lines + #"{"type":"system","sessionId":"de"#)?.user, "골라 줘")
        XCTAssertNil(try pair(#"{"type":"sys"# + "\n" + lines.split(separator: "\n")[1] + "\n"), "가운데가 깨졌으면 그 앞은 쓰지 않는다")
    }
}
