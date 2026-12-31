import Foundation
import Observation

/// Antigravity(Gemini)·Codex(GPT) 세션 감시·실시간 도구 추적·승인 대기열을 묶는 중앙 상태. AI 마다 하나씩 만든다(`AgentBrand`).
@MainActor @Observable
public final class GeminiCenter {
    public let brand: AgentBrand
    public private(set) var rows: [GeminiSessionRow] = []
    public private(set) var pending: [GeminiPendingRequest] = []
    private enum CardSelection: Equatable { case automatic, list, request(UUID) }
    private var selection = CardSelection.automatic
    public private(set) var bubble: GeminiBubbleSummary?
    /// 거품의 점·테두리. 끝나거나 오류로 멈춘 세션도 잠시 담는다.
    public private(set) var bubbleState = AgentBubbleState()
    @ObservationIgnored private var endedDismissedAt: Date?
    /// 끝나거나 멈춘 세션의 표시를 위성에서 지운다. 나중에 새로 끝나거나 멈추면 다시 나온다.
    public func dismissEnded() {
        endedDismissedAt = now()
        recompute()
    }
    /// 마지막으로 끝난 시각(거품의 체크 신호).
    public private(set) var finishedAt: Date?
    public private(set) var usage: GeminiUsageSummary = .zero
    /// 요금제 5시간·주간 한도(Claude 창과 같은 꼴). 아직 못 읽었으면 빈 목록.
    public private(set) var limits: [LimitRow] = []
    /// 한 시간 안에 다 쓸 것 같은 한도("5시간"). 없으면 nil.
    public private(set) var limitAboutToRunOut: String?
    /// 5시간·주간 한도가 90% 를 넘었다. 초기화돼 내려갈 때까지 한도마다 한 번만.
    @ObservationIgnored public var onLimitNear: ((LimitRow) -> Void)?
    /// 90% 를 넘겼던 한도가 초기화됐다. 값은 한도 이름("5시간").
    @ObservationIgnored public var onLimitReset: ((_ label: String) -> Void)?
    @ObservationIgnored private var limitNotice = LimitNotice()
    @ObservationIgnored private var quota: (limits: [RateLimit], at: Date)?
    @ObservationIgnored private var quotaAttempt: (at: Date, finished: Bool, failed: Bool)?
    public private(set) var hookEventCount = 0
    public private(set) var dbRefreshCount = 0
    /// 대화 DB 를 잇달아 읽지 못했다(Antigravity 가 표를 바꿨거나 파일을 열 수 없음). 옛 목록은 그대로 둔다.
    public private(set) var databaseUnreadable = false
    /// 쓰는 중이라 한두 번 못 읽는 것은 흔하다.
    @ObservationIgnored private var databaseFailures = 0

    /// 노치에서 표시할 요청 카드(선택한 요청 우선, 목록 보기 중이면 nil).
    public var displayedRequest: GeminiPendingRequest? {
        switch selection {
        case .automatic: pending.first
        case .list: nil
        case .request(let id): pending.first { $0.id == id }
        }
    }

    /// 승인 대기가 있거나 페이지를 숨겨야 할 때.
    @ObservationIgnored public var acceptsRequests = true {
        didSet {
            guard !acceptsRequests, oldValue != acceptsRequests else { return }
            releaseAllPending(with: brand.askReply)
        }
    }

    /// 노치 페이지가 지금 보이는가. 보이기 시작한 뒤 `cardArmingDelay` 가 지나야 승인 단추가 무장된다.
    @ObservationIgnored public var pageVisible = false {
        didSet {
            guard pageVisible != oldValue else { return }
            if !pageVisible {
                shownAt.removeAll()
                selection = .automatic
            }
            updateVisibleCard()
        }
    }

    @ObservationIgnored public var onNeedsAttention: (() -> Void)?
    @ObservationIgnored public var onQueueEmptyChanged: ((Bool) -> Void)?
    /// 노치에서 승인 요청에 답했다(거절 = true). 시간 초과·연결 끊김은 부르지 않는다. `onQueueEmptyChanged` 보다 먼저.
    @ObservationIgnored public var onAnswered: ((_ denied: Bool) -> Void)?
    @ObservationIgnored public var onSessionDone: ((_ id: String, _ title: String) -> Void)?
    public var needsFastTick: Bool { !pending.isEmpty }

    public static let approvalTimeout: TimeInterval = 112
    public static let cardArmingDelay: TimeInterval = 0.35
    public static let doneWindow: TimeInterval = 120
    public nonisolated static let staleWindow: TimeInterval = 1800

