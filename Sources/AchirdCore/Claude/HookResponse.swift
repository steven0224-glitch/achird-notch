// Ported from wxtsky/CodeIsland @03c77e9 Sources/CodeIsland/AppState+ToolUseCache.swift (MIT) — 허용·결정 없음 응답 문자열
// Adapted from wxtsky/CodeIsland @03c77e9 Sources/CodeIsland/AppState.swift (MIT) — 세션 규칙 허용(claudeAlwaysAllowResponse), AskUserQuestion updatedInput 모양
import Foundation

/// `PermissionRequest` 훅이 stdout 으로 내보낼 응답 본문. 노치가 답하지 않은 요청에는 반드시 `noDecision` 을 쓴다(기본 허용·거절 금지).
public enum HookResponse {
    /// 결정하지 않는다. Claude Code 가 자기 승인 창을 그대로 쓴다.
    public static let noDecision = Data("{}".utf8)

    /// 노치 거절 버튼이 `deny(message:)` 에 넘기는 문구. `interrupt` 는 보내지 않는다.
    public static let notchDenyMessage = String(localized: "사용자가 노치에서 거절함. 다른 방법을 쓰거나 멈추고 사용자에게 물을 것")

    /// 이번 한 번만 허용. 더 붙이면 일부 에이전트가 거부하므로 이 글자 그대로 둔다.
    public static func allowOnce() -> Data {
        Data(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#.utf8)
    }

    public static func deny(message: String) -> Data {
        permission(["behavior": .string("deny"), "message": .string(message)])
    }

    /// 허용하고, Claude Code 가 이 요청에 제안한 권한 갱신(`permission_suggestions`)을 이 세션 동안만 적용한다
    /// (`destination` 을 `session` 으로 바꿔 설정 파일에 쓰지 않는다). 데스크탑 앱의 "이 세션에서 계속 허용"과 같은 범위다.
    /// 제안이 없으면 nil — 도구 전체를 허용하는 규칙을 지어내지 않는다.
    public static func allowForSession(suggestions: [JSONValue]?) -> Data? {
        let entries = (suggestions ?? []).compactMap { suggestion -> JSONValue? in
            guard case .object(var entry) = suggestion else { return nil }
            entry["destination"] = .string("session")
            return .object(entry)
        }
        guard !entries.isEmpty else { return nil }
        return permission(["behavior": .string("allow"), "updatedPermissions": .array(entries)])
    }

    /// AskUserQuestion 에 답한다. `original` 은 요청의 `tool_input` 전체, `answers` 는 질문 문장 → 답.
    /// `questions` 배열이 없으면 Claude Code 가 죽으므로 답하지 않고 `noDecision` 을 돌려준다.
    public static func answerQuestions(original: JSONValue, answers: [String: String]) -> Data {
        guard case .object(var input) = original, case .array? = input["questions"] else { return noDecision }
        input["answers"] = .object(answers.mapValues { .string($0) })
        return permission(["behavior": .string("allow"), "updatedInput": .object(input)])
    }

    /// 여러 개 고르기의 답 문자열: 고른 라벨을 선택지 순서대로 ", " 로 잇는다.
    public static func multiSelectAnswer(selected: Set<String>, optionOrder: [String]) -> String {
        optionOrder.filter(selected.contains).joined(separator: ", ")
    }

    private static func permission(_ decision: [String: JSONValue]) -> Data {
        let root = JSONValue.object(["hookSpecificOutput": .object([
            "hookEventName": .string("PermissionRequest"),
            "decision": .object(decision),
        ])])
        return Data(root.canonicalString().utf8)
    }
}
