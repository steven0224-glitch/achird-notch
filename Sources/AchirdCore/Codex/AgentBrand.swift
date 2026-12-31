import Foundation

/// `GeminiCenter`(세션 줄·승인 카드·거품·한도)를 함께 쓰는 AI. 이름·페이지·훅 답 형식만 다르다.
public enum AgentBrand: String, CaseIterable, Sendable {
    /// Antigravity(Gemini).
    case gemini
    /// ChatGPT 앱·CLI 의 Codex(GPT).
    case gpt

    /// 코딩 도구 이름. 같은 회사의 일반 채팅은 `WidgetID.chatName`.
    public var name: String { self == .gemini ? "Antigravity" : "Codex" }
    /// 세션을 여는 앱 이름.
    public var appName: String { self == .gemini ? "Antigravity" : "ChatGPT" }
    public var widget: WidgetID { self == .gemini ? .gemini : .gpt }
    public var activity: ActivityKind { self == .gemini ? .gemini : .gpt }
    public var approvalHold: NotchHold { self == .gemini ? .geminiApproval : .gptApproval }

    var allowReply: Data {
        switch self {
        case .gemini: GeminiHookResponse.allow()
        case .gpt: CodexHook.allow
        }
    }

    /// 앱의 원래 승인 창으로 넘긴다.
    var askReply: Data {
        switch self {
        case .gemini: GeminiHookResponse.ask()
        case .gpt: CodexHook.undecided
        }
    }

    var denyReply: Data {
        switch self {
        case .gemini: GeminiHookResponse.deny()
        case .gpt: CodexHook.deny()
        }
    }
}

extension WidgetID {
    /// AI 페이지에 함께 있는 일반 채팅의 이름. 코딩 도구(Claude Code·Antigravity·Codex)와 다르게 부른다.
    public var chatName: String {
        switch self {
        case .gemini: "Gemini"
        case .gpt: "ChatGPT"
        default: "Claude"
        }
    }
}

/// 한 AI 의 연동 설정 네 가지.
public struct AgentSettings: Equatable, Sendable {
    public var enabled = true
    public var autoExpand = true
    public var doneNotice = true
    public var limitNotice = true
}

extension AppSettings {
    public subscript(agent brand: AgentBrand) -> AgentSettings {
        get {
            switch brand {
            case .gemini: AgentSettings(enabled: geminiEnabled, autoExpand: geminiAutoExpand, doneNotice: geminiDoneNotice, limitNotice: geminiLimitNotice)
            case .gpt: AgentSettings(enabled: gptEnabled, autoExpand: gptAutoExpand, doneNotice: gptDoneNotice, limitNotice: gptLimitNotice)
            }
        }
        set {
            switch brand {
            case .gemini: (geminiEnabled, geminiAutoExpand, geminiDoneNotice, geminiLimitNotice) = (newValue.enabled, newValue.autoExpand, newValue.doneNotice, newValue.limitNotice)
            case .gpt: (gptEnabled, gptAutoExpand, gptDoneNotice, gptLimitNotice) = (newValue.enabled, newValue.autoExpand, newValue.doneNotice, newValue.limitNotice)
            }
        }
    }
}
