import Foundation

/// 세션 하나의 상태. 비교 순서 = 선언 순서 = 급한 순.
public enum SessionStatus: Sendable, Equatable, Comparable {
    /// 노치에 승인(또는 요약) 카드가 열려 있다.
    case approval
    /// 노치에 질문 카드가 열려 있다.
    case question
    /// 세션 파일은 `waiting` 인데 노치에 요청이 없다(personOnly, auto 모드에서 훅 허용이 무시된 요청 등). 값은 `waitingFor`.
    case needsDesktop(String?)
    /// 마지막 일반 메시지에서 사용자의 답을 요청했다.
    case replyNeeded
    case working
    case failed(at: Date)
    /// 마지막 메인 턴이 끝난 시각.
    case done(at: Date)
    /// `stale`: `waiting` 이 오래 바뀌지 않은 고아 세션.
    case idle(stale: Bool)

    private var rank: Int {
        switch self {
        case .approval: return 0
        case .question: return 1
        case .needsDesktop: return 2
        case .replyNeeded: return 3
        case .working: return 4
        case .failed: return 5
        case .done: return 6
        case .idle: return 7
        }
    }

    /// 같은 종류끼리는 최근에 끝난 쪽, 오래되지 않은 쪽이 앞.
    public static func < (a: SessionStatus, b: SessionStatus) -> Bool {
        if a.rank != b.rank { return a.rank < b.rank }
        switch (a, b) {
        case (.done(let x), .done(let y)), (.failed(let x), .failed(let y)): return x > y
        case (.idle(let x), .idle(let y)): return !x && y
        default: return false
        }
    }
}

public struct SessionRow: Sendable, Equatable, Identifiable {
    /// 세션 id.
    public let id: String
    public let title: String
    public let status: SessionStatus
    public let waitingSince: Date?
    public let questionPreview: String?
    /// "3 / 5 단계 · <지금 단계 이름>". 작업 목록이 없으면 nil.
    public let stepText: String?
    public let tool: String?
    public let context: ContextFill?
    /// 데스크탑 앱에서 그 세션을 여는 데 쓰는 `local_…`.
    public let hostSessionId: String?
    /// 지금 도는 하위 에이전트 수와 하는 일: "하위 작업 2 · 파일 읽기, 명령 실행". 없으면 nil.
    public internal(set) var agentText: String? = nil
    /// 끝난 턴의 마지막 답. 답을 기다리거나 일하는 중이면 nil.
    public internal(set) var answer: String? = nil
    /// 그 답이 끝난 시각과 끝 조각. 둘 다 있으면 노치에서 이어서 시킬 수 있다.
    public internal(set) var answeredAt: Date? = nil
    var answerAnchor: String? = nil
    /// 오류로 멈춘 이유("한도 도달"). 멈추지 않았거나 모르는 종류면 nil.
    public internal(set) var failureReason: String? = nil
    /// 한도로 멈췄을 때, 거의 다 쓴 한도 중 초기화 시각을 아는 것.
    public internal(set) var failureLimit: LimitRow? = nil
    /// 멈춘 데서 다시 시켜 볼 만한 오류다. 한도로 멈췄으면 풀린 뒤에만 참.
    public internal(set) var canResume = false
    /// 일하는 중이면 이 작업을 시킨 시각, 끝났으면 걸린 시간. 앱을 켜기 전에 시작한 작업은 nil.
    public internal(set) var workingSince: Date? = nil
    public internal(set) var took: TimeInterval? = nil
    /// 대화를 압축하는 중이다. 사용자를 기다리거나 오류로 멈춘 세션에서는 false.
    public internal(set) var isCompacting = false
    public var answerPreview: String? { answer.flatMap(ClaudeAnswer.preview) }

    public func waitTimeText(at now: Date) -> String? {
        guard let waitingSince,
              let minutes = Int(exactly: (now.timeIntervalSince(waitingSince) / 60).rounded(.down)) else { return nil }
        guard minutes > 0 else { return String(localized: "방금") }
        if minutes < 60 { return String(localized: "\(minutes)분 대기") }
        if minutes >= 24 * 60 { return String(localized: "\(minutes / (24 * 60))일 대기") }
        let (hours, remainder) = minutes.quotientAndRemainder(dividingBy: 60)
        return remainder == 0 ? String(localized: "\(hours)시간 대기") : String(localized: "\(hours)시간 \(remainder)분 대기")
    }
}

