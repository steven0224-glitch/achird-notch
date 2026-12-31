import XCTest
@testable import AchirdCore

// 이벤트는 필드 구성만 따라 지어낸 예시다. 시각은 인자로만 넘긴다.
private let t0 = Date(timeIntervalSince1970: 1_000_000)
private let session = "s-demo-1"

private func event(
    _ name: String, session: String = session, agent: String? = nil, tool: String? = nil, input: String? = nil
) throws -> HookEvent {
    var fields = [#""hook_event_name":"\#(name)""#, #""session_id":"\#(session)""#]
    if let agent { fields.append(#""agent_id":"\#(agent)""#) }
    if let tool { fields.append(#""tool_name":"\#(tool)""#) }
    if let input { fields.append(#""tool_input":\#(input)"#) }
    return try XCTUnwrap(HookEvent.parse(Data(("{" + fields.joined(separator: ",") + "}").utf8)))
}

private func bash(_ command: String = "ls -l", agent: String? = nil, name: String = "PermissionRequest") throws -> HookEvent {
    try event(name, agent: agent, tool: "Bash", input: #"{"command":"\#(command)"}"#)
}

private let questionInput = #"{"questions":[{"question":"어느 곡선으로 맞출까요?","header":"곡선","multiSelect":false,"options":[{"label":"Langmuir","description":"a"},{"label":"Freundlich","description":"b"}]}]}"#

private func question(agent: String? = nil) throws -> HookEvent {
    try event("PermissionRequest", agent: agent, tool: "AskUserQuestion", input: questionInput)
}

private func decisionBehavior(_ body: Data) throws -> String? {
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let output = try XCTUnwrap(root["hookSpecificOutput"] as? [String: Any])
    return (output["decision"] as? [String: Any])?["behavior"] as? String
}

final class ClaudeRequestQueueTests: XCTestCase {
    func testEnqueueSetsDeadline() throws {
        var q = RequestQueue()
        let r = q.enqueue(try bash(), now: t0)
        XCTAssertEqual(r.receivedAt, t0)
        XCTAssertEqual(r.deadline, t0.addingTimeInterval(43_200 - 5))
        XCTAssertEqual(r.summary.kind, .approval)
        XCTAssertEqual(q.pending, [r])
        let short = q.enqueue(try bash("pwd"), now: t0, hookTimeout: 60)
        XCTAssertEqual(short.deadline, t0.addingTimeInterval(55))
    }

    func testMatchKeySeparatesAgentAndInput() throws {
        var q = RequestQueue()
        let main = q.enqueue(try bash(), now: t0)
        let again = q.enqueue(try bash(), now: t0)
        let sub = q.enqueue(try bash(agent: "a1"), now: t0)
        let other = q.enqueue(try bash("pwd"), now: t0)
        XCTAssertEqual(main.matchKey, again.matchKey)
        XCTAssertNotEqual(main.id, again.id)
        XCTAssertNotEqual(main.matchKey, sub.matchKey)
        XCTAssertNotEqual(main.matchKey, other.matchKey)
    }

    func testChooseAllowOnceReturnsAllowBody() throws {
        var q = RequestQueue()
        let r = q.enqueue(try bash(), now: t0)
        let res = q.choose(r.id, .allowOnce)
        XCTAssertEqual(res, .answered(id: r.id, body: HookResponse.allowOnce(), choice: .allowOnce))
        XCTAssertTrue(q.pending.isEmpty)
        XCTAssertNil(q.choose(r.id, .allowOnce), "이미 해결된 요청")
    }

    func testChooseDenyAndAllowForSession() throws {
        var q = RequestQueue()
        let a = q.enqueue(try bash(), now: t0)
        var suggested = try bash("pwd")
        let suggestion: JSONValue = .object(["type": .string("addRules"), "behavior": .string("allow"), "destination": .string("localSettings"),
                                             "rules": .array([.object(["toolName": .string("Bash"), "ruleContent": .string("pwd")])])])
        suggested.permissionSuggestions = [suggestion]
        let b = q.enqueue(suggested, now: t0)
        XCTAssertNil(q.choose(a.id, .allowForSession), "제안 없는 요청은 세션 허용을 고를 수 없다(데스크탑처럼)")
        XCTAssertEqual(q.choose(a.id, .deny)?.body, HookResponse.deny(message: HookResponse.notchDenyMessage))
        XCTAssertEqual(q.choose(b.id, .allowForSession)?.body, HookResponse.allowForSession(suggestions: [suggestion]))
    }

    func testChooseOnSummaryCardIsRejected() throws {
        var q = RequestQueue()
        let plan = q.enqueue(try event("PermissionRequest", tool: "ExitPlanMode", input: #"{"plan":"단계 1"}"#), now: t0)
        XCTAssertEqual(plan.summary.kind, .summary)
        for choice in [UserChoice.allowOnce, .allowForSession, .deny, .answer(["q": "a"])] {
            XCTAssertNil(q.choose(plan.id, choice))
        }
        // 내용이 빈 승인 도구도 요약 카드로 내려가므로 허용할 수 없다.
        let blank = q.enqueue(try event("PermissionRequest", tool: "Bash", input: #"{"command":"  "}"#), now: t0)
        XCTAssertEqual(blank.summary.kind, .summary)
        XCTAssertNil(q.choose(blank.id, .allowOnce))
        XCTAssertEqual(q.pending.map(\.id), [plan.id, blank.id])
    }

    func testChooseRejectsMismatchedKinds() throws {
        var q = RequestQueue()
        let approval = q.enqueue(try bash(), now: t0)
        let ask = q.enqueue(try question(), now: t0)
        XCTAssertNil(q.choose(approval.id, .answer(["x": "y"])))
        XCTAssertNil(q.choose(ask.id, .allowOnce))
        XCTAssertNil(q.choose(ask.id, .deny))
        XCTAssertNil(q.choose(UUID(), .allowOnce))
        XCTAssertEqual(q.pending.count, 2)
    }

    func testAnswerOnQuestionCard() throws {
        var q = RequestQueue()
        let e = try question()
        let r = q.enqueue(e, now: t0)
        XCTAssertEqual(r.summary.kind, .question)
        let answers = ["어느 곡선으로 맞출까요?": "Langmuir"]
        let res = q.choose(r.id, .answer(answers))
        XCTAssertEqual(res, .answered(id: r.id, body: HookResponse.answerQuestions(original: try XCTUnwrap(e.toolInput), answers: answers), choice: .answer(answers)))
        XCTAssertEqual(try decisionBehavior(try XCTUnwrap(res).body), "allow")
        XCTAssertTrue(q.pending.isEmpty)
    }

    func testMovedOnEventClosesMatchingRequestWithNoDecision() throws {
        var q = RequestQueue()
        let r = q.enqueue(try bash(), now: t0)
        let out = q.observe(try bash(name: "PostToolUse"))
        XCTAssertEqual(out, [.dropped(id: r.id, reason: .answeredElsewhere)])
        XCTAssertEqual(out.first?.body, HookResponse.noDecision)
        XCTAssertEqual(String(decoding: HookResponse.noDecision, as: UTF8.self), "{}")
        XCTAssertTrue(q.pending.isEmpty)
    }

    func testEveryMovedOnEventClosesAndOthersDoNot() throws {
        for name in ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionDenied"] {
            var q = RequestQueue()
            _ = q.enqueue(try bash(), now: t0)
            XCTAssertEqual(q.observe(try bash(name: name)).count, 1, name)
        }
        for name in ["Stop", "StopFailure", "UserPromptSubmit"] {
            var q = RequestQueue()
            _ = q.enqueue(try bash(), now: t0)
            XCTAssertEqual(q.observe(try event(name)).count, 1, name)
        }
        for name in ["Notification", "SessionStart", "PreCompact", "SubagentStop"] {
            var q = RequestQueue()
            _ = q.enqueue(try bash(), now: t0)
            XCTAssertTrue(q.observe(try event(name)).isEmpty, name)
            XCTAssertEqual(q.pending.count, 1)
        }
    }

    func testDifferentToolDoesNotClose() throws {
        var q = RequestQueue()
        _ = q.enqueue(try bash(), now: t0)
        XCTAssertTrue(q.observe(try event("PostToolUse", tool: "Read", input: #"{"file_path":"/tmp/a"}"#)).isEmpty)
        XCTAssertTrue(q.observe(try bash("rm -rf build", name: "PostToolUse")).isEmpty, "같은 도구라도 입력이 다르면 다른 호출")
        XCTAssertEqual(q.pending.count, 1)
    }

    func testInputComparisonIgnoresKeyOrder() throws {
        var q = RequestQueue()
        _ = q.enqueue(try event("PermissionRequest", tool: "Bash", input: #"{"command":"ls","description":"d"}"#), now: t0)
        let out = q.observe(try event("PostToolUse", tool: "Bash", input: #"{"description":"d","command":"ls"}"#))
        XCTAssertEqual(out.count, 1)
    }

    /// 입력 비교는 이벤트에 입력이 있을 때만: 입력 없는 요청은 입력 있는 이벤트로 닫히지 않고,
    /// 입력 없는 이벤트는 도구 이름만 맞으면 닫는다.
    func testMissingInputOnEitherSide() throws {
        var q = RequestQueue()
        let bare = q.enqueue(try event("PermissionRequest", tool: "Bash"), now: t0)
        XCTAssertTrue(q.observe(try bash(name: "PostToolUse")).isEmpty, "입력 없는 요청은 입력 있는 이벤트로 닫히지 않는다")
        XCTAssertEqual(q.pending.map(\.id), [bare.id])

        var p = RequestQueue()
        let r = p.enqueue(try bash(), now: t0)
        XCTAssertEqual(p.observe(try event("PostToolUse", tool: "Bash")), [.dropped(id: r.id, reason: .answeredElsewhere)])
        XCTAssertTrue(p.pending.isEmpty)
    }

    func testSameInputDifferentAgentsAreSeparate() throws {
        var q = RequestQueue()
        let main = q.enqueue(try bash(), now: t0)
        let sub = q.enqueue(try bash(agent: "a1"), now: t0)
        XCTAssertEqual(q.observe(try bash(agent: "a1", name: "PostToolUse")), [.dropped(id: sub.id, reason: .answeredElsewhere)])
        XCTAssertEqual(q.pending.map(\.id), [main.id])
        XCTAssertTrue(q.observe(try bash(agent: "a2", name: "PostToolUse")).isEmpty)
        XCTAssertEqual(q.observe(try bash(name: "PostToolUse")), [.dropped(id: main.id, reason: .answeredElsewhere)])
    }

    func testOtherSessionDoesNotClose() throws {
        var q = RequestQueue()
        _ = q.enqueue(try bash(), now: t0)
        XCTAssertTrue(q.observe(try event("Stop", session: "other")).isEmpty)
        XCTAssertTrue(q.observe(try event("SessionEnd", session: "other")).isEmpty)
    }

    func testPostCompactKeepsTheQuestionOpen() throws {
        var q = RequestQueue()
        _ = q.enqueue(try question(), now: t0)
        XCTAssertTrue(q.observe(try event("PostCompact")).isEmpty)
    }

    func testQuestionClosesOnAnyEventExceptNotification() throws {
        for name in ["Notification", "SessionStart", "PreCompact"] {
            var q = RequestQueue()
            _ = q.enqueue(try question(), now: t0)
            XCTAssertTrue(q.observe(try event(name)).isEmpty, name)
        }
        for name in ["PreToolUse", "PostToolUse", "Stop", "UserPromptSubmit", "SubagentStop"] {
            var q = RequestQueue()
            let r = q.enqueue(try question(), now: t0)
            // 도구·입력이 달라도 질문은 에이전트를 막고 있으므로 아무 활동이나 닫는다.
            let out = q.observe(try event(name, tool: "Read", input: #"{"file_path":"/tmp/a"}"#))
            XCTAssertEqual(out, [.dropped(id: r.id, reason: .answeredElsewhere)], name)
        }
        // 다른 에이전트의 활동은 이 질문을 닫지 않는다.
        var q = RequestQueue()
        _ = q.enqueue(try question(), now: t0)
        XCTAssertTrue(q.observe(try event("PostToolUse", agent: "a1", tool: "Read", input: "{}")).isEmpty)
    }

    func testSessionEndDropsAll() throws {
        var q = RequestQueue()
        let a = q.enqueue(try bash(), now: t0)
        let b = q.enqueue(try bash(agent: "a1"), now: t0)
        let c = q.enqueue(try question(), now: t0)
        let keep = q.enqueue(try event("PermissionRequest", session: "other", tool: "Bash", input: #"{"command":"ls"}"#), now: t0)
        let out = q.observe(try event("SessionEnd"))
        XCTAssertEqual(out, [a, b, c].map { .dropped(id: $0.id, reason: .sessionEnded) })
        XCTAssertTrue(out.allSatisfy { $0.body == HookResponse.noDecision })
        XCTAssertEqual(q.pending.map(\.id), [keep.id])
    }

    func testExpireDropsPastDeadline() throws {
        var q = RequestQueue()
        let early = q.enqueue(try bash(), now: t0)
        let late = q.enqueue(try bash("pwd"), now: t0.addingTimeInterval(100))
        XCTAssertTrue(q.expire(now: t0.addingTimeInterval(43_194)).isEmpty)
        XCTAssertEqual(q.expire(now: t0.addingTimeInterval(43_195)), [.dropped(id: early.id, reason: .timedOut)])
        XCTAssertEqual(q.pending.map(\.id), [late.id])
        XCTAssertEqual(q.expire(now: t0.addingTimeInterval(44_000)).first?.body, HookResponse.noDecision)
    }

    func testHookGoneDrops() throws {
        var q = RequestQueue()
        let a = q.enqueue(try bash(), now: t0)
        let b = q.enqueue(try bash("pwd"), now: t0)
        let res = q.hookGone(a.id)
        XCTAssertEqual(res, .dropped(id: a.id, reason: .hookGone))
        XCTAssertEqual(res?.body, HookResponse.noDecision)
        XCTAssertNil(q.hookGone(a.id))
        XCTAssertEqual(q.pending.map(\.id), [b.id])
    }

    func testOrderIsFirstInFirstOut() throws {
        var q = RequestQueue()
        let ids = try ["a", "b", "c"].map { q.enqueue(try bash($0), now: t0).id }
        XCTAssertEqual(q.pending.map(\.id), ids)
        _ = q.choose(ids[1], .allowOnce)
        XCTAssertEqual(q.pending.map(\.id), [ids[0], ids[2]])
        // 같은 입력의 요청 둘은 카드 둘이고, 한 이벤트가 둘 다 닫으면 도착 순서대로 돌려준다.
        var dup = RequestQueue()
        let first = dup.enqueue(try bash(), now: t0)
        let second = dup.enqueue(try bash(), now: t0)
        XCTAssertEqual(dup.observe(try event("Stop")).map(\.id), [first.id, second.id])
    }
}
