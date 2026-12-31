import XCTest
@testable import AchirdCore

@MainActor final class ClaudeReplyDeliveryTests: XCTestCase {
    private let clock = Date(timeIntervalSince1970: 2000)
    private let host = "local_test-123"

    private func row(_ id: String = "session-a", at time: TimeInterval = 1, preview: String = "어느 그림을 쓸까요?") -> SessionRow {
        SessionRow(id: id, title: "겹치는 제목", status: .replyNeeded, waitingSince: clock + time,
                   questionPreview: preview, stepText: nil, tool: nil, context: nil, hostSessionId: host)
    }

    private func send(_ delivery: ClaudeReplyDelivery, _ row: SessionRow, _ text: String = "그림 2로 해줘") -> Task<ClaudeReplyError?, Never> {
        Task {
            do { try await delivery.send(row, text: text); return nil }
            catch let error as ClaudeReplyError { return error }
            catch { XCTFail("unexpected error: \(error)"); return nil }
        }
    }

    private func claim(_ delivery: ClaudeReplyDelivery, _ session: String, _ key: String) async throws -> [String: String] {
        for _ in 0..<100 {
            await Task.yield()
            let data = delivery.poll(sessionID: session, hostID: host, turnKey: key)
            let command = try JSONDecoder().decode([String: String].self, from: data)
            if !command.isEmpty { return command }
        }
        throw FixtureError.noClaim
    }

    private enum FixtureError: Error { case noClaim }

