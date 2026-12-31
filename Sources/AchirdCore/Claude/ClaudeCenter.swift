import Foundation
import Observation

/// 훅·mod·세션 파일을 받아 승인 대기열과 세션 목록을 들고, 훅 연결에 정확히 한 번 답한다.
/// 소켓·파일 감시는 엣지(AchirdNotch)가 하고 여기에는 값과 시각만 들어온다.
/// 노치는 사용자가 누르지 않은 허용·거절을 보내지 않는다. 누르지 않고 닫힌 요청에는 `HookResponse.noDecision`.
@MainActor @Observable
public final class ClaudeCenter {
    /// 급한 순 세션 목록. 기준은 세션 파일이다.
    public private(set) var rows: [SessionRow] = []
    public private(set) var memoryBankWorking = false
    /// 한 세션은 한 줄만 보이며, 여러 요청이 있으면 가장 먼저 기다리기 시작한 시각을 쓴다.
    public private(set) var waitingRows: [SessionRow] = []
    @ObservationIgnored private var lockedAt: Date?
    private var lastAbsence: ClosedRange<Date>?

    public var questionsWhileAway: [SessionRow] {
        guard let lastAbsence else { return [] }
        return waitingRows.filter { row in
            guard let since = row.waitingSince else { return false }
            return lastAbsence.lowerBound < since && lastAbsence.contains(since)
        }
    }

    public func screenLocked() {
        guard acceptsRequests, lockedAt == nil else { return }
        lockedAt = now()
        lastAbsence = nil
    }

    public func screenUnlocked() {
        guard let start = lockedAt else { return }
        lockedAt = nil
        let end = now()
        if end > start { lastAbsence = start...end }
    }
    /// 활동 중인 세션이 없으면 nil(거품 없음).
    public private(set) var bubble: BubbleSummary?
    /// 거품의 점·테두리. 끝나거나 오류로 멈춘 세션도 잠시 담는다.
    public private(set) var bubbleState = AgentBubbleState()
    @ObservationIgnored private var endedDismissedAt: Date?
    /// 끝나거나 멈춘 세션의 표시를 위성에서 지운다. 나중에 새로 끝나거나 멈추면 다시 나온다.
    public func dismissEnded() {
        endedDismissedAt = now()
        recompute()
    }
    /// 끝남을 확인한 마지막 시각(거품의 체크 신호).
    public private(set) var finishedAt: Date?
    public private(set) var limits: [LimitRow] = []
    /// 한 시간 안에 다 쓸 것 같은 한도("5시간"). 없으면 nil.
    public private(set) var limitAboutToRunOut: String?
    /// 노치가 들고 있는 승인·질문 요청(먼저 온 순).
    public var pending: [PendingRequest] { queue.pending }
    private enum CardSelection: Equatable { case automatic, list, request(UUID) }
    private var selection = CardSelection.automatic
    public var displayedRequest: PendingRequest? {
        switch selection {
        case .automatic: queue.pending.first
        case .list: nil
        case .request(let id): queue.pending.first { $0.id == id }
        }
    }
    public let stats = ClaudeStats()
    /// 오늘의 기록. 세션 목록에 있는 세션만 센다.
    public private(set) var dayLog: ClaudeDayLog
    /// 지금 일하는 세션이 일을 시작한 시각. 뒤에서 도는 하위 작업을 기다리는 동안도 일하는 중이다.
    private var workingSince: [String: Date] = [:]
    /// 지금 작업을 시킨 시각. `workingSince` 와 달리 승인·질문에 막힌 시간도 이어서 센다(줄에 보이는 "12분").
    @ObservationIgnored private var taskSince: [String: Date] = [:]
    /// 마지막 작업에 걸린 시간. 다음 작업이 시작되면 비운다.
    @ObservationIgnored private var taskTook: [String: TimeInterval] = [:]
    /// 하위 작업을 기다리며 쉬는 세션 → 하위 작업의 마지막 신호 시각.
    @ObservationIgnored private var awaitingAgents: [String: Date] = [:]
    @ObservationIgnored private var lastTick: Date?
    /// 승인·질문에 막혀 멈춘 일. 답이 나면 시간을 다시 잰다.
    @ObservationIgnored private var blockedWork: Set<String> = []
    /// 하위 작업이 이만큼 조용하면 깨우는 턴 없이 끝난 것으로 보고 마지막 신호까지만 센다.
    /// shortcut: 하위 작업의 도구 하나가 이보다 오래 돌면 다음 턴까지의 시간이 빠진다. 도구 끝남 신호를 따로 세면 풀린다.
    static let agentSilenceLimit: TimeInterval = 15 * 60
    @ObservationIgnored private let saveDayLog: (ClaudeDayLog) -> Void
    public func weekTotals() -> [ClaudeDayLog.DayTotal] { dayLog.week(now: now(), running: Array(workingSince.values)) }
    public func daySummary() -> ClaudeDayLog.Summary { dayLog.summary(now: now(), running: Array(workingSince.values)) }

