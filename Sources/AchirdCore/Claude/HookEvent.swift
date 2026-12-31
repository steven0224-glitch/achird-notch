// Adapted from wxtsky/CodeIsland @03c77e9 Sources/CodeIslandCore/Models.swift (MIT) — 필드 이름(hook_event_name·session_id·tool_use_id·agent_id)
import Foundation

/// Claude Code 훅이 보내는 JSON 한 건. 필요한 필드만 꺼내고 `tool_input` 은 모양 그대로 둔다.
public struct HookEvent: Sendable, Equatable {
    public let name: String
    public let sessionId: String
    /// 서브에이전트 안에서 난 이벤트에만 있다(메인 스레드는 nil). 서브에이전트는 부모와 `session_id` 를 공유한다.
    public let agentId: String?
    public let toolName: String?
    /// `PermissionRequest` 에는 없다.
    public let toolUseId: String?
    public let toolInput: JSONValue?
    public let permissionMode: String?
    public let cwd: String?
    public let notificationType: String?
    /// 메인 `Stop` 의 마지막 답(앞 `answerLimit` 자). 메모리에만 두고 저장하거나 기록하지 않는다.
    private(set) var lastAnswer: String? = nil
    var hasLastAnswer: Bool { lastAnswer != nil }
    static let answerLimit = 20_000
    /// 답 전체의 끝에서 고른 조각(`ClaudeAnswer.anchor`).
    private(set) var answerAnchor: String? = nil
    private(set) var questionPreview: String? = nil
    /// `PermissionRequest` 의 `permission_suggestions`: Claude Code 가 이 요청에 제안하는 권한 갱신(규칙 추가 등). 없거나 빈 배열이면 nil.
    /// 데스크탑 앱도 이게 없으면 "한 번만 허용"만 보인다.
    public internal(set) var permissionSuggestions: [JSONValue]? = nil
    /// 메인 `Stop` 의 `background_tasks` 중 아직 도는 서브에이전트·워크플로 수. 0 보다 크면 메인은 끝난 게 아니라
    /// 그 작업이 깨워 주길 기다리며 쉬는 중이다.
    public internal(set) var runningAgentTasks = 0
    /// 메인 멈춤을 "끝남"으로 보지 않게 하는 `background_tasks` 종류. 셸·모니터는 dev 서버처럼, 팀원은 할 일을 마쳐도 대기 상태로
    /// 오래 살 수 있어 넣지 않는다.
    static let agentTaskTypes: Set<String> = ["subagent", "workflow"]
    /// `StopFailure` 의 `error`(오류 종류). 원문 오류 글(`error_details`)은 읽지 않는다.
    public internal(set) var failureKind: String? = nil

    /// 이벤트 이름이나 세션 id 가 없거나 JSON 객체가 아니면 nil.
    public static func parse(_ data: Data) -> HookEvent? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data), case .object = root else { return nil }
        func text(_ key: String) -> String? { root[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }
        guard let name = text("hook_event_name"), let sessionId = text("session_id") else { return nil }
        var event = HookEvent(
            name: name,
            sessionId: sessionId,
            agentId: text("agent_id"),
            toolName: text("tool_name"),
            toolUseId: text("tool_use_id"),
            toolInput: root["tool_input"],
            permissionMode: text("permission_mode"),
            cwd: text("cwd"),
            notificationType: text("notification_type")
        )
        if name == "Stop", event.agentId == nil, let answer = text("last_assistant_message") {
            event.lastAnswer = String(answer.prefix(answerLimit))
            event.questionPreview = replyQuestion(in: answer)
            event.answerAnchor = ClaudeAnswer.anchor(answer)
        }
        if name == "Stop", case .array(let tasks)? = root["background_tasks"] {
            event.runningAgentTasks = tasks.filter { $0["type"]?.string.map(agentTaskTypes.contains) == true }.count
        }
        if name == "StopFailure" { event.failureKind = text("error") }
        // 객체가 아닌 항목은 버린다(`HookResponse.allowForSession` 이 쓸 수 없어 버튼만 보이고 눌러도 안 먹게 된다).
        if name == "PermissionRequest", case .array(let suggestions)? = root["permission_suggestions"] {
            let entries = suggestions.filter { if case .object = $0 { true } else { false } }
            if !entries.isEmpty { event.permissionSuggestions = entries }
        }
        return event
    }
}
