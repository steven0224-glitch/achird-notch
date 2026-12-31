import Foundation

/// 세션 대화창이 찬 정도. mod `session.measure` 의 `context`.
public struct ContextFill: Sendable, Equatable {
    /// 그 창의 첫 응답 전이나 압축 직후에는 없다.
    public let tokens: Int?
    /// mod 측정이 없고 대화 기록 토큰만 알 때는 없다(막대·% 없이 토큰만 보여 준다).
    public let window: Int?
    /// 0–100 정수. 엔진이 모르면 없다.
    public let percent: Int?
}

/// 요금제 한도 하나. 계정 공통이라 세션과 상관없다.
public struct RateLimit: Sendable, Equatable {
    /// five_hour | seven_day | spend_limit | …
    public let kind: String
    /// 0–100, 소수 한 자리.
    public let percentUsed: Double
    public let resetsAt: Date?
}

/// achird-bridge mod 가 `POST /achird/mod/<event>` 로 보내는 이벤트. 서브에이전트의 turn 이벤트는 mod 가 거른다.
public enum ModEvent: Sendable, Equatable {
    case start(sessionId: String, hostSessionId: String?, cwd: String, model: String?)
    case measure(sessionId: String, context: ContextFill?, limits: [RateLimit])
    /// `planInput` 은 `mcp__ccd_turn__update_plan` 의 입력(본문 키 `plan`).
    case toolCall(sessionId: String, tool: String, agentId: String?, planInput: JSONValue?)
    case turnStart(sessionId: String)
    case turnComplete(sessionId: String, reason: String, durationMs: Int)

    /// 모르는 이벤트, JSON 객체가 아닌 본문, 필수 키(`sessionId` 등)가 없거나 빈 본문은 nil.
    /// 한도 항목 중 `kind`·`percentUsed` 가 없는 것은 건너뛴다.
    public static func parse(event: String, body: Data) -> ModEvent? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: body), case .object = root,
              let sessionId = text(root["sessionId"]) else { return nil }
        switch event {
        case "session.start":
            guard let cwd = text(root["cwd"]) else { return nil }
            return .start(sessionId: sessionId, hostSessionId: text(root["hostSessionId"]), cwd: cwd, model: text(root["model"]))
        case "session.measure":
            return .measure(sessionId: sessionId, context: root["context"].flatMap(contextFill),
                            limits: root["rateLimits"]?.array?.compactMap(rateLimit) ?? [])
        case "tool.call":
            guard let tool = text(root["tool"]) else { return nil }
            let plan = root["plan"].flatMap { $0 == .null ? nil : $0 }
            return .toolCall(sessionId: sessionId, tool: tool, agentId: text(root["agentId"]), planInput: plan)
        case "turn.start":
            return .turnStart(sessionId: sessionId)
        case "turn.complete":
            guard let reason = text(root["reason"]) else { return nil }
            let duration = root["durationMs"]?.double.flatMap { Int(exactly: $0.rounded()) } ?? 0
            return .turnComplete(sessionId: sessionId, reason: reason, durationMs: duration)
        default:
            return nil
        }
    }

    private static func text(_ v: JSONValue?) -> String? {
        v?.string.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func contextFill(_ v: JSONValue) -> ContextFill? {
        guard let window = v["window"]?.int else { return nil }
        return ContextFill(tokens: v["tokens"]?.int, window: window, percent: v["percent"]?.int)
    }

    private static func rateLimit(_ v: JSONValue) -> RateLimit? {
        guard let kind = text(v["kind"]), let used = v["percentUsed"]?.double else { return nil }
        return RateLimit(kind: kind, percentUsed: used, resetsAt: v["resetsAt"]?.string.flatMap(date))
    }

    /// JS `toISOString()` 은 밀리초를 붙이고, 다른 곳은 안 붙일 수 있다.
    private static func date(_ s: String) -> Date? {
        (try? Date(s, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(s, strategy: .iso8601))
    }
}