    /// 카드를 보일 Claude 페이지가 있는가(연동 켬 + 페이지 켬, R17). 거짓이면 새 요청에는 바로 `noDecision` 이고
    /// (대기열·붙잡기·자동 펼침 없음), 거짓이 되는 순간 대기 중인 요청도 결정 없음으로 닫는다.
    @ObservationIgnored public var acceptsRequests = true {
        didSet {
            guard !acceptsRequests, oldValue else { return }
            lockedAt = nil
            lastAbsence = nil
            let resolved = queue.dropAll(.pageHidden)
            recompute()
            settle(resolved)
        }
    }

    /// 카드가 처음 보인 뒤 누름을 받기까지(R18). 연속 요청·화면 전환 때 다른 것을 누르려던 클릭이 결정이 되지 않게.
    public static let cardArmingDelay: TimeInterval = 0.5

    /// Claude 페이지가 펼친 노치의 지금 페이지다. 실제 선택한 카드만 누를 수 있다.
    /// 페이저는 모든 페이지를 뷰 트리에 두므로 뷰의 onAppear 로는 화면에 보였는지 알 수 없다.
    public var pageVisible = false {
        didSet {
            guard pageVisible != oldValue else { return }
            if !pageVisible {
                shownAt.removeAll()
                selection = .automatic
            }
            updateVisibleCard()
        }
    }

    /// 훅을 받는 로컬 서버가 멈춘 이유. 돌고 있거나 꺼 두었으면 nil.
    public var connectionProblem: String?

    /// 새 요청이 대기열에 들었다(노치를 펼칠 때).
    @ObservationIgnored public var onNeedsAttention: (() -> Void)?
    /// 대기열이 비었다(true) / 찼다(false). 바뀔 때만.
    @ObservationIgnored public var onQueueEmptyChanged: ((Bool) -> Void)?
    /// 요청에 답이 났다(노치에서 눌렀거나 데스크탑에서 답함). 시간 초과·세션 종료는 부르지 않는다. `onQueueEmptyChanged` 보다 먼저.
    @ObservationIgnored public var onAnswered: ((_ denied: Bool) -> Void)?
    /// 데스크탑 세션의 메인 턴이 답으로 끝났다(세션 id, 제목). 같은 턴은 한 번만.
    @ObservationIgnored public var onSessionDone: ((_ sessionId: String, _ title: String) -> Void)?
    /// 5시간·주간 한도가 90% 를 넘었다. 초기화돼 내려갈 때까지 한도마다 한 번만.
    @ObservationIgnored public var onLimitNear: ((LimitRow) -> Void)?
    /// 90% 를 넘겼던 한도가 초기화됐다. 값은 한도 이름("5시간").
    @ObservationIgnored public var onLimitReset: ((_ label: String) -> Void)?
    @ObservationIgnored private var limitNotice = LimitNotice()
    /// 끝남 유예처럼 1초 주기가 필요해진 순간 틱 루프를 바로 깨운다.
    @ObservationIgnored public var onNeedsFastTick: (() -> Void)?
    /// 승인은 12시간까지 기다리므로 마감 직전에만 1초 주기로 본다.
    public var needsFastTick: Bool {
        !pendingDone.isEmpty || queue.pending.contains { $0.deadline.timeIntervalSince(now()) < 30 }
    }
    @ObservationIgnored public var onQuestionAnswered: (() -> Void)?
    @ObservationIgnored public var onWaitingBegan: (() -> Void)?

