// Adapted from wxtsky/CodeIsland @03c77e9 Sources/CodeIsland/AppState+ToolUseCache.swift (MIT) — 다른 곳에서 답한 요청 닫기(step), 질문 카드 전면 닫기(AppState.swift drainQuestions)
import Foundation

/// 노치가 들고 있는 승인·질문 요청 한 건. 훅 연결은 이 요청이 해결될 때까지 열려 있다.
public struct PendingRequest: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let event: HookEvent
    public let summary: ToolInputSummary
    public let receivedAt: Date
    /// 훅 타임아웃보다 5초 앞. 이 시각이 지나면 노치가 먼저 포기한다.
    public let deadline: Date
    /// `session_id`·`agent_id`·`tool_name`·`tool_input` 의 해시. 서브에이전트는 부모와 `session_id` 를 공유하므로 `agent_id` 도 들어간다.
    public let matchKey: String

    public var canAnswerInNotch: Bool {
        switch summary.kind {
        case .approval: true
        case .question: ClaudeQuestionForm.questions(event.toolInput) != nil
        case .summary: false
        }
    }
}

public enum UserChoice: Sendable, Equatable {
    case allowOnce
    /// 이번 허용 + Claude Code 가 제안한 규칙을 이 세션 동안 적용. 제안이 없는 요청에는 고를 수 없다.
    case allowForSession
    case deny
    /// 질문 문장 → 답.
    case answer([String: String])
}

public enum DropReason: String, Sendable {
    /// `pageHidden` = Claude 페이지가 숨겨져(연동 끔·페이지 끔) 카드를 보일 곳이 없다.
    case answeredElsewhere, timedOut, sessionEnded, hookGone, pageHidden
}

public enum Resolution: Sendable, Equatable {
    case answered(id: UUID, body: Data, choice: UserChoice)
    case dropped(id: UUID, reason: DropReason)

    public var id: UUID {
        switch self {
        case .answered(let id, _, _), .dropped(let id, _): return id
        }
    }

    /// 훅 연결에 돌려줄 본문. 버려진 요청은 언제나 `noDecision` — 노치가 누르지 않은 허용·거절은 없다.
    public var body: Data {
        switch self {
        case .answered(_, let body, _): return body
        case .dropped: return HookResponse.noDecision
        }
    }
}

/// 승인·질문 요청의 선입선출 대기열. 값 타입이고 시각은 인자로만 받는다.
public struct RequestQueue: Sendable {
    public private(set) var pending: [PendingRequest] = []

    private struct Mark: Sendable, Equatable {
        let sessionId: String
        let tool: String?
        let at: Date
    }
    /// 데스크탑 로그보다 먼저 닫은 요청. 뒤늦게 오는 그 요청의 로그 줄이 바로 다음 요청을 닫지 않게 한다.
    private var closedFirst: [Mark] = []
    /// 병렬 요청이라 어느 것인지 가리지 못한 로그 줄. 훅 이벤트가 그 요청을 닫으면 짝이 맞는다.
    private var unplaced: [Mark] = []

    public init() {}

    /// 승인·요약 요청이 "이미 지나갔다"고 보는 이벤트.
    private static let movedOn: Set<String> = [
        "PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionDenied", "Stop", "StopFailure", "UserPromptSubmit",
    ]
    /// 질문 카드를 닫지 않는 이벤트. 질문은 에이전트를 막으므로 이것들 말고 무엇이든 오면 다른 곳에서 답한 것이다.
    private static let keepsQuestionOpen: Set<String> = ["Notification", "SessionStart", "SessionEnd", "PreCompact", "PostCompact"]

    /// `id` 는 훅 연결 쪽이 정할 수 있다(연결이 끊기면 그 id 로 `hookGone`).
    public mutating func enqueue(_ e: HookEvent, now: Date, hookTimeout: TimeInterval = TimeInterval(HookInstaller.approvalWait), id: UUID = UUID()) -> PendingRequest {
        let request = PendingRequest(
            id: id,
            event: e,
            summary: ToolInputSummary.make(toolName: e.toolName ?? "", input: e.toolInput),
            receivedAt: now,
            deadline: now.addingTimeInterval(hookTimeout - 5),
            matchKey: Self.matchKey(e)
        )
        pending.append(request)
        return request
    }

    /// 사용자가 누른 선택. 카드 종류와 맞지 않으면(요약 카드에 허용, 승인 카드에 답 등) nil 이고 대기열은 그대로다.
    public mutating func choose(_ id: UUID, _ c: UserChoice) -> Resolution? {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
        let request = pending[index]
        let body: Data
        switch (request.summary.kind, c) {
        case (.approval, .allowOnce): body = HookResponse.allowOnce()
        case (.approval, .deny): body = HookResponse.deny(message: HookResponse.notchDenyMessage)
        case (.approval, .allowForSession):
            guard let allow = HookResponse.allowForSession(suggestions: request.event.permissionSuggestions) else { return nil }
            body = allow
        case (.question, .answer(let answers)):
            body = HookResponse.answerQuestions(original: request.event.toolInput ?? .null, answers: answers)
        default: return nil
        }
        settleMark(pending.remove(at: index))
        return .answered(id: id, body: body, choice: c)
    }