    func testOnlyExactSessionTurnCanClaimOnceAndAckCanFollowNextTurnStart() async throws {
        let a = row(), b = row("session-b")
        let delivery = ClaudeReplyDelivery(currentRows: { [a, b] })
        let key = "turn-a"
        let empty = Data("{}".utf8)
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: host, turnKey: key), empty)
        let submission = send(delivery, a)
        await Task.yield()
        XCTAssertEqual(delivery.poll(sessionID: b.id, hostID: host, turnKey: key), empty)
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: "local_wrong", turnKey: key), empty)
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: host, turnKey: "other-turn"), empty)
        let command = try await claim(delivery, a.id, key)
        XCTAssertEqual(command["text"], "그림 2로 해줘")
        XCTAssertEqual(command["turnKey"], key)
        XCTAssertEqual(command["question"], a.questionPreview)
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: host, turnKey: key), empty)
        let request = try XCTUnwrap(command["requestId"])
        delivery.ack(sessionID: a.id, hostID: "local_wrong", turnKey: key, requestID: request, result: "failed")
        delivery.ack(sessionID: a.id, hostID: host, turnKey: "other-turn", requestID: request, result: "failed")
        delivery.turnStarted(sessionID: a.id)
        delivery.ack(sessionID: a.id, hostID: host, turnKey: key, requestID: request, result: "accepted")
        let outcome = await submission.value
        XCTAssertNil(outcome)
        let repeatAttempt = await send(delivery, a).value
        XCTAssertEqual(repeatAttempt, .alreadySent)
    }

    func testPollSaysIdleOnlyWhenTheSessionHasNoWaitingQuestion() {
        let a = row()
        let delivery = ClaudeReplyDelivery(currentRows: { [a] })
        XCTAssertEqual(delivery.poll(sessionID: "session-none", hostID: host, turnKey: "one"), Data(#"{"idle":true}"#.utf8))
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: host, turnKey: "one"), Data("{}".utf8))
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: "local_wrong", turnKey: "one"), Data("{}".utf8))
    }

    func testPostClaimTimeoutCannotResendAfterResetButNewQuestionMaySend() async throws {
        let first = row(), next = row(at: 2, preview: "어느 표를 쓸까요?")
        var current = first
        let delivery = ClaudeReplyDelivery(currentRows: { [current] }, timeout: .milliseconds(100))
        _ = delivery.poll(sessionID: first.id, hostID: host, turnKey: "one")
        let task = send(delivery, first)
        _ = try await claim(delivery, first.id, "one")
        let lostAck = await task.value
        XCTAssertEqual(lostAck, .uncertain)
        delivery.reset()
        _ = delivery.poll(sessionID: first.id, hostID: host, turnKey: "one")
        let again = await send(delivery, first).value
        XCTAssertEqual(again, .uncertain)
        current = next
        _ = delivery.poll(sessionID: first.id, hostID: host, turnKey: "one")
        let stale = await send(delivery, first).value
        XCTAssertEqual(stale, .staleQuestion)
        let notRebound = await send(delivery, next).value
        XCTAssertEqual(notRebound, .unavailable)
        _ = delivery.poll(sessionID: next.id, hostID: host, turnKey: "two")
        let fresh = send(delivery, next)
        let retry = try await claim(delivery, next.id, "two")
        delivery.ack(sessionID: next.id, hostID: host, turnKey: "two", requestID: try XCTUnwrap(retry["requestId"]), result: "accepted")
        let accepted = await fresh.value
        XCTAssertNil(accepted)
    }

    func testPreclaimTimeoutAndKnownRefusalAllowRetry() async throws {
        let a = row()
        let delivery = ClaudeReplyDelivery(currentRows: { [a] }, timeout: .milliseconds(100))
        _ = delivery.poll(sessionID: a.id, hostID: host, turnKey: "one")
        let unclaimed = await send(delivery, a).value
        XCTAssertEqual(unclaimed, .unavailable)
        for result in ["failed", "accepted"] {
            let task = send(delivery, a)
            let command = try await claim(delivery, a.id, "one")
            delivery.ack(sessionID: a.id, hostID: host, turnKey: "one", requestID: try XCTUnwrap(command["requestId"]), result: result)
            let outcome = await task.value
            XCTAssertEqual(outcome, result == "failed" ? .failed : nil)
        }
    }

    func testInvalidOrStaleInputDoesNotQueue() async {
        let a = row()
        var time = clock
        let delivery = ClaudeReplyDelivery(currentRows: { [a] }, now: { time })
        _ = delivery.poll(sessionID: a.id, hostID: host, turnKey: "one")
        for invalid in ["/clear", "/plugin reload", "/Users/me/project", "  /tmp/a"] {
            let result = await send(delivery, a, invalid).value
            XCTAssertEqual(result, .leadingSlash)
        }
        for invalid in ["  !echo nope", "  ", "a\r\nb", String(repeating: "a", count: 1001)] {
            let result = await send(delivery, a, invalid).value
            XCTAssertEqual(result, .invalidText)
        }
        time += 9
        let offline = await send(delivery, a).value
        XCTAssertEqual(offline, .unavailable)
        delivery.turnStarted(sessionID: a.id)
        _ = delivery.poll(sessionID: a.id, hostID: host, turnKey: "one")
        let latePoll = await send(delivery, a).value
        XCTAssertEqual(latePoll, .unavailable)
    }

    func testUserQuotedPathAndPunctuationPassThroughVerbatim() async throws {
        let a = row()
        let delivery = ClaudeReplyDelivery(currentRows: { [a] })
        _ = delivery.poll(sessionID: a.id, hostID: host, turnKey: "one")
        for answer in ["경로는 /Users/me/project", "`/Users/me/project`", "!!", String(repeating: "👨‍👩‍👦", count: 700)] {
            let task = send(delivery, a, answer)
            let command = try await claim(delivery, a.id, "one")
            XCTAssertEqual(command["text"], answer)
            delivery.ack(sessionID: a.id, hostID: host, turnKey: "one", requestID: try XCTUnwrap(command["requestId"]), result: "failed")
            let outcome = await task.value
            XCTAssertEqual(outcome, .failed)
        }
    }

    func testDelayedFailedAckAfterTimeoutClearsUncertainAndAllowsRetry() async throws {
        let a = row()
        let delivery = ClaudeReplyDelivery(currentRows: { [a] }, timeout: .milliseconds(80))
        _ = delivery.poll(sessionID: a.id, hostID: host, turnKey: "one")
        let task = send(delivery, a)
        let command = try await claim(delivery, a.id, "one")
        let lost = await task.value
        XCTAssertEqual(lost, .uncertain)
        let blocked = await send(delivery, a).value
        XCTAssertEqual(blocked, .uncertain)
        // 타임아웃 뒤 mod 가 failed ack 를 보내면 같은 질문에 다시 답장할 수 있어야 한다.
        delivery.ack(sessionID: a.id, hostID: host, turnKey: "one",
                     requestID: try XCTUnwrap(command["requestId"]), result: "failed")
        let retryTask = send(delivery, a, "다시 보냄")
        let retryCommand = try await claim(delivery, a.id, "one")
        delivery.ack(sessionID: a.id, hostID: host, turnKey: "one",
                     requestID: try XCTUnwrap(retryCommand["requestId"]), result: "accepted")
        let retryResult = await retryTask.value
        XCTAssertNil(retryResult)
    }

    // MARK: 이어서 시키기

    private func finished(_ id: String = "session-a", at time: TimeInterval = 1, idle: Bool = false,
                          anchor: String? = "시험 1,132건이 모두 통과했습니다") -> SessionRow {
        var row = SessionRow(id: id, title: "끝난 세션", status: idle ? .idle(stale: false) : .done(at: clock + time), waitingSince: nil,
                             questionPreview: nil, stepText: nil, tool: nil, context: nil, hostSessionId: host)
        row.answer = "답"
        row.answeredAt = clock + time
        row.answerAnchor = anchor
        return row
    }

    func testFinishedSessionTakesNextTaskAndStaysIdleUntilRead() async throws {
        let a = finished()
        let delivery = ClaudeReplyDelivery(currentRows: { [a] })
        let idle = Data(#"{"idle":true}"#.utf8)
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: host, turnKey: "one"), idle, "읽지 않는 끝난 세션은 폴링을 늦춘다")
        delivery.setReading(a.id)
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: host, turnKey: "one"), Data("{}".utf8))
        delivery.setReading(nil)
        XCTAssertEqual(delivery.poll(sessionID: a.id, hostID: host, turnKey: "one"), idle)

        let task = send(delivery, a, "이제 커밋해줘")
        await Task.yield()
        let data = delivery.poll(sessionID: a.id, hostID: host, turnKey: "one")
        let command = try JSONDecoder().decode([String: String].self, from: data)
        XCTAssertEqual(command["text"], "이제 커밋해줘")
        XCTAssertEqual(command["question"], a.answerAnchor)
        delivery.turnStarted(sessionID: a.id)
        delivery.ack(sessionID: a.id, hostID: host, turnKey: "one", requestID: try XCTUnwrap(command["requestId"]), result: "accepted")
        let outcome = await task.value
        XCTAssertNil(outcome)
        let again = await send(delivery, a, "이제 커밋해줘").value
        XCTAssertEqual(again, .alreadySent, "같은 턴에 두 번 시키지 않는다")
    }

    /// "끝남"이 "쉬는 중"으로 바뀌어도 같은 답이면 이어서 시킬 수 있다. 다음 턴이 시작되면 안 된다.
    func testFollowUpSurvivesIdleButNotTheNextTurn() async throws {
        var current = finished()
        let opened = current
        let delivery = ClaudeReplyDelivery(currentRows: { [current] }, followUpTimeout: .milliseconds(80))
        _ = delivery.poll(sessionID: opened.id, hostID: host, turnKey: "one")
        current = finished(idle: true)
        let unclaimed = await send(delivery, opened).value
        XCTAssertEqual(unclaimed, .unavailable, "가져가지 않은 채 시간이 지나면 다시 시도할 수 있다")
        delivery.turnStarted(sessionID: opened.id)
        let started = await send(delivery, opened).value
        XCTAssertEqual(started, .unavailable)
        current = finished(at: 5)
        let stale = await send(delivery, opened).value
        XCTAssertEqual(stale, .staleQuestion)
    }

    func testWorkingOrUnanchoredSessionTakesNothing() async {
        let working = SessionRow(id: "session-a", title: "일하는 세션", status: .working, waitingSince: nil, questionPreview: nil,
                                 stepText: nil, tool: nil, context: nil, hostSessionId: host)
        for row in [working, finished(anchor: nil)] {
            let delivery = ClaudeReplyDelivery(currentRows: { [row] })
            XCTAssertEqual(delivery.poll(sessionID: row.id, hostID: host, turnKey: "one"), Data(#"{"idle":true}"#.utf8))
            let result = await send(delivery, row).value
            XCTAssertEqual(result, .staleQuestion)
        }
    }

    /// 질문을 숨기면 같은 턴의 답이 끝난 답이 된다. mod 의 턴 키는 그대로다.
    func testHiddenQuestionBecomesFollowUpInTheSameTurn() async throws {
        var current = row()
        let delivery = ClaudeReplyDelivery(currentRows: { [current] })
        _ = delivery.poll(sessionID: current.id, hostID: host, turnKey: "one")
        current = finished()
        _ = delivery.poll(sessionID: current.id, hostID: host, turnKey: "one")
        let task = send(delivery, current, "다음 그림도 그려줘")
        let command = try await claim(delivery, current.id, "one")
        XCTAssertEqual(command["text"], "다음 그림도 그려줘")
        delivery.ack(sessionID: current.id, hostID: host, turnKey: "one", requestID: try XCTUnwrap(command["requestId"]), result: "accepted")
        let outcome = await task.value
        XCTAssertNil(outcome)
    }

    /// 숨긴 질문을 되돌리면 같은 턴에서 다시 답할 수 있다.
    func testUndoingHiddenQuestionReconnectsTheReply() async throws {
        let question = row()
        var current = question
        let delivery = ClaudeReplyDelivery(currentRows: { [current] })
        for shown in [question, finished(), question] {
            current = shown
            _ = delivery.poll(sessionID: current.id, hostID: host, turnKey: "one")
        }
        let task = send(delivery, current)
        let command = try await claim(delivery, current.id, "one")
        XCTAssertEqual(command["question"], question.questionPreview)
        delivery.ack(sessionID: current.id, hostID: host, turnKey: "one", requestID: try XCTUnwrap(command["requestId"]), result: "accepted")
        let outcome = await task.value
        XCTAssertNil(outcome)
        // 이미 답한 턴의 질문을 숨기면 더 줄 것이 없다. mod 는 폴링을 늦춘다.
        current = finished()
        XCTAssertEqual(delivery.poll(sessionID: current.id, hostID: host, turnKey: "one"), Data(#"{"idle":true}"#.utf8))
    }

    /// 앱이 보낸 조각은 mod(`plainText`·`containsQuestion`)가 자기 답에서 찾을 수 있어야 한다.
    func testAnchorIsFoundByTheModsNormalisation() throws {
        func plainText(_ text: String) -> String {
            text.precomposedStringWithCanonicalMapping
                .replacingOccurrences(of: #"(\*\*|__|`+)([\s\S]+?)\1"#, with: "$2", options: .regularExpression)
                .replacingOccurrences(of: #"^[*_]+|[*_]+$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        let answers = [
            "고쳤습니다.\n\n- **시험** 1,132건 통과\n- 남은 일: `swift build` 다시 돌리기",
            "끝.",
            "# 제목\n\n```swift\nlet a_b = 1 * 2\n```\n\n| 표 | 값 |\n|---|---|\n| __snake__ | *기울임* |",
            "**굵게만 있는 답입니다**",
            "마지막 줄이 탭과   여러 칸\t을 품는다…",
            "e\u{0301}와 한글 \u{1112}\u{1161}\u{11AB}글 조합형 글자",
            String(repeating: "아주 긴 답입니다. ", count: 4000) + "\n마지막 문장은 이것입니다",
        ]
        for answer in answers {
            let anchor = try XCTUnwrap(ClaudeAnswer.anchor(answer), answer.prefix(30).description)
            let tail = String(decoding: Array(answer.utf16.suffix(16384)), as: UTF16.self)
            let match = plainText(anchor).replacingOccurrences(of: "…$", with: "", options: .regularExpression)
            XCTAssertFalse(match.isEmpty)
            XCTAssertTrue(plainText(tail).contains(match), anchor)
        }
        XCTAssertNil(ClaudeAnswer.anchor("```\n---\n"))
    }
}
