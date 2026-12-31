import XCTest
@testable import AchirdCore

final class GeminiTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("GeminiTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: 파싱·요약·응답

    func testParsesCamelCasePreToolUseAndStopPayloads() throws {
        let preData = Data(#"""
        {
          "hookEventName": "PreToolUse",
          "conversationId": "conv-1",
          "cwd": "/tmp/work",
          "workspacePaths": ["/Users/me/proj"],
          "modelName": "gemini-4-neon",
          "toolCall": {
            "id": "call-1",
            "name": "run_command",
            "args": { "CommandLine": "swift test", "toolSummary": "Run tests" }
          }
        }
        """#.utf8)
        let pre = try XCTUnwrap(GeminiHookEvent.parse(preData))
        XCTAssertEqual(pre.name, "PreToolUse")
        XCTAssertEqual(pre.conversationId, "conv-1")
        XCTAssertEqual(pre.workspacePath, "/Users/me/proj")
        XCTAssertEqual(pre.modelName, "gemini-4-neon")
        XCTAssertEqual(pre.toolName, "run_command")

        let summary = GeminiToolSummary.make(toolName: "run_command", args: pre.toolArgs)
        XCTAssertEqual(summary.title, "run_command")
        XCTAssertEqual(summary.detail, "Run tests")
        XCTAssertEqual(summary.body, "swift test")

        let stopData = Data(#"{"conversationId":"conv-1","terminationReason":"ERROR","error":"boom","fullyIdle":true}"#.utf8)
        let stop = try XCTUnwrap(GeminiHookEvent.parse(stopData, fallbackEvent: "Stop"))
        XCTAssertEqual(stop.name, "Stop")
        XCTAssertEqual(stop.terminationReason, "ERROR")
        XCTAssertEqual(stop.error, "boom")
        XCTAssertEqual(stop.fullyIdle, true)
    }

    func testEditFileSummarySupportsSingleAndBatchEdits() throws {
        let singleArgs = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"Path":"/tmp/App.swift","Target":"old()","Replacement":"new()"}
        """#.utf8))
        let single = GeminiToolSummary.make(toolName: "edit_file", args: singleArgs)
        XCTAssertEqual(single.title, "edit_file · App.swift")
        XCTAssertEqual(single.editComparison, .init(before: "old()", after: "new()"))

        let batchArgs = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"Path":"/tmp/App.swift","Edits":[{"Target":"a","Replacement":"b"},{"Target":"c","Replacement":"d"}]}
        """#.utf8))
        let batch = GeminiToolSummary.make(toolName: "edit_file", args: batchArgs)
        XCTAssertEqual(batch.title, "edit_file · App.swift (2곳)")
        XCTAssertEqual(batch.editComparison, .init(before: "[1/2]\na\n[2/2]\nc", after: "[1/2]\nb\n[2/2]\nd"))
    }

    func testHookResponsesMatchStrictProtoJSON() {
        XCTAssertEqual(String(decoding: GeminiHookResponse.allow(), as: UTF8.self), #"{"decision":"allow"}"#)
        XCTAssertEqual(String(decoding: GeminiHookResponse.ask(), as: UTF8.self), #"{"decision":"ask"}"#)
        let deny = String(decoding: GeminiHookResponse.deny(reason: "nope"), as: UTF8.self)
        XCTAssertEqual(deny, #"{"decision":"deny","reason":"nope"}"#)
    }

    // MARK: 훅 설치기

    func testHookInstallerPreservesOtherHooksCreatesBackupAndRejectsSymlink() throws {
        let hooksURL = root.appendingPathComponent("hooks.json")
        let initial = Data(#"{"custom-hook":{"enabled":true,"Stop":[]}}"#.utf8)
        try initial.write(to: hooksURL)

        let planned = try GeminiHookInstaller.plannedInstall(initial).get()
        let statusAfterPlan = GeminiHookInstaller.analyze(Data(planned.utf8))
        XCTAssertTrue(statusAfterPlan.isObject)
        XCTAssertTrue(statusAfterPlan.isInstalled)
        XCTAssertEqual(statusAfterPlan.otherHookNames, ["custom-hook"])

        try GeminiHookInstaller.write(planned, to: hooksURL, expectedOriginal: initial, now: Date(timeIntervalSince1970: 1_700_000_000))
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("hooks.json.achird-backup-") })

        // expectedOriginal 불일치 시 거부
        XCTAssertThrowsError(try GeminiHookInstaller.write(planned, to: hooksURL, expectedOriginal: initial)) { error in
            XCTAssertEqual(error as? GeminiHookInstallError, .changedSinceRead)
        }

        // 제거 시 다른 훅 보존
        let installedData = try Data(contentsOf: hooksURL)
        let uninstalled = try GeminiHookInstaller.plannedUninstall(installedData).get()
        let statusAfterUninstall = GeminiHookInstaller.analyze(Data(uninstalled.utf8))
        XCTAssertFalse(statusAfterUninstall.isInstalled)
        XCTAssertEqual(statusAfterUninstall.otherHookNames, ["custom-hook"])

        // 심링크 거부
        let target = root.appendingPathComponent("real.json")
        try Data("{}".utf8).write(to: target)
        let link = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try GeminiHookInstaller.write("{}\n", to: link, expectedOriginal: Data("{}".utf8))) { error in
            XCTAssertEqual(error as? GeminiHookInstallError, .symlink)
        }
    }

    func testPreToolUseHookIsScopedToApprovableToolsAndFallsBackToAsk() throws {
        let all: Set<String> = ["run_command", "write_file", "edit_file"]
        let planned = try GeminiHookInstaller.plannedInstall(Data(), tools: all).get()
        let spec = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(planned.utf8)) as? [String: Any])?["achird-notch"] as? [String: Any])
        let pre = try XCTUnwrap(spec["PreToolUse"] as? [[String: Any]])
        XCTAssertEqual(pre.first?["matcher"] as? String, "run_command|write_file|edit_file")

        XCTAssertFalse(GeminiHookInstaller.analyze(Data(planned.utf8), tools: all).isOutdated)
        XCTAssertTrue(GeminiHookInstaller.analyze(Data(planned.utf8), tools: ["run_command"]).isOutdated, "고른 도구가 바뀌면 다시 설치해야 한다")
        let none = try GeminiHookInstaller.plannedInstall(Data(), tools: []).get()
        XCTAssertFalse(none.contains("PreToolUse"), "고른 도구가 없으면 Antigravity 권한 설정을 덮지 않는다")
        let old = planned.replacingOccurrences(of: "run_command|write_file|edit_file", with: "*")
        XCTAssertTrue(GeminiHookInstaller.analyze(Data(old.utf8), tools: all).isOutdated)

        // 토큰 파일이 없고 앱이 꺼진 상태로 실제 셸에서 실행한다.
        for (event, expected) in [("PreToolUse", #"{"decision":"ask"}"#), ("Stop", "{}")] {
            let command = GeminiHookInstaller.hookCommand(event: event, port: 1)
            XCTAssertTrue(command.contains("{{token:trim}}"))
            XCTAssertFalse(command.contains("$(cat"))
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            process.environment = ["HOME": root.path]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            XCTAssertEqual(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), expected)
        }
    }

    func testBackupFailureThrowsAndKeepsOriginal() throws {
        final class NoCopy: FileManager, @unchecked Sendable {
            override func copyItem(at srcURL: URL, to dstURL: URL) throws { throw CocoaError(.fileWriteNoPermission) }
        }
        let url = root.appendingPathComponent("hooks.json")
        let original = Data("{}".utf8)
        try original.write(to: url)
        XCTAssertThrowsError(try GeminiHookInstaller.write("{\"x\":1}\n", to: url, expectedOriginal: original, fileManager: NoCopy()))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    // MARK: 기록 경로·파일 변경 감지

    func testBrainDirectoryFollowsAppDataDirAndIgnoresUnknownNames() {
        XCTAssertEqual(GeminiApp.brainDirectory(appDataDir: "antigravity-cli", root: root).path, root.path + "/antigravity-cli/brain")
        for other in ["", "../../etc"] {
            XCTAssertEqual(GeminiApp.brainDirectory(appDataDir: other, root: root).path, root.path + "/antigravity/brain")
        }
    }

    func testDatabaseStampChangesWhenWALIsWritten() throws {
        let db = root.appendingPathComponent("c.db")
        try Data("a".utf8).write(to: db)
        let before = GeminiFileStamp.database(db)
        XCTAssertEqual(GeminiFileStamp.database(db), before)
        try Data("b".utf8).write(to: URL(fileURLWithPath: db.path + "-wal"))
        XCTAssertNotEqual(GeminiFileStamp.database(db), before)
    }

    // MARK: GeminiCenter 상태·승인 흐름

    @MainActor
    func testCenterAsksForUnselectedToolsAndKeepsSessionAllowanceForHookOnlySessions() {
        let clock = Date(timeIntervalSince1970: 10_000)
        let center = GeminiCenter(now: { clock }, approvalTools: { ["run_command"] })
        func pre(_ tool: String, _ id: UUID = UUID(), _ reply: @escaping (Data) -> Void) {
            center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "h1", toolName: tool), requestId: id, reply: reply)
        }
        var unselected: Data?
        pre("write_file") { unselected = $0 }
        XCTAssertEqual(unselected, GeminiHookResponse.ask())

        let id = UUID()
        pre("run_command", id) { _ in }
        center.choose(id, .allowForSession)
        center.applyDBSnapshot([])
        var cached: Data?
        pre("run_command") { cached = $0 }
        XCTAssertEqual(cached, GeminiHookResponse.allow())
    }

    @MainActor
    func testStopWithBackgroundWorkIsNotDoneAndBubbleKeepsActualDoneTime() {
        var clock = Date(timeIntervalSince1970: 10_000)
        var doneCount = 0
        let center = GeminiCenter(now: { clock })
        center.onSessionDone = { _, _ in doneCount += 1 }
        func stop(fullyIdle: Bool) {
            center.receiveHook(GeminiHookEvent(name: "Stop", conversationId: "h1", fullyIdle: fullyIdle), requestId: UUID()) { _ in }
        }
        stop(fullyIdle: false)
        XCTAssertEqual(center.rows.first?.status, .working)
        XCTAssertEqual(doneCount, 0)
        clock += GeminiCenter.staleWindow + 1
        center.tick()
        XCTAssertEqual(center.rows.first?.status, .idle(stale: true))

        stop(fullyIdle: true)
        let doneAt = clock
        clock += 10
        center.tick()
        XCTAssertEqual(doneCount, 1)
        XCTAssertEqual(center.bubble?.urgent, .done(doneAt))
    }

    @MainActor
    func testCenterApprovalLifecycleArmingSessionCacheTimeoutAndDone() {
        var clock = Date(timeIntervalSince1970: 10_000)
        var attentionCount = 0
        var queueStates: [Bool] = []
        var doneEvents: [(String, String)] = []

        let center = GeminiCenter(now: { clock }, approvalTools: { ["run_command"] })
        center.onNeedsAttention = { attentionCount += 1 }
        center.onQueueEmptyChanged = { queueStates.append($0) }
        center.onSessionDone = { doneEvents.append(($0, $1)) }

        center.applyDBSnapshot([
            GeminiDBRecord(id: "c1", title: "노치 작업", preview: "", stepCount: 12,
                           lastModified: clock, workspacePath: "/Users/me/achird-notch",
                           isRunning: true, isCLI: false)
        ])
        XCTAssertEqual(center.rows.count, 1)
        XCTAssertEqual(center.rows[0].status, .working)
        XCTAssertEqual(center.bubble?.urgent, .working)

        // 승인 대상이 아닌 도구(read_file)는 즉시 {} 반환
        var nonApprovalReply: Data?
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c1", toolName: "read_file"),
                           requestId: UUID()) { nonApprovalReply = $0 }
        XCTAssertEqual(nonApprovalReply, GeminiHookResponse.empty)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(center.rows[0].tool, "read_file")

        // 승인 대상 도구(run_command)는 대기열 진입 + 무장 지연 전 클릭 무시
        let reqID = UUID()
        var reply1: Data?
        center.pageVisible = true
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c1", toolName: "run_command"),
                           requestId: reqID) { reply1 = $0 }
        XCTAssertEqual(attentionCount, 1)
        XCTAssertEqual(queueStates, [false])
        XCTAssertEqual(center.bubble?.urgent, .approval)

        center.choose(reqID, .allowForSession)
        XCTAssertNil(reply1, "무장 지연(0.35초) 전 클릭은 무시돼야 한다")

        clock = clock.addingTimeInterval(0.4)
        center.choose(reqID, .allowForSession)
        XCTAssertEqual(reply1, GeminiHookResponse.allow())
        XCTAssertEqual(queueStates, [false, true])

        // 같은 세션·같은 도구는 캐시로 즉시 허용
        var cachedReply: Data?
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c1", toolName: "run_command"),
                           requestId: UUID()) { cachedReply = $0 }
        XCTAssertEqual(cachedReply, GeminiHookResponse.allow())
        XCTAssertTrue(center.pending.isEmpty)

        // 다른 세션은 타임아웃 시 ask() 로 폴백
        let req2 = UUID()
        var timeoutReply: Data?
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c2", toolName: "run_command"),
                           requestId: req2) { timeoutReply = $0 }
        clock = clock.addingTimeInterval(GeminiCenter.approvalTimeout + 1)
        center.tick()
        XCTAssertEqual(timeoutReply, GeminiHookResponse.ask())
        XCTAssertTrue(center.pending.isEmpty)

        // Stop 이벤트 시 완료 알림
        var stopReply: Data?
        center.receiveHook(GeminiHookEvent(name: "Stop", conversationId: "c1", terminationReason: "DONE"),
                           requestId: UUID()) { stopReply = $0 }
        XCTAssertEqual(stopReply, GeminiHookResponse.empty)
        XCTAssertEqual(doneEvents.count, 1)
        XCTAssertEqual(doneEvents[0].0, "c1")
        XCTAssertEqual(doneEvents[0].1, "노치 작업")
    }

    // MARK: transcript 컨텍스트 잔여량·사용량 집계

    func testTranscriptTailExtractsLatestContextAndRemainingTokens() throws {
        let jsonl = Data("""
        {"type":"GENERIC","created_at":"2026-12-09T07:00:00Z"}
        {"type":"PLANNER_RESPONSE","created_at":"2026-12-09T07:10:00Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":99000,"output_tokens":500}
        {"type":"PLANNER_RESPONSE","created_at":"2026-12-09T07:20:00Z","model":"gemini-4-neon-high","input_tokens":4000,"cache_read_tokens":246000,"output_tokens":800}
        {"type":"GENERIC","created_at":"2026-12-09T07:21:00Z"}
        """.utf8)
        let snap = try XCTUnwrap(GeminiTranscriptSnapshot.parseTail(jsonl))
        XCTAssertEqual(snap.model, "gemini-4-neon-high")
        XCTAssertEqual(snap.context?.usedTokens, 250_000)
        XCTAssertEqual(snap.context?.windowTokens, 1_000_000)
        XCTAssertEqual(snap.context?.remainingTokens, 750_000)
        XCTAssertEqual(snap.context?.usedPercent, 25)
    }

    @MainActor
    func testDatabaseIsUnreadableOnlyAfterRepeatedFailuresAndRecovers() {
        let center = GeminiCenter(now: Date.init)
        XCTAssertFalse(center.databaseReadFailed())
        XCTAssertFalse(center.databaseReadFailed())
        XCTAssertFalse(center.databaseUnreadable, "쓰는 중이라 한두 번 못 읽는 것은 흔하다")
        XCTAssertTrue(center.databaseReadFailed())
        XCTAssertTrue(center.databaseUnreadable)
        XCTAssertFalse(center.databaseReadFailed(), "같은 고장은 한 번만 알린다")
        center.applyDBSnapshot([])
        XCTAssertFalse(center.databaseUnreadable)
    }

    func testFileStampSeesSizeAndTimeAndMissingFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "stamp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(GeminiFileStamp(url))
        try Data("abc".utf8).write(to: url)
        let first = try XCTUnwrap(GeminiFileStamp(url))
        XCTAssertEqual(first.size, 3)
        XCTAssertEqual(first.mtime.timeIntervalSinceNow, 0, accuracy: 5)
        XCTAssertEqual(GeminiFileStamp(url), first)
        try Data("abcd".utf8).write(to: url)
        XCTAssertNotEqual(GeminiFileStamp(url), first)
    }

    func testUsageAggregateSplitsFiveHourAndWeeklyWindows() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z"))
        let jsonl = Data("""
        {"type":"PLANNER_RESPONSE","created_at":"2026-12-09T10:00:00Z","input_tokens":1000,"output_tokens":200,"cache_read_tokens":5000}
        {"type":"PLANNER_RESPONSE","created_at":"2026-12-08T12:00:00Z","input_tokens":3000,"output_tokens":400,"cache_read_tokens":10000}
        {"type":"PLANNER_RESPONSE","created_at":"2026-12-01T10:00:00Z","input_tokens":9000,"output_tokens":900,"cache_read_tokens":90000}
        """.utf8)
        let entries = GeminiTranscriptSnapshot.parseUsageEntries(jsonl)
        XCTAssertEqual(entries.count, 3)

        let summary = GeminiUsageSummary.aggregate(entries: entries, now: now)
        XCTAssertEqual(summary.fiveHour, GeminiUsageWindow(inputTokens: 1000, outputTokens: 200, cacheReadTokens: 5000))
        XCTAssertEqual(summary.fiveHour.directTokens, 1200)
        XCTAssertEqual(summary.weekly, GeminiUsageWindow(inputTokens: 4000, outputTokens: 600, cacheReadTokens: 15000))
        XCTAssertEqual(summary.weekly.directTokens, 4600)
    }

    func testKnownAppDataDirsIncludesIDE() {
        XCTAssertEqual(GeminiApp.knownAppDataDirs, ["antigravity", "antigravity-cli", "antigravity-ide"])
        XCTAssertEqual(GeminiApp.brainDirectory(appDataDir: "antigravity-ide", root: root).path,
                       root.path + "/antigravity-ide/brain")
    }

    @MainActor
    func testUnansweredApprovalKeepsWaitingInAppUntilNews() {
        var clock = Date(timeIntervalSince1970: 10_000)
        let center = GeminiCenter(now: { clock }, approvalTools: { ["run_command"] })
        func record(step: Int, running: Bool = true) -> GeminiDBRecord {
            GeminiDBRecord(id: "c", title: "작업", preview: "", stepCount: step, lastModified: clock, workspacePath: nil,
                           isRunning: running, isCLI: false)
        }
        func ask() {
            center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c", toolName: "run_command"), requestId: UUID()) { _ in }
            clock += GeminiCenter.approvalTimeout + 1
            center.tick()
        }
        center.applyDBSnapshot([record(step: 1)])
        ask()
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(center.rows[0].status, .approval, "앱의 확인 창이 기다린다")
        XCTAssertEqual(center.rows[0].waitingSince, clock)
        XCTAssertEqual(center.bubble?.urgent, .approval)
        center.applyDBSnapshot([record(step: 1)])
        XCTAssertEqual(center.rows[0].status, .approval)
        center.applyDBSnapshot([record(step: 2)])
        XCTAssertEqual(center.rows[0].status, .working, "단계가 늘었으면 답한 것이다")

        ask()
        clock += 1
        center.receiveHook(GeminiHookEvent(name: "PostToolUse", conversationId: "c", toolName: "run_command"), requestId: UUID()) { _ in }
        XCTAssertEqual(center.rows[0].status, .working)

        // 강제로 끝난 앱의 기록은 "작업 중" 으로 남아 있어도 30분 뒤 믿지 않는다.
        center.applyDBSnapshot([record(step: 3)])
        clock += GeminiCenter.staleWindow
        center.tick()
        XCTAssertEqual(center.rows[0].status, .idle(stale: true))
    }
}