/// 접힌 노치의 Claude 위성 거품.
public struct BubbleSummary: Sendable, Equatable {
    /// 작업 중 + 승인 + 질문 + 데스크탑 답 필요 세션 수.
    public let count: Int
    public let urgent: SessionStatus?
    /// "Claude 작업 2 · 승인 1". 거품의 접근성 이름으로도 쓴다.
    public let tooltip: String
}

public struct LimitRow: Sendable, Equatable {
    public let kind: String
    /// "5시간" | "주간"
    public let label: String
    public let percent: Double
    public let resetsAt: Date?
    /// 마지막 측정이 `SessionBoard.staleLimitsAfter` 보다 오래됐다.
    public let isStale: Bool

    private static let windows: [String: TimeInterval] = ["five_hour": 5 * 3600, "seven_day": 7 * 86_400]

    /// 이 창에서 지금까지 쓴 평균 속도가 이어질 때 초기화 전에 다 쓰는 시각. 초기화까지 버티면 nil.
    /// 창이 10% 지나기 전에는 몇 번의 요청으로도 크게 흔들려 내지 않는다.
    public func runsOutAt(now: Date) -> Date? {
        guard !isStale, percent > 0, percent < 100, let resetsAt, let window = Self.windows[kind] else { return nil }
        let start = resetsAt.addingTimeInterval(-window)
        let elapsed = now.timeIntervalSince(start)
        guard elapsed >= window * 0.1, now < resetsAt else { return nil }
        let end = start.addingTimeInterval(elapsed * 100 / percent)
        return end < resetsAt ? end : nil
    }
}

/// 세션 파일·데스크탑 메타·훅·mod·대화 기록 꼬리를 모아 세션 목록과 거품·한도를 만든다. 값 타입이고 시각은 인자로만 받는다.
/// 목록의 기준은 세션 파일이다. 파일에 없는 세션의 이벤트는 들고 있다가 파일이 나타나면 쓴다.
public struct SessionBoard: Sendable {
    struct HiddenQuestion: Codable, Sendable {
        let through: Date
        let fingerprint: String

        func matches(_ reply: TranscriptReply, userPromptAt: Date? = nil) -> Bool {
            // Stop보다 나중에 쓴 기록이어도, 앞선 실제 사용자 입력이 같은 턴이면 같은 질문이다.
            guard reply.at <= through || userPromptAt.map({ $0 < through }) == true,
                  let preview = reply.questionPreview else { return false }
            return fingerprint == JSONValue.string(preview).stableHash
        }
    }
    private struct AgentTrack: Sendable {
        var tool: String
        var isRunning: Bool
        var at: Date
    }

    private struct Track: Sendable {
        /// 메인 턴이 시작된 시각. 턴이 끝나면 nil.
        var turnStartedAt: Date?
        var doneAt: Date?
        var failureAt: Date?
        var failureKind: String?
        var compactingSince: Date?
        /// 훅 `PreToolUse`·mod `tool.call` 의 메인 도구.
        var tool: String?
        /// mod 로 받은 작업 목록. 있으면 대화 기록 쪽보다 우선한다.
        var modPlan: [PlanItem]?
        var transcriptPlan: [PlanItem] = []
        var transcriptTool: String?
        var reply: TranscriptReply?
        var replyUserPromptAt: Date?
        var answeredReply: TranscriptReply?
        var answeredFileWait: (at: Date, reason: String?)?
        /// 사용자가 노치에서 지운 데스크탑 대기. 그 대기가 바뀌면(답함·새 요청) 다시 알린다.
        /// shortcut: 메모리에만 두어 앱을 다시 켜면 `staleWaitingAfter` 안의 대기는 한 번 더 보인다. 불편하면 `hiddenQuestions` 처럼 저장한다.
        var hiddenFileWait: Date?
        // 새 입력·오류 뒤 늦게 읽은 이전 턴의 질문이 목록에 되살아나지 않도록 한다.
        var lastReplyUpdate = Date.distantPast

