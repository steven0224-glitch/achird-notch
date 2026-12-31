import Foundation

public struct GeminiHookStatus: Equatable, Sendable {
    public var isObject: Bool
    public var isInstalled: Bool
    /// 설치돼 있지만 지금 앱이 쓰는 훅과 다르다(다시 설치해야 갱신된다).
    public var isOutdated = false
    public var otherHookNames: [String]
}

public enum GeminiHookInstallError: Error, Equatable, Sendable {
    case notObject
    case symlink
    case changedSinceRead
}

/// `~/.gemini/config/hooks.json` 에 `"achird-notch"` 훅 묶음만 안전하게 추가·제거한다.
/// 다른 훅 키는 건드리지 않고, 쓰기 전에 백업 파일을 만들며, 심링크에는 쓰지 않는다.
public enum GeminiHookInstaller {
    public static let hookKey = "achird-notch"
    public static let defaultTools: Set<String> = ["run_command"]
    public static let events = ["SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"]

    /// `tools` = 노치에서 승인받을 도구. 고른 도구가 바뀌면 설치된 훅은 옛것이다.
    public static func analyze(_ data: Data, tools: Set<String> = defaultTools, port: UInt16 = ClaudeEndpoint.port) -> GeminiHookStatus {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return GeminiHookStatus(isObject: false, isInstalled: false, otherHookNames: [])
        }
        let installed = root[hookKey] != nil
        let others = root.keys.filter { $0 != hookKey }.sorted()
        let outdated = installed && !((root[hookKey] as? NSDictionary)?.isEqual(to: hookSpec(tools: tools, port: port)) ?? false)
        return GeminiHookStatus(isObject: true, isInstalled: installed, isOutdated: outdated, otherHookNames: others)
    }

    /// 훅 명령: 노치 앱이 꺼져 있거나 연결에 실패해도 0 으로 종료해 Antigravity 를 막지 않는다.
    /// `PreToolUse` 는 decision 이 없으면 Antigravity 가 allow 로 보므로 `ask`(원래 권한 확인)로 넘긴다.
    /// 토큰은 `HookInstaller.command` 처럼 curl 이 파일에서 읽어 `ps` 인자에 남지 않는다.
    public static func hookCommand(event: String, port: UInt16 = ClaudeEndpoint.port) -> String {
        let maxTime = event == "PreToolUse" ? 115 : 2
        let fallback = String(decoding: event == "PreToolUse" ? GeminiHookResponse.ask() : GeminiHookResponse.empty, as: UTF8.self)
        return "OUT=\"$(/usr/bin/curl -sS --max-time \(maxTime) "
            + "--variable \"token@$HOME/Library/Application Support/achird notch/hook-token\" "
            + "--expand-header 'X-Achird-Token: {{token:trim}}' -H 'Content-Type: application/json' "
            + "--data-binary @- 'http://127.0.0.1:\(port)/achird/gemini?event=\(event)' 2>/dev/null)\"; "
            + "if [ -n \"$OUT\" ]; then printf '%s' \"$OUT\"; else printf '%s' '\(fallback)'; fi"
    }

    public static func plannedInstall(_ original: Data, tools: Set<String> = defaultTools,
                                      port: UInt16 = ClaudeEndpoint.port) -> Result<String, GeminiHookInstallError> {
        editing(original) { $0[hookKey] = hookSpec(tools: tools, port: port) }
    }

    public static func plannedUninstall(_ original: Data) -> Result<String, GeminiHookInstallError> {
        editing(original) { $0.removeValue(forKey: hookKey) }
    }

    private static func editing(_ original: Data, _ mutate: (inout [String: Any]) -> Void) -> Result<String, GeminiHookInstallError> {
        let input = original.isEmpty ? Data("{}\n".utf8) : original
        guard var root = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] else {
            return .failure(.notObject)
        }
        mutate(&root)
        guard let encoded = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
            return .failure(.notObject)
        }
        return .success(String(decoding: encoded, as: UTF8.self) + "\n")
    }

    public static func write(_ text: String, to url: URL, expectedOriginal: Data, now: Date = Date(),
                             fileManager fm: FileManager = .default) throws {
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if let dirAttrs = try? fm.attributesOfItem(atPath: dir.path),
           dirAttrs[.type] as? FileAttributeType == .typeSymbolicLink {
            throw GeminiHookInstallError.symlink
        }
        // 백업 실패가 원본 덮어쓰기로 이어지지 않게 Claude 설치기의 쓰기 절차를 그대로 쓴다.
        do {
            try HookInstaller.write(text, to: url, expectedOriginal: expectedOriginal, now: now, fileManager: fm)
        } catch InstallError.symlink {
            throw GeminiHookInstallError.symlink
        } catch InstallError.changedSinceRead {
            throw GeminiHookInstallError.changedSinceRead
        }
    }

    private static func hookSpec(tools: Set<String>, port: UInt16) -> [String: Any] {
        func flat(_ event: String, timeout: Int) -> [[String: Any]] {
            [["type": "command", "command": hookCommand(event: event, port: port), "timeout": timeout]]
        }
        func grouped(_ event: String, matcher: String, timeout: Int) -> [[String: Any]] {
            [["matcher": matcher, "hooks": flat(event, timeout: timeout)]]
        }
        var spec: [String: Any] = [
            "enabled": true,
            "SessionStart": flat("SessionStart", timeout: 5),
            "PreInvocation": flat("PreInvocation", timeout: 5),
            "PostToolUse": grouped("PostToolUse", matcher: "*", timeout: 5),
            "Stop": flat("Stop", timeout: 5),
        ]
        // 고른 도구에만 건다. 훅이 걸린 도구는 "의견 없음"으로 답할 수 없어(기본값 allow) Antigravity 의 권한 설정을 덮는다.
        let matched = GeminiApp.configurableApprovalTools.map(\.id).filter(tools.contains)
        if !matched.isEmpty { spec["PreToolUse"] = grouped("PreToolUse", matcher: matched.joined(separator: "|"), timeout: 120) }
        return spec
    }
}