    private struct HookTrack {
        var working = false
        var tool: String?
        var model: String?
        var workspacePath: String?
        var doneAt: Date?
        var failedAt: Date?
        var updatedAt: Date = .distantPast
        /// 지금 작업이 시작된 시각과, 끝난 작업에 걸린 시간.
        var startedAt: Date?
        var took: TimeInterval?
        /// 노치에서 답을 못 받아 앱으로 넘긴 시각과 그때의 단계 수. 그 뒤 소식이 오면 지운다.
        var passed: (at: Date, step: Int?)?
    }

    @ObservationIgnored private var dbRecords: [GeminiDBRecord] = []
    @ObservationIgnored private var transcripts: [String: GeminiTranscriptSnapshot] = [:]
    @ObservationIgnored private var tracks: [String: HookTrack] = [:]
    @ObservationIgnored private var waiters: [UUID: (Data) -> Void] = [:]
    @ObservationIgnored private var sessionAllowedTools: [String: Set<String>] = [:]
    private var shownAt: [UUID: Date] = [:]
    @ObservationIgnored private var wasQueueEmpty = true

    /// 앱이 승인을 스스로 심사하는 대화. 노치가 묻지 않고 그 심사에 맡긴다.
    @ObservationIgnored public var selfReviewed: Set<String> = []
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let approvalTools: () -> Set<String>
    @ObservationIgnored private let log: (String, [String: String]) -> Void

    public init(brand: AgentBrand = .gemini, now: @escaping () -> Date = Date.init,
                approvalTools: @escaping () -> Set<String> = { ["run_command"] },
                log: @escaping (String, [String: String]) -> Void = { _, _ in }) {
        self.brand = brand
        self.now = now
        self.approvalTools = approvalTools
        self.log = log
    }

    /// 카드 무장 완료 시각. 페이지가 안 보이면 nil.
    public func armedAt(_ id: UUID) -> Date? {
        shownAt[id]?.addingTimeInterval(Self.cardArmingDelay)
    }

    public func selectRequest(_ id: UUID?) {
        if let id, !pending.contains(where: { $0.id == id }) { return }
        selection = id.map(CardSelection.request) ?? .list
        updateVisibleCard()
    }

    /// SQLite 백그라운드 스냅숏과 세션별 `transcript.jsonl` 컨텍스트·사용량 반영.
    public func applyDBSnapshot(_ records: [GeminiDBRecord],
                                transcripts: [String: GeminiTranscriptSnapshot] = [:],
                                usage: GeminiUsageSummary? = nil) {
        dbRefreshCount += 1
        databaseFailures = 0
        if databaseUnreadable { databaseUnreadable = false }
        dbRecords = records
        for record in records {
            if let passed = tracks[record.id]?.passed, passed.step != record.stepCount { tracks[record.id]?.passed = nil }
        }
        if !transcripts.isEmpty {
            for (id, snap) in transcripts { self.transcripts[id] = snap }
        }
        if let usage { self.usage = usage }
        let liveIDs = Set(records.map(\.id)).union(pending.map(\.event.conversationId))
        let cutoff = now().addingTimeInterval(-Self.staleWindow)
        tracks = tracks.filter { liveIDs.contains($0.key) || $0.value.updatedAt > cutoff }
        self.transcripts = self.transcripts.filter { liveIDs.contains($0.key) }
        // DB 에 아직 없는 훅 세션의 "계속 허용"이 2초 갱신에 지워지지 않게.
        sessionAllowedTools = sessionAllowedTools.filter { liveIDs.contains($0.key) || tracks[$0.key] != nil }
        recompute()
    }

    /// 지금 한도를 새로 읽을 때면 읽는 중으로 적고 true.
    public func beginQuotaRead() -> Bool {
        let at = now()
        guard quotaAttempt?.finished != false,
              GeminiQuota.isDue(lastAttempt: quotaAttempt?.at, visible: pageVisible, lastActivity: rows.map(\.lastModified).max(),
                                resets: quota?.limits.compactMap(\.resetsAt) ?? [],
                                nearLimit: limits.contains { $0.percent >= SessionBoard.warningPercent }, now: at) else { return false }
        quotaAttempt = (at, false, quotaAttempt?.failed ?? false)
        return true
    }

    /// 못 읽었으면(nil) 옛 값을 두고, 오래되면 "오래된 값" 으로 보인다.
    public func finishQuotaRead(_ limits: [RateLimit]?) {
        let at = now()
        quotaAttempt = (quotaAttempt?.at ?? at, true, limits == nil)
        if let limits { quota = (limits, at) }
        refreshLimits()
    }