    private var queue = RequestQueue()
    @ObservationIgnored private var board = SessionBoard()
    @ObservationIgnored private let hiddenQuestionDefaults: UserDefaults?
    private static let hiddenQuestionKey = "ClaudeHiddenQuestions.v1"
    @ObservationIgnored private var files: [SessionFile] = []
    /// 답을 기다리는 훅 연결. 꺼내고 부르므로 한 번만 답한다.
    @ObservationIgnored private var waiters: [UUID: Waiter] = [:]
    /// 요청 id → 카드가 보이기 시작한 시각(무장 기준). 페이지가 가려지면 지운다. 카드 뷰가 `armedAt` 으로 본다.
    private var shownAt: [UUID: Date] = [:]
    /// 받은 뒤 카드가 보이기까지 지연을 이미 잰 요청(다시 보여도 한 번만 잰다).
    @ObservationIgnored private var latencyMeasured: Set<UUID> = []
    /// 끝남을 이미 알린 세션. 다음 턴이 시작되면 뺀다(`Stop` 과 mod `turn.complete` 가 둘 다 와도 한 번).
    @ObservationIgnored private var doneNoticed: Set<String> = []
    /// 훅 이벤트를 한 번이라도 보낸 세션. 이 세션들의 끝남은 `Stop` 으로만 판정한다.
    @ObservationIgnored private var hookSessions: Set<String> = []
    /// 메인이 멈춘 시각(세션 id → 시각). `doneGrace` 안에 같은 세션의 다음 턴이 시작되지 않으면 `tick` 이 끝남을 알린다.
    @ObservationIgnored private var pendingDone: [String: Date] = [:]
    /// 멈춘 뒤 끝남을 알리기까지 기다리는 시간. 몇 초 간격으로 끝난 서브에이전트들의 알림 턴이 이어 붙거나
    /// 다른 Stop 훅이 멈춤을 막아 작업이 이어지면, 그 사이 다음 턴이 시작돼 알림이 취소된다.
    public static let doneGrace: TimeInterval = 3
    /// 유예가 지난 뒤로 이만큼 넘게 틱이 없었으면(연동 끔·잠자기) 그 끝남은 알리지 않는다.
    public static let doneStaleAfter: TimeInterval = 10

    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let log: (String, [String: String]) -> Void
    @ObservationIgnored private let fileSource: () -> (files: [SessionFile], meta: [DesktopSessionMeta])
    @ObservationIgnored private let transcriptTail: (SessionFile) -> TranscriptSnapshot?
    @ObservationIgnored private let readConversationTail: @Sendable (SessionFile) throws -> Data

    private struct Waiter {
        let reply: (Data) -> Void
        let receivedAt: Date
    }

    /// `log(event, fields)` — 엣지가 `EventLog.log("claude", …)` 로 잇는다. 필드에는 종류·길이·세션 id 앞 8자·도구 이름·결과·지연만.
    public init(now: @escaping @Sendable () -> Date,
                log: @escaping (String, [String: String]) -> Void,
                fileSource: @escaping () -> (files: [SessionFile], meta: [DesktopSessionMeta]),
                transcriptTail: @escaping (SessionFile) -> TranscriptSnapshot?,
                readConversationTail: @escaping @Sendable (SessionFile) throws -> Data = { _ in Data() },
                hiddenQuestionDefaults: UserDefaults? = nil,
                dayLog: ClaudeDayLog = ClaudeDayLog(), saveDayLog: @escaping (ClaudeDayLog) -> Void = { _ in }) {
        self.dayLog = dayLog
        self.saveDayLog = saveDayLog
        self.now = now
        self.log = log
        self.fileSource = fileSource
        self.transcriptTail = transcriptTail
        self.readConversationTail = readConversationTail
        self.hiddenQuestionDefaults = hiddenQuestionDefaults
        if let data = hiddenQuestionDefaults?.data(forKey: Self.hiddenQuestionKey),
           let hidden = try? PropertyListDecoder().decode([String: SessionBoard.HiddenQuestion].self, from: data) {
            board.hiddenQuestions = hidden
        }
    }

    // MARK: 받기

    public func conversation(for target: ClaudeContextQuestion) async -> ClaudeConversationPair? {
        guard let source = contextSource(for: target) else { return nil }
        let pair = await Self.readPair(source, using: readConversationTail)
        guard !Task.isCancelled, let current = contextSource(for: target), current.question == source.question,
              current.start == source.start, current.file.pid == source.file.pid, current.file.cwd == source.file.cwd,
              current.file.hostSessionId == source.file.hostSessionId else { return nil }
        return pair
    }

    private typealias ContextSource = (file: SessionFile, question: TranscriptQuestion, start: Date?)

    private func contextSource(for target: ClaudeContextQuestion) -> ContextSource? {
        let id: String
        let question: TranscriptQuestion
        let start: Date?
        switch target {
        case let .reply(sessionID, since, preview):
            guard waitingRows.contains(where: { $0.id == sessionID && $0.status == .replyNeeded
                && $0.waitingSince == since && $0.questionPreview == preview }) else { return nil }
            id = sessionID
            question = .reply(since: since, preview: preview)
            start = board.contextStart(for: id, reply: true)
        case .request(let requestID):
            guard let request = displayedRequest, request.id == requestID, request.summary.kind == .question,
                  request.event.agentId == nil, let input = request.event.toolInput else { return nil }
            id = request.event.sessionId
            question = .ask(received: request.receivedAt, input: input, toolID: request.event.toolUseId)
            start = board.contextStart(for: id, reply: false)
        }
        guard let file = files.first(where: { $0.sessionId == id && $0.entrypoint == "claude-desktop" }) else { return nil }
        return (file, question, start)
    }

