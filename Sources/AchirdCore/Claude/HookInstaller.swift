import Foundation

public struct HookStatus: Equatable, Sendable {
    public var oursInstalled: Set<String>
    public var oursMissing: Set<String>
    /// 설치돼 있지만 지금 앱이 쓰는 명령·시간과 다른 이벤트. 다시 설치하면 그 자리에서 바꾼다.
    public var oursOutdated: Set<String> = []
    public var hasLogi: Bool
    public var isObject: Bool
}

public enum InstallError: Error, Equatable {
    case notAnObject, symlink, alreadyInstalled, changedSinceRead
}

/// `~/.claude/settings.json` 의 `hooks` 에 노치 훅을 덧붙이고 빼는 순수 함수들(CodeIsland ConfigInstaller 의 생각만 빌림).
/// 다시 쓰는 것은 `hooks` 값 하나뿐이고 나머지 텍스트는 바이트 그대로 둔다. `hooks` 안 Logi 항목은 내용(명령 문자열)은 그대로지만
/// 다시 직렬화되므로 이스케이프·키 순서 같은 겉모양은 바뀔 수 있다.
public enum HookInstaller {
    /// 승인·질문을 노치에서 답할 수 있는 시간(12시간). 5분이던 때 자리를 비운 26건이 끊겼고 가장 오래 기다린 것은 3시간 47분이었다(2026-12-27).
    public static let approvalWait = 43_200

    /// matcher 가 nil 이면 항목에 matcher 키를 쓰지 않는다.
    public typealias Event = (name: String, matcher: String?, curlTimeout: Int, hookTimeout: Int)

    /// 한 AI 의 설정 파일에 더할 훅 묶음. `path` = 이 앱이 받는 주소.
    public struct Hooks: Sendable {
        public let events: [Event]
        public let path: String
    }

    public static let claude = Hooks(events: events, path: "/achird/hook")

    public static let events: [Event] = [
        ("PermissionRequest", "*", approvalWait, approvalWait + 5),
        ("PreToolUse", "", 3, 5),
        ("PostToolUse", "", 3, 5),
        ("PostToolUseFailure", "", 3, 5),
        ("PermissionDenied", "", 3, 5),
        ("Stop", nil, 3, 5),
        ("StopFailure", nil, 3, 5),
        ("Notification", nil, 3, 5),
        ("SessionStart", nil, 3, 5),
        ("SessionEnd", nil, 3, 5),
        ("UserPromptSubmit", nil, 3, 5),
        ("SubagentStop", nil, 3, 5),
        ("PreCompact", nil, 3, 5),
        ("PostCompact", nil, 3, 5),
    ]

    /// 토큰은 curl 이 파일에서 읽어 헤더에 넣는다(`--variable`·`--expand-header`, curl 8.3 이상). 셸이 펼치지 않으므로
    /// `ps` 에 보이는 인자에는 `{{token:trim}}` 만 남는다. 토큰 파일이 없으면 curl 이 보내지 않고 끝나며 `exit 0` 으로 지나간다.
    public static func command(event: String, curlTimeout: Int, path: String = claude.path) -> String {
        "curl -s --connect-timeout 0.5 -m \(curlTimeout) -X POST --variable \"token@$HOME/Library/Application Support/achird notch/hook-token\" --expand-header \"X-Achird-Token: {{token:trim}}\" -H 'Content-Type: application/json' --data-binary @- \"http://127.0.0.1:52733\(path)?event=\(event)&client=achird-notch\" 2>/dev/null; exit 0"
    }