    private func refreshLimits() {
        guard let quota else { return }
        let next = GeminiQuota.rows(quota.limits, readFailed: quotaAttempt?.failed ?? false, measuredAt: quota.at, now: now())
        for kind in limitNotice.released(next, now: now()) { onLimitReset?(next.first { $0.kind == kind }?.label ?? SessionBoard.limitLabel(kind)) }
        guard next != limits else { return }
        limits = next
        for row in limitNotice.take(next, now: now()) { onLimitNear?(row) }
    }

    /// DB 읽기 실패. 세 번 잇달아 실패해 막 "못 읽음" 이 되었으면 true.
    public func databaseReadFailed() -> Bool {
        databaseFailures += 1
        guard databaseFailures >= 3, !databaseUnreadable else { return false }
        databaseUnreadable = true
        return true
    }

    /// 훅 이벤트 처리. `at` = 기록에서 읽어 그 일이 일어난 때를 아는 경우.
    public func receiveHook(_ event: GeminiHookEvent, requestId: UUID, at: Date? = nil, reply: @escaping (Data) -> Void) {
        hookEventCount += 1
        let at = at ?? now()
        let cid = event.conversationId
        var track = tracks[cid] ?? HookTrack()
        let lastSignal = track.updatedAt
        track.updatedAt = at
        if let passed = track.passed, at > passed.at { track.passed = nil }
        if let model = event.modelName, !model.isEmpty { track.model = model }
        if let ws = event.workspacePath, !ws.isEmpty { track.workspacePath = ws }

        switch event.name {
        case "SessionStart":
            track.failedAt = nil
            tracks[cid] = track
            recompute()
            reply(GeminiHookResponse.empty)

        case "PreInvocation":
            // 한 작업에 여러 번 온다. 끝 신호 없이 끊긴 지난 작업에는 이어 붙이지 않는다.
            if !track.working || at.timeIntervalSince(lastSignal) >= Self.staleWindow { track.startedAt = at }
            track.took = nil
            track.working = true
            track.doneAt = nil
            track.failedAt = nil
            tracks[cid] = track
            recompute()
            reply(GeminiHookResponse.empty)

        case "PreToolUse":
            track.working = true
            track.doneAt = nil
            track.failedAt = nil
            track.tool = event.toolName
            tracks[cid] = track
            recompute()

            // 옛 훅(matcher "*")은 모든 도구에 불린다. 승인 대상이 될 수 없는 도구까지 ask 하면 읽기마다 묻게 된다.
            if let tool = event.toolName, !approvalTools().contains(tool),
               !GeminiApp.configurableApprovalTools.contains(where: { $0.id == tool }) {
                reply(GeminiHookResponse.empty)
                return
            }
            // 노치가 결정하지 않는 승인 가능 도구는 allow(응답 기본값)가 아니라 Antigravity 의 확인으로 넘긴다.
            guard let tool = event.toolName, acceptsRequests, approvalTools().contains(tool) else {
                reply(brand.askReply)
                return
            }
            if sessionAllowedTools[cid]?.contains(tool) == true {
                log("approval", ["tool": tool, "decision": "sessionCached"])
                reply(brand.allowReply)
                return
            }
            queue(event, tool: tool, id: requestId, at: at, reply: reply)

        case "PermissionRequest":
            // Codex 는 사용자에게 물을 때만 부른다. 도구를 따로 고르지 않는다.
            tracks[cid] = track
            recompute()
            guard let tool = event.toolName, acceptsRequests, !selfReviewed.contains(cid) else {
                reply(brand.askReply)
                return
            }
            queue(event, tool: tool, id: requestId, at: at, reply: reply)

        case "PostToolUse":
            if track.tool == event.toolName { track.tool = nil }
            if event.error != nil { track.failedAt = at }
            tracks[cid] = track
            recompute()
            reply(GeminiHookResponse.empty)

        case "Stop":
            track.working = false
            track.tool = nil
            let reason = event.terminationReason ?? ""
            if reason == "ERROR" || event.error != nil {
                track.failedAt = at
                track.doneAt = nil
            } else if reason == "USER_CANCELED" {
                track.failedAt = nil
                track.doneAt = nil
            } else if event.fullyIdle == false {
                // 백그라운드 작업이 남은 Stop 은 끝난 것이 아니다.
                track.working = true
                track.failedAt = nil
                track.doneAt = nil
            } else {
                track.failedAt = nil
                track.doneAt = at
            }
            if !track.working {
                track.took = track.doneAt == nil ? nil : track.startedAt.map { at.timeIntervalSince($0) }
                track.startedAt = nil
            }
            tracks[cid] = track
            // Codex 에서 멈춘 작업의 승인 카드는 눌러도 소용없다. 훅 연결이 끊기기를 기다리지 않고 닫는다.
            if brand == .gpt { release(pending.filter { $0.event.conversationId == cid && $0.receivedAt <= at }, "stopped") }
            recompute()
            // 화면이 잠겼거나 연동을 끈 동안 끝난 지 오래된 작업은 한꺼번에 알리지 않는다.
            if track.doneAt != nil, now().timeIntervalSince(at) < Self.doneWindow {
                finishedAt = at
                let title = rows.first(where: { $0.id == cid })?.title ?? String(localized: "\(brand.name) 대화")
                onSessionDone?(cid, title)
            }
            reply(GeminiHookResponse.empty)

        default:
            tracks[cid] = track
            recompute()
            reply(GeminiHookResponse.empty)
        }
    }