    @concurrent private static func readPair(_ source: ContextSource, using read: @Sendable (SessionFile) throws -> Data) async -> ClaudeConversationPair? {
        guard !Task.isCancelled, let data = try? read(source.file) else { return nil }
        return TranscriptTail.conversation(in: data, sessionID: source.file.sessionId, question: source.question, turnStart: source.start)
    }

    /// 훅 이벤트 하나. `PermissionRequest` 는 결정·드롭까지 기다렸다 그 본문을 돌려주고, 그 밖은 바로 빈 본문.
    public func receiveHook(_ e: HookEvent) async -> Data {
        await withCheckedContinuation { continuation in
            receiveHook(e) { continuation.resume(returning: $0) }
        }
    }

    /// 엣지용: 대기열 판정·닫기를 지금 끝내고 답은 `reply` 로 정확히 한 번 준다. 요청이 아닌 이벤트는 닫기(`observe`)를 마친 뒤
    /// 바로 답하므로 받은 순서대로 처리된다. `requestId` 는 연결 쪽 id(끊기면 `hookConnectionClosed(requestId)`).
    public func receiveHook(_ e: HookEvent, requestId: UUID = UUID(), reply: @escaping (Data) -> Void) {
        stats.hookEvents += 1
        var fields = ["name": e.name, "session": String(e.sessionId.prefix(8))]
        if let tool = e.toolName { fields["tool"] = tool }
        log("hook", fields)
        hookSessions.insert(e.sessionId)

        // /clear 뒤에는 세션 id 가 바뀌고 mod 의 session.start 도 오지 않는다. 처음 보는 id 면 파일을 다시 읽어 본다.
        if Self.refreshesUnknown.contains(e.name), !files.contains(where: { $0.sessionId == e.sessionId }) { refreshFiles(readsTranscripts: false) }
        if e.name == "Stop", e.agentId == nil, !e.hasLastAnswer || board.hiddenQuestions[e.sessionId] != nil,
           let file = files.first(where: { $0.sessionId == e.sessionId }) { refreshTranscript(for: file) }
        if e.agentId == nil {
            switch e.name {
            case "UserPromptSubmit": workStarted(e.sessionId)
            case "PreToolUse": awaitingAgents[e.sessionId] = nil
            case "StopFailure", "SessionEnd":
                workEnded(e.sessionId, at: pendingDone[e.sessionId] ?? now(), finished: pendingDone[e.sessionId] != nil)
            case "Stop" where e.runningAgentTasks > 0: awaitingAgents[e.sessionId] = now()
            default: break
            }
        } else if awaitingAgents[e.sessionId] != nil {
            awaitingAgents[e.sessionId] = now()
        }
        board.apply(e, now: now())
        if e.name == "UserPromptSubmit", e.agentId == nil { doneNoticed.remove(e.sessionId) }
        if e.agentId == nil, e.name == "UserPromptSubmit" || e.name == "PreToolUse" { pendingDone.removeValue(forKey: e.sessionId) }

        guard e.name == Self.permissionRequest else {
            // 요청 자체로는 닫기를 보지 않는다(R6).
            let resolved = queue.observe(e)
            recompute()
            settle(resolved)
            // 서브에이전트·워크플로가 아직 돌면 메인은 끝난 게 아니라 그 결과를 기다리며 쉬는 중이다. 마지막 결과를 받고 멈출 때 알린다.
            // 바로 알리지 않고 `doneGrace` 동안 다음 턴이 시작되는지 본다(`tick`).
            if e.name == "Stop", e.agentId == nil {
                if e.runningAgentTasks == 0 {
                    pendingDone[e.sessionId] = now()
                    onNeedsFastTick?()
                } else {
                    pendingDone.removeValue(forKey: e.sessionId)
                }
            }
            // `PreCompact` 훅의 stdout 은 압축 요약 지시로 들어간다. `{}` 도 보내지 않고 빈 본문이어야 한다.
            reply(Data())
            return
        }
        // 데스크탑이 아닌 세션(CLI·헤드리스)은 노치가 맡지 않는다. Claude Code 가 제 창을 쓴다.
        guard acceptsRequests else {
            log("approval", ["result": DropReason.pageHidden.rawValue, "latencyMs": "0"])
            reply(HookResponse.noDecision)
            return
        }
        guard files.contains(where: { $0.sessionId == e.sessionId && $0.entrypoint == "claude-desktop" }),
              waiters[requestId] == nil else {
            log("approval", ["result": "notDesktop", "latencyMs": "0"])
            reply(HookResponse.noDecision)
            return
        }
        let wasEmpty = queue.pending.isEmpty
        let request = queue.enqueue(e, now: now(), id: requestId)
        waiters[request.id] = Waiter(reply: reply, receivedAt: request.receivedAt)
        recompute()
        if wasEmpty { onQueueEmptyChanged?(false) }
        onNeedsFastTick?()
        onNeedsAttention?()
    }