    public static func analyze(_ settings: Data, hooks: Hooks = claude) -> HookStatus {
        let names = Set(hooks.events.map(\.name))
        guard let doc = parse(settings) else {
            return HookStatus(oursInstalled: [], oursMissing: names, hasLogi: false, isObject: false)
        }
        var installed = Set<String>(), outdated = Set<String>()
        var hasLogi = false
        for (event, list) in doc.hooks {
            for entry in list as? [Any] ?? [] {
                for hook in hookList(entry) {
                    let c = hook["command"] as? String ?? ""
                    if isOurs(c) {
                        installed.insert(event)
                        if let now = hooks.events.first(where: { $0.name == event }), !isCurrent(hook, now, hooks) { outdated.insert(event) }
                    }
                    if c.contains("localhost:51517") { hasLogi = true }
                }
            }
        }
        installed.formIntersection(names)
        return HookStatus(oursInstalled: installed, oursMissing: names.subtracting(installed), oursOutdated: outdated, hasLogi: hasLogi, isObject: true)
    }

    /// 각 이벤트 배열 끝에 우리 항목을 덧붙인 새 텍스트. 우리 항목이 이미 있는 이벤트는 건너뛰되, 명령·시간이 옛것이면 그 둘만 바꾼다.
    public static func plannedInstall(_ settings: Data, hooks ours: Hooks = claude) -> Result<String, InstallError> {
        guard let doc = parse(settings) else { return .failure(.notAnObject) }
        var hooks = doc.hooks
        var changed = false
        for e in ours.events {
            let existing = hooks[e.name]
            guard existing == nil || existing is [Any] else { return .failure(.notAnObject) }
            var list = existing as? [Any] ?? []
            if list.contains(where: { commands($0).contains(where: isOurs) }) {
                let updated = list.map { updating($0, to: hook(e, ours)) }
                guard let new = updated as? [NSObject], let old = list as? [NSObject], new != old else { continue }
                hooks[e.name] = updated
                changed = true
                continue
            }
            var entry: [String: Any] = ["hooks": [hook(e, ours)]]
            if let matcher = e.matcher { entry["matcher"] = matcher }
            list.append(entry)
            hooks[e.name] = list
            changed = true
        }
        guard changed else { return .failure(.alreadyInstalled) }
        return JSONMinimalEditor.setTopLevelValue(in: doc.text, key: "hooks", value: hooks).map { .success($0) } ?? .failure(.notAnObject)
    }

    /// 우리 훅만 뺀 새 텍스트. 빈 항목·빈 이벤트 배열·빈 `hooks` 는 지운다. 우리 훅이 없으면 원문 그대로.
    public static func plannedUninstall(_ settings: Data) -> Result<String, InstallError> {
        guard let doc = parse(settings) else { return .failure(.notAnObject) }
        var hooks = doc.hooks
        var changed = false
        for (event, value) in doc.hooks {
            guard let list = value as? [Any] else { continue }
            var kept: [Any] = []
            var eventChanged = false
            for entry in list {
                guard var dict = entry as? [String: Any], let inner = dict["hooks"] as? [Any] else { kept.append(entry); continue }
                let rest = inner.filter { !isOurs(($0 as? [String: Any])?["command"] as? String ?? "") }
                if rest.count == inner.count { kept.append(entry); continue }
                eventChanged = true
                if !rest.isEmpty { dict["hooks"] = rest; kept.append(dict) }
            }
            guard eventChanged else { continue }
            hooks[event] = kept.isEmpty ? nil : kept
            changed = true
        }
        guard changed else { return .success(doc.text) }
        let result = hooks.isEmpty
            ? JSONMinimalEditor.deleteTopLevelKey(in: doc.text, key: "hooks")
            : JSONMinimalEditor.setTopLevelValue(in: doc.text, key: "hooks", value: hooks)
        return result.map { .success($0) } ?? .failure(.notAnObject)
    }