    private func queue(_ event: GeminiHookEvent, tool: String, id: UUID, at: Date, reply: @escaping (Data) -> Void) {
        let req = GeminiPendingRequest(
            id: id,
            event: event,
            summary: GeminiToolSummary.make(toolName: tool, args: event.toolArgs),
            receivedAt: at,
            deadline: at.addingTimeInterval(Self.approvalTimeout)
        )
        waiters[id] = reply
        pending.append(req)
        // 목록을 보던 중 새 승인 요청이 오면 그 카드를 보인다.
        if selection == .list { selection = .request(req.id) }
        updateVisibleCard()
        recompute()
        notifyQueueChange()
        onNeedsAttention?()
        log("approval", ["tool": tool, "state": "queued"])
    }

    public func choose(_ id: UUID, _ choice: GeminiApprovalChoice) {
        if let at = armedAt(id), now() < at { return }
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let req = pending.remove(at: index)
        shownAt.removeValue(forKey: id)
        reconcileSelection(removed: id)
        updateVisibleCard()

        let response: Data
        let decisionName: String
        switch choice {
        case .allowOnce:
            response = brand.allowReply
            decisionName = "allowOnce"
        case .allowForSession:
            if let tool = req.event.toolName {
                sessionAllowedTools[req.event.conversationId, default: []].insert(tool)
            }
            response = brand.allowReply
            decisionName = "allowForSession"
        case .askInApp:
            response = brand.askReply
            decisionName = "askInApp"
        case .deny:
            response = brand.denyReply
            decisionName = "deny"
        }
        waiters.removeValue(forKey: id)?(response)
        log("approval", ["tool": req.event.toolName ?? "-", "decision": decisionName])
        recompute()
        onAnswered?(choice == .deny)
        notifyQueueChange()
    }