    public func receiveMod(_ e: ModEvent) {
        stats.modEvents += 1
        switch e {
        case .start(let id, _, _, _), .turnStart(let id):
            if !files.contains(where: { $0.sessionId == id }) { refreshFiles(readsTranscripts: false) }
            if case .turnStart = e {
                workStarted(id)
                doneNoticed.remove(id)
                pendingDone.removeValue(forKey: id)
            }
        case .turnComplete(let id, "answer", _):
            if let file = files.first(where: { $0.sessionId == id }) { refreshTranscript(for: file) }
        case .turnComplete(let id, _, _):
            workEnded(id, at: now(), finished: false)
        case .measure(_, _, let limits):
            if let five = limits.first(where: { $0.kind == "five_hour" }), dayLog.addLimit(five.percentUsed, at: now()) { saveDayLog(dayLog) }
        default:
            break
        }
        board.apply(e, now: now())
        recompute()
        // 훅이 오는 세션은 `Stop` 만 보고 알린다(남은 백그라운드 작업을 `Stop` 만 알려 주고, 두 신호는 도착 순서가 제각각).
        // mod 의 턴 끝은 훅이 설치되지 않은 세션의 대비책이다.
        if case .turnComplete(let id, "answer", _) = e, !hookSessions.contains(id), pendingDone[id] == nil {
            pendingDone[id] = now()
            onNeedsFastTick?()
        }
    }

    /// 세션 파일·데스크탑 메타·대화 기록 꼬리를 메인에서 다시 읽는다. 훅을 받는 길에서는 꼬리를 읽지 않는다
    /// (세션 13개에 약 0.1초 막힌다. 꼬리는 2초 폴링이 백그라운드에서 채운다).
    public func refreshFiles(readsTranscripts: Bool = true) {
        let loaded = fileSource()
        let filtered = loaded.files.filter { !$0.isMemoryBankWorker }
        var tails: [String: TranscriptSnapshot] = [:]
        if readsTranscripts { for file in filtered {
            if let snapshot = transcriptTail(file) { tails[file.sessionId] = snapshot }
        } }
        applyDiskSnapshot(allFiles: loaded.files, meta: loaded.meta, tails: tails)
    }

    /// 백그라운드에서 읽은 세션 파일·메타·대화 꼬리 스냅숏을 메인 액터 상태에 반영한다.
    public func applyDiskSnapshot(allFiles: [SessionFile], meta: [DesktopSessionMeta], tails: [String: TranscriptSnapshot]) {
        stats.fileEvents += 1
        let working = allFiles.contains { $0.status == "busy" && $0.isMemoryBankWorker }
        if working != memoryBankWorking { memoryBankWorking = working }
        files = allFiles.filter { !$0.isMemoryBankWorker }
        board.apply(files: files, meta: meta)
        let activeIDs = Set(files.map(\.sessionId)).union(pending.map(\.event.sessionId)).union(pendingDone.keys)
        doneNoticed.formIntersection(activeIDs)
        hookSessions.formIntersection(activeIDs)
        // 방금 시작한 세션은 그 파일이 생기기 전에 읽은 목록에 없을 수 있다.
        let gone = workingSince.filter { !activeIDs.contains($0.key) && now().timeIntervalSince($0.value) > 5 }
        for id in gone.keys { workingSince[id] = nil }
        taskSince = taskSince.filter { activeIDs.contains($0.key) || now().timeIntervalSince($0.value) <= 5 }
        taskTook = taskTook.filter { activeIDs.contains($0.key) }
        awaitingAgents = awaitingAgents.filter { activeIDs.contains($0.key) || workingSince[$0.key] != nil }
        blockedWork.formIntersection(activeIDs)
        for file in files {
            if let snapshot = tails[file.sessionId] { board.apply(transcript: snapshot, sessionId: file.sessionId) }
        }
        recompute()
    }

    private func refreshTranscript(for file: SessionFile) {
        if let snapshot = transcriptTail(file) { board.apply(transcript: snapshot, sessionId: file.sessionId) }
    }

