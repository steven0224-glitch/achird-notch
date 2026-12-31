import XCTest
@testable import AchirdCore

// 픽스처 `Fixtures/claude/settings-with-logi.json` 은 실제 settings.json 의 구조(2칸 들여쓰기, 줄끝 개행 없음,
// 대문자 \uXXXX 이스케이프, Logi 훅 10개 이벤트, `_comment`)만 본떠 지어낸 예시다. 실제 경로·값은 없다.
private func fixtureData() throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "settings-with-logi", withExtension: "json", subdirectory: "Fixtures/claude"))
    return try Data(contentsOf: url)
}

private func object(_ text: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

private func commands(_ entry: Any) -> [String] {
    ((entry as? [String: Any])?["hooks"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["command"] as? String }
}

/// 이벤트 이름 → 그 이벤트 배열 안 Logi 명령 문자열들.
private func logiCommands(_ root: [String: Any]) -> [String: [String]] {
    var out: [String: [String]] = [:]
    for (event, list) in root["hooks"] as? [String: Any] ?? [:] {
        let logi = (list as? [Any] ?? []).flatMap(commands).filter { $0.contains("localhost:51517") }
        if !logi.isEmpty { out[event] = logi }
    }
    return out
}

private func installed(_ data: Data) throws -> String {
    try HookInstaller.plannedInstall(data).get()
}

final class ClaudeHookInstallerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeHookInstallerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testCommandIsFailOpen() {
        let cmd = HookInstaller.command(event: "PreToolUse", curlTimeout: 3)
        for part in ["--connect-timeout 0.5", "-m 3 ", "127.0.0.1:52733", "/achird/hook?event=PreToolUse", "achird-notch", "X-Achird-Token"] {
            XCTAssertTrue(cmd.contains(part), part)
        }
        XCTAssertTrue(cmd.hasSuffix("; exit 0"))
    }

    /// 토큰을 셸이 펼쳐 curl 인자에 넣지 않는다(`ps` 에 보이지 않게). curl 이 토큰 파일을 읽어 헤더에 넣는다.
    func testTokenIsNotExpandedIntoArguments() {
        let cmd = HookInstaller.command(event: "PermissionRequest", curlTimeout: 330)
        XCTAssertFalse(cmd.contains("$("))
        XCTAssertFalse(cmd.contains("`"))
        XCTAssertTrue(cmd.contains(#"--variable "token@$HOME/Library/Application Support/achird notch/hook-token""#))
        XCTAssertTrue(cmd.contains(#"--expand-header "X-Achird-Token: {{token:trim}}""#))
    }

    func testEventsTable() throws {
        let byName = Dictionary(uniqueKeysWithValues: HookInstaller.events.map { ($0.name, $0) })
        XCTAssertEqual(HookInstaller.events.count, 14)
        let pr = try XCTUnwrap(byName["PermissionRequest"])
        XCTAssertEqual(pr.matcher, "*"); XCTAssertEqual(pr.curlTimeout, 43_200); XCTAssertEqual(pr.hookTimeout, 43_205)
        for name in ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionDenied"] {
            XCTAssertEqual(byName[name]?.matcher, "", name)
        }
        for name in ["Stop", "StopFailure", "Notification", "SessionStart", "SessionEnd", "UserPromptSubmit"] {
            let e = try XCTUnwrap(byName[name], name)
            XCTAssertNil(e.matcher, name)
            XCTAssertEqual(e.curlTimeout, 3, name); XCTAssertEqual(e.hookTimeout, 5, name)
        }
    }

    func testInstallAppendsAfterLogi() throws {
        let root = try object(try installed(try fixtureData()))
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let pr = try XCTUnwrap(hooks["PermissionRequest"] as? [Any])
        XCTAssertEqual(pr.count, 2)
        XCTAssertTrue(commands(pr[0])[0].contains("localhost:51517"))
        let ours = try XCTUnwrap(pr[1] as? [String: Any])
        XCTAssertEqual(ours["matcher"] as? String, "*")
        let hook = try XCTUnwrap((ours["hooks"] as? [Any])?.first as? [String: Any])
        XCTAssertEqual(hook["type"] as? String, "command")
        XCTAssertEqual(hook["timeout"] as? Int, 43_205)
        XCTAssertEqual(hook["command"] as? String, HookInstaller.command(event: "PermissionRequest", curlTimeout: 43_200))

        // Logi 에 없는 이벤트는 키를 새로 만든다. matcher 없는 이벤트에는 matcher 키를 쓰지 않는다.
        let denied = try XCTUnwrap(hooks["PermissionDenied"] as? [Any])
        XCTAssertEqual((denied[0] as? [String: Any])?["matcher"] as? String, "")
        let stop = try XCTUnwrap(hooks["Stop"] as? [Any])
        XCTAssertEqual(stop.count, 2)
        XCTAssertNil((stop[1] as? [String: Any])?["matcher"])
        XCTAssertEqual((hooks["SessionStart"] as? [Any])?.count, 3)
    }

    func testLogiEntriesSemanticallyIdentical() throws {
        let data = try fixtureData()
        let original = try object(String(decoding: data, as: UTF8.self))
        let afterInstall = try installed(data)
        XCTAssertEqual(logiCommands(try object(afterInstall)), logiCommands(original))
        XCTAssertEqual(logiCommands(original).count, 10)

        let afterUninstall = try HookInstaller.plannedUninstall(Data(afterInstall.utf8)).get()
        let back = try object(afterUninstall)
        XCTAssertTrue(NSDictionary(dictionary: back).isEqual(to: original))
        // 명령 문자열은 디코딩 뒤 바이트까지 같다.
        for (event, list) in logiCommands(original) {
            XCTAssertEqual(logiCommands(back)[event]?.map { Array($0.utf8) }, list.map { Array($0.utf8) }, event)
        }
    }

    func testTextOutsideHooksUntouched() throws {
        let text = String(decoding: try fixtureData(), as: UTF8.self)
        let result = try installed(try fixtureData())
        let head = try XCTUnwrap(text.range(of: "\"hooks\": "))
        XCTAssertTrue(result.hasPrefix(String(text[..<head.upperBound])))
        let tail = try XCTUnwrap(text.range(of: ",\n  \"permissions\""))
        XCTAssertTrue(result.hasSuffix(String(text[tail.lowerBound...])))
        XCTAssertFalse(result.hasSuffix("\n"))
    }

    func testInstallIsIdempotent() throws {
        let once = try installed(try fixtureData())
        XCTAssertEqual(HookInstaller.plannedInstall(Data(once.utf8)), .failure(.alreadyInstalled))
        let status = HookInstaller.analyze(Data(once.utf8))
        XCTAssertEqual(status.oursInstalled, Set(HookInstaller.events.map(\.name)))
        XCTAssertTrue(status.oursMissing.isEmpty)
        XCTAssertTrue(status.hasLogi)
        XCTAssertTrue(status.isObject)
    }

    func testUninstallRemovesOnlyOurs() throws {
        let once = try installed(try fixtureData())
        let removed = try HookInstaller.plannedUninstall(Data(once.utf8)).get()
        let status = HookInstaller.analyze(Data(removed.utf8))
        XCTAssertTrue(status.oursInstalled.isEmpty)
        XCTAssertTrue(status.hasLogi)
        let hooks = try XCTUnwrap(try object(removed)["hooks"] as? [String: Any])
        XCTAssertNil(hooks["PermissionDenied"])
        XCTAssertEqual((hooks["SessionStart"] as? [Any])?.count, 2)

        // 한 항목 안에 남의 훅과 섞여 있으면 우리 훅만 빼고 항목은 남긴다.
        let mixed = """
        {"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo mine"}, {"type": "command", "command": "\(HookInstaller.command(event: "Stop", curlTimeout: 3).replacingOccurrences(of: "\"", with: "\\\""))"}]}]}}
        """
        let cleaned = try object(try HookInstaller.plannedUninstall(Data(mixed.utf8)).get())
        let stop = try XCTUnwrap((cleaned["hooks"] as? [String: Any])?["Stop"] as? [Any])
        XCTAssertEqual(stop.flatMap(commands), ["echo mine"])
    }

    func testUninstallWithoutOursLeavesTextAlone() throws {
        let text = String(decoding: try fixtureData(), as: UTF8.self)
        XCTAssertEqual(try HookInstaller.plannedUninstall(try fixtureData()).get(), text)
    }

    func testInstallIntoFileWithoutHooksAndBack() throws {
        let plain = "{\n  \"env\": {}\n}"
        let once = try installed(Data(plain.utf8))
        XCTAssertEqual(HookInstaller.analyze(Data(once.utf8)).oursMissing, [])
        XCTAssertFalse(HookInstaller.analyze(Data(once.utf8)).hasLogi)
        XCTAssertEqual(try HookInstaller.plannedUninstall(Data(once.utf8)).get(), plain)
    }

    /// 옛 앱이 설치한 훅: 새 이벤트 3개만 빠졌다고 알리고, 다시 설치하면 그것만 더한다.
    func testOlderInstallReportsAndAddsOnlyTheNewEvents() throws {
        let new: Set<String> = ["SubagentStop", "PreCompact", "PostCompact"]
        var root = try object(try installed(try fixtureData()))
        var hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        for name in new {
            let ours = try XCTUnwrap((hooks[name] as? [Any])?.last as? [String: Any], name)
            XCTAssertNil(ours["matcher"], name)
            hooks[name] = (hooks[name] as? [Any]).map { $0.filter { !commands($0).contains { $0.contains("achird-notch") } } }
        }
        root["hooks"] = hooks
        let older = try JSONSerialization.data(withJSONObject: root)
        XCTAssertEqual(HookInstaller.analyze(older).oursMissing, new)

        let again = try XCTUnwrap(try object(try installed(older))["hooks"] as? [String: Any])
        for e in HookInstaller.events {
            let ours = (again[e.name] as? [Any] ?? []).flatMap(commands).filter { $0.contains("achird-notch") }
            XCTAssertEqual(ours.count, 1, e.name)
        }
    }

    func testMissingOursAfterRewriteIsReportedMissing() throws {
        var root = try object(try installed(try fixtureData()))
        var hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        hooks["PermissionDenied"] = nil
        hooks["Stop"] = (hooks["Stop"] as? [Any]).map { $0.filter { !commands($0).contains { $0.contains("achird-notch") } } }
        root["hooks"] = hooks
        let rewritten = try JSONSerialization.data(withJSONObject: root)
        let status = HookInstaller.analyze(rewritten)
        XCTAssertEqual(status.oursMissing, ["PermissionDenied", "Stop"])
        XCTAssertTrue(status.oursInstalled.contains("PreToolUse"))

        // 다시 설치하면 빠진 것만 채운다.
        let again = try object(try installed(rewritten))
        let againHooks = try XCTUnwrap(again["hooks"] as? [String: Any])
        XCTAssertEqual((againHooks["PreToolUse"] as? [Any])?.count, 2)
        XCTAssertEqual((againHooks["Stop"] as? [Any])?.count, 2)
    }

    func testNonObjectRefused() {
        for text in ["[1, 2]", "not json", "", "{\"hooks\": [1]}"] {
            XCTAssertEqual(HookInstaller.plannedInstall(Data(text.utf8)), .failure(.notAnObject), text)
            XCTAssertEqual(HookInstaller.plannedUninstall(Data(text.utf8)), .failure(.notAnObject), text)
            XCTAssertFalse(HookInstaller.analyze(Data(text.utf8)).isObject, text)
        }
    }

    func testSymlinkTargetIsRefused() throws {
        let real = dir.appendingPathComponent("settings.mac.json")
        try Data("{}".utf8).write(to: real)
        let link = dir.appendingPathComponent("settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        XCTAssertThrowsError(try HookInstaller.write("{\"a\": 1}", to: link, expectedOriginal: Data("{}".utf8), now: Date(), fileManager: .default)) {
            XCTAssertEqual($0 as? InstallError, .symlink)
        }
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "{}")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 2)
    }

    func testBackupCreatedBeforeWrite() throws {
        let target = dir.appendingPathComponent("settings.json")
        try Data("{\"old\": true}".utf8).write(to: target)
        let now = Date(timeIntervalSince1970: 1_000_000)
        try HookInstaller.write("{\"new\": true}", to: target, expectedOriginal: Data("{\"old\": true}".utf8), now: now, fileManager: .default)

        let backup = HookInstaller.backupURL(for: target, now: now)
        XCTAssertEqual(backup.deletingLastPathComponent().path, dir.path)
        XCTAssertNotNil(backup.lastPathComponent.range(of: #"^settings\.json\.achird-backup-\d{8}-\d{6}$"#, options: .regularExpression))
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), "{\"old\": true}")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "{\"new\": true}")
        // 임시 파일은 남지 않는다.
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)), ["settings.json", backup.lastPathComponent])
    }

    func testChangedSinceReadIsRefused() throws {
        let target = dir.appendingPathComponent("settings.json")
        let a = Data("{\"a\": 1}".utf8)
        try a.write(to: target)
        let planned = try HookInstaller.plannedInstall(a).get()
        try Data("{\"b\": 2}".utf8).write(to: target)

        XCTAssertThrowsError(try HookInstaller.write(planned, to: target, expectedOriginal: a, now: Date(), fileManager: .default)) {
            XCTAssertEqual($0 as? InstallError, .changedSinceRead)
        }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "{\"b\": 2}")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["settings.json"])
    }

    func testBackupNamesDoNotCollideWithinOneSecond() throws {
        let target = dir.appendingPathComponent("settings.json")
        let now = Date(timeIntervalSince1970: 1_000_000)
        try Data("v1".utf8).write(to: target)
        try HookInstaller.write("v2", to: target, expectedOriginal: Data("v1".utf8), now: now, fileManager: .default)
        try HookInstaller.write("v3", to: target, expectedOriginal: Data("v2".utf8), now: now, fileManager: .default)
        try HookInstaller.write("v4", to: target, expectedOriginal: Data("v3".utf8), now: now, fileManager: .default)

        let base = HookInstaller.backupURL(for: target, now: now).path
        XCTAssertEqual(try String(contentsOfFile: base, encoding: .utf8), "v1")
        XCTAssertEqual(try String(contentsOfFile: base + "-2", encoding: .utf8), "v2")
        XCTAssertEqual(try String(contentsOfFile: base + "-3", encoding: .utf8), "v3")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "v4")
    }

    func testInstallAndUninstallPreserveSurrogatePairEscapes() throws {
        let source = "{\n  \"greeting\": \"\\uD83D\\uDE00\"\n}"
        let installedText = try installed(Data(source.utf8))
        XCTAssertTrue(installedText.contains("\"greeting\": \"\\uD83D\\uDE00\""))
        let restored = try HookInstaller.plannedUninstall(Data(installedText.utf8)).get()
        XCTAssertEqual(restored, source)
    }

    func testWriteCreatesMissingParentDirectory() throws {
        let target = dir.appendingPathComponent("missing-claude/settings.json")
        try HookInstaller.write("{\"ok\": true}\n", to: target, expectedOriginal: Data(), now: Date(), fileManager: .default)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "{\"ok\": true}\n")
    }

    /// 앱이 훅 시간을 바꾸면 이미 설치된 우리 훅의 명령·시간만 그 자리에서 바뀐다.
    func testOutdatedHookIsReplacedInPlace() throws {
        let old = HookInstaller.command(event: "PermissionRequest", curlTimeout: 330)
        let full = try installed(fixtureData())
        var root = try object(full)
        var hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        // 남의 훅과 한 항목에 섞이고 matcher 를 사용자가 고친 경우.
        hooks["PermissionRequest"] = [["matcher": "Bash", "hooks": [
            ["type": "command", "command": "echo other", "timeout": 9], ["type": "command", "command": old, "timeout": 335],
        ]]]
        root["hooks"] = hooks
        let before = try JSONSerialization.data(withJSONObject: root)
        let status = HookInstaller.analyze(before)
        XCTAssertEqual(status.oursOutdated, ["PermissionRequest"])
        XCTAssertTrue(status.oursMissing.isEmpty)

        let after = try installed(before)
        let entries = try XCTUnwrap((object(after)["hooks"] as? [String: Any])?["PermissionRequest"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0]["matcher"] as? String, "Bash")
        let inner = try XCTUnwrap(entries[0]["hooks"] as? [[String: Any]])
        XCTAssertEqual(inner.map { $0["timeout"] as? Int }, [9, 43_205])
        XCTAssertEqual(inner[0]["command"] as? String, "echo other")
        XCTAssertEqual(inner[1]["command"] as? String, HookInstaller.command(event: "PermissionRequest", curlTimeout: 43_200))
        XCTAssertEqual(HookInstaller.analyze(Data(after.utf8)).oursOutdated, [])
        XCTAssertEqual(HookInstaller.plannedInstall(Data(after.utf8)), .failure(.alreadyInstalled))
    }
}
