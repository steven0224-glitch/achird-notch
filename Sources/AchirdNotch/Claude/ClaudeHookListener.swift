import AchirdCore
import Foundation
import Network

/// 훅 명령(curl)·achird-bridge mod 가 보내는 요청을 받는 루프백 HTTP 서버. `127.0.0.1:52733` 에만 연다.
/// 머리만 먼저 읽어 토큰(`X-Achird-Token`)·선언된 크기·경로를 판정하고(틀리면 401·413·404, 본문은 읽지 않음), 통과한 요청만 본문까지 받는다.
/// 승인 요청 연결은 `ClaudeCenter` 가 답할 때까지 열어 두고, 그 전에 끊기면 `hookConnectionClosed` 를 알린다.
/// 연결 처리는 모두 메인 큐에서 한다(요청은 작고 1 MiB 를 넘지 않는다). 받은 순서대로 센터에 넘기기 위함이기도 하다(R6).
@MainActor
final class ClaudeHookListener {
    private let center: ClaudeCenter
    private let gemini: GeminiCenter?
    private let gpt: GeminiCenter?
    private let replies: ClaudeReplyDelivery
    private let log: (String, [String: String]) -> Void
    private let port: UInt16
    private let tokenURL: URL
    private var listener: NWListener?
    private var token = ""
    private var connections: [UUID: Connection] = [:]
    private var retry: Task<Void, Never>?

    /// `port`·`tokenURL` 은 확인용 하네스가 임시 포트(0 = 아무 포트)·임시 토큰을 넣는 자리. 앱은 기본값만 쓴다.
    init(center: ClaudeCenter, gemini: GeminiCenter? = nil, gpt: GeminiCenter? = nil, replies: ClaudeReplyDelivery,
         log: @escaping (String, [String: String]) -> Void,
         port: UInt16 = ClaudeEndpoint.port, tokenURL: URL = ClaudeEndpoint.tokenURL) {
        self.center = center
        self.gemini = gemini
        self.gpt = gpt
        self.replies = replies
        self.log = log
        self.port = port
        self.tokenURL = tokenURL
    }

    var isRunning: Bool { listener != nil }

    func start() {
        guard listener == nil else { return }
        do {
            token = try HookToken.loadOrCreate(at: tokenURL)
        } catch {
            return failed(String(localized: "토큰 파일 준비 실패"), ["state": "noToken"])
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        params.acceptLocalOnly = true
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params) else {
            return failed(String(localized: "로컬 서버 시작 실패"), ["state": "failed"])
        }
        l.newConnectionHandler = { [weak self, weak l] nw in
            MainActor.assumeIsolated {
                guard let self, let l, self.listener === l else { return nw.cancel() }
                self.accept(nw)
            }
        }
        l.stateUpdateHandler = { [weak self, weak l] state in
            MainActor.assumeIsolated {
                // 재시작 직후 옛 리스너의 늦은 실패 알림이 새 리스너를 끄지 않게 한다.
                guard let self, let l, self.listener === l else { return }
                self.listenerChanged(state)
            }
        }
        listener = l
        l.start(queue: .main)
    }

