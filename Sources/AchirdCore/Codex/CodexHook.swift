import Foundation

/// Codex(ChatGPT 앱·CLI)의 파일 자리. 로그인 파일(`auth.json`)은 읽지 않는다.
public enum CodexApp {
    /// 앞의 것부터 찾는다. Codex 가 든 ChatGPT 앱, 예전 ChatGPT 앱.
    public static let bundleIDs = ["com.openai.codex", "com.openai.chat"]

    public static var rootDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex", directoryHint: .isDirectory)
    }

    public static var hooksURL: URL { rootDirectory.appending(path: "hooks.json", directoryHint: .notDirectory) }

    /// 세션 표가 든 `state_<판>.sqlite`. 판이 오르면 파일이 새로 생겨 가장 높은 것을 쓴다.
    public static func databaseURL(root: URL = rootDirectory) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let versions = names.compactMap { name -> Int? in
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite") else { return nil }
            return Int(name.dropFirst(6).dropLast(7))
        }
        return versions.max().map { root.appending(path: "state_\($0).sqlite", directoryHint: .notDirectory) }
    }

    /// "gpt-6.3-astra" → "GPT-6.3 Astra". 다른 모양의 이름은 그대로 둔다.
    public static func modelName(_ id: String) -> String {
        let parts = id.split(separator: "-")
        guard parts.count > 1, parts[0] == "gpt" else { return id }
        return (["GPT-\(parts[1])"] + parts.dropFirst(2).map(\.capitalized)).joined(separator: " ")
    }

    /// 앱에서 그 대화를 여는 주소(공식 문서 "Deep links").
    public static func threadURL(_ id: String) -> URL? {
        UUID(uuidString: id) == nil ? nil : URL(string: "codex://threads/\(id)")
    }
}

/// Codex `PermissionRequest` 훅. Codex 가 사용자에게 승인을 물으려 할 때만 불린다.
/// 작업 시작·끝은 세션 기록(`CodexTail`)에서 알 수 있어 다른 이벤트에는 걸지 않는다.
public enum CodexHook {
    public static let event = "PermissionRequest"
    static let allow = Data(#"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#.utf8)
    /// 아무것도 출력하지 않으면 Codex 가 원래 승인 창을 띄운다.
    static let undecided = Data()

    static func deny(message: String = GeminiHookResponse.notchDenyMessage) -> Data {
        let body: [String: Any] = ["hookSpecificOutput": ["hookEventName": event, "decision": ["behavior": "deny", "message": message]]]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? undecided
    }

    public static func parse(_ data: Data, fallbackEvent: String? = nil) -> GeminiHookEvent? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data), let id = root["session_id"]?.string, !id.isEmpty,
              let name = root["hook_event_name"]?.string ?? fallbackEvent, !name.isEmpty else { return nil }
        let cwd = root["cwd"]?.string
        return GeminiHookEvent(name: name, conversationId: id, cwd: cwd, workspacePath: cwd, modelName: root["model"]?.string,
                               toolName: root["tool_name"]?.string, toolArgs: root["tool_input"])
    }

    /// `HookInstaller` 가 `~/.codex/hooks.json` 에 더할 항목. 시간은 `GeminiCenter.approvalTimeout` 보다 길어야 노치가 먼저 넘긴다.
    public static let hooks = HookInstaller.Hooks(events: [(event, "*", 115, 120)], path: ClaudeRoute.gptPath)
}
