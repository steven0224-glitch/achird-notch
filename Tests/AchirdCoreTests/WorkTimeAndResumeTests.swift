@testable import AchirdCore
import XCTest

private let host = "local_demo"
private let start = Date(timeIntervalSince1970: 1_800_000_000)

private final class Clock: @unchecked Sendable { var now = start }

/// 작업 시간 표시, 한도 풀림 알림, 멈춘 세션 이어서 시키기(2026-12-29).
@MainActor
final class WorkTimeAndResumeTests: XCTestCase {
    private let clock = Clock()
    private var now: Date { get { clock.now } set { clock.now = newValue } }
    private var status = "busy"
    private lazy var center = ClaudeCenter(
        now: { [clock] in clock.now }, log: { _, _ in },
        fileSource: { [unowned self] in
            ([SessionFile(pid: 1, sessionId: "s", cwd: "/x", name: "작업", status: status, statusUpdatedAt: start - 60,
                          entrypoint: "claude-desktop", hostSessionId: host)], [])
        }, transcriptTail: { _ in nil })

    private func hook(_ name: String, tool: String? = nil, failure: String? = nil) {
        var e = HookEvent(name: name, sessionId: "s", agentId: nil, toolName: tool, toolUseId: nil, toolInput: nil,
                          permissionMode: nil, cwd: nil, notificationType: nil)
        e.failureKind = failure
        center.receiveHook(e) { _ in }
    }

    func testTextCountsFullMinutesOnly() {
        XCTAssertNil(WorkTime.text(59))
        XCTAssertEqual(WorkTime.text(60), "1분")
        XCTAssertEqual(WorkTime.text(119), "1분")
        XCTAssertEqual(WorkTime.text(3_900), "1시간 5분")
    }

    /// 승인을 기다린 시간도 이어서 세고, 끝나면 걸린 시간이 남고, 다음 작업은 처음부터 센다.
    func testWorkTimeRunsThroughApprovalAndStaysAfterDone() {
        center.refreshFiles()
        XCTAssertNil(center.rows.first?.workingSince, "앱을 켜기 전에 시작한 작업은 모른다")
        hook("UserPromptSubmit")
        XCTAssertEqual(center.rows.first?.workingSince, start)
        now += 120; hook("PermissionRequest", tool: "Bash")
        XCTAssertNil(center.rows.first?.workingSince, "기다리는 동안에는 대기 시간이 보인다")
        now += 60; hook("PostToolUse", tool: "Bash")
        XCTAssertEqual(center.rows.first?.workingSince, start)
        now += 420; status = "idle"; hook("Stop"); center.refreshFiles()
        XCTAssertEqual(center.rows.first?.took, 600, "끝남 유예 동안에도 멈춘 때까지만 센다")
        now += 4; center.tick(); center.tick()
        XCTAssertEqual(center.rows.first?.took, 600)
        now += 30; status = "busy"; hook("UserPromptSubmit")
        XCTAssertEqual(center.rows.first?.workingSince, now)
        XCTAssertNil(center.rows.first?.took)
    }

    func testLimitResetIsToldOnceAfterNinetyPercent() {
        var seen: [String] = []
        center.onLimitReset = { seen.append($0) }
        center.onLimitNear = { seen.append("\($0.label) \(Int($0.percent))") }
        func measure(_ percent: Double, resets: Date) {
            center.receiveMod(.measure(sessionId: "s", context: nil, limits: [RateLimit(kind: "five_hour", percentUsed: percent, resetsAt: resets)]))
        }
        let reset = start + 600, next = reset + 5 * 3600
        measure(50, resets: reset); measure(95, resets: reset); measure(89, resets: reset)
        XCTAssertEqual(seen, ["5시간 95"], "같은 창에서 조금 내려온 것은 초기화가 아니다")
        now = reset + 1; center.tick(); center.tick()
        XCTAssertEqual(seen, ["5시간 95", "5시간"], "새 측정이 없어도 초기화 시각이 지나면 한 번 알린다")
        measure(96, resets: reset)
        XCTAssertEqual(seen.count, 2, "지난 창의 늦은 값으로 다시 울리지 않는다")
        measure(3, resets: next); measure(91, resets: next)
        XCTAssertEqual(seen, ["5시간 95", "5시간", "5시간 91"])
    }

    func testUntroubledLimitResetIsSilent() {
        center.onLimitReset = { _ in XCTFail("90%를 넘지 않은 한도는 알리지 않는다") }
        center.receiveMod(.measure(sessionId: "s", context: nil, limits: [RateLimit(kind: "five_hour", percentUsed: 60, resetsAt: start + 60)]))
        now += 120; center.tick()
    }

    /// 한도로 멈춘 세션은 한도가 풀린 뒤에만, 로그인·결제 문제는 아예 이어서 시키지 않는다.
    func testOnlyRetryableStopsCanResume() {
        center.refreshFiles()
        for (kind, expected) in [("server_error", true), ("unknown", true), ("max_output_tokens", true),
                                 ("authentication_failed", false), ("billing_error", false), ("invalid_request", false)] {
            hook("UserPromptSubmit"); hook("StopFailure", failure: kind)
            XCTAssertEqual(center.rows.first?.canResume, expected, kind)
        }
        center.receiveMod(.measure(sessionId: "s", context: nil, limits: [RateLimit(kind: "five_hour", percentUsed: 100, resetsAt: start + 600)]))
        hook("UserPromptSubmit"); hook("StopFailure", failure: "rate_limit")
        XCTAssertEqual(center.rows.first?.canResume, false)
        now += 601; center.tick()
        XCTAssertEqual(center.rows.first?.canResume, true)
        hook("UserPromptSubmit")
        XCTAssertEqual(center.rows.first?.canResume, false)
    }

    func testStoppedSessionTakesResumeOnce() async throws {
        center.refreshFiles()
        hook("UserPromptSubmit"); hook("StopFailure", failure: "server_error")
        let row = try XCTUnwrap(center.rows.first)
        let delivery = ClaudeReplyDelivery(currentRows: { [center] in center.rows })
        _ = delivery.poll(sessionID: "s", hostID: host, turnKey: "t1")
        let task = Task { try await delivery.send(row, text: ClaudeReplyDelivery.resumeText) }
        await Task.yield()
        let command = try JSONDecoder().decode([String: String].self, from: delivery.poll(sessionID: "s", hostID: host, turnKey: "t1"))
        XCTAssertEqual(command["text"], ClaudeReplyDelivery.resumeText)
        XCTAssertEqual(command["question"], "achird:stopped", "mod 의 STOPPED 와 같은 값")
        delivery.ack(sessionID: "s", hostID: host, turnKey: "t1", requestID: try XCTUnwrap(command["requestId"]), result: "accepted")
        try await task.value
        do { try await delivery.send(row, text: ClaudeReplyDelivery.resumeText); XCTFail("두 번 보내면 안 된다") } catch {
            XCTAssertEqual(error as? ClaudeReplyError, .alreadySent)
        }
    }

    func testGeminiWorkTime() {
        let gemini = GeminiCenter(now: { [clock] in clock.now })
        func send(_ name: String) {
            gemini.receiveHook(GeminiHookEvent(name: name, conversationId: "g"), requestId: UUID()) { _ in }
        }
        send("PreInvocation"); now += 200; send("PreInvocation")
        XCTAssertEqual(gemini.rows.first?.workingSince, start, "한 작업에 여러 번 와도 처음 시각을 지킨다")
        now += 100; send("Stop")
        XCTAssertEqual(gemini.rows.first?.took, 300)
        XCTAssertNil(gemini.rows.first?.workingSince)
    }
}