        /// 하위 에이전트마다 마지막으로 쓴 도구. `SubagentStop` 이 오면 빼고, 못 받아도 조용하면 뺀다(`SessionBoard.agentText`).
        var agents: [String: AgentTrack] = [:]

        /// 마지막 메인 턴의 답. 다음 턴이 시작되면 비운다.
        var answer: String?
        var answeredAt: Date?
        var answerAnchor: String?

        var transcriptTokens: Int?
        var context: ContextFill?
        var hostSessionId: String?

        var plan: [PlanItem] { modPlan ?? transcriptPlan }

        mutating func observeReply(_ question: String?, at date: Date, finishing: Bool = false, userPromptAt: Date? = nil) {
            guard date >= lastReplyUpdate else { return }
            lastReplyUpdate = date
            if finishing, reply?.questionPreview == question { return }
            replyUserPromptAt = userPromptAt
            reply = question.map { TranscriptReply(at: date, questionPreview: $0) }
        }
    }

    private var files: [SessionFile] = []
    private var meta: [DesktopSessionMeta] = []
    private var tracks: [String: Track] = [:]

    func contextStart(for id: String, reply: Bool) -> Date? {
        reply ? tracks[id]?.replyUserPromptAt : tracks[id]?.turnStartedAt
    }
    var hiddenQuestions: [String: HiddenQuestion] = [:]
    /// 한도는 계정 공통이라 가장 최근 값 하나만 둔다.
    private var latestLimits: (limits: [RateLimit], at: Date)?

    public init() {}

    mutating func hideQuestion(sessionID: String, since: Date, preview: String) {
        if hiddenQuestions[sessionID] == nil, hiddenQuestions.count >= 512,
           let oldest = hiddenQuestions.min(by: { $0.value.through < $1.value.through })?.key {
            hiddenQuestions.removeValue(forKey: oldest)
        }
        hiddenQuestions[sessionID] = HiddenQuestion(through: since, fingerprint: JSONValue.string(preview).stableHash)
    }

    mutating func unhideQuestion(_ row: SessionRow, pending: [PendingRequest], now: Date) -> Bool {
        guard row.status == .replyNeeded, let hidden = hiddenQuestions[row.id],
              hidden.through == row.waitingSince, let preview = row.questionPreview,
              hidden.fingerprint == JSONValue.string(preview).stableHash, hidesCurrentQuestion(row.id),
              let file = files.first(where: { $0.sessionId == row.id }), let track = tracks[row.id],
              status(file, track, Self.turnState(file, track), pending, now, includeHidden: true).0 == .replyNeeded
        else { return false }
        hiddenQuestions.removeValue(forKey: row.id)
        return true
    }

    func hidesCurrentQuestion(_ id: String) -> Bool {
        guard let hidden = hiddenQuestions[id], let reply = tracks[id]?.reply else { return false }
        return hidden.matches(reply, userPromptAt: tracks[id]?.replyUserPromptAt)
    }

    /// 데스크탑에서 답할 대기를 지우거나(`hidden`) 되살린다. 그 사이 세션이 다음으로 넘어갔으면 false.
    mutating func setFileWaitHidden(_ hidden: Bool, for row: SessionRow) -> Bool {
        guard case .needsDesktop = row.status,
              let file = files.first(where: { $0.sessionId == row.id && $0.status == "waiting" }), file.statusUpdatedAt == row.waitingSince,
              (tracks[row.id]?.hiddenFileWait == file.statusUpdatedAt) != hidden else { return false }
        tracks[row.id, default: Track()].hiddenFileWait = hidden ? file.statusUpdatedAt : nil
        return true
    }

    mutating func replyAccepted(for row: SessionRow) {
        guard row.status == .replyNeeded, let old = tracks[row.id]?.reply,
              old.at == row.waitingSince, old.questionPreview == row.questionPreview else { return }
        tracks[row.id]?.answeredReply = old
    }

