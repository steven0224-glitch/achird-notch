import XCTest
@testable import AchirdCore

// 세션 id·명령·질문은 지어낸 예시다. 시각·파일은 가짜를 넣는다(실제 ~/.claude 를 읽지 않는다).
private let t0 = Date(timeIntervalSince1970: 1_000_000)
private let desk = "11111111-desk-4000-8000-000000000001"
private let secretCommand = "rm -rf ~/private-demo-folder"

private func hook(_ name: String, _ session: String = desk, agent: String? = nil, tool: String? = nil,
                  input: JSONValue? = nil) -> HookEvent {
    HookEvent(name: name, sessionId: session, agentId: agent, toolName: tool, toolUseId: nil, toolInput: input,
              permissionMode: nil, cwd: nil, notificationType: nil)
}

private func bash(_ session: String = desk, name: String = "PermissionRequest") -> HookEvent {
    hook(name, session, tool: "Bash", input: .object(["command": .string(secretCommand)]))
}

private let questionInput: JSONValue = .object(["questions": .array([
    .object(["question": .string("어느 곡선?"), "multiSelect": .bool(false),
             "options": .array([.object(["label": .string("Langmuir")]), .object(["label": .string("Freundlich")])])]),
    .object(["question": .string("몇 번?"), "multiSelect": .bool(false),
             "options": .array([.object(["label": .string("한 번")]), .object(["label": .string("두 번")])])]),
])])

private func file(_ id: String = desk, status: String = "busy", entrypoint: String = "claude-desktop", name: String = "노치 작업", at: Date = t0 - 60) -> SessionFile {
    SessionFile(pid: 1, sessionId: id, cwd: "/Users/x/Projects/notch", name: name, status: status,
                statusUpdatedAt: at, entrypoint: entrypoint, hostSessionId: "local_demo")
}

/// 끝남 알림 유예를 지나게 하고 1초 틱을 한 번 돌린다.
@MainActor
private func passDoneGrace(_ rig: Rig) {
    rig.now += ClaudeCenter.doneGrace
    rig.center.tick()
}

/// 가짜 시계·파일 소스·로그.
@MainActor
private final class Rig {
    var now = t0
    var files: [SessionFile] = [file()]
    var fileLoads = 0
    var logs: [(String, [String: String])] = []
    lazy var center = ClaudeCenter(
        now: { [unowned self] in MainActor.assumeIsolated { self.now } },
        log: { [unowned self] in self.logs.append(($0, $1)) },
        fileSource: { [unowned self] in self.fileLoads += 1; return (self.files, []) },
        transcriptTail: { _ in nil })

    init() { center.refreshFiles() }
}

private func behavior(_ body: Data) throws -> String? {
    let root = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let output = try XCTUnwrap(root["hookSpecificOutput"] as? [String: Any])
    return (output["decision"] as? [String: Any])?["behavior"] as? String
}

@MainActor
final class ClaudeCenterTests: XCTestCase {
    /// 오늘의 기록: 하위 작업을 기다리는 동안도 일한 시간이고, 끝남 유예 안에 이어진 턴은 한 작업이다.
    func testDayLogCountsOneTaskAcrossAgentWaitsAndQuickContinuations() {
        let rig = Rig()
        func stop(running: Int) {
            var e = hook("Stop"); e.runningAgentTasks = running
            rig.center.receiveHook(e) { _ in }
        }
        func prompt() { rig.center.receiveHook(hook("UserPromptSubmit")) { _ in } }
        prompt()
        rig.now += 60; stop(running: 1)
        rig.now += 60; prompt()
        rig.now += 60; stop(running: 0)
        rig.now += 1; prompt()
        rig.now += 60; stop(running: 0)
        XCTAssertEqual(rig.center.dayLog.works, [], "유예가 지나야 끝난 작업이다")
        passDoneGrace(rig)
        XCTAssertEqual(rig.center.dayLog.works, [.init(start: t0, end: t0 + 241, finished: true)])
        rig.center.tick()
        XCTAssertEqual(rig.center.dayLog.works.count, 1)

        rig.now += 100; prompt()
        rig.now += 30; rig.center.receiveHook(hook("StopFailure")) { _ in }
        XCTAssertEqual(rig.center.dayLog.works.last.map { $0.finished }, false)
        XCTAssertEqual(rig.center.dayLog.works.last.map { $0.end.timeIntervalSince($0.start) }, 30)
    }

