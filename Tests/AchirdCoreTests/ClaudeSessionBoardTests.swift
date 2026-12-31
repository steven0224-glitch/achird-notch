import XCTest
@testable import AchirdCore

// 세션 id·이름·경로는 지어낸 예시다.
private let t0 = Date(timeIntervalSince1970: 1_000_000)

private func file(_ id: String, _ status: String, updated: Date = t0, name: String? = nil, cwd: String = "/Users/x/Projects/notch",
                  waitingFor: String? = nil, host: String? = nil) -> SessionFile {
    SessionFile(pid: 1, sessionId: id, cwd: cwd, name: name, status: status, waitingFor: waitingFor,
                statusUpdatedAt: updated, entrypoint: "claude-desktop", hostSessionId: host)
}

private func hook(_ name: String, _ session: String, agent: String? = nil, tool: String? = nil, input: JSONValue? = nil) -> HookEvent {
    HookEvent(name: name, sessionId: session, agentId: agent, toolName: tool, toolUseId: nil, toolInput: input,
              permissionMode: nil, cwd: nil, notificationType: nil)
}

private func approval(_ session: String) -> PendingRequest {
    var q = RequestQueue()
    return q.enqueue(hook("PermissionRequest", session, tool: "Bash", input: .object(["command": .string("ls")])), now: t0)
}

private func question(_ session: String) -> PendingRequest {
    var q = RequestQueue()
    let input = JSONValue.object(["questions": .array([.object(["question": .string("어느 쪽?")])])])
    return q.enqueue(hook("PermissionRequest", session, tool: "AskUserQuestion", input: input), now: t0)
}

private func body(_ json: String) -> Data { Data(json.utf8) }

final class ClaudeSessionBoardTests: XCTestCase {
    private func board(_ files: [SessionFile], meta: [DesktopSessionMeta] = []) -> SessionBoard {
        var b = SessionBoard()
        b.apply(files: files, meta: meta)
        return b
    }

    private func status(_ b: SessionBoard, _ id: String, pending: [PendingRequest] = [], now: Date = t0) -> SessionStatus? {
        b.rows(pending: pending, now: now).first { $0.id == id }?.status
    }

    // MARK: 상태

    func testWaitingTimeUsesWholeElapsedMinutesAndSkipsRowsWithoutAWait() throws {
        let b = board([file("waiting", "busy"), file("other", "busy")])
        let rows = b.rows(pending: [approval("waiting")], now: t0)
        let waiting = try XCTUnwrap(rows.first { $0.id == "waiting" })
        let other = try XCTUnwrap(rows.first { $0.id == "other" })
        XCTAssertNil(other.waitTimeText(at: t0))
        XCTAssertEqual(waiting.waitTimeText(at: t0 - 1), "방금")
        XCTAssertEqual(waiting.waitTimeText(at: t0 + 59.9), "방금")
        XCTAssertEqual(waiting.waitTimeText(at: t0 + 60), "1분 대기")
        XCTAssertEqual(waiting.waitTimeText(at: t0 + 3_599), "59분 대기")
        XCTAssertEqual(waiting.waitTimeText(at: t0 + 3_600), "1시간 대기")
        XCTAssertEqual(waiting.waitTimeText(at: t0 + 4_320), "1시간 12분 대기")
        XCTAssertEqual(waiting.waitTimeText(at: t0 + 86_400), "1일 대기")
    }

    func testStatusPriority() {
        var b = board([file("a", "waiting", waitingFor: "approve Bash"), file("q", "busy"), file("w", "waiting", waitingFor: "personOnly"),
                       file("busy", "busy"), file("done", "idle")])
        XCTAssertEqual(status(b, "a", pending: [approval("a")]), .approval)
        XCTAssertEqual(status(b, "q", pending: [question("q")]), .question)
        XCTAssertEqual(status(b, "q", pending: [question("q"), approval("q")]), .approval)
        XCTAssertEqual(status(b, "w"), .needsDesktop("personOnly"))
        XCTAssertEqual(status(b, "busy"), .working)

        b.apply(hook("Stop", "done"), now: t0)
        XCTAssertEqual(status(b, "done", now: t0 + 300), .done(at: t0))
        XCTAssertEqual(status(b, "done", now: t0 + 660), .idle(stale: false))
    }