    mutating func formAnswered(in sessionID: String) {
        // 세션 파일 갱신 전에는 처리한 질문이 데스크탑 전용 대기로 다시 나타날 수 있다.
        guard let file = files.first(where: { $0.sessionId == sessionID && $0.status == "waiting" }) else { return }
        tracks[sessionID, default: Track()].answeredFileWait = (file.statusUpdatedAt, file.waitingFor)
    }

    public mutating func apply(files: [SessionFile], meta: [DesktopSessionMeta]) {
        for file in files where file.status == "busy" || file.status == "waiting" {
            if let failure = tracks[file.sessionId]?.failureAt, file.statusUpdatedAt > failure {
                tracks[file.sessionId]?.failureAt = nil
            }
        }
        self.files = files
        self.meta = meta
    }

    public mutating func apply(_ e: HookEvent, now: Date) {
        if e.name == "SessionEnd" {
            tracks[e.sessionId] = nil
            return
        }
        // 서브에이전트는 부모와 session_id 를 공유한다. 그 이벤트로 메인 턴 상태를 바꾸지 않는다.
        if let agent = e.agentId {
            if e.name == "SubagentStop" { tracks[e.sessionId]?.agents[agent] = nil }
            guard let tool = e.toolName else { return }
            tracks[e.sessionId, default: Track()].agents[agent] = AgentTrack(
                tool: tool, isRunning: e.name == "PreToolUse" || e.name == "PermissionRequest", at: now)
            return
        }
        // 압축하는 동안 메인은 다른 일을 하지 않는다. `PostCompact` 를 놓쳐도 다음 이벤트가 오면 끝난 것이다.
        if e.name != "Notification" { tracks[e.sessionId]?.compactingSince = nil }
        // 메인이 멈췄고 뒤에서 도는 하위 작업도 없다.
        if e.name == "StopFailure" || (e.name == "Stop" && e.runningAgentTasks == 0) { tracks[e.sessionId]?.agents = [:] }
        switch e.name {
        case "UserPromptSubmit": startTurn(e.sessionId, at: now)
        case "PreToolUse":
            tracks[e.sessionId, default: Track()].tool = e.toolName
            tracks[e.sessionId]?.failureAt = nil
        case "Stop":
            let userPromptAt = tracks[e.sessionId]?.turnStartedAt
            finishTurn(e.sessionId, at: now, done: true)
            // 같은 답으로 겹쳐 온 Stop 은 처음 시각을 지킨다.
            if tracks[e.sessionId]?.answer == nil || tracks[e.sessionId]?.answer != e.lastAnswer {
                tracks[e.sessionId]?.answer = e.lastAnswer
                tracks[e.sessionId]?.answeredAt = now
                tracks[e.sessionId]?.answerAnchor = e.answerAnchor
            }
            if e.hasLastAnswer {
                // 재실행 직후 기록보다 중복 Stop이 먼저 도착하면 세션 파일도 같은 시점인지 확인한다.
                var observed = now
                if tracks[e.sessionId]?.lastReplyUpdate == .distantPast, let hidden = hiddenQuestions[e.sessionId],
                   let file = files.first(where: { $0.sessionId == e.sessionId }), file.statusUpdatedAt <= hidden.through,
                   hidden.matches(TranscriptReply(at: hidden.through, questionPreview: e.questionPreview)) {
                    observed = hidden.through
                }
                tracks[e.sessionId]?.observeReply(e.questionPreview, at: observed, finishing: true, userPromptAt: userPromptAt)
            }
        case "StopFailure":
            finishTurn(e.sessionId, at: now, done: false)
            tracks[e.sessionId]?.failureAt = now
            tracks[e.sessionId]?.failureKind = e.failureKind
        case "PreCompact":
            tracks[e.sessionId, default: Track()].compactingSince = now
            tracks[e.sessionId]?.failureAt = nil // 문맥이 넘쳐 멈춘 뒤 압축으로 다시 움직인다.
        default: break
        }
    }

