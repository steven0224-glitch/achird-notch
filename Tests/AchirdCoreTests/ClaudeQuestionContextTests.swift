import XCTest
@testable import AchirdCore

final class ClaudeQuestionContextTests: XCTestCase {
    private let session = "demo"
    private let preview = "어느 쪽인가요?"
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)
    private let input: JSONValue = .object(["questions": .array([.object(["question": .string("어느 쪽?")])])])

    private func time(_ seconds: Int) -> Date { epoch.addingTimeInterval(Double(seconds)) }
    private func row(_ role: String, _ content: JSONValue, _ sec: Int, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        .object([
            "type": .string(role), "sessionId": .string(session), "timestamp": .string(time(sec).ISO8601Format()),
            "message": .object(["role": .string(role), "content": content])
        ].merging(extra) { _, new in new })
    }
    private func tail(_ rows: [JSONValue]) throws -> Data {
        try rows.map { try JSONEncoder().encode($0) }.reduce(into: Data()) { $0.append($1); $0.append(0x0A) }
    }
    private func pair(_ rows: [JSONValue], _ question: TranscriptQuestion, start: Int? = nil) throws -> ClaudeConversationPair? {
        TranscriptTail.conversation(in: try tail(rows), sessionID: session, question: question, turnStart: start.map(time))
    }
    private func text(_ value: String) -> JSONValue { .object(["type": .string("text"), "text": .string(value)]) }
    private func ask(_ id: String) -> JSONValue {
        .object(["type": .string("tool_use"), "id": .string(id), "name": .string("AskUserQuestion"), "input": input])
    }

    func testReplyUsesOnlyLatestVisiblePairOnActiveBranch() throws {
        let rows = [
            row("user", .string("첫 요청"), 1, ["uuid": .string("first")]),
            row("user", .string("실제 요청\n두 번째 줄"), 3, ["uuid": .string("u"), "parentUuid": .string("first")]),
            row("assistant", .array([text("직전 설명"), .object(["type": .string("thinking"), "thinking": .string("hidden")])]),
                4, ["uuid": .string("a"), "parentUuid": .string("u")]),
            row("user", .string("다른 가지"), 5, ["uuid": .string("branch"), "parentUuid": .string("first")]),
            row("user", .string("자동 안내"), 5, ["isMeta": .bool(true)]),
            row("user", .string("다른 세션"), 5, ["sessionId": .string("other")]),
            row("user", .string("서브에이전트"), 5, ["isSidechain": .bool(true)]),
            row("assistant", .string(preview), 6, ["uuid": .string("question"), "parentUuid": .string("a")])
        ]
        let answer = try pair(rows, .reply(since: time(7), preview: preview), start: 3)
        XCTAssertEqual(answer?.user, "실제 요청\n두 번째 줄")
        XCTAssertEqual(answer?.assistant, "직전 설명")
        XCTAssertNil(try pair(rows, .reply(since: time(8), preview: preview), start: 7))
        XCTAssertNil(try pair(rows, .reply(since: time(6), preview: "다른 질문?")))
        XCTAssertNil(try pair(rows + [row("user", .string("답했습니다"), 8)], .reply(since: time(6), preview: preview)))
    }

    func testContinuousAssistantMessagePreservesOriginalParagraphs() throws {
        let body = "두 가지가 가능합니다.\n\n" + preview
        let rows = [row("user", .string("선택지를 보여줘"), 1), row("assistant", .array([text(body)]), 2)]
        let result = try pair(rows, .reply(since: time(2), preview: preview))
        XCTAssertEqual(result?.assistant, body)
    }

    func testStructuredQuestionExcludesToolResultsAndMatchesExactPendingCall() throws {
        let rows = [
            row("user", .string("내 요청"), 1),
            row("assistant", .string("이전 안내"), 2),
            row("user", .array([.object(["type": .string("tool_result"), "tool_use_id": .string("read"),
                                          "content": .string("private tool output")]), text("hook text")]), 3),
            row("user", .string("meta"), 4, ["isMeta": .bool(true)]),
            row("assistant", .array([text("설명 하나"), text("설명 둘"), ask("q"), text("이후에 나온 글")]), 5)
        ]
        let target = TranscriptQuestion.ask(received: time(6), input: input, toolID: nil)
        let result = try pair(rows, target)
        XCTAssertEqual(result?.user, "내 요청")
        XCTAssertEqual(result?.assistant, "설명 하나\n설명 둘")
        XCTAssertNil(try pair(rows, .ask(received: time(6), input: .null, toolID: nil)))
        XCTAssertNil(try pair(rows, .ask(received: time(6), input: input, toolID: "other")))
        XCTAssertNil(try pair(rows + [row("assistant", .array([ask("parallel")]), 6)], target))
        let done = row("user", .array([.object(["type": .string("tool_result"), "tool_use_id": .string("q")])]), 7)
        XCTAssertNil(try pair(rows + [done], target))
        let repeated = row("assistant", .array([text("나중에 다시 물음"), ask("later")]), 8)
        XCTAssertNil(try pair(rows + [done, repeated], target))
    }

    func testMissingOrCompactedTurnHasNoContext() throws {
        let target = TranscriptQuestion.reply(since: time(4), preview: preview)
        let question = row("assistant", .string(preview), 4)
        let user = row("user", .string("이전 요청"), 1)
        XCTAssertNil(try pair([question], target))
        XCTAssertNil(try pair([user, .object(["type": .string("system"), "subtype": .string("compact_boundary")]), question], target))
        XCTAssertNil(try pair([user, row("user", .array([.object(["type": .string("image")])]), 2), question], target))
        XCTAssertNil(try pair([user, row("assistant", .array([ask("q")]), 4)], .ask(received: time(5), input: input, toolID: nil)))
        XCTAssertNil(TranscriptTail.conversation(in: try tail([user]) + Data("{broken\n".utf8) + tail([question]),
                                                 sessionID: session, question: target, turnStart: nil))
    }

    @MainActor func testClosingRequestDuringReadDiscardsResult() async throws {
        let gate = DispatchSemaphore(value: 0)
        let (started, reading) = AsyncStream<Void>.makeStream()
        let data = try tail([row("user", .string("요청"), 1), row("assistant", .array([text("설명"), ask("q")]), 2)])
        let file = SessionFile(pid: 1, sessionId: session, cwd: "/demo", status: "busy", statusUpdatedAt: time(2),
                               entrypoint: "claude-desktop")
        let now = time(3)
        let center = ClaudeCenter(now: { now }, log: { _, _ in }, fileSource: { ([file], []) }, transcriptTail: { _ in nil },
            readConversationTail: { _ in
                reading.yield(())
                _ = gate.wait(timeout: .now() + 5)
                return data
            })
        let hook = HookEvent(name: "PermissionRequest", sessionId: session, agentId: nil, toolName: "AskUserQuestion",
                             toolUseId: "q", toolInput: input, permissionMode: nil, cwd: nil, notificationType: nil)
        center.refreshFiles()
        let id = UUID()
        center.receiveHook(hook, requestId: id) { _ in }
        let task = Task { await center.conversation(for: .request(id)) }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        center.hookConnectionClosed(id)
        gate.signal()
        let result = await task.value
        XCTAssertNil(result)
    }
}