    /// 이 요청들과 상관없이 들어온 훅 이벤트를 보고, 사용자가 다른 곳(데스크탑 앱·Logi)에서 답했거나 세션이 끝난 요청을 닫는다.
    public mutating func observe(_ e: HookEvent) -> [Resolution] {
        // 기다리는 요청이 없는 때가 대부분이다. 도구 입력을 해시하지 않는다.
        guard !pending.isEmpty else { return [] }
        let eventHash = e.toolInput?.stableHash
        return drop { request in
            guard request.event.sessionId == e.sessionId else { return nil }
            if e.name == "SessionEnd" { return .sessionEnded }
            guard request.event.agentId == e.agentId else { return nil }
            if request.summary.kind == .question {
                return Self.keepsQuestionOpen.contains(e.name) ? nil : .answeredElsewhere
            }
            guard Self.movedOn.contains(e.name) else { return nil }
            // 병렬 도구 호출이나 형제 서브에이전트의 이벤트가 이 요청을 닫으면 안 된다(CodeIsland #147·#169).
            if let tool = e.toolName, tool != request.event.toolName { return nil }
            if let eventHash, eventHash != request.event.toolInput?.stableHash { return nil }
            return .answeredElsewhere
        }
    }

    /// 모든 요청을 대기열 순서대로 닫는다.
    public mutating func dropAll(_ reason: DropReason) -> [Resolution] {
        drop { _ in reason }
    }

    /// 마감이 지난 요청을 닫는다.
    public mutating func expire(now: Date) -> [Resolution] {
        drop { $0.deadline <= now ? .timedOut : nil }
    }

    /// 훅 프로세스가 죽었다(Claude Code 가 끊었거나 종료).
    public mutating func hookGone(_ id: UUID) -> Resolution? {
        guard let resolution = close(id, .hookGone) else { return nil }
        settleMark(resolution.request)
        return resolution.resolution
    }

    /// 데스크탑 앱에서 답했거나 취소된 승인 창과 짝이 맞는 요청을 닫는다. 훅이 승인 창보다 0~1초 늦거나 빨라(실측 63건)
    /// `promptTolerance` 안에 하나뿐일 때만 닫고, 병렬 요청이라 가릴 수 없으면 두고 훅 이벤트(`observe`)를 기다린다.
    public mutating func answeredOnDesktop(sessionIds: Set<String>, tool: String, promptedAt: Date) -> Resolution? {
        func gap(_ at: Date) -> TimeInterval { abs(at.timeIntervalSince(promptedAt)) }
        let matches = pending.filter {
            sessionIds.contains($0.event.sessionId) && $0.event.toolName == tool && gap($0.receivedAt) <= Self.promptTolerance
        }
        // 로그 시각은 초 단위라 1초 안의 차이로는 어느 쪽인지 모른다. 그때는 먼저 닫은 요청의 줄로 본다.
        let limit = min(Self.promptTolerance, (matches.map { gap($0.receivedAt) }.min() ?? .infinity) + 1)
        if let first = closedFirst.firstIndex(where: { sessionIds.contains($0.sessionId) && $0.tool == tool && gap($0.at) <= limit }) {
            closedFirst.remove(at: first)
            return nil
        }
        guard matches.count == 1 else {
            if let request = matches.first { Self.keep(Mark(sessionId: request.event.sessionId, tool: tool, at: promptedAt), in: &unplaced) }
            return nil
        }
        return close(matches[0].id, .answeredElsewhere)?.resolution
    }

    private static let promptTolerance: TimeInterval = 3

    private mutating func close(_ id: UUID, _ reason: DropReason) -> (request: PendingRequest, resolution: Resolution)? {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
        return (pending.remove(at: index), .dropped(id: id, reason: reason))
    }

    /// 로그 줄 없이 닫은 요청을 적어 둔다. 이미 온 줄이 짝이면 그 줄을 지운다.
    private mutating func settleMark(_ request: PendingRequest) {
        let mark = Mark(sessionId: request.event.sessionId, tool: request.event.toolName, at: request.receivedAt)
        if let i = unplaced.firstIndex(where: {
            $0.sessionId == mark.sessionId && $0.tool == mark.tool && abs($0.at.timeIntervalSince(mark.at)) <= Self.promptTolerance
        }) {
            unplaced.remove(at: i)
        } else {
            Self.keep(mark, in: &closedFirst)
        }
    }

    private static func keep(_ mark: Mark, in marks: inout [Mark]) {
        marks.append(mark)
        if marks.count > 32 { marks.removeFirst() }
    }

    /// 이유를 돌려준 요청을 대기열 순서대로 뺀다.
    private mutating func drop(_ reason: (PendingRequest) -> DropReason?) -> [Resolution] {
        var resolutions: [Resolution] = []
        var closed: [PendingRequest] = []
        pending.removeAll { request in
            guard let why = reason(request) else { return false }
            resolutions.append(.dropped(id: request.id, reason: why))
            closed.append(request)
            return true
        }
        closed.forEach { settleMark($0) }
        return resolutions
    }

    private static func matchKey(_ e: HookEvent) -> String {
        func text(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
        return JSONValue.array([.string(e.sessionId), text(e.agentId), text(e.toolName), e.toolInput ?? .null]).stableHash
    }
}
