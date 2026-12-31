import Foundation

/// 위성 거품에서 세션 하나를 나타내는 점. 순서 = 급한 순.
public enum AgentDot: Int, Sendable, Comparable {
    /// 승인·질문·답을 기다린다.
    case attention
    case working, failed, done

    public static func < (a: AgentDot, b: AgentDot) -> Bool { a.rawValue < b.rawValue }
}

/// Claude·Gemini 위성 거품 하나가 그리는 것: 세션마다 점 하나, 가장 급한 점의 색이 테두리.
public struct AgentBubbleState: Sendable, Equatable {
    /// 급한 순. 쉬는 세션과 끝난 지 오래된 세션은 없다.
    public private(set) var dots: [AgentDot] = []
    /// 일하거나 기다리는 세션이 없을 때 거품을 치우는 시각. 있으면 nil.
    public private(set) var visibleUntil: Date?

    public init() {}

    /// `dismissed` = 사용자가 위성에서 지운 시각. 그때까지 끝나거나 멈춘 세션은 빼고, 일하거나 기다리는 세션은 그대로 둔다.
    public init(_ all: [(dot: AgentDot, at: Date?)], dismissed: Date? = nil, now: Date) {
        let sessions = all.filter { s in
            guard let dismissed, let at = s.at else { return true }
            return at > dismissed
        }
        func ends(_ window: TimeInterval, _ dot: AgentDot) -> Date? {
            sessions.filter { $0.dot == dot }.compactMap(\.at).max().map { $0 + window }
        }
        dots = sessions.filter { s in
            switch s.dot {
            case .attention, .working: true
            case .failed: s.at.map { now < $0 + Self.failedFor } ?? false
            case .done: s.at.map { now < $0 + Self.doneFor } ?? false
            }
        }.map(\.dot).sorted()
        if let first = dots.first, first > .working {
            visibleUntil = [ends(Self.failedFor, .failed), ends(Self.doneAlone, .done)].compactMap { $0 }.max()
        }
    }

    public var urgent: AgentDot? { dots.first }

    public func isVisible(at now: Date) -> Bool { !dots.isEmpty && (visibleUntil.map { now < $0 } ?? true) }
}

// MARK: - 값

extension AgentBubbleState {
    /// 다른 세션이 거품을 띄우고 있을 때 끝난 세션의 점이 남는 시간(초).
    public static let doneFor: TimeInterval = 60
    /// 끝난 세션만 남았을 때 거품이 남는 시간. 끝남 확인(`ClaudeCenter.doneGrace` 3초, 1초 틱) 뒤 체크 신호까지 보인다.
    public static let doneAlone: TimeInterval = 6.5
    /// 오류로 멈춘 세션은 볼 때까지 조금 더 남긴다.
    public static let failedFor: TimeInterval = 600
    /// 체크 신호가 보이는 시간.
    public static let finishFor: TimeInterval = 2.2
    /// 이보다 많으면 점 대신 숫자.
    public static let maxDots = 4
}

extension SessionStatus {
    /// 거품의 점과 끝난 시각. 쉬는 세션은 nil.
    public var bubbleDot: (dot: AgentDot, at: Date?)? {
        switch self {
        case .approval, .question, .needsDesktop, .replyNeeded: (.attention, nil)
        case .working: (.working, nil)
        case .failed(let at): (.failed, at)
        case .done(let at): (.done, at)
        case .idle: nil
        }
    }
}

extension GeminiSessionStatus {
    public var bubbleDot: (dot: AgentDot, at: Date?)? {
        switch self {
        case .approval: (.attention, nil)
        case .working: (.working, nil)
        case .failed(let at): (.failed, at)
        case .done(let at): (.done, at)
        case .idle: nil
        }
    }
}