    /// 새 연결을 받지 않는다. 답을 기다리던 승인 요청에는 결정 없음(`{}`)으로 답하고 닫는다(센터가 끊김으로 처리).
    func stop() {
        replies.reset()
        retry?.cancel()
        retry = nil
        center.connectionProblem = nil
        guard let l = listener else { return }
        listener = nil
        l.cancel()
        let active = Array(connections.values)
        connections.removeAll()
        for c in active {
            if c.waiting && !c.responded { notifyClosed(c) }
            c.nw.cancel()
        }
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            center.connectionProblem = nil
            log("listener", ["state": "ready"])
        case .failed(let error):
            // 포트가 이미 쓰이는 경우 등(업데이트 중 옛 앱이 아직 살아 있음).
            let code = Self.code(error)
            listener?.cancel()
            listener = nil
            failed(code == "posix48" ? String(localized: "포트 \(String(port)) 이미 사용 중") : String(localized: "로컬 서버 오류 (\(code))"), ["state": "failed", "error": code])
        default:
            break
        }
    }

    /// 이유를 설정 창에 보이고 5초 뒤 다시 연다. 같은 이유가 이어지면 기록은 한 번만 남긴다.
    private func failed(_ problem: String, _ details: [String: String]) {
        if center.connectionProblem != problem {
            center.connectionProblem = problem
            log("listener", details)
        }
        retry?.cancel()
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.start()
        }
    }

    // MARK: 연결

    @MainActor
    private final class Connection {
        enum Owner { case claude, gemini, gpt }

        let id = UUID()
        let nw: NWConnection
        var buffer = Data()
        /// 요청을 다 받아 센터에 넘겼고 답을 기다린다. 그 뒤 오는 바이트는 버리고 끊김만 본다.
        var waiting = false
        var responded = false
        var owner: Owner = .claude

        init(_ nw: NWConnection) { self.nw = nw }
    }

    private func accept(_ nw: NWConnection) {
        guard listener != nil else { return nw.cancel() }
        // 상한을 넘으면 읽지 않고 닫는다(`ClaudeConnectionLimits`).
        guard ClaudeConnectionLimits.admits(open: connections.count,
                                            waiting: connections.values.filter { $0.waiting && !$0.responded }.count) else {
            log("http", ["status": "refused"])
            return nw.cancel()
        }
        let c = Connection(nw)
        connections[c.id] = c
        // 마감까지 요청을 다 받지 못한 연결은 닫는다. 승인 대기·답한 연결은 그대로 둔다.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(ClaudeConnectionLimits.headDeadline))
            guard let self, self.connections[c.id] != nil,
                  ClaudeConnectionLimits.expiresAtDeadline(waiting: c.waiting, responded: c.responded) else { return }
            self.log("http", ["status": "timeout"])
            c.nw.cancel()
        }
        nw.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.closed(c)
                default: break
                }
            }
        }
        nw.start(queue: .main)
        receive(c)
    }

    private func receive(_ c: Connection) {
        c.nw.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !c.responded else { return }
                if c.waiting {
                    if isComplete || error != nil { self.closed(c) } else { self.receive(c) }
                    return
                }
                if let data { c.buffer.append(data) }
                self.handle(c)
                guard !c.responded, !c.waiting else { return }
                if isComplete || error != nil { c.nw.cancel() } else { self.receive(c) }
            }
        }
    }

    /// 머리 → 판정 → (훅·mod 만) 본문. 아직 덜 왔으면 아무것도 하지 않는다(더 받는다).
    private func handle(_ c: Connection) {
        switch HTTPRequest.parseHead(c.buffer) {
        case .incomplete: return
        case .invalid: return respond(c, 400)
        case .head(let head, _):
            let route = ClaudeRoute.route(head: head, token: token)
            switch route {
            case .unauthorized: return respond(c, 401)
            case .tooLarge: return respond(c, 413)
            case .notFound: return respond(c, 404)
            case .hook, .mod, .gemini, .gpt: break
            }
            switch HTTPRequest.parseHTTP(c.buffer) {
            case .incomplete: return
            case .invalid: respond(c, 400)
            case .tooLarge: respond(c, 413)
            case .request(let request): dispatch(c, route, request.body)
            }
        }
    }

    private func dispatch(_ c: Connection, _ route: ClaudeRoute, _ body: Data) {
        // 승인 대기가 수 분 이어져도 파싱이 끝난 요청 본문 버퍼를 붙잡지 않는다.
        c.buffer = Data()
        switch route {
        case .hook:
            guard let event = HookEvent.parse(body) else { return respond(c, 400) }
            if event.agentId == nil, event.name == "UserPromptSubmit" || event.name == "SessionEnd" {
                replies.turnStarted(sessionID: event.sessionId)
            }
            c.waiting = true
            center.receiveHook(event, requestId: c.id) { [weak self] reply in self?.respond(c, 200, reply) }
            // 바로 답하지 않은 승인 요청은 끊김을 지켜본다.
            if !c.responded { receive(c) }
        case .mod(let name) where name == "reply.poll" || name == "reply.ack":
            guard let message = try? JSONDecoder().decode(ReplyMessage.self, from: body),
                  !message.sessionId.isEmpty, message.sessionId.utf8.count <= 128,
                  ClaudeDeepLink.url(hostSessionId: message.hostSessionId) != nil,
                  !message.turnKey.isEmpty, message.turnKey.utf8.count <= 128 else { return respond(c, 400) }
            if name == "reply.poll" {
                respond(c, 200, replies.poll(sessionID: message.sessionId, hostID: message.hostSessionId, turnKey: message.turnKey))
            } else {
                guard let id = message.requestId, UUID(uuidString: id) != nil,
                      let result = message.result, ["accepted", "failed", "uncertain"].contains(result) else { return respond(c, 400) }
                replies.ack(sessionID: message.sessionId, hostID: message.hostSessionId, turnKey: message.turnKey,
                            requestID: id, result: result)
                respond(c, 200)
            }
        case .mod(let name):
            guard let event = ModEvent.parse(event: name, body: body) else { return respond(c, 400) }
            if case .turnStart(let id) = event { replies.turnStarted(sessionID: id) }
            center.receiveMod(event)
            respond(c, 200)
        case .gemini(let eventName):
            deliver(GeminiHookEvent.parse(body, fallbackEvent: eventName), to: gemini, as: .gemini, c)
        case .gpt(let eventName):
            deliver(CodexHook.parse(body, fallbackEvent: eventName), to: gpt, as: .gpt, c)
        case .unauthorized, .tooLarge, .notFound:
            respond(c, 404)
        }
    }

    private func deliver(_ event: GeminiHookEvent?, to agent: GeminiCenter?, as owner: Connection.Owner, _ c: Connection) {
        guard let agent else { return respond(c, 404) }
        guard let event else { return respond(c, 400) }
        c.owner = owner
        c.waiting = true
        agent.receiveHook(event, requestId: c.id) { [weak self] reply in self?.respond(c, 200, reply) }
        if !c.responded { receive(c) }
    }

    private struct ReplyMessage: Decodable {
        var sessionId: String
        var hostSessionId: String
        var turnKey: String
        var requestId: String?
        var result: String?
    }

    private func respond(_ c: Connection, _ status: Int, _ body: Data = Data()) {
        guard !c.responded else { return }
        c.responded = true
        if status != 200 { log("http", ["status": String(status)]) }
        let head = "HTTP/1.1 \(status) \(Self.reason(status))\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        let nw = c.nw
        nw.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in nw.cancel() })
    }

    /// 끊겼다. 답을 기다리던 승인 요청이면 센터에 알린다(센터는 결정 없음으로 답하려 하지만 연결이 없어 버려진다).
    private func closed(_ c: Connection) {
        guard connections.removeValue(forKey: c.id) != nil else { return }
        if c.waiting && !c.responded { notifyClosed(c) }
        c.nw.cancel()
    }

    private func notifyClosed(_ c: Connection) {
        switch c.owner {
        case .claude: center.hookConnectionClosed(c.id)
        case .gemini: gemini?.hookConnectionClosed(c.id)
        case .gpt: gpt?.hookConnectionClosed(c.id)
        }
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 413: "Payload Too Large"
        default: "Error"
        }
    }

    /// 오류 번호만(48 = 포트를 이미 씀).
    private static func code(_ error: NWError) -> String {
        if case .posix(let code) = error { return "posix\(code.rawValue)" }
        return "other"
    }
}