    /// 1초마다: 마감이 지난 요청을 닫고 시각에 따른 상태(끝남·오래됨)를 다시 계산하고, 멈춘 뒤 유예가 지난 세션의 끝남을 알린다.
    public func tick() {
        skipSleep()
        let resolved = queue.expire(now: now())
        recompute()
        settle(resolved)
        let due = pendingDone.filter { now().timeIntervalSince($0.value) >= Self.doneGrace }.sorted { $0.key < $1.key }
        for (id, stoppedAt) in due {
            pendingDone.removeValue(forKey: id)
            workEnded(id, at: stoppedAt, finished: true)
            // 연동을 껐다 켜거나 잠자기에서 깨어나 틱이 늦게 돌면 오래전 턴이다. 알리지 않고 버린다.
            if now().timeIntervalSince(stoppedAt) < Self.doneGrace + Self.doneStaleAfter { sessionDone(id) }
        }
    }

    /// 잠자기 동안은 틱이 없었다. 그 사이는 일한 시간에서 뺀다.
    private func skipSleep() {
        let t = now()
        defer { lastTick = t }
        guard let last = lastTick, t.timeIntervalSince(last) > 120 else { return }
        for (id, start) in workingSince where start < last {
            dayLog.addWork(from: start, to: last, finished: false)
            workingSince[id] = t
        }
        for (id, start) in taskSince where start < last { taskSince[id] = start + t.timeIntervalSince(last) }
    }

    // MARK: 사용자·연결

    public func replyAccepted(for row: SessionRow) {
        board.replyAccepted(for: row)
        recompute()
    }

    /// 노치에서 지울 수 있는 대기인가. 노치가 답을 쥐고 있는 승인·질문 요청은 답하거나 Claude 에서 처리해야 닫힌다.
    public func canHide(_ row: SessionRow) -> Bool {
        switch row.status {
        case .replyNeeded, .needsDesktop: !pending.contains { $0.event.sessionId == row.id }
        default: false
        }
    }

    @discardableResult public func hideQuestion(_ row: SessionRow) -> Bool {
        if case .needsDesktop = row.status {
            guard canHide(row), board.setFileWaitHidden(true, for: row) else { return false }
            recompute()
            return true
        }
        guard row.status == .replyNeeded, let since = row.waitingSince, let preview = row.questionPreview,
              waitingRows.contains(where: { $0.id == row.id && $0.status == .replyNeeded &&
                  $0.waitingSince == since && $0.questionPreview == preview }) else { return false }
        board.hideQuestion(sessionID: row.id, since: since, preview: preview)
        saveHiddenQuestions()
        recompute()
        return true
    }

    @discardableResult public func unhideQuestion(_ row: SessionRow) -> Bool {
        if case .needsDesktop = row.status {
            guard board.setFileWaitHidden(false, for: row) else { return false }
            recompute(notifyWaitingBegan: false)
            return true
        }
        guard board.unhideQuestion(row, pending: pending, now: now()) else { return false }
        saveHiddenQuestions()
        recompute(notifyWaitingBegan: false)
        return true
    }

    private func saveHiddenQuestions() {
        if let defaults = hiddenQuestionDefaults, let data = try? PropertyListEncoder().encode(board.hiddenQuestions) {
            defaults.set(data, forKey: Self.hiddenQuestionKey)
        }
    }

    /// 거품에 포인터를 올리거나 카드에서 돌아오면 nil, 목록에서 요청을 고르면 그 요청의 id.
    public func selectRequest(_ id: UUID?) {
        if let id, !queue.pending.contains(where: { $0.id == id }) { return }
        selection = id.map(CardSelection.request) ?? .list
        updateVisibleCard()
    }

    /// 노치 카드에서 누른 선택. 카드 종류와 맞지 않거나 질문 답이 모자라면 무시하고 요청은 남는다.
    /// 질문 답은 그 요청의 질문 글자마다 빈 칸 없는 답이 하나씩이어야 한다(R7).
    /// 카드가 보이지 않았거나 보인 지 `cardArmingDelay` 가 지나지 않았으면 무시한다(R18).
    public func choose(_ id: UUID, _ c: UserChoice) {
        guard let request = displayedRequest, request.id == id, let shown = shownAt[id],
              now().timeIntervalSince(shown) >= Self.cardArmingDelay else { return }
        if case .answer(let answers) = c {
            guard Self.answersComplete(answers, for: request) else { return }
        }
        guard let resolution = queue.choose(id, c) else { return }
        if case .answer = c { board.formAnswered(in: request.event.sessionId) }
        recompute()
        settle([resolution])
        if case .answer = c { onQuestionAnswered?() }
    }

    /// 훅 연결이 답을 받기 전에 끊겼다(Claude Code 가 끊었거나 종료). 이미 답한 id 면 아무것도 안 한다.
    public func hookConnectionClosed(_ id: UUID) {
        guard let resolution = queue.hookGone(id) else { return }
        recompute()
        settle([resolution])
    }

