import Foundation

public enum ClaudeReplyError: Error, LocalizedError, Equatable {
    case invalidText, leadingSlash, staleQuestion, unavailable, inProgress, alreadySent, failed, uncertain

    public var errorDescription: String? {
        switch self {
        case .invalidText: String(localized: "답은 1~1,000자의 일반 텍스트 한 줄로 입력하세요. 셸 명령은 Claude에서 입력하세요.")
        case .leadingSlash: String(localized: "Claude Code는 /로 시작하는 노치 답장을 받지 않습니다. 경로라면 ‘경로는 /Users/…’처럼 입력하세요.")
        case .staleQuestion: String(localized: "질문이 바뀌었습니다. 대기 목록에서 현재 질문을 확인하세요.")
        case .unavailable: String(localized: "이 세션의 답장 연결을 기다리고 있습니다. 잠시 뒤 다시 시도하세요. 계속 연결되지 않으면 Claude에서 /reload-plugins를 실행하거나 새 세션을 여세요.")
        case .inProgress: String(localized: "이 질문에 답을 보내는 중입니다.")
        case .alreadySent: String(localized: "이 질문에는 이미 답을 보냈습니다.")
        case .failed: String(localized: "세션에서 답을 받지 못했습니다. 다시 시도할 수 있습니다.")
        case .uncertain: String(localized: "전송 결과를 확인하지 못했습니다. Claude에서 이 세션을 열어 답이 도착했는지 확인하세요.")
        }
    }
}

/// 인증된 세션의 mod가 정확히 한 번 답을 가져가고, 턴 시작을 확인한 뒤에만 전송을 완료한다.
@MainActor public final class ClaudeReplyDelivery {
    private struct Question: Equatable {
        let session: String
        let host: String
        let since: Date
        /// 질문 글자, 이어서 시키기면 끝난 답의 끝 조각, 오류로 멈춘 턴이면 `stoppedMarker`.
        let preview: String
        let followUp: Bool

        init?(_ row: SessionRow) {
            followUp = row.status != .replyNeeded
            let stoppedAt: Date? = if case .failed(let at) = row.status, row.canResume { at } else { nil }
            guard let host = row.hostSessionId, ClaudeDeepLink.url(hostSessionId: host) != nil,
                  let since = stoppedAt ?? (followUp ? row.answeredAt : row.waitingSince),
                  let preview = stoppedAt != nil ? stoppedMarker : followUp ? row.answerAnchor : row.questionPreview,
                  !preview.isEmpty else { return nil }
            self.session = row.id
            self.host = host
            self.since = since
            self.preview = preview
        }
    }

    /// mod 가 오류로 멈춘 턴을 이 글자로 기억한다. 멈춘 턴에는 맞춰 볼 답이 없다(`mod/achird-bridge/hooks/register.ts` 와 같은 값).
    nonisolated static let stoppedMarker = "achird:stopped"
    /// 멈춘 세션에 보내는 말.
    public static let resumeText = String(localized: "멈춘 데서 이어서 진행해 줘.")

    private struct Route {
        let question: Question
        let turnKey: String
        var lastSeen: Date
        var invalidated = false
        var repeatError: ClaudeReplyError?
        var lastClaimedID: UUID?
    }

    private struct Pending {
        let id: UUID
        let question: Question
        let turnKey: String
        // nil이면 mod가 이미 가져갔다. 응답 패킷이 사라져도 같은 내용을 다시 주지 않는다.
        var text: String?
        let expires: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, any Error>
        let timer: Task<Void, Never>
    }

    private let currentRows: @MainActor () -> [SessionRow]
    private let now: @MainActor () -> Date
    private let timeout: Duration
    /// 쉬는 세션의 mod 는 20초에 한 번만 물어본다. 그 한 번을 기다린다.
    private let followUpTimeout: Duration
    /// 지금 노치에서 답을 읽는 세션. mod 가 2초마다 묻게 해 이어서 시킨 일이 바로 간다.
    private var reading: String?
    private var routes: [String: Route] = [:]
    private var pending: [String: Pending] = [:]
    private static let empty = Data("{}".utf8)
    /// 이 세션에 기다리는 질문이 없다. mod 는 폴링을 늦추고, 이 필드를 모르는 옛 mod 는 빈 응답처럼 지나친다.
    private static let idle = Data(#"{"idle":true}"#.utf8)

    public init(currentRows: @escaping @MainActor () -> [SessionRow],
                now: @escaping @MainActor () -> Date = { Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime) },
                timeout: Duration = .seconds(10), followUpTimeout: Duration = .seconds(35)) {
        self.currentRows = currentRows
        self.now = now
        self.timeout = timeout
        self.followUpTimeout = followUpTimeout
    }

    public func setReading(_ sessionID: String?) { reading = sessionID }