    public func hookConnectionClosed(_ id: UUID) {
        waiters.removeValue(forKey: id)
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index)
        shownAt.removeValue(forKey: id)
        reconcileSelection(removed: id)
        updateVisibleCard()
        recompute()
        notifyQueueChange()
    }

    public func tick() {
        let at = now()
        let late = pending.filter { at >= $0.deadline }
        release(late, "timeout")
        // 앱에는 확인 창이 떠 있다. "작업 중" 으로 돌아가면 멈춰 있는 것을 모른다.
        for id in Set(late.map(\.event.conversationId)) {
            tracks[id]?.passed = (at, dbRecords.first { $0.id == id }?.stepCount)
        }
        recompute()
        refreshLimits()
    }

    /// 노치가 정하지 않고 앱의 확인으로 넘긴다.
    private func release(_ requests: [GeminiPendingRequest], _ reason: String) {
        guard !requests.isEmpty else { return }
        for req in requests {
            pending.removeAll { $0.id == req.id }
            shownAt.removeValue(forKey: req.id)
            reconcileSelection(removed: req.id)
            waiters.removeValue(forKey: req.id)?(brand.askReply)
            log("approval", ["tool": req.event.toolName ?? "-", "decision": reason])
        }
        updateVisibleCard()
        notifyQueueChange()
    }

    private func releaseAllPending(with data: Data) {
        let items = pending
        pending.removeAll()
        selection = .automatic
        shownAt.removeAll()
        for req in items { waiters.removeValue(forKey: req.id)?(data) }
        if !items.isEmpty {
            recompute()
            notifyQueueChange()
        }
    }

    private func reconcileSelection(removed id: UUID) {
        if pending.isEmpty || selection == .request(id) { selection = .automatic }
    }

    private func updateVisibleCard() {
        guard pageVisible else { return }
        guard let id = displayedRequest?.id else {
            if !shownAt.isEmpty { shownAt.removeAll() }
            return
        }
        if shownAt[id] == nil {
            shownAt.removeAll()
            shownAt[id] = now()
        }
    }

    private func notifyQueueChange() {
        let empty = pending.isEmpty
        if empty != wasQueueEmpty {
            wasQueueEmpty = empty
            onQueueEmptyChanged?(empty)
        }
    }

    private func recompute() {
        let at = now()
        let pendingBySession = Dictionary(grouping: pending, by: \.event.conversationId)
        let dbByID = Dictionary(uniqueKeysWithValues: dbRecords.map { ($0.id, $0) })
        let allIDs = Set(dbByID.keys).union(tracks.keys).union(pendingBySession.keys)

        var built: [GeminiSessionRow] = []
        for id in allIDs {
            let db = dbByID[id]
            let track = tracks[id]
            let reqs = pendingBySession[id] ?? []
            let lastModified = max(db?.lastModified ?? .distantPast, track?.updatedAt ?? .distantPast)
            let status: GeminiSessionStatus
            let passed = track?.passed.flatMap { at.timeIntervalSince($0.at) < Self.staleWindow ? $0.at : nil }
            if !reqs.isEmpty || passed != nil {
                status = .approval
            } else if (track.map { $0.working && at.timeIntervalSince($0.updatedAt) < Self.staleWindow } ?? false)
                        || db.map({ $0.isRunning && at.timeIntervalSince($0.lastModified) < Self.staleWindow }) == true {
                status = .working
            } else if let failed = track?.failedAt, at.timeIntervalSince(failed) < Self.staleWindow {
                status = .failed(failed)
            } else if let done = track?.doneAt, at.timeIntervalSince(done) < Self.doneWindow {
                status = .done(done)
            } else {
                status = .idle(stale: at.timeIntervalSince(lastModified) >= Self.staleWindow)
            }

            let folder = db?.workspaceName ?? track?.workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent }
            let title = CompactText.singleLine(db?.displayTitle ?? folder ?? String(localized: "\(brand.name) 대화"))
            let snap = transcripts[id]
            built.append(GeminiSessionRow(
                id: id,
                title: title,
                status: status,
                waitingSince: reqs.map(\.receivedAt).min() ?? passed,
                tool: reqs.first?.event.toolName ?? track?.tool,
                model: track?.model ?? snap?.model,
                stepCount: db?.stepCount ?? 0,
                workspaceName: folder,
                isCLI: db?.isCLI ?? false,
                lastModified: lastModified,
                context: snap?.context,
                workingSince: status == .working ? track?.startedAt : nil,
                took: track?.doneAt == nil ? nil : track?.took
            ))
        }

        built.sort { lhs, rhs in
            if lhs.status.sortRank != rhs.status.sortRank { return lhs.status.sortRank < rhs.status.sortRank }
            return lhs.lastModified > rhs.lastModified
        }
        let nextRows = Array(built.prefix(12))
        // 값이 같으면 쓰지 않아 매초 관찰자(노치 액티비티 재계산)가 깨어나지 않게 한다.
        if nextRows != rows { rows = nextRows }

        // 위성 거품 요약: 승인 대기 > 작업 중 > 방금 끝남 순으로 가장 급한 상태.
        let approvals = rows.filter { $0.status == .approval }.count
        let working = rows.filter { $0.status == .working }.count
        let doneTimes = rows.compactMap { if case .done(let at) = $0.status { at } else { nil } }
        let done = doneTimes.count
        let nextBubble: GeminiBubbleSummary?
        if approvals > 0 {
            let parts = [working > 0 ? String(localized: "작업 \(working)") : nil, String(localized: "승인 \(approvals)")].compactMap { $0 }.joined(separator: " · ")
            nextBubble = GeminiBubbleSummary(urgent: .approval, count: approvals, tooltip: "\(brand.name) \(parts)")
        } else if working > 0 {
            nextBubble = GeminiBubbleSummary(urgent: .working, count: working, tooltip: String(localized: "\(brand.name) 작업 \(working)"))
        } else if let latest = doneTimes.max() {
            nextBubble = GeminiBubbleSummary(urgent: .done(latest), count: done, tooltip: String(localized: "\(brand.name) 끝남 \(done)"))
        } else {
            nextBubble = nil
        }
        if nextBubble != bubble { bubble = nextBubble }
        let state = AgentBubbleState(rows.compactMap(\.status.bubbleDot), dismissed: endedDismissedAt, now: at)
        if state != bubbleState { bubbleState = state }
        let running = SessionBoard.limitAboutToRunOut(limits, now: at)
        if running != limitAboutToRunOut { limitAboutToRunOut = running }
    }
}