    /// 데스크탑 앱에서 승인 창에 답했다(`DesktopPermissionLog`). 도구가 끝나기를 기다리지 않고 카드를 바로 닫는다.
    public func desktopAnswered(_ answer: DesktopPermissionLog.Answer) {
        let sessions = Set(files.filter { $0.hostSessionId == answer.hostSessionId }.map(\.sessionId))
        guard let request = queue.pending.first(where: { sessions.contains($0.event.sessionId) }),
              let resolution = queue.answeredOnDesktop(sessionIds: sessions, tool: answer.tool, promptedAt: answer.promptedAt)
        else { return }
        board.formAnswered(in: request.event.sessionId)
        recompute()
        settle([resolution])
    }

    /// 페이지에서 실제로 보이는 카드의 시각을 한 번 기록한다.
    /// 받은 뒤 지연은 요청마다 한 번만 잰다.
    func cardShown(_ id: UUID) {
        guard displayedRequest?.id == id, let waiter = waiters[id], shownAt[id] == nil else { return }
        shownAt[id] = now()
        guard latencyMeasured.insert(id).inserted else { return }
        stats.recordCardLatency(ms: Self.milliseconds(now().timeIntervalSince(waiter.receivedAt)))
    }

    /// 그 요청의 카드가 누름을 받기 시작하는 시각(보인 시각 + `cardArmingDelay`). 지금 보이지 않으면 nil.
    public func armedAt(_ id: UUID) -> Date? { shownAt[id]?.addingTimeInterval(Self.cardArmingDelay) }

    // MARK: 내부

    /// 해결된 요청마다 결과를 세고 남기고 연결에 답한다. 대기열이 비면 알린다.
    private func settle(_ resolutions: [Resolution]) {
        guard !resolutions.isEmpty else { return }
        for resolution in resolutions {
            guard let waiter = waiters.removeValue(forKey: resolution.id) else { continue }
            shownAt.removeValue(forKey: resolution.id)
            latencyMeasured.remove(resolution.id)
            let result: String
            switch resolution {
            case .answered(_, _, .allowOnce): stats.notchAllow += 1; result = "allowOnce"
            case .answered(_, _, .allowForSession): stats.notchAllow += 1; result = "allowSession"
            case .answered(_, _, .deny): stats.notchDeny += 1; result = "deny"
            case .answered(_, _, .answer): stats.answered += 1; result = "answer"
            case .dropped(_, let why):
                if why == .timedOut { stats.timeout += 1 } else { stats.elsewhere += 1 }
                result = why.rawValue
            }
            log("approval", ["result": result, "latencyMs": String(Self.milliseconds(now().timeIntervalSince(waiter.receivedAt)))])
            waiter.reply(resolution.body)
        }
        let answers = resolutions.compactMap { resolution -> Bool? in
            switch resolution {
            case .answered(_, _, let choice): choice == .deny
            case .dropped(_, .answeredElsewhere): false
            case .dropped: nil
            }
        }
        if let denied = answers.last { onAnswered?(denied) }
        if queue.pending.isEmpty { onQueueEmptyChanged?(true) }
    }

    /// 이미 일하는 중이면(대기열에 더한 말, 하위 작업이 깨운 턴) 처음 시각을 지킨다. 신호 없이 끊긴 지난 일은 버리고 새로 잰다.
    private func workStarted(_ id: String) {
        let alive = pendingDone[id] != nil || awaitingAgents[id] != nil || rows.contains { $0.id == id && $0.status <= .working }
        blockedWork.remove(id)
        awaitingAgents[id] = nil
        if workingSince[id] == nil || !alive { workingSince[id] = now() }
        if taskSince[id] == nil || !alive { taskSince[id] = now() }
        taskTook[id] = nil
    }

    /// `blocked`: 끝난 게 아니라 승인·질문에 막혔다. 작업 시간은 이어서 센다.
    private func workEnded(_ id: String, at end: Date, finished: Bool, blocked: Bool = false) {
        awaitingAgents[id] = nil
        if !blocked, let since = taskSince.removeValue(forKey: id), finished { taskTook[id] = end.timeIntervalSince(since) }
        let wasBlocked = blockedWork.remove(id) != nil
        guard let start = workingSince.removeValue(forKey: id) ?? (wasBlocked && finished ? end : nil),
              rows.contains(where: { $0.id == id }) else { return }
        dayLog.addWork(from: start, to: end, finished: finished)
        saveDayLog(dayLog)
    }