    /// 같은 폴더의 `<파일명>.achird-backup-YYYYMMDD-HHmmss` (로컬 시각).
    public static func backupURL(for target: URL, now: Date) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return target.deletingLastPathComponent().appendingPathComponent("\(target.lastPathComponent).achird-backup-\(f.string(from: now))")
    }

    /// 심링크면 쓰지 않는다. `expectedOriginal`(계획을 만든 원문, 파일이 없었으면 빈 Data)과 지금 내용이 다르면 쓰지 않는다.
    /// 원본이 있으면 백업부터 만들고(같은 초에 또 쓰면 `-2`, `-3` … 을 붙임), 같은 폴더 임시 파일에 쓴 뒤 rename 으로 바꿔 끼운다.
    public static func write(_ text: String, to target: URL, expectedOriginal: Data, now: Date, fileManager: FileManager) throws {
        let path = target.path
        // attributesOfItem 은 lstat 이라 링크를 따라가지 않는다.
        let attributes = try? fileManager.attributesOfItem(atPath: path)
        if attributes?[.type] as? FileAttributeType == .typeSymbolicLink { throw InstallError.symlink }
        let current = attributes == nil ? Data() : try Data(contentsOf: target)
        // 미리보기를 보는 사이 Logi·Claude Code 가 파일을 고쳤으면 그 변경을 덮지 않는다.
        guard current == expectedOriginal else { throw InstallError.changedSinceRead }
        if attributes != nil {
            let base = backupURL(for: target, now: now)
            var backup = base
            var n = 2
            while fileManager.fileExists(atPath: backup.path) {
                backup = URL(fileURLWithPath: "\(base.path)-\(n)")
                n += 1
            }
            try fileManager.copyItem(at: target, to: backup)
        }
        let dir = target.deletingLastPathComponent()
        // 새 파일 생성 시 부모 폴더(~/.claude)가 없으면 임시 파일 쓰기가 실패한다.
        if attributes == nil, !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let tmp = dir.appendingPathComponent(".\(target.lastPathComponent).achird-tmp-\(UUID().uuidString)")
        do {
            try Data(text.utf8).write(to: tmp)
            if let mode = attributes?[.posixPermissions] {
                try fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: tmp.path)
            }
            guard rename(tmp.path, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? fileManager.removeItem(at: tmp)
            throw error
        }
    }

    // MARK: - Private

    private static func isOurs(_ command: String) -> Bool {
        command.contains("/achird/") && command.contains("achird-notch")
    }

    private static func hookList(_ entry: Any) -> [[String: Any]] {
        ((entry as? [String: Any])?["hooks"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }

    private static func commands(_ entry: Any) -> [String] { hookList(entry).compactMap { $0["command"] as? String } }

    private static func hook(_ e: Event, _ hooks: Hooks) -> [String: Any] {
        ["type": "command", "command": command(event: e.name, curlTimeout: e.curlTimeout, path: hooks.path), "timeout": e.hookTimeout]
    }

    private static func isCurrent(_ installed: [String: Any], _ e: Event, _ hooks: Hooks) -> Bool {
        installed["command"] as? String == command(event: e.name, curlTimeout: e.curlTimeout, path: hooks.path) && installed["timeout"] as? Int == e.hookTimeout
    }

    /// 한 항목 안에서 우리 훅의 명령·시간만 바꾼다. matcher 와 남의 훅은 그대로다.
    private static func updating(_ entry: Any, to new: [String: Any]) -> Any {
        guard var dict = entry as? [String: Any], let inner = dict["hooks"] as? [Any] else { return entry }
        dict["hooks"] = inner.map { item -> Any in
            guard let old = item as? [String: Any], isOurs(old["command"] as? String ?? "") else { return item }
            return old.merging(new) { $1 }
        }
        return dict
    }

    /// 최상위가 객체이고 `hooks` 가 없거나 객체일 때만 값을 준다.
    private static func parse(_ settings: Data) -> (text: String, hooks: [String: Any])? {
        guard let text = String(data: settings, encoding: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: settings)) as? [String: Any] else { return nil }
        guard let hooks = root["hooks"] else { return (text, [:]) }
        guard let dict = hooks as? [String: Any] else { return nil }
        return (text, dict)
    }
}