    public mutating func apply(_ e: ModEvent, now: Date) {
        switch e {
        case .start(let id, let host, _, _):
            if let host { tracks[id, default: Track()].hostSessionId = host }
        case .measure(let id, let context, let limits):
            if let context { tracks[id, default: Track()].context = context }
            // 빈 목록은 구독 밖이거나 첫 측정 전이다. 아는 값을 지우지 않는다.
            if !limits.isEmpty { latestLimits = (limits, now) }
        case .toolCall(let id, let tool, let agentId, let planInput):
            // 서브에이전트의 도구는 세션의 도구로 보여 주지 않고 하위 작업으로 센다. 도구가 끝난 때는 훅만 알려 준다.
            if let agentId {
                let known = tracks[id]?.agents[agentId]
                tracks[id, default: Track()].agents[agentId] = AgentTrack(tool: tool, isRunning: known?.tool == tool && known?.isRunning == true, at: now)
                return
            }
            var track = tracks[id, default: Track()]
            track.tool = tool
            track.failureAt = nil
            if let planInput { track.modPlan = PlanReducer.apply(planInput, to: track.plan) }
            // mod 는 wrap_up 의 입력을 보내지 않는다. 도구 이름만으로 목록을 닫는다.
            // 목록이 없으면 그대로 둔다. 빈 modPlan 은 뒤에 오는 대화 기록 목록을 가린다.
            if tool == PlanReducer.wrapUpTool, !track.plan.isEmpty { track.modPlan = PlanReducer.completeAll(track.plan) }
            tracks[id] = track
        case .turnStart(let id):
            startTurn(id, at: now)
        case .turnComplete(let id, let reason, _):
            // 중단·오류·거절로 끝난 턴은 "끝남" 이 아니라 쉬는 중.
            finishTurn(id, at: now, done: reason == "answer")
            if reason != "answer" { tracks[id]?.agents = [:] }
        }
    }

    /// 대화 기록 꼬리는 비어 있으면 "모름" 이다. 아는 작업 목록·토큰을 빈 값으로 덮지 않는다.
    public mutating func apply(transcript: TranscriptSnapshot, sessionId: String) {
        var track = tracks[sessionId, default: Track()]
        track.transcriptTool = transcript.inFlightTool
        if let reply = transcript.reply { track.observeReply(reply.questionPreview, at: reply.at, userPromptAt: transcript.userPromptAt) }
        if !transcript.plan.isEmpty { track.transcriptPlan = transcript.plan }
        if let tokens = transcript.contextTokens { track.transcriptTokens = tokens }
        tracks[sessionId] = track
    }

    /// 급한 순, 같으면 이름순.
    public func rows(pending: [PendingRequest], now: Date) -> [SessionRow] {
        files.map { file in
            let track = tracks[file.sessionId] ?? Track()
            let host = file.hostSessionId ?? track.hostSessionId
            let meta = meta.first { $0.cliSessionId == file.sessionId || $0.hostSessionId == host }
            // mod 측정이 우선이고, 비어 있는 토큰만 대화 기록으로 채운다. 측정이 없으면 토큰만(창 크기·% 없음).
            let context = track.context.map { ContextFill(tokens: $0.tokens ?? track.transcriptTokens, window: $0.window, percent: $0.percent) }
                ?? track.transcriptTokens.map { ContextFill(tokens: $0, window: nil, percent: nil) }
            let turn = Self.turnState(file, track)
            let (status, waitingSince, questionPreview) = self.status(file, track, turn, pending, now)
            let finished = switch status {
            case .done, .idle(stale: false): true
            default: false
            }
            let failure: String? = if case .failed = status { track.failureKind } else { nil }
            let failureLimit = failure == "rate_limit" ? exhaustedLimit(now: now) : nil
            let canResume = if case .failed = status { failureLimit == nil && Self.resumable.contains(track.failureKind ?? "unknown") } else { false }
            return SessionRow(
                id: file.sessionId,
                title: CompactText.singleLine(Self.title(file, meta)),
                status: status,
                waitingSince: waitingSince,
                questionPreview: questionPreview,
                stepText: Self.stepText(track.plan),
                tool: turn == .endedByFile ? nil : track.tool ?? (file.status == "busy" ? track.transcriptTool : nil),
                context: context,
                hostSessionId: host ?? meta?.hostSessionId,
                agentText: turn == .endedByFile ? nil : Self.agentText(Array(track.agents.values), now: now),
                answer: finished ? track.answer : nil,
                answeredAt: finished && track.answer != nil ? track.answeredAt : nil,
                answerAnchor: finished ? track.answerAnchor : nil,
                failureReason: failure.flatMap(Self.failureLabel),
                failureLimit: failureLimit,
                canResume: canResume,
                isCompacting: (finished || status == .working) && Self.isCompacting(file, track, now: now)
            )
        }
        .sorted { a, b in
            if a.status < b.status { return true }
            if b.status < a.status { return false }
            return (a.title, a.id) < (b.title, b.id)
        }
    }