    /// 사용자를 기다리는 시간과 신호 없이 멈춘 뒤의 시간은 일한 시간이 아니다. 줄의 상태와 맞춘다.
    private func reconcileWork(now t: Date) {
        guard !workingSince.isEmpty || !blockedWork.isEmpty else { return }
        for row in rows where pendingDone[row.id] == nil {
            if let quiet = awaitingAgents[row.id] {
                if t.timeIntervalSince(quiet) > Self.agentSilenceLimit { workEnded(row.id, at: quiet, finished: false) }
                continue
            }
            switch row.status {
            case .approval, .question, .needsDesktop, .idle(stale: true):
                guard workingSince[row.id] != nil else { continue }
                workEnded(row.id, at: t, finished: false, blocked: true)
                blockedWork.insert(row.id)
            case .working:
                if blockedWork.remove(row.id) != nil { workingSince[row.id] = t }
            case .idle(stale: false):
                blockedWork.remove(row.id)
                guard let start = workingSince[row.id] else { continue }
                // Esc 로 멈추면 끝남 신호가 오지 않고 세션 파일만 쉬는 중으로 바뀐다.
                let stopped = files.first { $0.sessionId == row.id }?.statusUpdatedAt ?? t
                workEnded(row.id, at: min(max(stopped, start), t), finished: false)
            default: break
            }
        }
    }

    private func sessionDone(_ id: String) {
        guard let row = rows.first(where: { $0.id == id }), row.waitingSince == nil else { return }
        if case .failed = row.status { return }
        guard !board.hidesCurrentQuestion(id),
              doneNoticed.insert(id).inserted else { return }
        finishedAt = now()
        onSessionDone?(id, row.title)
    }

    /// 같은 값은 다시 쓰지 않는다(관찰자가 깨지 않게).
    private func recompute(notifyWaitingBegan: Bool = true) {
        let t = now()
        let p = queue.pending
        var r = board.rows(pending: p, now: t)
        for i in r.indices {
            let id = r[i].id
            switch bubbleStatus(r[i]) {
            case .working: r[i].workingSince = taskSince[id]
            case .done: r[i].took = taskTook[id] ?? taskSince[id].map { (pendingDone[id] ?? t).timeIntervalSince($0) }
            default: break
            }
        }
        if r != rows {
            rows = r
            let waiting = r.filter { $0.waitingSince != nil }.sorted {
                ($0.waitingSince ?? .distantFuture, $0.title, $0.id) < ($1.waitingSince ?? .distantFuture, $1.title, $1.id)
            }
            if waiting != waitingRows {
                let began = waitingRows.isEmpty && !waiting.isEmpty
                waitingRows = waiting
                if began && notifyWaitingBegan { onWaitingBegan?() }
            }
        }
        if p.isEmpty && waitingRows.isEmpty {
            if selection != .automatic { selection = .automatic }
        } else if case .request(let id) = selection, !p.contains(where: { $0.id == id }) {
            selection = .list
        }
        let b = SessionBoard.bubble(of: r)
        if b != bubble { bubble = b }
        let state = AgentBubbleState(r.compactMap { bubbleStatus($0).bubbleDot }, dismissed: endedDismissedAt, now: t)
        if state != bubbleState { bubbleState = state }
        let l = board.limits(now: t)
        for kind in limitNotice.released(l, now: t) { onLimitReset?(SessionBoard.limitLabel(kind)) }
        if l != limits {
            limits = l
            for row in limitNotice.take(l, now: t) { onLimitNear?(row) }
        }
        let running = SessionBoard.limitAboutToRunOut(l, now: t)
        if running != limitAboutToRunOut { limitAboutToRunOut = running }
        reconcileWork(now: t)
        updateVisibleCard()
    }

    /// 거품과 카드에 보일 상태. 하위 작업의 결과를 기다리며 쉬는 세션은 끝난 게 아니라 일하는 중이다.
    public func bubbleStatus(_ row: SessionRow) -> SessionStatus {
        guard awaitingAgents[row.id] != nil else { return row.status }
        return switch row.status {
        case .done, .idle(stale: false): .working
        default: row.status
        }
    }

    private func updateVisibleCard() {
        guard pageVisible else { return }
        guard let id = displayedRequest?.id else {
            if !shownAt.isEmpty { shownAt.removeAll() }
            return
        }
        if shownAt[id] == nil {
            shownAt.removeAll()
            cardShown(id)
        }
    }

    private static func answersComplete(_ answers: [String: String], for request: PendingRequest) -> Bool {
        let questions = request.event.toolInput?["questions"]?.array?.compactMap { $0["question"]?.string } ?? []
        return !questions.isEmpty && Set(answers.keys) == Set(questions)
            && answers.values.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int { Int((max(0, seconds) * 1000).rounded()) }

    private static let permissionRequest = "PermissionRequest"
    /// 처음 보는 세션 id 로 오면 세션 파일을 다시 읽는 이벤트(새 세션·/clear 뒤 첫 입력·승인 요청).
    private static let refreshesUnknown: Set<String> = ["PermissionRequest", "SessionStart", "UserPromptSubmit"]
}