    func testProseReplySurvivesDuplicateCompletionAndLaggingDiskButClearsOnNextTurn() throws {
        var b = board([file("s", "busy", updated: t0)])
        let stop = try XCTUnwrap(HookEvent.parse(body(#"{"hook_event_name":"Stop","session_id":"s","last_assistant_message":"어느 쪽으로 할까요?"}"#)))
        b.apply(stop, now: t0 + 3)
        b.apply(.turnComplete(sessionId: "s", reason: "answer", durationMs: 100), now: t0 + 4)
        var transcript = TranscriptSnapshot(inFlightTool: nil, plan: [], contextTokens: nil, model: nil)
        transcript.reply = TranscriptReply(at: t0 + 1, questionPreview: nil)
        b.apply(transcript: transcript, sessionId: "s")
        XCTAssertEqual(b.rows(pending: [], now: t0 + 5).first?.waitingSince, t0 + 3)
        XCTAssertEqual(status(b, "s", now: t0 + 5), .replyNeeded)
        XCTAssertEqual(b.rows(pending: [], now: t0 + 5).first?.questionPreview, "어느 쪽으로 할까요?")
        b.apply(hook("UserPromptSubmit", "s"), now: t0 + 6)
        transcript.reply = TranscriptReply(at: t0 + 2, questionPreview: "원문 질문?")
        b.apply(transcript: transcript, sessionId: "s")
        b.apply(hook("StopFailure", "s"), now: t0 + 7)
        b.apply(files: [file("s", "idle", updated: t0 + 7)], meta: [])
        XCTAssertNil(b.rows(pending: [], now: t0 + 8).first?.waitingSince)
        XCTAssertNil(b.rows(pending: [], now: t0 + 8).first?.questionPreview)
    }

    func testRecoversQuestionFromTranscriptAndKeepsFirstRequestTimePerSession() {
        var b = board([file("p", "idle"), file("s", "waiting")])
        var transcript = TranscriptSnapshot(inFlightTool: nil, plan: [], contextTokens: nil, model: nil)
        transcript.reply = TranscriptReply(at: t0 - 70, questionPreview: "원문 질문?")
        b.apply(transcript: transcript, sessionId: "p")
        var q = RequestQueue()
        let second = q.enqueue(hook("PermissionRequest", "s", tool: "Edit"), now: t0 + 10)
        let rows = b.rows(pending: [second, question("s")], now: t0 + 20)
        XCTAssertEqual(rows.first(where: { $0.id == "p" })?.status, .replyNeeded)
        XCTAssertEqual(rows.first(where: { $0.id == "p" })?.questionPreview, "원문 질문?")
        XCTAssertEqual(rows.first(where: { $0.id == "p" })?.waitingSince, t0 - 70)
        XCTAssertEqual(rows.first(where: { $0.id == "s" })?.waitingSince, t0)
        XCTAssertEqual(b.bubble(pending: [], now: t0)?.count, 2)
        b.apply(files: [file("p", "busy", updated: t0 + 8)], meta: [])
        XCTAssertNil(b.rows(pending: [], now: t0 + 9).first?.waitingSince)
    }

    func testReplyReceiptSuppressesOnlyThatQuestionAcrossRefreshes() throws {
        var b = board([file("s", "idle")])
        var tail = TranscriptSnapshot(inFlightTool: nil, plan: [], contextTokens: nil, model: nil)
        tail.reply = TranscriptReply(at: t0, questionPreview: "첫 질문?")
        b.apply(transcript: tail, sessionId: "s")
        let answered = try XCTUnwrap(b.rows(pending: [], now: t0).first)
        b.replyAccepted(for: answered)
        b.apply(transcript: tail, sessionId: "s")
        XCTAssertNil(b.rows(pending: [], now: t0).first?.waitingSince)
        XCTAssertNil(b.bubble(pending: [], now: t0))
        let stop = try XCTUnwrap(HookEvent.parse(body(#"{"hook_event_name":"Stop","session_id":"s","last_assistant_message":"첫 질문?"}"#)))
        b.apply(stop, now: t0 + 1)
        XCTAssertNil(b.rows(pending: [], now: t0 + 1).first?.waitingSince)
        tail.reply = TranscriptReply(at: t0 + 2, questionPreview: "다음 질문?")
        b.apply(transcript: tail, sessionId: "s")
        b.replyAccepted(for: answered)
        let next = try XCTUnwrap(b.rows(pending: [], now: t0 + 3).first)
        XCTAssertEqual(next.questionPreview, "다음 질문?")
        XCTAssertEqual(next.waitingSince, t0 + 2)
        XCTAssertEqual(b.bubble(pending: [], now: t0 + 3)?.count, 1)
    }

    func testQuestionPreviewMatchesRequestOpenedFromWaitingList() {
        let b = board([file("s", "waiting")])
        let input: JSONValue = .object(["questions": .array([
            .object(["question": .string("그림 2와\n 그림 3 중 어느 것을 쓸까요?"), "options": .array([.object(["label": .string("2")])])]),
            .object(["question": .string("두 번째 질문?"), "options": .array([.object(["label": .string("네")])])])
        ])])
        var q = RequestQueue()
        let ask = q.enqueue(hook("PermissionRequest", "s", tool: "AskUserQuestion", input: input), now: t0)
        func preview(_ pending: [PendingRequest]) -> String? { b.rows(pending: pending, now: t0).first?.questionPreview }
        XCTAssertEqual(preview([ask, approval("s")]), "그림 2와 그림 3 중 어느 것을 쓸까요?")
        XCTAssertNil(preview([approval("s"), ask]))
        XCTAssertEqual(preview([question("s")]), "어느 쪽?") // 선택지가 없어 데스크탑에서만 답할 수 있는 질문
        XCTAssertNil(preview([]))
    }

    func testStaleWaitingIsMarkedStale() {
        let b = board([file("w", "waiting", updated: t0, waitingFor: "personOnly")])
        XCTAssertEqual(status(b, "w", now: t0 + 31 * 60), .idle(stale: true))
        XCTAssertEqual(status(b, "w", pending: [approval("w")], now: t0 + 31 * 60), .approval)
    }

    /// 끝남은 `doneFor` 미만까지(`<`), 오래됨은 `staleWaitingAfter` 초과부터(`>`).
    func testDoneAndStaleBoundaries() {
        var b = board([file("d", "idle"), file("w", "waiting", updated: t0, waitingFor: "personOnly")])
        b.apply(hook("Stop", "d"), now: t0)
        XCTAssertEqual(status(b, "d", now: t0 + SessionBoard.doneFor - 1), .done(at: t0))
        XCTAssertEqual(status(b, "d", now: t0 + SessionBoard.doneFor), .idle(stale: false))
        XCTAssertEqual(status(b, "w", now: t0 + SessionBoard.staleWaitingAfter), .needsDesktop("personOnly"))
        XCTAssertEqual(status(b, "w", now: t0 + SessionBoard.staleWaitingAfter + 1), .idle(stale: true))
    }

    /// `SessionEnd` 는 그 세션의 턴·도구·작업 목록을 버린다.
    func testSessionEndPrunesTrack() {
        var b = board([file("s", "idle", updated: t0 - 10)])
        let items: JSONValue = .array([.object(["content": .string("하나"), "status": .string("in_progress")])])
        b.apply(hook("UserPromptSubmit", "s"), now: t0)
        b.apply(.toolCall(sessionId: "s", tool: "mcp__ccd_turn__update_plan", agentId: nil, planInput: .object(["items": items])), now: t0)
        b.apply(hook("PreToolUse", "s", tool: "Bash"), now: t0 + 1)
        let before = b.rows(pending: [], now: t0 + 2).first
        XCTAssertEqual(before?.status, .working)
        XCTAssertEqual(before?.tool, "Bash")
        XCTAssertEqual(before?.stepText, "1 / 1 단계 · 하나")

        b.apply(hook("SessionEnd", "s"), now: t0 + 3)
        let after = b.rows(pending: [], now: t0 + 4).first
        XCTAssertEqual(after?.status, .idle(stale: false))
        XCTAssertNil(after?.tool)
        XCTAssertNil(after?.stepText)
    }

    func testTurnCompleteMarksDone() {
        var b = board([file("s", "idle"), file("x", "idle")])
        b.apply(.turnStart(sessionId: "s"), now: t0)
        XCTAssertEqual(status(b, "s"), .working)
        b.apply(.turnComplete(sessionId: "s", reason: "answer", durationMs: 1200), now: t0 + 10)
        XCTAssertEqual(status(b, "s", now: t0 + 20), .done(at: t0 + 10))

        b.apply(.turnStart(sessionId: "x"), now: t0)
        b.apply(.turnComplete(sessionId: "x", reason: "aborted", durationMs: 50), now: t0 + 10)
        XCTAssertEqual(status(b, "x", now: t0 + 20), .idle(stale: false))
    }

    func testSubagentStopDoesNotEndTurn() {
        var b = board([file("s", "idle")])
        b.apply(hook("UserPromptSubmit", "s"), now: t0)
        b.apply(hook("Stop", "s", agent: "sub1"), now: t0 + 5)
        XCTAssertEqual(status(b, "s", now: t0 + 6), .working)
    }

    func testStopFailureIsVisibleUntilNextTurnAndIsNeverCountedAsWaiting() {
        var b = board([file("s", "idle", updated: t0 - 10)])
        b.apply(hook("UserPromptSubmit", "s"), now: t0)
        b.apply(hook("PreToolUse", "s", tool: "Bash"), now: t0 + 1)
        XCTAssertEqual(b.rows(pending: [], now: t0 + 2).first?.tool, "Bash")
        b.apply(hook("StopFailure", "s"), now: t0 + 5)
        let row = b.rows(pending: [], now: t0 + 6).first
        XCTAssertEqual(row?.status, .failed(at: t0 + 5))
        XCTAssertNil(row?.tool)
        XCTAssertNil(row?.waitingSince)
        XCTAssertNil(b.bubble(pending: [], now: t0 + 6))
        b.apply(.turnComplete(sessionId: "s", reason: "error", durationMs: 50), now: t0 + 6)
        XCTAssertEqual(status(b, "s", now: t0 + 7), .failed(at: t0 + 5))
        b.apply(hook("UserPromptSubmit", "s"), now: t0 + 8)
        XCTAssertEqual(status(b, "s", now: t0 + 9), .working)
    }

    func testFailureShowsKnownReasonsOnly() {
        func row(_ kind: String?) -> SessionRow? {
            var b = board([file("s", "idle", updated: t0 - 10)])
            var e = hook("StopFailure", "s")
            e.failureKind = kind
            b.apply(e, now: t0)
            return b.rows(pending: [], now: t0 + 1).first
        }
        XCTAssertEqual(row("rate_limit")?.failureReason, "한도 도달")
        XCTAssertNil(row("rate_limit")?.failureLimit, "측정이 없으면 시각도 없다")
        XCTAssertEqual(row("authentication_failed")?.failureReason, "로그인 필요")
        XCTAssertEqual(row("server_error")?.failureReason, "서버 오류")
        for kind in [nil, "unknown", "brand_new"] {
            XCTAssertEqual(row(kind)?.status, .failed(at: t0))
            XCTAssertNil(row(kind)?.failureReason)
        }
    }

    func testRateLimitFailureShowsTheResetOfTheExhaustedLimit() {
        func row(five: (Double, TimeInterval?), week: (Double, TimeInterval?), kind: String = "rate_limit") -> SessionRow? {
            var b = board([file("s", "idle", updated: t0 - 10)])
            b.apply(.measure(sessionId: "s", context: nil, limits: [
                RateLimit(kind: "five_hour", percentUsed: five.0, resetsAt: five.1.map { t0 + $0 }),
                RateLimit(kind: "seven_day", percentUsed: week.0, resetsAt: week.1.map { t0 + $0 }),
            ]), now: t0 - 5)
            var e = hook("StopFailure", "s")
            e.failureKind = kind
            b.apply(e, now: t0)
            return b.rows(pending: [], now: t0 + 1).first
        }
        XCTAssertEqual(row(five: (99, 3600), week: (85, 86_400))?.failureLimit?.kind, "five_hour")
        XCTAssertEqual(row(five: (100, 3600), week: (100, 86_400))?.failureLimit?.kind, "seven_day", "둘 다 찼으면 늦게 풀리는 쪽")
        XCTAssertNil(row(five: (100, nil), week: (20, 86_400))?.failureLimit, "초기화 시각을 모른다")
        XCTAssertNil(row(five: (100, -5), week: (20, 86_400))?.failureLimit, "이미 초기화됐다")
        XCTAssertNil(row(five: (30, 3600), week: (20, 86_400))?.failureLimit, "잠깐의 요청 제한")
        XCTAssertNil(row(five: (100, 3600), week: (20, 86_400), kind: "server_error")?.failureLimit)
    }

    func testCompactingShowsUntilItEndsOrTheLimitPasses() {
        func compacting(_ b: SessionBoard, _ at: TimeInterval) -> Bool? { b.rows(pending: [], now: t0 + at).first?.isCompacting }
        var b = board([file("s", "busy")])
        XCTAssertEqual(compacting(b, 0), false)
        b.apply(hook("PreCompact", "s"), now: t0)
        XCTAssertEqual(compacting(b, 1), true)
        XCTAssertEqual(b.rows(pending: [approval("s")], now: t0 + 1).first?.isCompacting, false, "승인이 먼저다")
        XCTAssertEqual(compacting(b, SessionBoard.compactingLimit), false)
        // 뒤에서 도는 하위 작업의 이벤트는 메인의 압축이 끝난 신호가 아니다.
        b.apply(hook("PreToolUse", "s", agent: "a", tool: "Bash"), now: t0 + 2)
        XCTAssertEqual(compacting(b, 3), true)
        for next in ["PostCompact", "SessionStart", "PreToolUse", "Stop"] {
            var ended = b
            ended.apply(hook(next, "s"), now: t0 + 4)
            XCTAssertEqual(compacting(ended, 5), false, next)
        }
        b.apply(files: [file("s", "idle", updated: t0 + 4)], meta: [])
        XCTAssertEqual(compacting(b, 5), false, "Esc 로 끊긴 압축")
    }

    /// 문맥이 넘쳐 오류로 멈춘 뒤 `/compact` 하면 압축 중으로 보이고, 도중의 알림은 압축을 끝내지 않는다.
    func testCompactingAfterFailureSurvivesNotification() {
        var b = board([file("s", "busy")])
        b.apply(hook("StopFailure", "s"), now: t0)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.isCompacting, false)
        b.apply(hook("PreCompact", "s"), now: t0 + 1)
        b.apply(hook("Notification", "s"), now: t0 + 2)
        XCTAssertEqual(b.rows(pending: [], now: t0 + 3).first?.isCompacting, true)
    }

    /// Esc 로 끊긴 턴은 Stop 없이 끝난다. 다음 턴이 시작되면 지난 턴의 도구를 보이지 않는다.
    func testTurnStartClearsPreviousTool() {
        var b = board([file("s", "busy")])
        b.apply(hook("UserPromptSubmit", "s"), now: t0)
        b.apply(hook("PreToolUse", "s", tool: "Bash"), now: t0 + 1)
        b.apply(hook("UserPromptSubmit", "s"), now: t0 + 5)
        XCTAssertNil(b.rows(pending: [], now: t0 + 6).first?.tool)
        b.apply(.toolCall(sessionId: "s", tool: "Edit", agentId: nil, planInput: nil), now: t0 + 7)
        b.apply(.turnStart(sessionId: "s"), now: t0 + 8)
        XCTAssertNil(b.rows(pending: [], now: t0 + 9).first?.tool)
    }

    /// `mcp__ccd_turn__wrap_up` 은 작업 목록을 닫는다(mod 는 도구 이름만 보낸다).
    func testWrapUpCompletesPlan() {
        var b = board([file("s", "busy")])
        let items: JSONValue = .array([.object(["content": .string("하나"), "status": .string("completed")]),
                                       .object(["content": .string("둘"), "status": .string("in_progress")]),
                                       .object(["content": .string("셋"), "status": .string("pending")])])
        b.apply(.toolCall(sessionId: "s", tool: "mcp__ccd_turn__update_plan", agentId: nil, planInput: .object(["items": items])), now: t0)
        b.apply(.toolCall(sessionId: "s", tool: "mcp__ccd_turn__wrap_up", agentId: nil, planInput: nil), now: t0)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.stepText, "3 / 3 단계")
    }

    /// 목록이 없을 때의 wrap_up 은 빈 mod 목록을 만들지 않는다(mod 설치 전에 시작한 세션의 대화 기록 목록이 보여야 한다).
    func testWrapUpOnEmptyPlanDoesNotMaskTranscriptPlan() {
        var b = board([file("s", "busy")])
        b.apply(.toolCall(sessionId: "s", tool: "mcp__ccd_turn__wrap_up", agentId: nil, planInput: nil), now: t0)
        XCTAssertNil(b.rows(pending: [], now: t0).first?.stepText)
        b.apply(transcript: TranscriptSnapshot(inFlightTool: nil, plan: [PlanItem(content: "기록 단계", status: "in_progress")],
                                               contextTokens: nil, model: nil), sessionId: "s")
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.stepText, "1 / 1 단계 · 기록 단계")
    }

    func testStopClearsTool() {
        var b = board([file("s", "idle", updated: t0 - 10)])
        b.apply(hook("UserPromptSubmit", "s"), now: t0)
        b.apply(.toolCall(sessionId: "s", tool: "Edit", agentId: nil, planInput: nil), now: t0 + 1)
        b.apply(hook("Stop", "s"), now: t0 + 5)
        XCTAssertNil(b.rows(pending: [], now: t0 + 6).first?.tool)
    }

    /// Esc 중단은 `Stop` 을 보내지 않는다. 턴 시작 뒤 세션 파일이 busy 가 아닌 상태로 다시 쓰이면 턴이 끝난 것이다.
    func testSessionFileLeavingBusyAfterTurnStartEndsTurn() {
        var b = board([file("s", "idle", updated: t0 - 10)])
        b.apply(hook("UserPromptSubmit", "s"), now: t0)
        b.apply(hook("PreToolUse", "s", tool: "Bash"), now: t0 + 1)
        XCTAssertEqual(status(b, "s", now: t0 + 2), .working)

        b.apply(files: [file("s", "busy", updated: t0 + 1)], meta: [])
        XCTAssertEqual(b.rows(pending: [], now: t0 + 2).first?.tool, "Bash")

        b.apply(files: [file("s", "idle", updated: t0 + 5)], meta: [])
        let row = b.rows(pending: [], now: t0 + 6).first
        XCTAssertEqual(row?.status, .idle(stale: false))
        XCTAssertNil(row?.tool)
    }

    /// `waiting` 은 승인·질문에 멈춘 턴이다. 턴을 끝내지 않고 도구도 남긴다.
    func testWaitingDoesNotEndTurnOrClearTool() {
        var b = board([file("s", "idle", updated: t0 - 10)])
        b.apply(hook("UserPromptSubmit", "s"), now: t0)
        b.apply(hook("PreToolUse", "s", tool: "Bash"), now: t0 + 1)

        b.apply(files: [file("s", "waiting", updated: t0 + 2, waitingFor: "approve Bash")], meta: [])
        let waiting = b.rows(pending: [approval("s")], now: t0 + 3).first
        XCTAssertEqual(waiting?.status, .approval)
        XCTAssertEqual(waiting?.tool, "Bash")
        XCTAssertEqual(b.rows(pending: [], now: t0 + 3).first?.tool, "Bash")

        b.apply(files: [file("s", "busy", updated: t0 + 4)], meta: [])
        XCTAssertEqual(status(b, "s", now: t0 + 5), .working)
        XCTAssertEqual(b.rows(pending: [], now: t0 + 5).first?.tool, "Bash")
    }

    // MARK: 줄

    func testRowsSortedByUrgency() {
        var b = board([file("idle", "idle", name: "가"), file("busy", "busy", name: "나"), file("ask", "busy", name: "다"),
                       file("desk", "waiting", name: "라", waitingFor: "personOnly"), file("ok", "waiting", name: "마"),
                       file("done", "idle", name: "바"), file("stale", "waiting", updated: t0 - 3600, name: "사")])
        b.apply(hook("Stop", "done"), now: t0)
        let ids = b.rows(pending: [question("ask"), approval("ok")], now: t0 + 1).map(\.id)
        XCTAssertEqual(ids, ["ok", "ask", "desk", "busy", "done", "idle", "stale"])
    }

    /// 끝남끼리는 이름이 아니라 최근에 끝난 쪽이 앞.
    func testDoneRowsNewestFirst() {
        var b = board([file("old", "idle", name: "가"), file("new", "idle", name: "나")])
        b.apply(hook("Stop", "old"), now: t0)
        b.apply(hook("Stop", "new"), now: t0 + 10)
        XCTAssertEqual(b.rows(pending: [], now: t0 + 20).map(\.id), ["new", "old"])
    }

    func testTitleFallbacks() {
        let b = board([file("m", "idle", name: "파일 이름", host: "local_1"), file("n", "idle", name: "파일 이름"),
                       file("c", "idle", cwd: "/Users/x/Projects/achird notch"), file("e", "idle", name: " ", cwd: "/tmp/빈이름")],
                      meta: [DesktopSessionMeta(hostSessionId: "local_1", cliSessionId: "m", title: "데스크탑 제목")])
        let titles = Dictionary(uniqueKeysWithValues: b.rows(pending: [], now: t0).map { ($0.id, $0.title) })
        XCTAssertEqual(titles, ["m": "데스크탑 제목", "n": "파일 이름", "c": "achird notch", "e": "빈이름"])
    }

    func testStepTextFromPlan() {
        var b = board([file("s", "busy")])
        let items: JSONValue = .array(["계획 읽기", "코드 지도 보기", "노치 화면 목업 보여 드리기", "구현", "시험"].enumerated().map { i, c in
            .object(["content": .string(c), "status": .string(i < 2 ? "completed" : i == 2 ? "in_progress" : "pending")])
        })
        b.apply(.toolCall(sessionId: "s", tool: "mcp__ccd_turn__update_plan", agentId: nil, planInput: .object(["items": items])), now: t0)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.stepText, "3 / 5 단계 · 노치 화면 목업 보여 드리기")

        // 다음 호출은 advance 만 싣고 온다.
        b.apply(.toolCall(sessionId: "s", tool: "mcp__ccd_turn__update_plan", agentId: nil, planInput: .object(["advance": .bool(true)])), now: t0)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.stepText, "4 / 5 단계 · 구현")
    }

    func testModPlanWinsOverTranscriptPlan() {
        var b = board([file("s", "busy")])
        b.apply(transcript: TranscriptSnapshot(inFlightTool: nil, plan: [PlanItem(content: "기록 단계", status: "in_progress")],
                                               contextTokens: nil, model: nil), sessionId: "s")
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.stepText, "1 / 1 단계 · 기록 단계")

        let items: JSONValue = .array([.object(["content": .string("mod 단계"), "status": .string("in_progress")]),
                                       .object(["content": .string("다음"), "status": .string("pending")])])
        b.apply(.toolCall(sessionId: "s", tool: "mcp__ccd_turn__update_plan", agentId: nil, planInput: .object(["items": items])), now: t0)
        b.apply(transcript: TranscriptSnapshot(inFlightTool: nil, plan: [PlanItem(content: "기록 단계", status: "in_progress")],
                                               contextTokens: nil, model: nil), sessionId: "s")
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.stepText, "1 / 2 단계 · mod 단계")
    }

    func testTranscriptEmptyValuesDoNotOverwrite() {
        var b = board([file("s", "busy")])
        b.apply(.measure(sessionId: "s", context: ContextFill(tokens: nil, window: 200_000, percent: nil), limits: []), now: t0)
        b.apply(transcript: TranscriptSnapshot(inFlightTool: "Bash", plan: [PlanItem(content: "하나", status: "in_progress")],
                                               contextTokens: 50_000, model: "m"), sessionId: "s")
        b.apply(transcript: TranscriptSnapshot(inFlightTool: "Read", plan: [], contextTokens: nil, model: nil), sessionId: "s")
        let row = b.rows(pending: [], now: t0).first
        XCTAssertEqual(row?.stepText, "1 / 1 단계 · 하나")
        XCTAssertEqual(row?.context, ContextFill(tokens: 50_000, window: 200_000, percent: nil))
        XCTAssertEqual(row?.tool, "Read")
    }

    func testTranscriptOnlyTokensUntilMeasure() {
        var b = board([file("s", "busy")])
        b.apply(transcript: TranscriptSnapshot(inFlightTool: nil, plan: [], contextTokens: 50_000, model: nil), sessionId: "s")
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.context, ContextFill(tokens: 50_000, window: nil, percent: nil))

        let fill = ContextFill(tokens: 120_000, window: 200_000, percent: 60)
        b.apply(.measure(sessionId: "s", context: fill, limits: []), now: t0)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.context, fill)
    }

    func testTranscriptToolOnlyWhileBusy() {
        var b = board([file("s", "idle")])
        b.apply(transcript: TranscriptSnapshot(inFlightTool: "Bash", plan: [], contextTokens: nil, model: nil), sessionId: "s")
        XCTAssertNil(b.rows(pending: [], now: t0).first?.tool)
        b.apply(files: [file("s", "busy")], meta: [])
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.tool, "Bash")
        b.apply(.toolCall(sessionId: "s", tool: "Edit", agentId: nil, planInput: nil), now: t0)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.tool, "Edit")
    }

    func testSubagentTurnIgnored() {
        var b = board([file("s", "busy")])
        b.apply(.toolCall(sessionId: "s", tool: "Bash", agentId: nil, planInput: nil), now: t0)
        b.apply(.toolCall(sessionId: "s", tool: "Grep", agentId: "sub1", planInput: nil), now: t0 + 1)
        XCTAssertEqual(b.rows(pending: [], now: t0 + 2).first?.tool, "Bash")
    }

    func testSubagentsAreCountedWithWhatTheyDo() {
        func text(_ b: SessionBoard, _ at: TimeInterval) -> String? { b.rows(pending: [], now: t0 + at).first?.agentText }
        var b = board([file("s", "busy")])
        XCTAssertNil(text(b, 0))
        b.apply(hook("PreToolUse", "s", agent: "a", tool: "Bash"), now: t0)
        b.apply(.toolCall(sessionId: "s", tool: "Bash", agentId: "a", planInput: nil), now: t0)
        b.apply(hook("PreToolUse", "s", agent: "b", tool: "Grep"), now: t0 + 1)
        b.apply(hook("PostToolUse", "s", agent: "b", tool: "Grep"), now: t0 + 2)
        XCTAssertEqual(text(b, 3), "하위 작업 2 · 파일 읽기, 명령 실행")
        // 도구를 끝내고 조용한 쪽은 빠지고, 도구가 도는 쪽은 더 기다린다.
        XCTAssertEqual(text(b, 2 + SessionBoard.agentQuietAfter), "하위 작업 1 · 명령 실행")
        XCTAssertNil(text(b, SessionBoard.agentToolLimit))
        b.apply(hook("PreToolUse", "s", agent: "c", tool: "mcp__x__do_it"), now: t0 + 10)
        XCTAssertEqual(text(b, 1 + SessionBoard.agentQuietAfter + 5), "하위 작업 2 · do_it, 명령 실행")
        // 메인이 멈췄어도 뒤에서 도는 작업이 있으면 남긴다.
        var stop = hook("Stop", "s")
        stop.runningAgentTasks = 1
        b.apply(stop, now: t0 + 11)
        XCTAssertNotNil(text(b, 12))
        b.apply(hook("Stop", "s"), now: t0 + 13)
        XCTAssertNil(text(b, 14))
    }

    func testSubagentStopRemovesOnlyThatAgentAtOnce() {
        func text(_ b: SessionBoard, _ at: TimeInterval) -> String? { b.rows(pending: [], now: t0 + at).first?.agentText }
        var b = board([file("s", "busy")])
        b.apply(hook("PreToolUse", "s", agent: "a", tool: "Bash"), now: t0)
        b.apply(hook("PostToolUse", "s", agent: "b", tool: "Grep"), now: t0)
        b.apply(hook("SubagentStop", "s", agent: "b"), now: t0 + 1)
        XCTAssertEqual(text(b, 2), "하위 작업 1 · 명령 실행")
        b.apply(hook("SubagentStop", "s", agent: "internal"), now: t0 + 2)
        XCTAssertEqual(text(b, 3), "하위 작업 1 · 명령 실행", "세지 않던 내부 에이전트의 끝")
        b.apply(hook("SubagentStop", "s", agent: "a"), now: t0 + 4)
        XCTAssertNil(text(b, 5))
        XCTAssertEqual(status(b, "s", now: t0 + 5), .working)
    }

    func testInterruptedTurnDropsSubagentsAndApprovalKeepsThem() {
        func text(_ b: SessionBoard, _ at: TimeInterval) -> String? { b.rows(pending: [], now: t0 + at).first?.agentText }
        var b = board([file("s", "busy")])
        b.apply(.turnStart(sessionId: "s"), now: t0)
        b.apply(hook("PreToolUse", "s", agent: "a", tool: "Bash"), now: t0 + 1)
        b.apply(hook("PermissionRequest", "s", agent: "a", tool: "Bash"), now: t0 + 2)
        XCTAssertNotNil(text(b, 2 + SessionBoard.agentQuietAfter + 1), "승인받은 긴 명령은 아직 돈다")
        var stopped = b
        stopped.apply(.turnComplete(sessionId: "s", reason: "interrupted", durationMs: 0), now: t0 + 3)
        XCTAssertNil(text(stopped, 4))
        b.apply(hook("UserPromptSubmit", "s"), now: t0 + 5)
        XCTAssertNil(text(b, 6), "Esc 로 끊긴 지난 턴의 작업")
    }

    func testFinishedTurnShowsItsAnswerUntilTheNextTurn() throws {
        func row(_ b: SessionBoard, _ at: TimeInterval) -> SessionRow? { b.rows(pending: [], now: t0 + at).first }
        var b = board([file("s", "idle")])
        b.apply(hook("UserPromptSubmit", "s"), now: t0)
        let answer = "## 결과\n\n- **시험** 12건을 모두 통과했습니다.\n"
        let body = try JSONSerialization.data(withJSONObject: ["hook_event_name": "Stop", "session_id": "s", "last_assistant_message": answer])
        b.apply(try XCTUnwrap(HookEvent.parse(body)), now: t0 + 10)
        XCTAssertEqual(row(b, 11)?.answer, answer)
        XCTAssertEqual(row(b, 11)?.answerPreview, "시험 12건을 모두 통과했습니다.", "제목보다 본문이 먼저다")
        XCTAssertEqual(ClaudeAnswer.preview("# 끝"), "끝")
        XCTAssertEqual(row(b, 11 + SessionBoard.doneFor)?.answer, answer, "쉬는 중으로 바뀌어도 읽을 수 있다")
        b.apply(try XCTUnwrap(HookEvent.parse(body)), now: t0 + 12)
        XCTAssertEqual(row(b, 13)?.answeredAt, t0 + 10, "겹쳐 온 Stop 은 처음 시각을 지킨다")
        XCTAssertEqual(row(b, 13)?.answerAnchor, "12건을 모두 통과했습니다.")
        b.apply(hook("UserPromptSubmit", "s"), now: t0 + 20)
        XCTAssertNil(row(b, 21)?.answer)
        XCTAssertNil(row(b, 21)?.answeredAt)
        XCTAssertNil(row(b, 21)?.answerAnchor)
    }

    func testAnswerPreviewAndBody() {
        XCTAssertEqual(ClaudeAnswer.preview("```swift\nlet a = 1\n```\n---\n| a | b |\n1. **설치**까지 `끝`났습니다."), "1. 설치까지 끝났습니다.")
        XCTAssertNil(ClaudeAnswer.preview("```\ncode\n```"))
        let body = ClaudeAnswer.body("# 제목\n* 하나 [링크](https://example.com)\n```\n**그대로**\n```")
        XCTAssertEqual(String(body.characters), "제목\n• 하나 링크\n**그대로**")
        XCTAssertFalse(body.runs.contains { $0.link != nil })
    }

    func testHostSessionIdFromModStart() {
        var b = board([file("s", "idle")])
        b.apply(.start(sessionId: "s", hostSessionId: "local_9", cwd: "/x", model: "m"), now: t0)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.hostSessionId, "local_9")
    }

    // MARK: mod 측정·한도

    func testModMeasureSetsContextAndLimits() {
        var b = board([file("s", "busy")])
        let fill = ContextFill(tokens: 120_000, window: 200_000, percent: 60)
        let reset = t0 + 3600
        b.apply(.measure(sessionId: "s", context: fill,
                         limits: [RateLimit(kind: "five_hour", percentUsed: 42.5, resetsAt: reset), RateLimit(kind: "seven_day", percentUsed: 81, resetsAt: nil)]),
                now: t0)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.context, fill)
        XCTAssertEqual(b.limits(now: t0).map(\.percent), [42.5, 81])
        XCTAssertEqual(b.limits(now: t0).first?.resetsAt, reset)

        // 한도가 빈 measure(구독 밖·첫 측정 전)는 아는 값을 지우지 않는다.
        b.apply(.measure(sessionId: "other", context: nil, limits: []), now: t0 + 5)
        XCTAssertEqual(b.limits(now: t0 + 5).count, 2)
        XCTAssertEqual(b.rows(pending: [], now: t0).first?.context, fill)
    }

    func testLimitsLabelsAndStale() {
        var b = SessionBoard()
        XCTAssertEqual(b.limits(now: t0), [])
        b.apply(.measure(sessionId: "s", context: nil, limits: [RateLimit(kind: "seven_day", percentUsed: 10, resetsAt: nil),
                                                                RateLimit(kind: "spend_limit", percentUsed: 5, resetsAt: nil),
                                                                RateLimit(kind: "five_hour", percentUsed: 20, resetsAt: nil)]), now: t0)
        XCTAssertEqual(b.limits(now: t0 + 600), [
            LimitRow(kind: "five_hour", label: "5시간", percent: 20, resetsAt: nil, isStale: false),
            LimitRow(kind: "seven_day", label: "주간", percent: 10, resetsAt: nil, isStale: false),
        ])
        XCTAssertEqual(b.limits(now: t0 + 601).map(\.isStale), [true, true])
    }

    func testLimitForecast() {
        func row(_ percent: Double, resetIn: TimeInterval?, kind: String = "five_hour", stale: Bool = false) -> LimitRow {
            LimitRow(kind: kind, label: "5시간", percent: percent, resetsAt: resetIn.map { t0 + $0 }, isStale: stale)
        }
        // 2시간 동안 50% → 4시간째에 끝난다(초기화 1시간 전).
        XCTAssertEqual(row(50, resetIn: 3 * 3600).runsOutAt(now: t0), t0 + 2 * 3600)
        XCTAssertNil(row(40, resetIn: 3 * 3600).runsOutAt(now: t0), "딱 초기화 때 끝나면 경고하지 않는다")
        XCTAssertNil(row(20, resetIn: 4.8 * 3600).runsOutAt(now: t0), "창 초반")
        XCTAssertNil(row(50, resetIn: 3 * 3600, stale: true).runsOutAt(now: t0))
        XCTAssertNil(row(0, resetIn: 3600).runsOutAt(now: t0))
        XCTAssertNil(row(100, resetIn: 3600).runsOutAt(now: t0))
        XCTAssertNil(row(50, resetIn: nil).runsOutAt(now: t0))
        XCTAssertNil(row(90, resetIn: -10).runsOutAt(now: t0), "이미 초기화된 창")
        XCTAssertEqual(row(50, resetIn: 5 * 86_400, kind: "seven_day").runsOutAt(now: t0), t0 + 2 * 86_400)

        XCTAssertNil(SessionBoard.limitAboutToRunOut([row(50, resetIn: 3 * 3600)], now: t0))
        XCTAssertEqual(SessionBoard.limitAboutToRunOut([row(80, resetIn: 2 * 3600)], now: t0), "5시간")
    }

    // MARK: 거품

    func testBubbleTooltip() {
        let b = board([file("w1", "busy"), file("w2", "busy"), file("a", "waiting"), file("i", "idle")])
        let bubble = b.bubble(pending: [approval("a")], now: t0)
        XCTAssertEqual(bubble, BubbleSummary(count: 3, urgent: .approval, tooltip: "Claude Code 작업 2 · 승인 1"))
    }

    func testBubbleTooltipAllParts() {
        let b = board([file("w", "busy"), file("a", "waiting"), file("q", "busy"), file("d1", "waiting"), file("d2", "waiting")])
        XCTAssertEqual(b.bubble(pending: [approval("a"), question("q")], now: t0)?.tooltip, "Claude Code 작업 1 · 승인 1 · 질문 1 · 데스크탑 2")
    }

    func testBubbleTooltipWithoutWorking() {
        let b = board([file("q", "busy"), file("d", "waiting")])
        XCTAssertEqual(b.bubble(pending: [question("q")], now: t0), BubbleSummary(count: 2, urgent: .question, tooltip: "Claude Code 질문 1 · 데스크탑 1"))
        XCTAssertEqual(board([file("d", "waiting", waitingFor: "x")]).bubble(pending: [], now: t0)?.tooltip, "Claude Code 데스크탑 1")
    }

    func testNoBubbleWhenAllIdle() {
        var b = board([file("i", "idle"), file("done", "idle"), file("stale", "waiting", updated: t0 - 3600)])
        b.apply(hook("Stop", "done"), now: t0)
        XCTAssertNil(b.bubble(pending: [], now: t0 + 1))
        XCTAssertNil(SessionBoard().bubble(pending: [], now: t0))
    }

    // MARK: mod 본문

    func testModEventParse() throws {
        let measure = body(#"""
        {"sessionId":"s1","context":{"tokens":120000,"window":200000,"percent":60},
         "rateLimits":[{"kind":"five_hour","percentUsed":42.5,"resetsAt":"2026-11-07T10:00:00.000Z"},
                       {"kind":"seven_day","percentUsed":81,"resetsAt":"2026-11-10T00:00:00Z"},
                       {"kind":"bad"}]}
        """#)
        XCTAssertEqual(ModEvent.parse(event: "session.measure", body: measure), .measure(
            sessionId: "s1",
            context: ContextFill(tokens: 120_000, window: 200_000, percent: 60),
            limits: [RateLimit(kind: "five_hour", percentUsed: 42.5, resetsAt: Date(timeIntervalSince1970: 1_794_045_600)),
                     RateLimit(kind: "seven_day", percentUsed: 81, resetsAt: Date(timeIntervalSince1970: 1_794_268_800))]))

        XCTAssertEqual(ModEvent.parse(event: "session.measure", body: body(#"{"sessionId":"s1","context":{"window":200000},"rateLimits":[]}"#)),
                       .measure(sessionId: "s1", context: ContextFill(tokens: nil, window: 200_000, percent: nil), limits: []))
        XCTAssertEqual(ModEvent.parse(event: "session.start", body: body(#"{"sessionId":"s1","hostSessionId":"local_1","cwd":"/x","model":"m"}"#)),
                       .start(sessionId: "s1", hostSessionId: "local_1", cwd: "/x", model: "m"))
        XCTAssertEqual(ModEvent.parse(event: "tool.call", body: body(#"{"sessionId":"s1","tool":"mcp__ccd_turn__update_plan","plan":{"advance":true}}"#)),
                       .toolCall(sessionId: "s1", tool: "mcp__ccd_turn__update_plan", agentId: nil, planInput: .object(["advance": .bool(true)])))
        XCTAssertEqual(ModEvent.parse(event: "tool.call", body: body(#"{"sessionId":"s1","tool":"Bash","agentId":"a1"}"#)),
                       .toolCall(sessionId: "s1", tool: "Bash", agentId: "a1", planInput: nil))
        XCTAssertEqual(ModEvent.parse(event: "turn.start", body: body(#"{"sessionId":"s1"}"#)), .turnStart(sessionId: "s1"))
        XCTAssertEqual(ModEvent.parse(event: "turn.complete", body: body(#"{"sessionId":"s1","reason":"answer","durationMs":1234}"#)),
                       .turnComplete(sessionId: "s1", reason: "answer", durationMs: 1234))
    }

    func testModEventParseRejectsBadInput() {
        XCTAssertNil(ModEvent.parse(event: "session.end", body: body(#"{"sessionId":"s1"}"#)))
        XCTAssertNil(ModEvent.parse(event: "turn.start", body: body(#"{"sessionId":""}"#)))
        XCTAssertNil(ModEvent.parse(event: "turn.start", body: body("[1]")))
        XCTAssertNil(ModEvent.parse(event: "turn.start", body: body("not json")))
        XCTAssertNil(ModEvent.parse(event: "tool.call", body: body(#"{"sessionId":"s1"}"#)))
        XCTAssertNil(ModEvent.parse(event: "session.start", body: body(#"{"sessionId":"s1"}"#)))
        XCTAssertNil(ModEvent.parse(event: "turn.complete", body: body(#"{"sessionId":"s1","durationMs":5}"#)))
    }

    func testLimitPastItsResetIsStale() {
        var b = SessionBoard()
        b.apply(.measure(sessionId: "s", context: nil, limits: [RateLimit(kind: "five_hour", percentUsed: 95, resetsAt: t0 + 60)]), now: t0)
        XCTAssertEqual(b.limits(now: t0 + 59).map(\.isStale), [false])
        XCTAssertEqual(b.limits(now: t0 + 60).map(\.isStale), [true])
    }
}