    /// 승인을 기다린 시간은 일한 시간이 아니고, 이어서 끝내면 한 작업이다.
    func testDayLogLeavesOutApprovalWaits() {
        let rig = Rig()
        rig.center.receiveHook(hook("UserPromptSubmit")) { _ in }
        rig.now += 60
        let id = UUID()
        rig.center.receiveHook(bash(), requestId: id) { _ in }
        XCTAssertEqual(rig.center.rows.first { $0.id == desk }?.status, .approval)
        rig.now += 3600
        XCTAssertEqual(rig.center.daySummary().busySeconds, 60)
        rig.center.hookConnectionClosed(id)
        rig.now += 30; rig.center.receiveHook(hook("Stop")) { _ in }
        passDoneGrace(rig)
        XCTAssertEqual(rig.center.dayLog.works.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }, 90)
        XCTAssertEqual(rig.center.dayLog.works.filter(\.finished).count, 1)
    }

    /// Esc 로 멈추면 `Stop` 이 오지 않는다. 세션 파일이 쉬는 중이 된 때까지만 센다.
    func testDayLogClosesInterruptedWorkWhenTheFileGoesIdle() throws {
        let rig = Rig()
        rig.center.receiveHook(hook("UserPromptSubmit")) { _ in }
        rig.now += 300
        let i = try XCTUnwrap(rig.files.firstIndex { $0.sessionId == desk })
        rig.files[i] = file(desk, status: "idle", at: t0 + 290)
        rig.center.refreshFiles()
        XCTAssertEqual(rig.center.dayLog.works, [.init(start: t0, end: t0 + 290, finished: false)])
        rig.now += 3600
        rig.center.tick()
        XCTAssertEqual(rig.center.daySummary().busySeconds, 290)
    }

    /// 하위 작업이 깨운 턴이 길어도 끝까지 한 작업이다. 승인을 오래 묵혀도 답한 뒤의 일은 센다. 잠자기 시간은 뺀다.
    func testDayLogKeepsLongWokenTurnsAndLeavesOutSleep() {
        let rig = Rig()
        rig.center.receiveHook(hook("UserPromptSubmit")) { _ in }
        rig.now += 60
        var e = hook("Stop"); e.runningAgentTasks = 1
        rig.center.receiveHook(e) { _ in }
        rig.now += 60; rig.center.receiveHook(hook("UserPromptSubmit")) { _ in }
        for _ in 0..<20 { rig.now += 60; rig.center.tick() }
        XCTAssertEqual(rig.center.dayLog.works, [])
        XCTAssertEqual(rig.center.daySummary().busySeconds, 22 * 60)
        rig.now += 1800; rig.center.tick() // 뚜껑을 닫았다 열었다.
        rig.now += 60; rig.center.receiveHook(hook("Stop")) { _ in }
        passDoneGrace(rig)
        XCTAssertEqual(rig.center.daySummary().busySeconds, 23 * 60)
        XCTAssertEqual(rig.center.daySummary().finished, 1)
    }

    /// 하위 작업이 깨우는 턴 없이 끝나면 마지막 신호까지만 센다.
    func testDayLogStopsWaitingForSilentAgents() {
        let rig = Rig()
        rig.center.receiveHook(hook("UserPromptSubmit")) { _ in }
        rig.now += 60
        var e = hook("Stop"); e.runningAgentTasks = 1
        rig.center.receiveHook(e) { _ in }
        rig.now += ClaudeCenter.agentSilenceLimit - 1; rig.center.tick()
        XCTAssertEqual(rig.center.dayLog.works, [])
        rig.now += 2; rig.center.tick()
        XCTAssertEqual(rig.center.dayLog.works, [.init(start: t0, end: t0 + 60, finished: false)])
    }

    func testDayLogSkipsUnknownSessionsAndKeepsFiveHourLimitOnly() {
        let rig = Rig()
        rig.center.receiveHook(hook("UserPromptSubmit", "모르는-세션")) { _ in }
        rig.center.receiveHook(hook("Stop", "모르는-세션")) { _ in }
        passDoneGrace(rig)
        XCTAssertEqual(rig.center.dayLog.works, [])
        rig.center.receiveMod(.measure(sessionId: desk, context: nil, limits: [
            RateLimit(kind: "seven_day", percentUsed: 80, resetsAt: nil), RateLimit(kind: "five_hour", percentUsed: 12, resetsAt: nil)]))
        XCTAssertEqual(rig.center.dayLog.limits.map(\.percent), [12])
    }

    func testReturnSummaryOnlyIncludesStillWaitingSessionsFromLastLock() {
        let rig = Rig()
        let center = rig.center
        rig.files = [file(), file("away"), file("later")]
        center.refreshFiles()
        center.receiveHook(bash(), requestId: UUID()) { _ in }
        rig.now += 1
        center.screenLocked()
        rig.now += 1
        let away = UUID()
        center.receiveHook(bash("away"), requestId: away) { _ in }
        rig.now += 1
        center.screenLocked()
        XCTAssertTrue(center.questionsWhileAway.isEmpty)
        center.screenUnlocked()
        rig.now += 1
        center.receiveHook(bash("later"), requestId: UUID()) { _ in }
        center.screenUnlocked()
        XCTAssertEqual(center.questionsWhileAway.map(\.id), ["away"])
        center.hookConnectionClosed(away)
        XCTAssertTrue(center.questionsWhileAway.isEmpty)
        XCTAssertEqual(Set(center.waitingRows.map(\.id)), [desk, "later"])
        center.acceptsRequests = false
        center.screenLocked()
        center.screenUnlocked()
        XCTAssertTrue(center.questionsWhileAway.isEmpty)
    }

    /// 요청이 대기열에 들 때까지 메인 액터를 넘긴다.
    private func waitForPending(_ c: ClaudeCenter, _ count: Int = 1) async {
        for _ in 0..<100 where c.pending.count < count { await Task.yield() }
        XCTAssertEqual(c.pending.count, count)
    }

    /// 카드를 보이고 무장 지연만큼 시계를 넘긴다(R18: 그래야 누름이 결정이 된다).
    private func showArmed(_ rig: Rig, _ index: Int = 0) {
        rig.center.cardShown(rig.center.pending[index].id)
        rig.now += ClaudeCenter.cardArmingDelay
    }

    func testPermissionRequestWaitsUntilChoice() async throws {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        showArmed(rig)
        rig.center.choose(rig.center.pending[0].id, .allowOnce)
        let body = await task.value
        XCTAssertEqual(body, HookResponse.allowOnce())
        XCTAssertTrue(rig.center.pending.isEmpty)
    }

    /// `PreCompact` 훅의 출력은 요약 지시로 쓰인다. `{}` 도 나가면 안 된다.
    func testCompactAndSubagentHooksGetAnEmptyBody() async {
        let rig = Rig()
        for e in [hook("PreCompact"), hook("PostCompact"), hook("SubagentStop", agent: "a")] {
            let body = await rig.center.receiveHook(e)
            XCTAssertEqual(body, Data(), e.name)
        }
    }

    /// 다른 곳(데스크탑·Logi)에서 답하면 다음 이벤트가 요청을 닫고, 노치는 결정 없음으로 답한다.
    /// 닫기는 그 이벤트에 답하기 전에 끝난다(R6).
    func testElsewhereAnswerResumesWithNoDecision() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let reply = await rig.center.receiveHook(bash(name: "PostToolUse"))
        XCTAssertEqual(reply, Data())
        XCTAssertTrue(rig.center.pending.isEmpty, "PostToolUse 에 답하기 전에 카드를 닫는다")
        let body = await task.value
        XCTAssertEqual(body, HookResponse.noDecision)
    }

    /// 다른 도구의 PreToolUse(병렬 도구 호출)는 카드를 닫지 않는다(R5).
    func testOtherToolPreToolUseKeepsCard() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        _ = await rig.center.receiveHook(hook("PreToolUse", tool: "Read", input: .object(["file_path": .string("/x")])))
        XCTAssertEqual(rig.center.pending.count, 1)
        showArmed(rig)
        rig.center.choose(rig.center.pending[0].id, .deny)
        let body = await task.value
        XCTAssertEqual(try behavior(body), "deny")
    }

    func testExpireResumesWithNoDecision() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        rig.now = t0 + 43_194
        rig.center.tick()
        XCTAssertEqual(rig.center.pending.count, 1)
        rig.now = t0 + 43_195
        rig.center.tick()
        XCTAssertTrue(rig.center.pending.isEmpty)
        let body = await task.value
        XCTAssertEqual(body, HookResponse.noDecision)
    }

    /// 연결이 끊긴 뒤 늦게 누르거나 다시 끊겨도 두 번 답하지 않는다(두 번 resume 하면 트랩).
    func testConnectionClosedResumesOnce() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let id = rig.center.pending[0].id
        showArmed(rig)
        rig.center.hookConnectionClosed(id)
        rig.center.hookConnectionClosed(id)
        rig.center.choose(id, .allowOnce)
        rig.now = t0 + 44_000
        rig.center.tick()
        let body = await task.value
        XCTAssertEqual(body, HookResponse.noDecision)
        XCTAssertEqual(rig.center.stats.elsewhere, 1)
        XCTAssertEqual(rig.center.stats.notchAllow, 0)
    }

    /// 연결 쪽에서 정한 id 를 요청 id 로 쓴다(엣지가 끊김을 그 id 로 알린다).
    func testRequestIdFromCaller() async {
        let rig = Rig()
        let id = UUID()
        var replies: [Data] = []
        rig.center.receiveHook(bash(), requestId: id) { replies.append($0) }
        XCTAssertEqual(rig.center.pending.map(\.id), [id])
        rig.center.hookConnectionClosed(id)
        XCTAssertEqual(replies, [HookResponse.noDecision])
    }

    /// 세션 파일에 없거나 데스크탑이 아닌 세션(CLI·헤드리스)은 대기열에 넣지 않고 바로 결정 없음. 파일을 한 번 다시 읽어 본다.
    func testNonDesktopSessionGetsNoDecisionImmediately() async {
        let rig = Rig()
        rig.files = [file(), file("cli-1", entrypoint: "cli")]
        let loads = rig.fileLoads
        let unknown = await rig.center.receiveHook(bash("not-in-files"))
        XCTAssertEqual(unknown, HookResponse.noDecision)
        XCTAssertEqual(rig.fileLoads, loads + 1, "모르는 세션이면 파일을 다시 읽는다(/clear 뒤 새 세션 id)")
        let cli = await rig.center.receiveHook(bash("cli-1"))
        XCTAssertEqual(cli, HookResponse.noDecision)
        XCTAssertTrue(rig.center.pending.isEmpty)
    }

    /// 권한 무시(bypassPermissions) 세션에서도 Claude Code 는 위험한 명령(예: `rm -rf`)을 사람에게 묻고, 그때만 이 훅이 온다.
    /// 데스크탑 앱도 같은 승인 창을 띄우므로(2026-11-20 데스크탑 로그로 확인) 노치도 카드를 띄운다.
    func testBypassPermissionsRequestStillShowsCard() async {
        let rig = Rig()
        let bypassBash = HookEvent(name: "PermissionRequest", sessionId: desk, agentId: nil, toolName: "Bash", toolUseId: nil,
                                   toolInput: .object(["command": .string(secretCommand)]),
                                   permissionMode: "bypassPermissions", cwd: nil, notificationType: nil)
        var replies: [Data] = []
        rig.center.receiveHook(bypassBash) { replies.append($0) }
        XCTAssertEqual(replies, [], "결정 없음으로 바로 넘기지 않는다")
        XCTAssertEqual(rig.center.pending.map(\.event.toolName), ["Bash"])
        rig.center.pending.forEach { rig.center.hookConnectionClosed($0.id) }
        XCTAssertEqual(replies, [HookResponse.noDecision])
    }

    /// /clear 뒤처럼 처음 보는 세션 id 의 요청: 다시 읽은 파일에 있으면 대기열에 넣는다.
    func testUnknownSessionAppearsAfterRefresh() async {
        let rig = Rig()
        rig.files = [file(), file("after-clear")]
        let task = Task { await rig.center.receiveHook(bash("after-clear")) }
        await waitForPending(rig.center)
        XCTAssertEqual(rig.center.rows.map(\.id).sorted(), ["after-clear", desk].sorted())
        rig.center.hookConnectionClosed(rig.center.pending[0].id)
        _ = await task.value
    }

    /// 답한 순간의 신호는 대기열이 빈다는 신호보다 먼저, 거절인지와 함께 온다. 답하지 않고 끊긴 요청은 답이 아니다.
    func testOnAnsweredFiresBeforeQueueEmptiesWithDenial() async {
        let rig = Rig()
        var events: [String] = []
        rig.center.onAnswered = { events.append($0 ? "거절" : "허용") }
        rig.center.onQueueEmptyChanged = { if $0 { events.append("빔") } }
        for choice in [UserChoice.deny, .allowOnce] {
            let task = Task { await rig.center.receiveHook(bash()) }
            await waitForPending(rig.center)
            showArmed(rig)
            rig.center.choose(rig.center.pending[0].id, choice)
            _ = await task.value
        }
        XCTAssertEqual(events, ["거절", "빔", "허용", "빔"])

        let gone = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        rig.center.hookConnectionClosed(rig.center.pending[0].id)
        _ = await gone.value
        XCTAssertEqual(events.suffix(2).last, "빔")
    }

    func testCallbacksFire() async {
        let rig = Rig()
        var attention = 0
        var empties: [Bool] = []
        var done: [String] = []
        rig.center.onNeedsAttention = { attention += 1 }
        rig.center.onQueueEmptyChanged = { empties.append($0) }
        rig.center.onSessionDone = { done.append("\($0)|\($1)") }

        let first = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let second = Task { await rig.center.receiveHook(hook("PermissionRequest", tool: "AskUserQuestion", input: questionInput)) }
        await waitForPending(rig.center, 2)
        XCTAssertEqual(attention, 2)
        XCTAssertEqual(empties, [false])

        showArmed(rig)
        rig.center.choose(rig.center.pending[0].id, .allowOnce)
        XCTAssertEqual(empties, [false])
        _ = await rig.center.receiveHook(hook("Stop"))
        XCTAssertEqual(empties, [false, true])
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(done, [], "멈춘 직후가 아니라 유예가 지난 뒤 알린다")
        passDoneGrace(rig)
        XCTAssertEqual(done, ["\(desk)|노치 작업"])

        // 같은 턴의 mod turn.complete 는 두 번 알리지 않는다. 서브에이전트 Stop 은 끝남이 아니다.
        rig.center.receiveMod(.turnComplete(sessionId: desk, reason: "answer", durationMs: 10))
        _ = await rig.center.receiveHook(hook("Stop", agent: "sub-1"))
        passDoneGrace(rig)
        XCTAssertEqual(done.count, 1)
        // 다음 턴의 끝은 다시 알린다. 중단으로 끝난 턴은 알리지 않는다. 훅이 오는 세션은 mod 턴 끝이 아니라 `Stop` 으로 알린다.
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        rig.center.receiveMod(.turnComplete(sessionId: desk, reason: "interrupt", durationMs: 10))
        passDoneGrace(rig)
        XCTAssertEqual(done.count, 1)
        rig.center.receiveMod(.turnStart(sessionId: desk))
        rig.center.receiveMod(.turnComplete(sessionId: desk, reason: "answer", durationMs: 10))
        passDoneGrace(rig)
        XCTAssertEqual(done.count, 1)
        _ = await rig.center.receiveHook(hook("Stop"))
        passDoneGrace(rig)
        XCTAssertEqual(done.count, 2)
    }

    private func stop(running: Int) -> HookEvent {
        var e = hook("Stop")
        e.runningAgentTasks = running
        return e
    }

    /// 마지막 세션이 끝나도 거품이 잠시 남고, 끝남을 확인한 순간 체크 신호가 켜진다.
    func testBubbleStaysForFinishSignal() async {
        let rig = Rig()
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        XCTAssertEqual(rig.center.bubbleState.urgent, .working)
        _ = await rig.center.receiveHook(stop(running: 0))
        rig.files = [file(status: "idle")]
        rig.center.refreshFiles()
        XCTAssertNil(rig.center.bubble)
        XCTAssertEqual(rig.center.bubbleState.dots, [.done])
        XCTAssertNil(rig.center.finishedAt)
        passDoneGrace(rig)
        XCTAssertNotNil(rig.center.finishedAt)
    }

    /// 하위 작업이 도는 동안 메인이 쉬어도 거품은 일하는 중으로 남는다. 마지막 결과까지 받고 멈추면 끝남이다.
    func testBubbleKeepsWorkingWhileSubagentsRun() async throws {
        let rig = Rig()
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        _ = await rig.center.receiveHook(stop(running: 1))
        rig.files = [file(status: "idle")]
        rig.center.refreshFiles()
        XCTAssertEqual(rig.center.bubbleState.dots, [.working])
        XCTAssertEqual(rig.center.bubbleStatus(try XCTUnwrap(rig.center.rows.first)), .working)
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        _ = await rig.center.receiveHook(stop(running: 0))
        XCTAssertEqual(rig.center.bubbleState.dots, [.done])
    }

    /// 서브에이전트가 아직 돌 때 메인이 멈추면(그 결과를 기다리며 쉼) 알리지 않는다. 서브에이전트 끝남 알림으로 깨어난 짧은 턴도
    /// 다른 서브에이전트가 남아 있으면 알리지 않고, 마지막 것까지 받고 멈출 때 한 번 알린다. mod 턴 끝이 먼저 와도 마찬가지다.
    func testMainStopWhileSubagentsRunIsNotDone() async {
        let rig = Rig()
        var done = 0
        rig.center.onSessionDone = { _, _ in done += 1 }
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        rig.center.receiveMod(.turnComplete(sessionId: desk, reason: "answer", durationMs: 10))
        _ = await rig.center.receiveHook(stop(running: 2))
        passDoneGrace(rig)
        XCTAssertEqual(done, 0, "서브에이전트 2개가 아직 돈다")
        _ = await rig.center.receiveHook(hook("UserPromptSubmit")) // 첫 서브에이전트 끝남 알림으로 깨어남
        _ = await rig.center.receiveHook(stop(running: 1))
        passDoneGrace(rig)
        XCTAssertEqual(done, 0, "하나가 아직 돈다")
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        rig.center.receiveMod(.turnComplete(sessionId: desk, reason: "answer", durationMs: 10))
        passDoneGrace(rig)
        XCTAssertEqual(done, 0, "훅이 오는 세션은 Stop 을 기다린다")
        _ = await rig.center.receiveHook(stop(running: 0))
        passDoneGrace(rig)
        XCTAssertEqual(done, 1)
    }

    /// 두 서브에이전트가 몇 초 간격으로 끝나면 첫 알림 턴의 `Stop` 에는 둘째가 이미 빠져 있다(끝났지만 알림은 대기 중).
    /// 유예 안에 둘째 알림 턴이 시작되므로 첫 `Stop` 은 알리지 않고, 둘째 턴이 멈춘 뒤 한 번만 알린다.
    func testBackToBackSubagentFinishesAnnounceOnce() async {
        let rig = Rig()
        var done = 0
        rig.center.onSessionDone = { _, _ in done += 1 }
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        _ = await rig.center.receiveHook(stop(running: 2))
        _ = await rig.center.receiveHook(hook("UserPromptSubmit")) // A 끝남 알림 턴
        _ = await rig.center.receiveHook(stop(running: 0))          // B 도 이미 끝나 목록에 없다
        rig.now += 1
        rig.center.tick()
        _ = await rig.center.receiveHook(hook("UserPromptSubmit")) // 유예 안에 B 끝남 알림 턴
        rig.now += ClaudeCenter.doneGrace
        rig.center.tick()
        XCTAssertEqual(done, 0, "B 알림 턴이 도는 중")
        _ = await rig.center.receiveHook(stop(running: 0))
        passDoneGrace(rig)
        XCTAssertEqual(done, 1)
    }

    /// 다른 Stop 훅이 멈춤을 막아 메인이 도구를 다시 쓰면 그 멈춤은 끝남이 아니다. 진짜 마지막 멈춤에서 알린다.
    func testStopFollowedByToolUseWithinGraceIsNotDone() async {
        let rig = Rig()
        var done = 0
        rig.center.onSessionDone = { _, _ in done += 1 }
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        _ = await rig.center.receiveHook(stop(running: 0))
        _ = await rig.center.receiveHook(hook("PreToolUse", tool: "Bash", input: .object(["command": .string("ls")])))
        passDoneGrace(rig)
        XCTAssertEqual(done, 0)
        _ = await rig.center.receiveHook(stop(running: 0))
        passDoneGrace(rig)
        XCTAssertEqual(done, 1)

        // 연동을 껐다 켜거나 잠자기에서 깨어나 틱이 한참 늦으면 오래전 턴의 끝남은 알리지 않는다.
        _ = await rig.center.receiveHook(hook("UserPromptSubmit"))
        _ = await rig.center.receiveHook(stop(running: 0))
        rig.now += ClaudeCenter.doneGrace + ClaudeCenter.doneStaleAfter + 1
        rig.center.tick()
        XCTAssertEqual(done, 1)
    }

    /// 훅이 없는 세션은 mod 턴 끝으로 알린다(유예 뒤). 앱을 다시 켠 직후처럼 mod 턴 끝이 먼저 와도 유예 안에 온
    /// `Stop` 이 서브에이전트가 돈다고 하면 알리지 않는다.
    func testModTurnCompleteFallbackRespectsLaterStop() async {
        let rig = Rig()
        var done = 0
        rig.center.onSessionDone = { _, _ in done += 1 }
        rig.center.receiveMod(.turnComplete(sessionId: desk, reason: "answer", durationMs: 10))
        _ = await rig.center.receiveHook(stop(running: 1))
        passDoneGrace(rig)
        XCTAssertEqual(done, 0)

        let plain = Rig()
        var plainDone = 0
        plain.center.onSessionDone = { _, _ in plainDone += 1 }
        plain.center.receiveMod(.turnComplete(sessionId: desk, reason: "answer", durationMs: 10))
        XCTAssertEqual(plainDone, 0)
        passDoneGrace(plain)
        XCTAssertEqual(plainDone, 1, "훅이 없는 세션은 mod 턴 끝으로 알린다")
    }

    /// 로그에는 종류·세션 id 앞 8자·도구 이름·결과·지연만. 명령·질문 글자는 없다.
    func testLogHasNoCommandText() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        showArmed(rig)
        rig.center.choose(rig.center.pending[0].id, .deny)
        _ = await task.value
        let q = Task { await rig.center.receiveHook(hook("PermissionRequest", tool: "AskUserQuestion", input: questionInput)) }
        await waitForPending(rig.center)
        rig.center.hookConnectionClosed(rig.center.pending[0].id)
        _ = await q.value

        let values = rig.logs.flatMap { $0.1.values }
        XCTAssertFalse(values.contains { $0.contains("rm -rf") || $0.contains("private-demo") || $0.contains("곡선") })
        XCTAssertFalse(values.contains { $0.contains(desk) }, "세션 id 는 앞 8자만")
        let hookLog = rig.logs.first { $0.0 == "hook" }?.1
        XCTAssertEqual(hookLog, ["name": "PermissionRequest", "session": String(desk.prefix(8)), "tool": "Bash"])
        let approvals = rig.logs.filter { $0.0 == "approval" }.map(\.1)
        XCTAssertEqual(approvals.map { $0["result"] }, ["deny", "hookGone"])
        XCTAssertEqual(Set(approvals.flatMap(\.keys)), ["result", "latencyMs"])
    }

    func testStatsCounts() async {
        let rig = Rig()
        func ask(_ e: HookEvent) -> Task<Data, Never> { Task { await rig.center.receiveHook(e) } }

        var suggested = bash()
        suggested.permissionSuggestions = [.object(["type": .string("addRules"), "behavior": .string("allow"), "destination": .string("session"),
                                                    "rules": .array([.object(["toolName": .string("Bash"), "ruleContent": .string(secretCommand)])])])]
        let a = ask(suggested)
        await waitForPending(rig.center)
        rig.now = t0 + 0.25
        rig.center.cardShown(rig.center.pending[0].id)
        rig.center.cardShown(rig.center.pending[0].id) // 두 번째는 세지 않는다
        rig.now += ClaudeCenter.cardArmingDelay
        rig.center.choose(rig.center.pending[0].id, .allowForSession)
        _ = await a.value

        rig.now = t0 + 0.25 // 무장 지연 전과 같은 시각에 받는다(지연 750 ms 를 그대로 잰다).
        let d = ask(bash())
        await waitForPending(rig.center)
        rig.now = t0 + 1
        rig.center.cardShown(rig.center.pending[0].id)
        rig.now += ClaudeCenter.cardArmingDelay
        rig.center.choose(rig.center.pending[0].id, .deny)
        _ = await d.value

        let q = ask(hook("PermissionRequest", tool: "AskUserQuestion", input: questionInput))
        await waitForPending(rig.center)
        // 질문 카드는 받은 지 500 ms 에 보인다. 세 값(250, 750, 500)의 중앙값은 그대로 500.
        rig.now += ClaudeCenter.cardArmingDelay
        showArmed(rig)
        rig.center.choose(rig.center.pending[0].id, .answer(["어느 곡선?": "Langmuir", "몇 번?": "한 번"]))
        _ = await q.value

        let e = ask(bash())
        await waitForPending(rig.center)
        _ = await rig.center.receiveHook(bash(name: "PermissionDenied"))
        _ = await e.value

        let t = ask(bash())
        await waitForPending(rig.center)
        rig.now = t0 + 44_000
        rig.center.tick()
        _ = await t.value

        rig.center.receiveMod(.turnStart(sessionId: desk))
        let s = rig.center.stats
        XCTAssertEqual(s.hookEvents, 6)
        XCTAssertEqual(s.modEvents, 1)
        XCTAssertEqual(s.fileEvents, 1)
        XCTAssertEqual([s.notchAllow, s.notchDeny, s.answered, s.elsewhere, s.timeout], [1, 1, 1, 1, 1])
        XCTAssertEqual(s.medianCardLatencyMs, 500) // 250, 750, 500
    }

    /// 짝수 개면 가운데 둘의 평균이고, 최근 `latencyWindow` 개만 남는다.
    func testStatsMedianEvenCountAndWindow() {
        let even = ClaudeStats()
        XCTAssertNil(even.medianCardLatencyMs)
        even.recordCardLatency(ms: 300)
        even.recordCardLatency(ms: 100)
        XCTAssertEqual(even.medianCardLatencyMs, 200)

        let window = ClaudeStats()
        for ms in 0...ClaudeStats.latencyWindow { window.recordCardLatency(ms: ms) }
        XCTAssertEqual(window.cardLatenciesMs, Array(1...ClaudeStats.latencyWindow))
    }

    /// 질문 답은 그 요청의 질문 글자마다 빈 칸 없이 하나씩이어야 보낸다. 아니면 무시하고 요청은 남는다(R7).
    func testAnswerValidation() async throws {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(hook("PermissionRequest", tool: "AskUserQuestion", input: questionInput)) }
        await waitForPending(rig.center)
        let id = rig.center.pending[0].id
        showArmed(rig)
        for bad: [String: String] in [
            ["어느 곡선?": "Langmuir"],                                   // 질문 하나 빠짐
            ["어느 곡선?": "Langmuir", "몇 번?": ""],                      // 빈 답
            ["어느 곡선?": "Langmuir", "몇 번?": "  "],                    // 공백뿐
            ["어느 곡선?": "Langmuir", "몇 번?": "한 번", "없는 질문": "x"], // 모르는 질문
        ] {
            rig.center.choose(id, .answer(bad))
            XCTAssertEqual(rig.center.pending.map(\.id), [id], "\(bad)")
        }
        // 승인 버튼은 질문 카드에 듣지 않는다.
        rig.center.choose(id, .allowOnce)
        XCTAssertEqual(rig.center.pending.count, 1)

        rig.center.choose(id, .answer(["어느 곡선?": "Freundlich", "몇 번?": "두 번"]))
        let body = await task.value
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let decision = try XCTUnwrap((root["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
        let answers = (decision["updatedInput"] as? [String: Any])?["answers"] as? [String: String]
        XCTAssertEqual(answers, ["어느 곡선?": "Freundlich", "몇 번?": "두 번"])
    }

    /// Claude 페이지가 숨겨져 있으면(연동 끔·페이지 끔) 요청을 들지 않는다: 바로 결정 없음, 붙잡기·자동 펼침 없음(R17).
    func testPageDisabledGivesNoDecisionImmediately() async {
        let rig = Rig()
        var attention = 0
        var empties: [Bool] = []
        rig.center.onNeedsAttention = { attention += 1 }
        rig.center.onQueueEmptyChanged = { empties.append($0) }
        rig.center.acceptsRequests = false
        // 콜백으로 받아 바로 확인한다. 막는 곳이 풀리면 기다리지 않고 실패한다.
        var replies: [Data] = []
        rig.center.receiveHook(bash()) { replies.append($0) }
        XCTAssertEqual(replies, [HookResponse.noDecision])
        XCTAssertTrue(rig.center.pending.isEmpty)
        XCTAssertEqual(attention, 0)
        XCTAssertEqual(empties, [])
        XCTAssertEqual(rig.logs.last?.1["result"], "pageHidden")
    }

    /// 대기 중에 페이지를 끄면 대기 중인 요청도 결정 없음으로 닫고 붙잡기를 놓는다.
    func testHidingPageDropsPendingRequests() async {
        let rig = Rig()
        var empties: [Bool] = []
        rig.center.onQueueEmptyChanged = { empties.append($0) }
        var replies: [Data] = []
        rig.center.receiveHook(bash()) { replies.append($0) }
        XCTAssertEqual(rig.center.pending.count, 1)
        XCTAssertEqual(replies, [])
        rig.center.acceptsRequests = false
        XCTAssertEqual(replies, [HookResponse.noDecision])
        XCTAssertTrue(rig.center.pending.isEmpty)
        XCTAssertEqual(empties, [false, true])
        XCTAssertEqual(rig.center.stats.notchAllow + rig.center.stats.notchDeny, 0)
    }

    /// 카드를 보이기 전의 누름은 결정이 아니다(R18). 요청은 남고 답하지 않는다.
    func testChoiceIgnoredBeforeCardShown() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let id = rig.center.pending[0].id
        rig.now = t0 + 10
        rig.center.choose(id, .allowOnce)
        XCTAssertEqual(rig.center.pending.map(\.id), [id])
        rig.center.hookConnectionClosed(id)
        let body = await task.value
        XCTAssertEqual(body, HookResponse.noDecision)
        XCTAssertEqual(rig.center.stats.notchAllow, 0)
    }

    /// 보인 지 `cardArmingDelay` 가 지나지 않은 누름은 결정이 아니다(연속 요청·화면 전환의 헛누름).
    func testChoiceIgnoredWithinArmingDelay() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let id = rig.center.pending[0].id
        rig.center.cardShown(id)
        rig.now = t0 + ClaudeCenter.cardArmingDelay - 0.001
        rig.center.choose(id, .allowOnce)
        XCTAssertEqual(rig.center.pending.map(\.id), [id])
        rig.center.hookConnectionClosed(id)
        let body = await task.value
        XCTAssertEqual(body, HookResponse.noDecision)
    }

    func testChoiceAcceptedAfterArmingDelay() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let id = rig.center.pending[0].id
        rig.center.cardShown(id)
        rig.now = t0 + ClaudeCenter.cardArmingDelay
        rig.center.choose(id, .allowOnce)
        let body = await task.value
        XCTAssertEqual(body, HookResponse.allowOnce())
        XCTAssertEqual(ClaudeCenter.cardArmingDelay, 0.5)
    }

    /// 카드는 Claude 페이지가 지금 페이지가 된 때부터 무장한다(R19). 페이지가 안 보이는 동안의 누름은 결정이 아니다.
    func testArmingStartsWhenPageBecomesVisible() async {
        let rig = Rig()
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let id = rig.center.pending[0].id
        rig.now = t0 + 10
        rig.center.choose(id, .allowOnce)
        XCTAssertNil(rig.center.armedAt(id), "페이지가 안 보이면 무장 시각이 없다")
        rig.center.pageVisible = true
        XCTAssertEqual(rig.center.armedAt(id), t0 + 10 + ClaudeCenter.cardArmingDelay)
        rig.now = t0 + 10 + ClaudeCenter.cardArmingDelay - 0.001
        rig.center.choose(id, .allowOnce)
        XCTAssertEqual(rig.center.pending.map(\.id), [id])
        rig.now = t0 + 10 + ClaudeCenter.cardArmingDelay
        rig.center.choose(id, .allowOnce)
        let body = await task.value
        XCTAssertEqual(body, HookResponse.allowOnce())
    }

    /// 페이지를 떠났다 돌아오면 무장을 새로 잰다. 받은 뒤 지연은 처음 보인 때 한 번만 잰다.
    func testArmingRestartsWhenPageShownAgain() async throws {
        let rig = Rig()
        rig.center.pageVisible = true
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let id = rig.center.pending[0].id
        XCTAssertEqual(rig.center.armedAt(id), t0 + ClaudeCenter.cardArmingDelay, "보이는 페이지에 들어온 요청은 바로 잰다")
        rig.now = t0 + 5
        rig.center.pageVisible = false
        XCTAssertNil(rig.center.armedAt(id))
        rig.center.choose(id, .allowOnce)
        rig.now = t0 + 8
        rig.center.pageVisible = true
        rig.now = t0 + 8.2
        rig.center.choose(id, .allowOnce)
        XCTAssertEqual(rig.center.pending.map(\.id), [id], "다시 보인 뒤 무장 지연 안의 누름")
        rig.now = t0 + 8 + ClaudeCenter.cardArmingDelay
        rig.center.choose(id, .deny)
        let body = await task.value
        XCTAssertEqual(try behavior(body), "deny")
        XCTAssertEqual(rig.center.stats.medianCardLatencyMs, 0)
    }

    /// 페이지가 보이는 동안 앞 요청이 끝나 다음 카드가 올라오면 그 카드는 올라온 때부터 잰다(연속 요청의 헛누름).
    func testNextCardArmsWhenItReachesTheFront() async throws {
        let rig = Rig()
        rig.center.pageVisible = true
        let first = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        let second = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center, 2)
        let next = rig.center.pending[1].id
        XCTAssertNil(rig.center.armedAt(next), "뒤에 선 카드는 보이지 않는다")
        rig.now = t0 + ClaudeCenter.cardArmingDelay
        rig.center.choose(rig.center.pending[0].id, .allowOnce)
        _ = await first.value
        rig.center.choose(next, .allowOnce)
        XCTAssertEqual(rig.center.pending.map(\.id), [next])
        rig.now += ClaudeCenter.cardArmingDelay
        rig.center.choose(next, .deny)
        let body = await second.value
        XCTAssertEqual(try behavior(body), "deny")
    }

    /// 세션 목록·거품·한도는 파일·이벤트·시각으로 다시 계산된다.
    func testRowsBubbleAndLimitsFollowEvents() async {
        let rig = Rig()
        XCTAssertEqual(rig.center.rows.map(\.status), [.working])
        XCTAssertEqual(rig.center.bubble?.tooltip, "Claude Code 작업 1")
        let task = Task { await rig.center.receiveHook(bash()) }
        await waitForPending(rig.center)
        XCTAssertEqual(rig.center.bubble?.urgent, .approval)
        rig.center.hookConnectionClosed(rig.center.pending[0].id)
        _ = await task.value

        rig.center.receiveMod(.measure(sessionId: desk, context: nil,
                                       limits: [RateLimit(kind: "five_hour", percentUsed: 42, resetsAt: nil)]))
        XCTAssertEqual(rig.center.limits.map(\.percent), [42])
        XCTAssertEqual(rig.center.limits.first?.isStale, false)
        rig.now = t0 + SessionBoard.staleLimitsAfter + 1
        rig.center.tick()
        XCTAssertEqual(rig.center.limits.first?.isStale, true)

        rig.files = []
        rig.center.refreshFiles()
        XCTAssertNil(rig.center.bubble)
        XCTAssertEqual(rig.center.rows, [])
    }

    func testMemoryBankWorkersOnlySetHeaderWhileBusy() async {
        func worker(_ id: String, _ status: String) -> SessionFile {
            SessionFile(pid: 20, sessionId: id, cwd: "/tmp/memory-bank-llm", status: status,
                        statusUpdatedAt: t0, entrypoint: "claude-desktop")
        }
        let rig = Rig()
        let center = rig.center
        rig.files = [worker("a", "busy"), worker("b", "busy")]
        center.refreshFiles()
        XCTAssertTrue(center.memoryBankWorking)
        XCTAssertTrue(center.rows.isEmpty)
        XCTAssertNil(center.bubble)
        var didNotify = false
        center.onSessionDone = { _, _ in didNotify = true }
        center.receiveMod(.turnComplete(sessionId: "a", reason: "answer", durationMs: 10))
        passDoneGrace(rig)
        XCTAssertFalse(didNotify)
        let permission = await center.receiveHook(bash("a"))
        XCTAssertEqual(permission, HookResponse.noDecision)
        XCTAssertTrue(center.pending.isEmpty)

        let foreground = file(name: "Memory Bank")
        rig.files = [worker("a", "waiting"), worker("b", "busy"), foreground]
        center.refreshFiles()
        center.receiveMod(.toolCall(sessionId: desk, tool: "mcp__memory_bank__recall", agentId: nil, planInput: nil))
        XCTAssertTrue(center.memoryBankWorking)
        XCTAssertTrue(center.waitingRows.isEmpty)
        XCTAssertEqual(center.rows.map(\.id), [desk])
        XCTAssertEqual(center.bubble?.tooltip, "Claude Code 작업 1")
        rig.files = [worker("a", "idle"), foreground]
        center.refreshFiles()
        XCTAssertFalse(center.memoryBankWorking)
        XCTAssertEqual(center.rows.map(\.id), [desk])
        rig.files = [worker("b", "busy")]
        center.refreshFiles()
        XCTAssertTrue(center.memoryBankWorking)
        rig.files = []
        center.refreshFiles()
        XCTAssertFalse(center.memoryBankWorking)
    }

    /// 대화 기록 꼬리는 파일을 다시 읽을 때 세션마다 넣는다.
    func testRefreshAppliesTranscriptTail() {
        let center = ClaudeCenter(
            now: { t0 }, log: { _, _ in },
            fileSource: { ([file()], []) },
            transcriptTail: { _ in TranscriptSnapshot(inFlightTool: "Grep", plan: [], contextTokens: 1234, model: nil) })
        center.refreshFiles()
        XCTAssertEqual(center.rows.first?.tool, "Grep")
        XCTAssertEqual(center.rows.first?.context, ContextFill(tokens: 1234, window: nil, percent: nil))
    }

    func testWaitingListGroupsSessionsOldestFirstAndOnlyArmsTheSelectedCard() {
        let rig = Rig()
        rig.files = [file(name: "Z"), file("session-b", name: "A")]
        rig.center.refreshFiles()
        let first = UUID(), second = UUID(), third = UUID()
        var replies: [UUID: Data] = [:]
        rig.center.receiveHook(bash(), requestId: first) { replies[first] = $0 }
        rig.now += 2
        rig.center.receiveHook(bash("session-b"), requestId: second) { replies[second] = $0 }
        rig.now += 2
        rig.center.receiveHook(bash(), requestId: third) { replies[third] = $0 }
        XCTAssertEqual(rig.center.waitingRows.map(\.id), [desk, "session-b"])
        rig.center.selectRequest(nil)
        rig.center.pageVisible = true
        XCTAssertNil(rig.center.displayedRequest)
        XCTAssertNil(rig.center.armedAt(first))

        rig.center.selectRequest(first)
        rig.now += ClaudeCenter.cardArmingDelay
        rig.center.selectRequest(second)
        rig.center.choose(first, .allowOnce)
        rig.center.choose(second, .allowOnce)
        XCTAssertTrue(replies.isEmpty)
        rig.now += ClaudeCenter.cardArmingDelay
        rig.center.choose(second, .allowOnce)
        XCTAssertEqual(replies, [second: HookResponse.allowOnce()])
        XCTAssertNil(rig.center.displayedRequest, "다른 세션의 카드가 포인터 아래에 자동으로 나타나지 않는다")
        XCTAssertNil(rig.center.armedAt(first))
        rig.center.hookConnectionClosed(first)
        XCTAssertEqual(rig.center.waitingRows.first?.waitingSince, t0 + 4)
        rig.center.hookConnectionClosed(third)
        XCTAssertTrue(rig.center.waitingRows.isEmpty)
    }

    func testPlainTextQuestionWaitsAlongsideApprovalUntilUserReplies() throws {
        let rig = Rig()
        rig.files = [file(status: "idle"), file("second")]
        rig.center.refreshFiles()
        var completions: [String] = []
        rig.center.onSessionDone = { id, _ in completions.append(id) }
        let stop = try XCTUnwrap(HookEvent.parse(Data("""
            {"hook_event_name":"Stop","session_id":"\(desk)","last_assistant_message":"A와 B 중 어느 쪽으로 할까요?"}
            """.utf8)))
        rig.center.receiveHook(stop) { _ in }
        rig.center.receiveMod(.turnComplete(sessionId: desk, reason: "answer", durationMs: 5))
        rig.now += 2
        let approval = UUID()
        rig.center.receiveHook(bash("second"), requestId: approval) { _ in }
        XCTAssertEqual(rig.center.waitingRows.map(\.status), [.replyNeeded, .approval])
        XCTAssertEqual(rig.center.waitingRows.map(\.id), [desk, "second"])
        XCTAssertEqual(rig.center.waitingRows.map(\.questionPreview), ["A와 B 중 어느 쪽으로 할까요?", nil])
        XCTAssertFalse(rig.logs.flatMap { $0.1.values }.contains { $0.contains("어느 쪽") })
        passDoneGrace(rig)
        XCTAssertTrue(completions.isEmpty)
        rig.center.receiveHook(hook("UserPromptSubmit")) { _ in }
        XCTAssertEqual(rig.center.waitingRows.map(\.id), ["second"])
        rig.center.hookConnectionClosed(approval)
    }

    func testHideOnlyCurrentProseAndKeepExplicitRequestsIndependent() throws {
        let rig = Rig()
        rig.files = [file(status: "idle"), file("other", status: "idle")]
        rig.center.refreshFiles()
        func stop(_ id: String) throws {
            let event = try XCTUnwrap(HookEvent.parse(Data("""
                {"hook_event_name":"Stop","session_id":"\(id)","last_assistant_message":"어느 그림을 쓸까요?"}
                """.utf8)))
            rig.center.receiveHook(event) { _ in }
        }
        var answered = 0, finished = 0
        rig.center.onQuestionAnswered = { answered += 1 }
        rig.center.onSessionDone = { _, _ in finished += 1 }
        try stop(desk)
        try stop("other")
        let old = try XCTUnwrap(rig.center.waitingRows.first { $0.id == desk })
        let id = UUID()
        var resolutions = 0
        rig.center.receiveHook(bash(), requestId: id) { _ in resolutions += 1 }
        XCTAssertFalse(rig.center.hideQuestion(old))
        XCTAssertFalse(rig.center.hideQuestion(try XCTUnwrap(rig.center.waitingRows.first { $0.id == desk })))
        XCTAssertEqual(resolutions, 0)
        rig.center.hookConnectionClosed(id)
        XCTAssertTrue(rig.center.hideQuestion(old))
        XCTAssertFalse(rig.center.hideQuestion(old))
        XCTAssertEqual(rig.center.waitingRows.map(\.id), ["other"])
        XCTAssertEqual(rig.center.bubble?.count, 1)
        try stop(desk)
        passDoneGrace(rig)
        XCTAssertEqual(finished, 0)
        rig.now += 1
        rig.center.receiveHook(hook("UserPromptSubmit")) { _ in }
        rig.now += 1
        try stop(desk)
        XCTAssertFalse(rig.center.hideQuestion(old))
        XCTAssertEqual(Set(rig.center.waitingRows.map(\.id)), [desk, "other"])
        XCTAssertEqual(answered, 0)
    }

    func testHiddenQuestionRestoresBeforeNotificationsAndDoesNotHideNextIdenticalTurn() throws {
        let defaults = try makeTestDefaults("hidden-claude-question")
        let rig = Rig()
        var tail: TranscriptSnapshot?
        let question = "Which hiddenword should I choose?"
        func makeCenter() -> ClaudeCenter {
            ClaudeCenter(now: { MainActor.assumeIsolated { rig.now } }, log: { _, _ in },
                         fileSource: { ([file(status: "idle")], []) }, transcriptTail: { _ in tail },
                         hiddenQuestionDefaults: defaults)
        }
        let first = makeCenter()
        first.refreshFiles()
        let stop = try XCTUnwrap(HookEvent.parse(Data("""
            {"hook_event_name":"Stop","session_id":"\(desk)","last_assistant_message":"\(question)"}
            """.utf8)))
        first.receiveHook(stop) { _ in }
        XCTAssertTrue(first.hideQuestion(try XCTUnwrap(first.waitingRows.first)))
        let data = try XCTUnwrap(defaults.data(forKey: "ClaudeHiddenQuestions.v1"))
        let records = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertNotNil(records[desk])
        XCTAssertFalse(String(describing: records).contains("hiddenword"))

        let restored = makeCenter()
        var events = 0
        restored.onWaitingBegan = { events += 1 }
        restored.onSessionDone = { _, _ in events += 1 }
        restored.refreshFiles()
        rig.now += 10
        restored.receiveHook(stop) { _ in } // 기록보다 Stop 재전달이 먼저
        rig.now += ClaudeCenter.doneGrace
        restored.tick()
        XCTAssertTrue(restored.waitingRows.isEmpty)
        tail = TranscriptSnapshot(inFlightTool: nil, plan: [], contextTokens: nil, model: nil)
        tail?.reply = TranscriptReply(at: t0 - 0.2, questionPreview: question)
        let fromDisk = makeCenter()
        fromDisk.onWaitingBegan = { events += 1 }
        fromDisk.refreshFiles()
        XCTAssertTrue(fromDisk.waitingRows.isEmpty)
        XCTAssertNil(fromDisk.bubble)
        XCTAssertEqual(events, 0)
        tail?.userPromptAt = t0 - 2
        tail?.reply = TranscriptReply(at: t0 + 1, questionPreview: question)
        fromDisk.refreshFiles()
        XCTAssertTrue(fromDisk.waitingRows.isEmpty, "Stop 후 쓴 동일한 턴의 기록")
        tail?.userPromptAt = t0 + 2
        tail?.reply = TranscriptReply(at: t0 + 5, questionPreview: question)
        fromDisk.refreshFiles()
        XCTAssertEqual(fromDisk.waitingRows.first?.questionPreview, question)
        XCTAssertEqual(events, 1)
    }

    func testUndoRestoresOnlySelectedQuestionAcrossLateTranscriptAndRelaunch() throws {
        let defaults = try makeTestDefaults("unhide-claude-question")
        let files = [file("a", status: "idle"), file("b", status: "idle")]
        let rig = Rig()
        var tails: [String: TranscriptSnapshot] = [:]
        func center() -> ClaudeCenter {
            ClaudeCenter(now: { MainActor.assumeIsolated { rig.now } }, log: { _, _ in },
                         fileSource: { (files, []) }, transcriptTail: { tails[$0.sessionId] }, hiddenQuestionDefaults: defaults)
        }
        let current = center()
        current.refreshFiles()
        for id in ["a", "b"] {
            let event = try XCTUnwrap(HookEvent.parse(Data("""
                {"hook_event_name":"Stop","session_id":"\(id)","last_assistant_message":"어느 쪽을 쓸까요?"}
                """.utf8)))
            current.receiveHook(event) { _ in }
        }
        let rows = current.waitingRows
        XCTAssertEqual(rows.count, 2)
        for row in rows { XCTAssertTrue(current.hideQuestion(row)) }
        var signals = 0
        current.onWaitingBegan = { signals += 1 }
        current.onQuestionAnswered = { signals += 1 }
        let last = try XCTUnwrap(rows.last)
        for row in rows {
            var tail = TranscriptSnapshot(inFlightTool: nil, plan: [], contextTokens: nil, model: nil)
            tail.userPromptAt = t0 - 3
            tail.reply = TranscriptReply(at: t0 + 1, questionPreview: row.questionPreview)
            tails[row.id] = tail
        }
        current.refreshFiles()
        XCTAssertTrue(current.waitingRows.isEmpty)
        XCTAssertTrue(current.unhideQuestion(last))
        XCTAssertFalse(current.unhideQuestion(last))
        XCTAssertEqual(current.waitingRows.map(\.id), [last.id])
        XCTAssertEqual(current.waitingRows.first?.waitingSince, t0 + 1)
        XCTAssertEqual(current.bubble?.count, 1)
        XCTAssertEqual(signals, 0)

        let relaunched = center()
        relaunched.refreshFiles()
        XCTAssertEqual(relaunched.waitingRows.map(\.id), [last.id])
    }

    func testUndoCannotReviveResolvedOverriddenOrReplacedQuestion() throws {
        let rig = Rig()
        let sessions = ["answered", "approval", "replaced", "ended"]
        rig.files = sessions.map { file($0, status: "idle") }
        rig.center.refreshFiles()
        func stop(_ id: String) throws {
            let event = try XCTUnwrap(HookEvent.parse(Data("""
                {"hook_event_name":"Stop","session_id":"\(id)","last_assistant_message":"어느 쪽을 쓸까요?"}
                """.utf8)))
            rig.center.receiveHook(event) { _ in }
        }
        for id in sessions { try stop(id) }
        let rows = Dictionary(uniqueKeysWithValues: rig.center.waitingRows.map { ($0.id, $0) })
        for row in rows.values { XCTAssertTrue(rig.center.hideQuestion(row)) }
        rig.center.replyAccepted(for: try XCTUnwrap(rows["answered"]))
        let request = UUID()
        rig.center.receiveHook(bash("approval"), requestId: request) { _ in }
        rig.now += 1
        rig.center.receiveHook(hook("UserPromptSubmit", "replaced")) { _ in }
        rig.now += 1
        try stop("replaced")
        let replacement = try XCTUnwrap(rig.center.waitingRows.first { $0.id == "replaced" })
        XCTAssertTrue(rig.center.hideQuestion(replacement))
        rig.center.receiveHook(hook("SessionEnd", "ended")) { _ in }
        for row in rows.values { XCTAssertFalse(rig.center.unhideQuestion(row)) }
        XCTAssertEqual(rig.center.waitingRows.map(\.status), [.approval])
        XCTAssertEqual(rig.center.pending.map(\.id), [request])
        rig.center.hookConnectionClosed(request)
        XCTAssertTrue(rig.center.unhideQuestion(replacement))
    }

    func testOnlySuccessfulFormAnswerAdvancesAfterSettlingAndSuppressesOldWaitFile() {
        let rig = Rig()
        rig.files = [file(status: "waiting")]
        rig.center.refreshFiles()
        rig.center.pageVisible = true
        var replies = 0
        var callbackRows: [[SessionStatus]] = []
        rig.center.onQuestionAnswered = {
            callbackRows.append(rig.center.waitingRows.map(\.status))
            XCTAssertEqual(replies, callbackRows.count)
        }
        let ids = [UUID(), UUID()]
        for id in ids {
            rig.center.receiveHook(hook("PermissionRequest", tool: "AskUserQuestion", input: questionInput),
                                   requestId: id) { _ in replies += 1 }
        }
        let answer = UserChoice.answer(["어느 곡선?": "Langmuir", "몇 번?": "한 번"])
        rig.center.choose(ids[0], answer)
        rig.now += ClaudeCenter.cardArmingDelay
        rig.center.choose(ids[0], .answer([:]))
        XCTAssertEqual(callbackRows, [])
        for id in ids {
            rig.now += ClaudeCenter.cardArmingDelay
            rig.center.choose(id, answer)
        }
        XCTAssertEqual(callbackRows, [[.question], []])
        rig.center.refreshFiles()
        XCTAssertTrue(rig.center.waitingRows.isEmpty)
        XCTAssertNil(rig.center.bubble)
        rig.files = [SessionFile(pid: 1, sessionId: desk, cwd: "/tmp", status: "waiting", waitingFor: "desktop",
                                 statusUpdatedAt: rig.now, entrypoint: "claude-desktop")]
        rig.center.refreshFiles()
        XCTAssertEqual(rig.center.waitingRows.map(\.status), [.needsDesktop("desktop")])
        let third = UUID()
        rig.center.receiveHook(hook("PermissionRequest", tool: "AskUserQuestion", input: questionInput), requestId: third) { _ in }
        rig.center.hookConnectionClosed(third)
        XCTAssertEqual(callbackRows.count, 2)
    }

    func testDesktopWaitCanBeHiddenUntilItChanges() throws {
        let rig = Rig()
        func wait(at: Date) {
            rig.files = [SessionFile(pid: 1, sessionId: desk, cwd: "/tmp", status: "waiting", waitingFor: "desktop",
                                     statusUpdatedAt: at, entrypoint: "claude-desktop")]
            rig.center.refreshFiles()
        }
        wait(at: rig.now)
        let row = try XCTUnwrap(rig.center.waitingRows.first)
        XCTAssertTrue(rig.center.canHide(row))
        let request = UUID()
        rig.center.receiveHook(bash(), requestId: request) { _ in }
        XCTAssertFalse(rig.center.canHide(row), "노치가 답을 쥔 요청은 지우지 않는다")
        XCTAssertFalse(rig.center.hideQuestion(row))
        rig.center.hookConnectionClosed(request)

        XCTAssertTrue(rig.center.hideQuestion(row))
        XCTAssertFalse(rig.center.hideQuestion(row))
        rig.center.refreshFiles()
        XCTAssertTrue(rig.center.waitingRows.isEmpty)
        XCTAssertNil(rig.center.bubble)
        XCTAssertTrue(rig.center.unhideQuestion(row))
        XCTAssertEqual(rig.center.waitingRows.map(\.status), [.needsDesktop("desktop")])

        XCTAssertTrue(rig.center.hideQuestion(row))
        rig.now += 5
        wait(at: rig.now)
        XCTAssertEqual(rig.center.waitingRows.map(\.id), [desk], "다음 대기는 새로 알린다")
        XCTAssertFalse(rig.center.unhideQuestion(row))
    }

    // MARK: 데스크탑에서 답한 승인 창

    func testDesktopAnswerClosesCardBeforeToolFinishes() {
        let rig = Rig()
        var replies: [Data] = []
        var empty: [Bool] = []
        rig.center.onQueueEmptyChanged = { empty.append($0) }
        rig.center.receiveHook(bash()) { replies.append($0) }
        rig.center.desktopAnswered(.init(hostSessionId: "local_demo", tool: "Bash", promptedAt: t0 - 1))
        XCTAssertTrue(rig.center.pending.isEmpty)
        XCTAssertEqual(replies, [HookResponse.noDecision], "노치는 허용을 대신 보내지 않는다")
        XCTAssertEqual(empty, [false, true])
        rig.center.receiveHook(bash(name: "PostToolUse")) { _ in }
        XCTAssertEqual(replies.count, 1)
    }

    func testDesktopAnswerIgnoresOtherSessionToolAndOldPrompt() {
        let rig = Rig()
        rig.center.receiveHook(bash()) { _ in }
        rig.center.desktopAnswered(.init(hostSessionId: "local_other", tool: "Bash", promptedAt: t0))
        rig.center.desktopAnswered(.init(hostSessionId: "local_demo", tool: "Edit", promptedAt: t0))
        rig.center.desktopAnswered(.init(hostSessionId: "local_demo", tool: "Bash", promptedAt: t0 - 60))
        XCTAssertEqual(rig.center.pending.count, 1)
    }

    func testDesktopAnswerLeavesParallelRequestsItCannotTellApart() {
        let rig = Rig()
        rig.center.receiveHook(bash()) { _ in }
        rig.center.receiveHook(hook("PermissionRequest", tool: "Bash", input: .object(["command": .string("pwd")]))) { _ in }
        rig.center.desktopAnswered(.init(hostSessionId: "local_demo", tool: "Bash", promptedAt: t0))
        XCTAssertEqual(rig.center.pending.count, 2)
    }

    /// 노치에서 답해도 데스크탑은 그 승인 창을 `aborted` 로 적는다. 뒤늦은 그 줄이 바로 다음 요청을 닫으면 안 된다.
    func testLateLogLineOfNotchAnswerSparesNextRequest() throws {
        let rig = Rig()
        rig.center.receiveHook(bash()) { _ in }
        showArmed(rig)
        rig.center.choose(try XCTUnwrap(rig.center.pending.first).id, .allowOnce)
        XCTAssertTrue(rig.center.pending.isEmpty)
        rig.now = t0 + 2
        rig.center.receiveHook(bash()) { _ in }
        rig.center.desktopAnswered(.init(hostSessionId: "local_demo", tool: "Bash", promptedAt: t0))
        XCTAssertEqual(rig.center.pending.count, 1, "첫 요청의 줄이다")
        rig.center.desktopAnswered(.init(hostSessionId: "local_demo", tool: "Bash", promptedAt: t0 + 2))
        XCTAssertTrue(rig.center.pending.isEmpty)
    }

    /// 병렬 요청이라 못 가린 줄은 훅이 닫은 요청과 짝지어, 남은 요청의 줄은 그대로 통한다.
    func testParallelRequestsCloseOneByOne() {
        let rig = Rig()
        rig.center.receiveHook(bash()) { _ in }
        rig.center.receiveHook(hook("PermissionRequest", tool: "Bash", input: .object(["command": .string("pwd")]))) { _ in }
        let line = DesktopPermissionLog.Answer(hostSessionId: "local_demo", tool: "Bash", promptedAt: t0)
        rig.center.desktopAnswered(line)
        rig.center.receiveHook(bash(name: "PostToolUse")) { _ in }
        XCTAssertEqual(rig.center.pending.count, 1)
        rig.center.desktopAnswered(line)
        XCTAssertTrue(rig.center.pending.isEmpty)
    }

    func testLongWaitTicksSlowlyUntilDeadline() {
        let rig = Rig()
        rig.center.receiveHook(bash()) { _ in }
        XCTAssertFalse(rig.center.needsFastTick)
        rig.now = t0 + 43_180
        XCTAssertTrue(rig.center.needsFastTick)
    }
}
