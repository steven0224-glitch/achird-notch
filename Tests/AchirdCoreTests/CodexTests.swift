import XCTest
@testable import AchirdCore

@MainActor
final class CodexTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func line(_ type: String, _ payload: String, outer: String = "event_msg") -> String {
        #"{"timestamp":"2027-01-15T08:00:00.000Z","ordinal":1,"type":"\#(outer)","payload":{"type":"\#(type)",\#(payload)}}"#
    }

    private func tail(_ lines: [String]) -> CodexTail { CodexTail.parse(Data(lines.joined(separator: "\n").utf8)) }

    // MARK: 세션 기록

    func testTailReadsRunningTurnToolContextAndLimits() {
        let t = tail([
            #"{"broken"#, // 끝부분만 읽어 잘린 첫 줄
            line("task_started", #""turn_id":"a","started_at":1799999000"#),
            line("task_complete", #""turn_id":"a","started_at":1799999000,"completed_at":1799999500"#),
            line("task_started", #""turn_id":"b","started_at":1799999900"#),
            #"{"timestamp":"2027-01-15T08:00:00.000Z","ordinal":2,"type":"turn_context","payload":{"turn_id":"b","model":"gpt-x","approvals_reviewer":"user"}}"#,
            line("token_count", #""info":{"last_token_usage":{"total_tokens":50000},"model_context_window":200000},"rate_limits":{"limit_id":"codex","primary":{"used_percent":91.5,"window_minutes":10080,"resets_at":1800100000},"secondary":{"used_percent":12,"window_minutes":300,"resets_at":1800003600}}"#),
            line("function_call", #""name":"shell","arguments":"{}""#, outer: "response_item"),
        ])
        XCTAssertEqual(t.turn, .running(id: "b", since: Date(timeIntervalSince1970: 1_799_999_900)))
        XCTAssertEqual(t.tool, "shell")
        XCTAssertEqual(t.model, "gpt-x")
        XCTAssertEqual(t.reviewsItself, false)
        XCTAssertEqual(t.context, GeminiContextFill(usedTokens: 50_000, windowTokens: 200_000))
        XCTAssertEqual(t.limits?.map(\.kind), ["five_hour", "seven_day"], "짧은 창이 먼저")
        XCTAssertEqual(t.limits?.map(\.percentUsed), [12, 91.5])
        XCTAssertNotNil(t.limitsAt)
    }

    func testTailFinishedFailedAbortedAndOtherLimits() {
        let done = tail([line("task_started", #""turn_id":"a""#), line("task_complete", #""turn_id":"a","completed_at":1799999500,"error":null"#)])
        XCTAssertEqual(done.turn, .finished(id: "a", since: nil, at: Date(timeIntervalSince1970: 1_799_999_500), failed: false))
        let failed = tail([line("task_complete", #""turn_id":"a","completed_at":1799999500,"error":{"message":"x"}"#)])
        XCTAssertEqual(failed.turn, .finished(id: "a", since: nil, at: Date(timeIntervalSince1970: 1_799_999_500), failed: true))
        guard case .aborted("a", _) = tail([line("turn_aborted", #""turn_id":"a","reason":"interrupted""#)]).turn else { return XCTFail("멈춘 작업") }
        // 다른 모델 전용 한도는 요금제 한도로 보이지 않는다.
        XCTAssertNil(tail([line("token_count", #""rate_limits":{"limit_id":"other","primary":{"used_percent":5,"window_minutes":300}}"#)]).limits)
        XCTAssertEqual(tail([]), CodexTail())
        XCTAssertNil(tail([line("function_call", #""name":"shell""#, outer: "response_item"), line("function_call_output", #""output":"x""#, outer: "response_item")]).tool, "끝난 도구")
    }

    func testTurnsReportOnlyNewWork() {
        var turns = CodexTurns()
        func pass(_ turn: CodexTail.Turn?, tool: String? = nil, modified: TimeInterval, now: TimeInterval) -> [String] {
            var t = CodexTail()
            t.turn = turn
            t.tool = tool
            return turns.events([("s", "/w", t, t0 + modified)], now: t0 + now).map(\.event.name)
        }
        let done = CodexTail.Turn.finished(id: "a", since: t0 - 100, at: t0 - 50, failed: false)
        XCTAssertEqual(pass(done, modified: -50, now: 0), [], "앱을 켜기 전에 끝난 작업은 알리지 않는다")
        XCTAssertEqual(pass(.running(id: "b", since: t0 + 1), modified: 1, now: 2), ["PreInvocation"])
        XCTAssertEqual(pass(.running(id: "b", since: t0 + 1), tool: "shell", modified: 3, now: 4), ["PreToolUse"])
        XCTAssertEqual(pass(.running(id: "b", since: t0 + 1), tool: "shell", modified: 3, now: 6), [], "파일이 그대로면 새 일이 없다")
        XCTAssertEqual(pass(nil, modified: 7, now: 8), ["PostToolUse"], "시작 줄이 밀려나도 이어진다")
        XCTAssertEqual(pass(.finished(id: "b", since: t0 + 1, at: t0 + 9, failed: false), modified: 9, now: 10), ["Stop"])
        XCTAssertEqual(pass(.finished(id: "b", since: t0 + 1, at: t0 + 9, failed: false), modified: 9, now: 12), [])
        XCTAssertEqual(pass(.finished(id: "c", since: t0 + 12, at: t0 + 13, failed: false), modified: 13, now: 14), ["PreInvocation", "Stop"], "두 번 훑는 사이에 시작하고 끝난 작업")
    }

    /// 두 번 훑는 사이에 앞 작업이 끝나고 다음 작업이 이어졌다.
    func testBackToBackTurnsEndSeparately() {
        let t = tail([line("task_complete", #""turn_id":"z","completed_at":1799999000"#), line("task_started", #""turn_id":"a""#),
                      line("task_complete", #""turn_id":"a","completed_at":1799999500"#), line("task_started", #""turn_id":"b","started_at":1799999501"#)])
        XCTAssertEqual(t.previous, .finished(id: "a", since: nil, at: Date(timeIntervalSince1970: 1_799_999_500), failed: false))

        var turns = CodexTurns()
        func pass(_ turn: CodexTail.Turn?, after previous: CodexTail.Turn? = nil, at: TimeInterval) -> [String] {
            var t = CodexTail()
            (t.turn, t.previous) = (turn, previous)
            return turns.events([("s", nil, t, t0 + at)], now: t0 + at).map { $0.event.name + ($0.event.terminationReason.map { " \($0)" } ?? "") }
        }
        func done(_ id: String, _ at: TimeInterval) -> CodexTail.Turn { .finished(id: id, since: t0 + at - 1, at: t0 + at, failed: false) }
        XCTAssertEqual(pass(.running(id: "a", since: t0), after: done("z", -9), at: 0), ["PreInvocation"], "앱을 켜기 전에 끝난 앞 작업")
        XCTAssertEqual(pass(.running(id: "a", since: t0), after: done("z", -9), at: 2), ["Progress"])
        XCTAssertEqual(pass(.running(id: "b", since: t0 + 3), after: done("a", 3), at: 4), ["Stop", "PreInvocation"])
        XCTAssertEqual(pass(.running(id: "d", since: t0 + 7), after: done("c", 7), at: 8), ["PreInvocation", "Stop", "PreInvocation"], "통째로 지나간 작업")
        XCTAssertEqual(pass(.running(id: "e", since: t0 + 9), at: 10), ["Stop USER_CANCELED", "PreInvocation"], "앞 작업의 끝을 못 봤으면 알리지 않고 닫는다")
        XCTAssertEqual(pass(done("e", 11), after: done("d", 9), at: 12), ["Stop"])
        XCTAssertEqual(pass(nil, at: 12), [], "기록이 그대로")
        XCTAssertEqual(pass(nil, at: 14), ["PreInvocation"], "새 작업의 시작 줄이 벌써 밀려났다")
        XCTAssertEqual(pass(done("f", 15), after: done("e", 11), at: 16), ["PreInvocation", "Stop"])
    }

    /// 앱을 켜기 전에 작업 둘이 모두 끝난 대화.
    func testFirstPassIsQuietAboutEveryOldTurn() {
        func events(_ passes: [TimeInterval], ended: TimeInterval) -> [String] {
            var turns = CodexTurns(), t = CodexTail()
            t.previous = .finished(id: "a", since: nil, at: t0 + ended - 10, failed: false)
            t.turn = .finished(id: "b", since: nil, at: t0 + ended, failed: false)
            _ = passes.dropLast().map { turns.events([], now: t0 + $0) }
            return turns.events([("s", nil, t, t0 + ended)], now: t0 + passes.last!).map(\.event.name)
        }
        XCTAssertEqual(events([0], ended: -50), [])
        XCTAssertEqual(events([0, 20], ended: 9), ["PreInvocation", "Stop"], "훑는 사이에 새로 나타난 대화는 그 뒤에 끝난 것만")
    }

    func testArchivedRunningThreadStops() {
        var turns = CodexTurns()
        var t = CodexTail()
        t.turn = .running(id: "a", since: t0)
        XCTAssertEqual(turns.events([("s", nil, t, t0)], now: t0).map(\.event.name), ["PreInvocation"])
        let gone = turns.events([], now: t0 + 2)
        XCTAssertEqual(gone.map(\.event.name), ["Stop"])
        XCTAssertEqual(gone.first?.event.terminationReason, "USER_CANCELED")
        XCTAssertTrue(turns.events([], now: t0 + 4).isEmpty)
    }

    func testStopClosesItsCardAndOldEndingsStayQuiet() throws {
        var now = t0
        let center = GeminiCenter(brand: .gpt, now: { now }, approvalTools: { [] })
        var done: [String] = []
        center.onSessionDone = { id, _ in done.append(id) }
        var reply: Data?
        center.receiveHook(try XCTUnwrap(CodexHook.parse(request)), requestId: UUID()) { reply = $0 }
        func stop(_ id: String, _ reason: String? = nil, at: Date) {
            center.receiveHook(GeminiHookEvent(name: "Stop", conversationId: id, terminationReason: reason), requestId: UUID(), at: at) { _ in }
        }
        now += 5
        stop("s", at: t0 - 1)
        XCTAssertEqual(center.pending.count, 1, "앞 작업의 끝은 지금 카드를 닫지 않는다")
        stop("other", "USER_CANCELED", at: now)
        XCTAssertEqual(center.pending.count, 1)
        stop("s", "USER_CANCELED", at: now)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(reply, Data())
        done = []
        stop("s", at: now - 86_400)
        XCTAssertEqual(done, [], "연동을 껐다 켰을 때 어제 끝난 작업")
        stop("s", at: now - 3)
        XCTAssertEqual(done, ["s"])
    }

    func testAbandonedRunIsNotWorking() {
        var turns = CodexTurns()
        var t = CodexTail()
        t.turn = .running(id: "a", since: t0 - 9000)
        XCTAssertTrue(turns.events([("s", nil, t, t0 - 8000)], now: t0).isEmpty)
    }

    // MARK: 훅

    private let request = Data(#"{"session_id":"s","cwd":"/w/app","hook_event_name":"PermissionRequest","model":"gpt-x","turn_id":"t","tool_name":"Bash","tool_input":{"command":"rm x","description":"파일 지우기"},"permission_mode":"default"}"#.utf8)

    private func behavior(_ data: Data?) -> String? {
        let root = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let out = root?["hookSpecificOutput"] as? [String: Any]
        XCTAssertEqual(out?["hookEventName"] as? String, "PermissionRequest")
        return (out?["decision"] as? [String: Any])?["behavior"] as? String
    }

    func testPermissionRequestIsAskedAndAnsweredInCodexFormat() throws {
        var now = t0
        let center = GeminiCenter(brand: .gpt, now: { now }, approvalTools: { [] })
        center.pageVisible = true
        let event = try XCTUnwrap(CodexHook.parse(request))
        for (choice, expected) in [(GeminiApprovalChoice.allowOnce, "allow"), (.deny, "deny")] {
            let id = UUID()
            var reply: Data?
            center.receiveHook(event, requestId: id) { reply = $0 }
            let card = try XCTUnwrap(center.pending.first)
            XCTAssertEqual(card.summary.body, "rm x")
            XCTAssertEqual(card.summary.detail, "파일 지우기")
            XCTAssertTrue(card.isShell)
            XCTAssertNil(reply)
            now += 1
            center.choose(id, choice)
            XCTAssertEqual(behavior(reply), expected)
        }
    }

    /// 노치가 정하지 않을 때는 아무것도 출력하지 않아 Codex 의 승인 창이 그대로 뜬다.
    func testUndecidedRepliesAreEmpty() throws {
        let center = GeminiCenter(brand: .gpt, now: { [t0] in t0 }, approvalTools: { [] })
        let event = try XCTUnwrap(CodexHook.parse(request))
        var reply: Data?
        center.acceptsRequests = false
        center.receiveHook(event, requestId: UUID()) { reply = $0 }
        XCTAssertEqual(reply, Data())
        center.acceptsRequests = true
        center.selfReviewed = ["s"]
        reply = nil
        center.receiveHook(event, requestId: UUID()) { reply = $0 }
        XCTAssertEqual(reply, Data(), "스스로 심사하는 대화")
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertNil(CodexHook.parse(Data(#"{"hook_event_name":"PermissionRequest"}"#.utf8)))
    }

    func testInstallKeepsOtherHooksAndUninstallRestoresThem() throws {
        let mine = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo done"}]}],"PermissionRequest":[{"matcher":"Bash","hooks":[{"type":"command","command":"mine"}]}]}}"#
        let installed = Data(try HookInstaller.plannedInstall(Data(mine.utf8), hooks: CodexHook.hooks).get().utf8)
        let status = HookInstaller.analyze(installed, hooks: CodexHook.hooks)
        XCTAssertEqual(status.oursInstalled, ["PermissionRequest"])
        XCTAssertTrue(status.oursMissing.isEmpty && status.oursOutdated.isEmpty)
        let hooks = try XCTUnwrap((JSONSerialization.jsonObject(with: installed) as? [String: Any])?["hooks"] as? [String: [Any]])
        XCTAssertEqual(hooks["Stop"]?.count, 1)
        XCTAssertEqual(hooks["PermissionRequest"]?.count, 2)
        XCTAssertTrue(String(decoding: installed, as: UTF8.self).contains("/achird/gpt?event=PermissionRequest"))
        guard case .failure(.alreadyInstalled) = HookInstaller.plannedInstall(installed, hooks: CodexHook.hooks) else { return XCTFail("두 번 설치") }
        let removed = Data(try HookInstaller.plannedUninstall(installed).get().utf8)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: removed) as? NSDictionary, try JSONSerialization.jsonObject(with: Data(mine.utf8)) as? NSDictionary)
    }

    func testApprovalTimeoutsAreNested() throws {
        let hook = try XCTUnwrap(CodexHook.hooks.events.first)
        XCTAssertGreaterThan(TimeInterval(hook.curlTimeout), GeminiCenter.approvalTimeout)
        XCTAssertGreaterThan(hook.hookTimeout, hook.curlTimeout)
    }

    func testThreadLinkTakesOnlyIds() {
        XCTAssertEqual(CodexApp.threadURL("0199a213-81c0-7800-8aa1-bbab2a035a53")?.absoluteString, "codex://threads/0199a213-81c0-7800-8aa1-bbab2a035a53")
        XCTAssertNil(CodexApp.threadURL("../x"))
    }

    func testPatchCardShowsEveryChange() {
        func card(_ patch: String, reason: String? = nil) -> GeminiToolSummary {
            GeminiToolSummary.make(toolName: "apply_patch", args: .object(["command": .string(patch), "description": reason.map(JSONValue.string) ?? .null]))
        }
        let one = card("*** Begin Patch\n*** Update File: Sources/App/Weather.swift\n@@ func a\n let x = 1\n-let rate = 1\n+let rate = 2\n@@\n-b\n+c\n*** End Patch\n")
        XCTAssertEqual(one.title, "Weather.swift 수정")
        XCTAssertEqual(one.place, "Sources/App")
        XCTAssertEqual(one.editComparison?.before, "[1/2]\nlet x = 1\nlet rate = 1\n[2/2]\nb")
        XCTAssertEqual(one.editComparison?.after, "[1/2]\nlet x = 1\nlet rate = 2\n[2/2]\nc")

        let new = card("*** Begin Patch\n*** Add File: a/New.swift\n+x\n+\n+y\n*** End Patch", reason: "새 화면")
        XCTAssertEqual([new.title, new.detail, new.body], ["New.swift 쓰기", "새 화면", "x\n\ny"])
        XCTAssertEqual(card("*** Begin Patch\n*** Delete File: a/Old.swift\n*** End Patch").title, "Old.swift 지우기")

        let many = card("*** Begin Patch\n*** Update File: a.swift\n*** Move to: b.swift\n@@\n-1\n+2\n*** Delete File: c.swift\n*** End Patch")
        XCTAssertEqual(many.title, "a.swift 외 1개 수정")
        XCTAssertEqual(many.body, "a.swift 수정 → b.swift\n-1\n+2\n\nc.swift 지우기")
        XCTAssertTrue(many.isDiff)
        XCTAssertNil(many.editComparison)

        for odd in ["*** Begin Patch\n*** Update File: a.swift\n@@\n-1\n+2\n*** Unknown: x\n*** End Patch", "rm x", "*** Begin Patch\n*** Update File: a.swift\n@@\n-1\n+2\n*** End Patch\nrm x", "*** Begin Patch\n*** Update File: a.swift\n*** End Patch"] {
            XCTAssertEqual(card(odd).body, odd, "모르는 모양은 원문 그대로")
        }
    }

    func testModelNames() {
        XCTAssertEqual(["gpt-6.3-astra", "gpt-6", "o3", "Gemini 4", "codex-auto-review"].map(CodexApp.modelName), ["GPT-6.3 Astra", "GPT-6", "o3", "Gemini 4", "codex-auto-review"])
    }

    // MARK: 설정

    func testAgentOrderMovesOnlyAgentsAndKeepsTaskPages() {
        var s = AppSettings()
        s.agentOrder = [.gpt, .claude, .gemini]
        XCTAssertEqual(Array(s.widgetOrder.prefix(4)), [.gpt, .claude, .gemini, .shelf])
        XCTAssertTrue(s.keepsTaskPages)
        let widths = Dictionary(uniqueKeysWithValues: WidgetID.allCases.map { ($0, CGFloat(200)) })
        XCTAssertEqual(paginate(s.widgetOrder, widths: widths, available: 620, spacing: 12, groupByTask: true).prefix(4),
                       [[.gpt], [.claude], [.gemini], [.shelf, .clipboard]])
        s.agentOrder = [.gpt]
        XCTAssertEqual(s.agentOrder, [.gpt, .claude, .gemini], "빠진 AI 가 있으면 바꾸지 않는다")
        s.widgetOrder.swapAt(3, 5)
        XCTAssertFalse(s.keepsTaskPages)
        s.widgetOrder = [.shelf, .claude, .clipboard, .gemini, .gpt, .music, .system, .storage, .battery, .weather]
        XCTAssertFalse(s.keepsTaskPages, "함께 쓰는 위젯 사이에 AI 를 끼웠다")
    }

    /// GPT 가 없던 설정: 기본 순서면 Gemini 뒤에, 켜진 채로 들어온다.
    func testSettingsFromBeforeGPTGetItAfterGemini() throws {
        let known = WidgetID.defaultOrder.filter { $0 != .gpt }.map(\.rawValue)
        let s = AppSettings.decodeMerged(try JSONEncoder().encode(["widgetOrder": known, "knownWidgets": known, "enabledWidgets": ["claude"]]))
        XCTAssertEqual(s.widgetOrder, WidgetID.defaultOrder)
        XCTAssertEqual(s.enabledWidgets, [.claude, .gpt])
        XCTAssertTrue(s[agent: .gpt].enabled)
    }

    func testAgentSettingsRoundTrip() throws {
        var s = AppSettings()
        s[agent: .gpt].enabled = false
        s[agent: .gpt].limitNotice = false
        let back = AppSettings.decodeMerged(try JSONEncoder().encode(s))
        XCTAssertEqual(back[agent: .gpt], s[agent: .gpt])
        XCTAssertEqual(back[agent: .gemini], AgentSettings())
    }

    /// 허용 단추가 있는 카드는 값을 자르지 않는다. 보지 못한 내용을 허용하게 하지 않는다.
    func testApprovalShowsWholeToolInput() {
        let long = String(repeating: "가", count: 300) + "\nrm -rf 끝"
        let s = GeminiToolSummary.make(toolName: "mcp__lab__run", args: .object(["note": .string(long), "n": .number(3)]))
        XCTAssertEqual(s.body, "n: 3\nnote: \(long)")
    }
}