    /// 활동 중인 세션이 하나도 없으면 nil(거품 없음).
    public func bubble(pending: [PendingRequest], now: Date) -> BubbleSummary? {
        Self.bubble(of: rows(pending: pending, now: now))
    }

    /// 이미 구한 줄로 만든다. 줄을 두 번 구하지 않는다.
    static func bubble(of rows: [SessionRow]) -> BubbleSummary? {
        let statuses = rows.map(\.status)
        let parts: [(String, Int)] = [
            (String(localized: "작업"), statuses.filter { $0 == .working }.count),
            (String(localized: "승인"), statuses.filter { $0 == .approval }.count),
            (String(localized: "질문"), statuses.filter { $0 == .question }.count),
            (String(localized: "답변"), statuses.filter { $0 == .replyNeeded }.count),
            (String(localized: "데스크탑"), statuses.filter { if case .needsDesktop = $0 { return true } else { return false } }.count),
        ]
        let count = parts.reduce(0) { $0 + $1.1 }
        guard count > 0 else { return nil }
        let tooltip = "Claude Code " + parts.filter { $0.1 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
        return BubbleSummary(count: count, urgent: statuses.min(), tooltip: tooltip)
    }

    /// 5시간 → 주간 순. 그 밖의 한도는 보여 주지 않는다. 측정이 없으면 빈 목록.
    public func limits(now: Date) -> [LimitRow] {
        guard let latest = latestLimits else { return [] }
        let stale = now.timeIntervalSince(latest.at) > Self.staleLimitsAfter
        return Self.limitLabels.compactMap { kind, label in
            latest.limits.first { $0.kind == kind }.map {
                LimitRow(kind: kind, label: label, percent: $0.percentUsed, resetsAt: $0.resetsAt,
                         isStale: stale || $0.resetsAt.map { $0 <= now } == true) // 초기화된 창의 옛 값이다.
            }
        }
    }

    /// 멈춤을 부른 한도로 볼 만한 것. `error` 는 어느 한도인지 알려 주지 않아, 많이 쓴 한도만 고른다
    /// (둘 다 여유가 있으면 잠깐의 요청 제한이라 몇 시간 뒤 초기화 시각을 보이지 않는다).
    private func exhaustedLimit(now: Date) -> LimitRow? {
        func key(_ l: LimitRow) -> (Double, Date) { (l.percent, l.resetsAt ?? .distantPast) }
        return limits(now: now).filter { $0.percent >= Self.warningPercent && key($0).1 > now }.max { key($0) < key($1) }
    }

    /// 한 시간 안에 다 쓸 것 같은 한도 이름. 접힌 거품의 경고에 쓴다.
    public static func limitAboutToRunOut(_ limits: [LimitRow], now: Date) -> String? {
        limits.first { ($0.runsOutAt(now: now)?.timeIntervalSince(now)).map { $0 <= 3600 } ?? false }?.label
    }

    private mutating func startTurn(_ id: String, at now: Date) {
        // 지난 턴이 끝 신호 없이 끊겼다. 살아 있는 하위 작업은 다음 도구에서 다시 잡힌다.
        if tracks[id]?.turnStartedAt != nil { tracks[id]?.agents = [:] }
        tracks[id, default: Track()].turnStartedAt = now
        tracks[id]?.doneAt = nil
        tracks[id]?.answer = nil
        tracks[id]?.failureAt = nil
        tracks[id]?.observeReply(nil, at: now)
        // Esc 로 끊긴 지난 턴은 Stop 없이 끝나 도구가 남아 있을 수 있다.
        tracks[id]?.tool = nil
    }

    private mutating func finishTurn(_ id: String, at now: Date, done: Bool) {
        var track = tracks[id, default: Track()]
        track.turnStartedAt = nil
        track.tool = nil
        track.doneAt = done ? now : nil
        if !done {
            track.observeReply(nil, at: now)
        }
        tracks[id] = track
    }

    private enum TurnState { case none, open, endedByFile }

    /// 턴 시작 뒤 세션 파일이 `idle` 로 다시 쓰였으면 턴이 끝난 것으로 본다. `waiting` 은 승인·질문에 멈춘 턴이라 끝난 게 아니다.
    /// Esc 중단에는 `Stop` 이 오지 않고, mod 가 죽으면 `turn.complete` 도 오지 않는다.
    private static func turnState(_ file: SessionFile, _ track: Track) -> TurnState {
        guard let start = track.turnStartedAt else { return .none }
        return file.status == "idle" && file.statusUpdatedAt > start ? .endedByFile : .open
    }

    private func status(_ file: SessionFile, _ track: Track, _ turn: TurnState, _ pending: [PendingRequest], _ now: Date,
                        includeHidden: Bool = false)
        -> (SessionStatus, Date?, String?) {
        let open = pending.filter { $0.event.sessionId == file.sessionId }
        let openStatus = open.map { request -> SessionStatus in
            switch request.summary.kind {
            case .question: .question
            case .approval: .approval
            case .summary: .needsDesktop(file.waitingFor)
            }
        }.min()
        if let openStatus {
            let target = open.first(where: \.canAnswerInNotch) ?? open.first
            let preview = target.flatMap { request -> String? in
                guard request.summary.kind == .question else { return nil }
                return request.event.toolInput?["questions"]?.array?.lazy.compactMap {
                    $0["question"]?.string.flatMap(singleLineQuestion)
                }.first
            }
            return (openStatus, open.map(\.receivedAt).min(), preview)
        }
        if let at = track.failureAt { return (.failed(at: at), nil, nil) }
        if file.status == "waiting", !(track.answeredFileWait?.at == file.statusUpdatedAt && track.answeredFileWait?.reason == file.waitingFor) {
            if now.timeIntervalSince(file.statusUpdatedAt) > Self.staleWaitingAfter || track.hiddenFileWait == file.statusUpdatedAt { return (.idle(stale: true), nil, nil) }
            return (.needsDesktop(file.waitingFor), file.statusUpdatedAt, nil)
        }
        if turn != .open, let reply = track.reply, reply != track.answeredReply, includeHidden || !hidesCurrentQuestion(file.sessionId),
           file.status == "idle" || (track.doneAt.map { $0 >= file.statusUpdatedAt } ?? false) {
            return (.replyNeeded, reply.at, reply.questionPreview)
        }
        if file.status == "busy" || turn == .open { return (.working, nil, nil) }
        if let doneAt = track.doneAt, now.timeIntervalSince(doneAt) < Self.doneFor { return (.done(at: doneAt), nil, nil) }
        return (.idle(stale: false), nil, nil)
    }

    /// Esc 로 끊은 압축에는 끝 이벤트가 없다. 세션 파일이 그 뒤 `idle` 로 쓰였거나 상한이 지나면 끝난 것으로 본다.
    private static func isCompacting(_ file: SessionFile, _ track: Track, now: Date) -> Bool {
        guard let since = track.compactingSince, now.timeIntervalSince(since) < compactingLimit else { return false }
        return !(file.status == "idle" && file.statusUpdatedAt > since)
    }

    /// Claude Code 훅 문서의 `StopFailure` `error` 값. `unknown` 과 문서에 없는 값은 nil.
    private static func failureLabel(_ kind: String) -> String? {
        switch kind {
        case "rate_limit": String(localized: "한도 도달")
        case "authentication_failed": String(localized: "로그인 필요")
        case "oauth_org_not_allowed": String(localized: "이 조직 계정은 쓸 수 없음")
        case "account_on_hold": String(localized: "계정 보류됨")
        case "billing_error": String(localized: "결제 문제")
        case "invalid_request": String(localized: "잘못된 요청")
        case "model_not_found": String(localized: "모델을 찾을 수 없음")
        case "server_error": String(localized: "서버 오류")
        case "max_output_tokens": String(localized: "답 길이 한도 초과")
        case "cloud_credential_error": String(localized: "클라우드 인증 오류")
        default: nil
        }
    }

    /// 같은 말을 다시 보내면 이어질 수 있는 오류. 로그인·결제·모델 문제는 Claude 에서 먼저 고쳐야 한다.
    private static let resumable: Set<String> = ["rate_limit", "server_error", "max_output_tokens", "unknown"]

    static func limitLabel(_ kind: String) -> String { limitLabels.first { $0.0 == kind }?.1 ?? "" }

    /// 데스크탑 제목 → 세션 파일 이름 → cwd 마지막 경로 요소. 공백뿐인 이름은 없는 것으로 본다.
    private static func title(_ file: SessionFile, _ meta: DesktopSessionMeta?) -> String {
        [meta?.title, file.name].compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            ?? URL(fileURLWithPath: file.cwd).lastPathComponent
    }

    /// 진행 중 단계가 없으면 이름 없이 완료 수만("5 / 5 단계").
    private static func stepText(_ plan: [PlanItem]) -> String? {
        guard !plan.isEmpty else { return nil }
        if let i = plan.firstIndex(where: { $0.status == "in_progress" }) {
            return String(localized: "\(i + 1) / \(plan.count) 단계 · \(plan[i].content)")
        }
        return String(localized: "\(plan.filter { $0.status == "completed" }.count) / \(plan.count) 단계")
    }

    private static func agentText(_ agents: [AgentTrack], now: Date) -> String? {
        let live = agents.filter { now.timeIntervalSince($0.at) < ($0.isRunning ? agentToolLimit : agentQuietAfter) }
            .sorted { ($0.at, $0.tool) > ($1.at, $1.tool) }
        guard !live.isEmpty else { return nil }
        var work: [String] = []
        for label in live.map({ workLabel($0.tool) }) where !work.contains(label) { work.append(label) }
        return String(localized: "하위 작업 \(live.count) · ") + work.prefix(2).joined(separator: ", ")
    }

    private static func workLabel(_ tool: String) -> String {
        switch tool {
        case "Bash": String(localized: "명령 실행")
        case "Read", "Grep", "Glob": String(localized: "파일 읽기")
        case "Edit", "Write", "NotebookEdit": String(localized: "파일 고치기")
        case "WebSearch", "WebFetch": String(localized: "웹 찾기")
        default: tool.components(separatedBy: "__").last ?? tool
        }
    }

    // MARK: 값

    /// 하위 에이전트가 도구를 끝내고 이만큼 조용하면 끝난 것으로 본다. 도구가 도는 중이면 더 기다린다(긴 시험·빌드).
    public static let agentQuietAfter: TimeInterval = 120
    public static let agentToolLimit: TimeInterval = 600
    /// `PostCompact` 도 다음 이벤트도 오지 않을 때 "대화 압축 중" 을 푸는 시간.
    public static let compactingLimit: TimeInterval = 300
    /// 메인 턴이 끝나고 "끝남" 으로 보여 주는 시간.
    public static let doneFor: TimeInterval = 600
    /// `waiting` 이 이만큼 바뀌지 않고 노치에 요청도 없으면 오래됨.
    public static let staleWaitingAfter: TimeInterval = 1800
    /// 한도 측정이 이만큼 오래되면 "N분 전 값".
    public static let staleLimitsAfter: TimeInterval = 600
    /// 대화창·한도가 이 % 이상이면 주황.
    public static let warningPercent: Double = 80
    private static let limitLabels: [(String, String)] = [("five_hour", String(localized: "5시간")), ("seven_day", String(localized: "주간"))]
}