    public func send(_ row: SessionRow, text: String) async throws {
        let answer = text.trimmingCharacters(in: .whitespaces)
        guard !answer.hasPrefix("/") else { throw ClaudeReplyError.leadingSlash }
        let shellCommand = answer.hasPrefix("!") && answer.dropFirst().contains { !$0.isPunctuation && !$0.isWhitespace }
        guard !answer.isEmpty, answer.count <= 1000, answer.utf8.count <= 64 * 1024, !shellCommand,
              text.rangeOfCharacter(from: .newlines) == nil,
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw ClaudeReplyError.invalidText
        }
        guard row.hostSessionId.flatMap(ClaudeDeepLink.url(hostSessionId:)) != nil else { throw ClaudeReplyError.unavailable }
        guard let question = Question(row), currentQuestion(question.session) == question else { throw ClaudeReplyError.staleQuestion }
        guard pending[question.session] == nil else { throw ClaudeReplyError.inProgress }
        guard let route = routes[question.session], route.question == question else { throw ClaudeReplyError.unavailable }
        if let error = route.repeatError { throw error }
        guard !route.invalidated, (0...(question.followUp ? 45 : 8)).contains(now().timeIntervalSince(route.lastSeen)) else { throw ClaudeReplyError.unavailable }
        try Task.checkCancellation()
        let id = UUID()
        let timeout = question.followUp ? followUpTimeout : timeout
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timer = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.expire(session: question.session, id: id)
                }
                pending[question.session] = Pending(id: id, question: question, turnKey: route.turnKey, text: answer,
                                                    expires: .now.advanced(by: timeout), continuation: continuation, timer: timer)
            }
        } onCancel: {
            Task { @MainActor in self.expire(session: question.session, id: id) }
        }
    }

    public func poll(sessionID: String, hostID: String, turnKey: String) -> Data {
        guard !turnKey.isEmpty, turnKey.utf8.count <= 256,
              turnKey.rangeOfCharacter(from: .controlCharacters) == nil else { return Self.empty }
        guard let question = currentQuestion(sessionID) else { return Self.idle }
        guard question.host == hostID else { return Self.empty }
        let at = now()
        if let route = routes[sessionID] {
            if route.question == question {
                guard !route.invalidated else { return Self.empty }
                if route.turnKey != turnKey {
                    // mod 재로드는 SDK 턴 id 대신 저장된 턴 수를 쓸 수 있다.
                    guard turnKey.hasPrefix("restored:"), !route.turnKey.hasPrefix("restored:"),
                          pending[sessionID] == nil, route.repeatError == nil else { return Self.empty }
                    routes[sessionID] = Route(question: question, turnKey: turnKey, lastSeen: at)
                }
            } else if question.followUp || route.question.followUp, route.turnKey == turnKey, !route.invalidated,
                      pending[sessionID] == nil, route.repeatError == nil {
                // 같은 턴의 질문을 숨기면 그 답은 끝난 답이 되고, 되돌리면 다시 질문이 된다.
                routes[sessionID] = Route(question: question, turnKey: turnKey, lastSeen: at)
            } else {
                guard route.turnKey != turnKey else { return question.followUp ? Self.idle : Self.empty }
                if pending[sessionID]?.text != nil { finish(sessionID, error: .staleQuestion) }
                routes[sessionID] = Route(question: question, turnKey: turnKey, lastSeen: at)
            }
        } else {
            // 사라진 세션의 토큰·질문을 보유하지 않는다. 활성 세션 수를 넘어 커지지 않게 한다.
            let liveIDs = Set(currentRows().map(\.id))
            routes = routes.filter { liveIDs.contains($0.key) || pending[$0.key] != nil || at.timeIntervalSince($0.value.lastSeen) < 60 }
            guard routes.count < 512 else { return Self.empty }
            routes[sessionID] = Route(question: question, turnKey: turnKey, lastSeen: at)
        }
        routes[sessionID]?.lastSeen = at
        guard let item = pending[sessionID], item.question == question, item.turnKey == turnKey, let text = item.text else {
            return question.followUp && reading != sessionID ? Self.idle : Self.empty
        }
        guard item.expires > .now else {
            expire(session: sessionID, id: item.id)
            return Self.empty
        }
        let command = ["requestId": item.id.uuidString, "text": text, "turnKey": turnKey, "question": question.preview]
        guard let data = try? JSONSerialization.data(withJSONObject: command) else { return Self.empty }
        pending[sessionID]?.text = nil
        routes[sessionID]?.repeatError = .uncertain
        routes[sessionID]?.lastClaimedID = item.id
        return data
    }

    public func ack(sessionID: String, hostID: String, turnKey: String, requestID: String, result: String) {
        guard let uuid = UUID(uuidString: requestID) else { return }
        if let item = pending[sessionID], item.text == nil, item.id == uuid,
           item.question.host == hostID, item.turnKey == turnKey {
            switch result {
            case "accepted": finish(sessionID, error: nil)
            case "failed": finish(sessionID, error: .failed)
            case "uncertain": finish(sessionID, error: .uncertain)
            default: break
            }
            return
        }
        // 타임아웃 이후 뒤늦게 도착한 ack: failed 면 재시도를 풀고, accepted 면 이미 보냄으로 확정한다.
        guard let route = routes[sessionID], route.lastClaimedID == uuid,
              route.question.host == hostID, route.turnKey == turnKey,
              route.repeatError == .uncertain else { return }
        switch result {
        case "failed": routes[sessionID]?.repeatError = nil
        case "accepted": routes[sessionID]?.repeatError = .alreadySent
        default: break
        }
    }

    public func turnStarted(sessionID: String) {
        routes[sessionID]?.invalidated = true
        if pending[sessionID]?.text != nil { finish(sessionID, error: .staleQuestion) }
    }

    public func reset() {
        for (session, item) in pending { expire(session: session, id: item.id) }
        for session in routes.keys { routes[session]?.lastSeen = .distantPast }
    }

    private func currentQuestion(_ session: String) -> Question? {
        currentRows().first { $0.id == session }.flatMap(Question.init)
    }

    private func expire(session: String, id: UUID) {
        guard let item = pending[session], item.id == id else { return }
        finish(session, error: item.text == nil ? .uncertain : .unavailable)
    }

    private func finish(_ session: String, error: ClaudeReplyError?) {
        guard let item = pending.removeValue(forKey: session) else { return }
        item.timer.cancel()
        if routes[session]?.question == item.question, item.text == nil {
            routes[session]?.repeatError = error == .failed ? nil : (error ?? .alreadySent)
        }
        if let error { item.continuation.resume(throwing: error) }
        else { item.continuation.resume() }
    }
}
