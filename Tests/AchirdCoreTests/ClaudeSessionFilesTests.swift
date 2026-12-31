import XCTest
@testable import AchirdCore

// 픽스처(`Fixtures/claude/`)는 세션 파일·데스크탑 메타·대화 기록의 키 구성만 따라 지어낸 예시다. 실제 값은 없다.
private let fixtureDir: URL = Bundle.module.resourceURL!.appending(path: "Fixtures/claude", directoryHint: .isDirectory)
private let fs = RealClaudeFileSystem()

private func transcriptFixture() throws -> Data {
    try Data(contentsOf: fixtureDir.appending(path: "transcript-tail.jsonl"))
}

private func line(_ type: String, _ content: String, usage: String? = nil, extra: String = "") -> String {
    let u = usage.map { #","usage":\#($0)"# } ?? ""
    return #"{"type":"\#(type)"\#(extra),"message":{"role":"x","content":\#(content)\#(u)}}"#
}

final class ClaudeSessionFilesTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appending(path: "achird-session-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: 세션 파일

    func testLoadsDesktopSessionsOnly() {
        let sessions = SessionFiles.load(dir: fixtureDir.appending(path: "sessions"), fs: fs, isAlive: { _ in true })
        XCTAssertEqual(sessions.map(\.pid), [101, 102, 105])
        XCTAssertFalse(sessions.contains { $0.entrypoint != "claude-desktop" })
    }

    func testRecognizesLiveWorkersByReservedTemporaryDirectory() throws {
        let workerDir = FileManager.default.temporaryDirectory.appendingPathComponent("memory-bank-llm").path
        let paths = [workerDir, "/tmp/tmp-example/memory-bank-llm", "/Users/example/Projects/memory-bank-llm",
                     "/tmp/memory-bank-llm-copy", "/private/tmp/memory-bank-llm", workerDir]
        for (i, cwd) in paths.enumerated() {
            var json: [String: Any] = ["pid": i + 10, "sessionId": "s\(i)", "cwd": cwd, "status": "busy",
                                       "statusUpdatedAt": 1000, "entrypoint": "sdk-cli", "name": "memory-bank-llm-dd"]
            if i == 4 { json["entrypoint"] = "claude-desktop"; json["hostSessionId"] = "local_user" }
            try JSONSerialization.data(withJSONObject: json).write(to: tmp.appendingPathComponent("\(i).json"))
        }
        let live = SessionFiles.load(dir: tmp, fs: fs, isAlive: { $0 != 15 })
        XCTAssertEqual(live.map(\.pid), [10, 11, 14])
        XCTAssertEqual(live.filter(\.isMemoryBankWorker).map(\.pid), [10, 11])
        XCTAssertEqual(SessionFiles.desktopHosts(for: live), ["local_user"])
    }

    func testDecodesFields() throws {
        let sessions = SessionFiles.load(dir: fixtureDir.appending(path: "sessions"), fs: fs, isAlive: { _ in true })
        let busy = try XCTUnwrap(sessions.first { $0.pid == 101 })
        XCTAssertEqual(busy.sessionId, "11111111-aaaa-4bbb-8ccc-000000000001")
        XCTAssertEqual(busy.cwd, "/tmp/example-project")
        XCTAssertEqual(busy.name, "Example busy session")
        XCTAssertEqual(busy.status, "busy")
        XCTAssertNil(busy.waitingFor)
        XCTAssertEqual(busy.hostSessionId, "local_aaa111")
        XCTAssertEqual(busy.statusUpdatedAt.timeIntervalSince1970, 1_760_000_090, accuracy: 0.001)

        let waiting = try XCTUnwrap(sessions.first { $0.pid == 102 })
        XCTAssertEqual(waiting.status, "waiting")
        XCTAssertEqual(waiting.waitingFor, "tool approval")
        XCTAssertNil(waiting.name)
    }

    func testCorruptFileIsSkipped() {
        // 104.json 은 잘린 JSON 이다. 나머지는 그대로 읽힌다.
        let sessions = SessionFiles.load(dir: fixtureDir.appending(path: "sessions"), fs: fs, isAlive: { _ in true })
        XCTAssertFalse(sessions.contains { $0.pid == 104 })
        XCTAssertEqual(sessions.count, 3)
    }

    func testDeadPidIsDropped() {
        let sessions = SessionFiles.load(dir: fixtureDir.appending(path: "sessions"), fs: fs, isAlive: { $0 != 105 })
        XCTAssertEqual(sessions.map(\.pid), [101, 102])
    }

    /// 죽은 세션의 pid 를 다른 프로세스가 물려받으면(강제 종료·재부팅 뒤) 그 프로세스는 세션보다 늦게 떴다: 세션이 아니다.
    /// pid 0·1 은 언제나 "살아 있지만" 세션이 아니다. `startedAt` 이 없는 파일은 pid 가 있는지만 본다.
    func testReusedPidIsDropped() throws {
        let started = Date(timeIntervalSince1970: 1_760_000_000) // 픽스처 startedAt
        let starts: [Int32: Date] = [101: started - 0.4,    // 세션을 띄운 프로세스
                                     102: started + 3600,   // pid 를 물려받은 다른 프로세스
                                     105: started + SessionFiles.processStartSlack - 0.1]
        let sessions = SessionFiles.load(dir: fixtureDir.appending(path: "sessions"), fs: fs, processStart: { starts[$0] })
        XCTAssertEqual(sessions.map(\.pid), [101, 105])
        XCTAssertEqual(try XCTUnwrap(sessions.first).startedAt, started)

        func file(pid: Int32, startedAt: Date?) -> SessionFile {
            SessionFile(pid: pid, sessionId: "s", cwd: "/tmp", status: "busy", statusUpdatedAt: started,
                        entrypoint: "claude-desktop", startedAt: startedAt)
        }
        let anyAge: (Int32) -> Date? = { _ in started + 86_400 }
        XCTAssertFalse(SessionFiles.isLive(file(pid: 0, startedAt: nil), processStart: anyAge))
        XCTAssertFalse(SessionFiles.isLive(file(pid: 1, startedAt: nil), processStart: anyAge))
        XCTAssertFalse(SessionFiles.isLive(file(pid: -1, startedAt: nil), processStart: anyAge))
        XCTAssertTrue(SessionFiles.isLive(file(pid: 200, startedAt: nil), processStart: anyAge))
        XCTAssertFalse(SessionFiles.isLive(file(pid: 200, startedAt: nil), processStart: { _ in nil }))
    }

    /// 호스트 id 를 모르는 세션 파일이 있으면 데스크탑 메타를 전부 읽는다(`cliSessionId`·mod 의 호스트 id 로 제목을 잇게).
    func testDesktopHostsReadAllWhenAHostIsUnknown() {
        func file(_ host: String?) -> SessionFile {
            SessionFile(pid: 200, sessionId: "s", cwd: "/tmp", status: "busy", statusUpdatedAt: .distantPast, hostSessionId: host)
        }
        XCTAssertEqual(SessionFiles.desktopHosts(for: [file("local_a"), file("local_b")]), ["local_a", "local_b"])
        XCTAssertEqual(SessionFiles.desktopHosts(for: []), [])
        XCTAssertNil(SessionFiles.desktopHosts(for: [file("local_a"), file(nil)]))
        XCTAssertNil(SessionFiles.desktopHosts(for: [file("")]))
    }

    func testMissingDirectoryGivesEmpty() {
        XCTAssertEqual(SessionFiles.load(dir: tmp.appending(path: "nope"), fs: fs, isAlive: { _ in true }), [])
    }

    // MARK: 데스크탑 메타

    private func makeDesktopRoot() throws -> URL {
        let root = tmp.appending(path: "claude-code-sessions", directoryHint: .isDirectory)
        let acct = root.appending(path: "org1/acct1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: acct, withIntermediateDirectories: true)
        for name in ["local_aaa111", "local_bbb222", "local_ccc333"] {
            try FileManager.default.copyItem(at: fixtureDir.appending(path: "\(name).json"), to: acct.appending(path: "\(name).json"))
        }
        try Data("{".utf8).write(to: acct.appending(path: "local_broken.json"))
        try Data(#"{"sessionId":"local_notes"}"#.utf8).write(to: acct.appending(path: "notes.json"))
        // 한 단계 얕은 위치의 파일은 읽지 않는다.
        try Data(#"{"sessionId":"local_shallow"}"#.utf8).write(to: root.appending(path: "org1/local_shallow.json"))
        return root
    }

    func testDesktopMetaJoinsByCliSessionId() throws {
        let metas = SessionFiles.loadDesktopMeta(root: try makeDesktopRoot(), fs: fs)
        XCTAssertEqual(metas.map(\.hostSessionId), ["local_aaa111", "local_bbb222", "local_ccc333"])

        let sessions = SessionFiles.load(dir: fixtureDir.appending(path: "sessions"), fs: fs, isAlive: { _ in true })
        let busy = try XCTUnwrap(sessions.first { $0.pid == 101 })
        let meta = try XCTUnwrap(metas.first { $0.cliSessionId == busy.sessionId })
        XCTAssertEqual(meta.hostSessionId, busy.hostSessionId)
        XCTAssertEqual(meta.title, "Example desktop title")
        XCTAssertEqual(meta.permissionMode, "default")
        XCTAssertEqual(meta.model, "claude-example-model")

        let started = try XCTUnwrap(metas.first { $0.hostSessionId == "local_ccc333" })
        XCTAssertNil(started.cliSessionId)
        XCTAssertNil(started.model)
        XCTAssertEqual(started.title, "Not started yet")
    }

    /// 세션 파일의 호스트 id 로 고른 메타만 읽는다(`local_*.json` 은 수백 KB 라 다 읽지 않는다).
    func testDesktopMetaOnlyRequestedHosts() throws {
        let root = try makeDesktopRoot()
        XCTAssertEqual(SessionFiles.loadDesktopMeta(root: root, fs: fs, only: ["local_bbb222", "local_missing"]).map(\.hostSessionId),
                       ["local_bbb222"])
        XCTAssertEqual(SessionFiles.loadDesktopMeta(root: root, fs: fs, only: []), [])
    }

    /// 대화 기록은 `projects/<cwd 의 영문·숫자 밖 글자를 - 로>/<세션 id>.jsonl`.
    func testTranscriptURL() {
        let projects = URL(fileURLWithPath: "/tmp/p", isDirectory: true)
        XCTAssertEqual(SessionFiles.transcriptURL(projects: projects, cwd: "/Users/x/OneDrive-개인/a_b.c", sessionId: "s1").path,
                       "/tmp/p/-Users-x-OneDrive----a-b-c/s1.jsonl")
    }

    /// 안 바뀐 파일은 다시 읽지 않고, 바뀐 파일·새 파일·없어진 파일은 바로 따라간다.
    func testCacheReadsOnlyChangedFiles() throws {
        final class CountingFS: ClaudeFileSystem, @unchecked Sendable {
            var reads: [String] = []
            func contents(of dir: URL) throws -> [URL] { try RealClaudeFileSystem().contents(of: dir) }
            func read(_ url: URL) throws -> Data { reads.append(url.lastPathComponent); return try Data(contentsOf: url) }
            func readTail(_ url: URL, maxBytes: Int) throws -> Data { Data() }
        }
        let fs = CountingFS(), cache = SessionFileCache()
        let root = try makeDesktopRoot(), acct = root.appending(path: "org1/acct1", directoryHint: .isDirectory)
        func titles() -> [String?] { SessionFiles.loadDesktopMeta(root: root, fs: fs, cache: cache).map(\.title) }

        XCTAssertEqual(titles(), SessionFiles.loadDesktopMeta(root: root, fs: RealClaudeFileSystem()).map(\.title))
        XCTAssertEqual(fs.reads.count, 4)
        fs.reads = []
        XCTAssertEqual(titles().count, 3)
        XCTAssertEqual(fs.reads, [], "풀리지 않는 파일도 그대로면 다시 읽지 않는다")

        try Data(#"{"sessionId":"local_bbb222","title":"새 제목"}"#.utf8).write(to: acct.appending(path: "local_bbb222.json"))
        try FileManager.default.removeItem(at: acct.appending(path: "local_ccc333.json"))
        XCTAssertEqual(titles(), ["Example desktop title", "새 제목"])
        XCTAssertEqual(fs.reads, ["local_bbb222.json"])

        // 세션 파일은 그대로여도 프로세스가 끝났는지는 매번 본다.
        let sessions = fixtureDir.appending(path: "sessions")
        XCTAssertFalse(SessionFiles.load(dir: sessions, fs: fs, cache: cache, processStart: { _ in .distantPast }).isEmpty)
        fs.reads = []
        XCTAssertTrue(SessionFiles.load(dir: sessions, fs: fs, cache: cache, processStart: { _ in nil }).isEmpty)
        XCTAssertEqual(fs.reads, [])
    }

    func testDesktopMetaMissingRootGivesEmpty() {
        XCTAssertEqual(SessionFiles.loadDesktopMeta(root: tmp.appending(path: "nope"), fs: fs), [])
    }

    // MARK: 대화 기록 꼬리

    func testTranscriptContextTokens() throws {
        let snap = TranscriptTail.snapshot(from: try transcriptFixture())
        XCTAssertEqual(snap.contextTokens, 347_406)
        XCTAssertEqual(snap.model, "claude-example-model-b")
    }

    func testTranscriptInFlightTool() throws {
        // Read 는 결과가 왔고 Bash 는 아직이다. 사이드체인의 SubTool 과 api-request-blob 의 Grep 은 세지 않는다.
        XCTAssertEqual(TranscriptTail.snapshot(from: try transcriptFixture()).inFlightTool, "Bash")
    }

    func testTranscriptInFlightToolClearsOnResult() {
        let use = line("assistant", #"[{"type":"tool_use","id":"t1","name":"Edit","input":{}}]"#)
        let result = line("user", #"[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]"#)
        XCTAssertEqual(TranscriptTail.snapshot(from: Data(use.utf8)).inFlightTool, "Edit")
        XCTAssertNil(TranscriptTail.snapshot(from: Data((use + "\n" + result + "\n").utf8)).inFlightTool)
    }

    func testFinalQuestionUsesMainConversationAndIsClearedByActualReply() throws {
        let stamp = #","timestamp":"2026-11-11T10:02:03.456Z""#
        let q = line("assistant", #"[{"type":"text","text":"**A안과 B안 중 어느 쪽으로 할까요?**\n\n제 추천은 A안입니다."}]"#, extra: stamp)
        let side = line("assistant", #"[{"type":"text","text":"완료했습니다."}]"#, extra: stamp + #","isSidechain":true"#)
        let result = line("user", #"[{"type":"tool_result","tool_use_id":"x","content":"A"}]"#, extra: stamp)
        let meta = line("user", #""reminder""#, extra: stamp + #","isMeta":true"#)
        func snapshot(_ records: [String]) -> TranscriptSnapshot {
            TranscriptTail.snapshot(from: Data(records.joined(separator: "\n").utf8))
        }
        let question = try XCTUnwrap(snapshot([q, side, result, meta]).reply)
        XCTAssertEqual(question.questionPreview, "A안과 B안 중 어느 쪽으로 할까요?")
        XCTAssertEqual(question.at.formatted(.iso8601), "2026-11-11T10:02:03Z")
        let replied = line("user", #""A안으로 진행해""#, extra: stamp)
        XCTAssertEqual(snapshot([replied, q, result, meta]).userPromptAt, question.at)
        XCTAssertNil(snapshot([q, result, meta]).userPromptAt)
        XCTAssertNil(try XCTUnwrap(snapshot([q, replied]).reply).questionPreview)
        let tool = line("assistant", #"[{"type":"text","text":"B안으로 할까요?"},{"type":"tool_use","id":"x","name":"Read"}]"#, extra: stamp)
        XCTAssertNil(try XCTUnwrap(snapshot([q, tool, result]).reply).questionPreview)
    }

    func testPlainReplyClassifierExcludesQuotedCodeAndOptionalOffers() {
        XCTAssertEqual(replyQuestion(in: "Which file should I use?\nA. Main.swift\nB. Entry.swift"), "Which file should I use?")
        XCTAssertEqual(replyQuestion(in: "방금 확인했습니다. A와 B 중 어느 쪽으로 할까요? 제 추천은 A입니다."), "A와 B 중 어느 쪽으로 할까요?")
        XCTAssertEqual(replyQuestion(in: "Which option should we use? I recommend A."), "Which option should we use?")
        XCTAssertEqual(replyQuestion(in: "그림 **2**와 그림 3 중\n어느 것을 쓸까요?"), "그림 2와 그림 3 중 어느 것을 쓸까요?")
        XCTAssertEqual(replyQuestion(in: "Should we use Fig. 2 or Fig. 3?"), "Should we use Fig. 2 or Fig. 3?")
        XCTAssertEqual(replyQuestion(in: "Which figure (see Fig. 2) should we use?"), "Which figure (see Fig. 2) should we use?")
        XCTAssertEqual(replyQuestion(in: "검토를 마쳤습니다. **어느 쪽으로 할까요?**"), "어느 쪽으로 할까요?")
        XCTAssertNil(replyQuestion(in: "Which file did we use? We used Main.swift."))
        XCTAssertEqual(replyQuestion(in: "계속하려면 파일명을 알려 주세요."), "계속하려면 파일명을 알려 주세요.")
        XCTAssertEqual(replyQuestion(in: "Please choose a file to continue."), "Please choose a file to continue.")
        XCTAssertNil(replyQuestion(in: "끝났습니다. 필요하면 예시를 더 보여 드릴까요?"))
        XCTAssertNil(replyQuestion(in: "Example: Which file should I use?\n> 어떤 안을 쓸까요?\n```swift\n// Which file?\n```"))
        XCTAssertNil(replyQuestion(in: "Which file did we use?\nWe used Main.swift."))
        XCTAssertEqual(replyQuestion(in: String(repeating: "가", count: 400) + "?"), String(repeating: "가", count: 239) + "…")
    }

    func testTranscriptPlanItemsWithAdvance() throws {
        let plan = TranscriptTail.snapshot(from: try transcriptFixture()).plan
        XCTAssertEqual(plan.map(\.content), ["Read the notes", "Write the draft", "Check the result"])
        XCTAssertEqual(plan.map(\.status), ["completed", "completed", "in_progress"])
    }

    func testTruncatedFirstLineIgnored() throws {
        // 첫 줄은 usage 999999 와 모델 이름을 담은 잘린 줄이다. 뒤 줄이 값을 덮어쓰므로 전체 입력으로는 구분이 안 된다.
        // 잘린 줄만 넣으면 읽힌 값이 하나라도 있는지 바로 드러난다.
        let data = try transcriptFixture()
        let first = Data(data.prefix { $0 != 0x0A })
        XCTAssertTrue(String(decoding: first, as: UTF8.self).hasPrefix("ng\":"))
        XCTAssertTrue(String(decoding: first, as: UTF8.self).contains("999999"))
        XCTAssertEqual(TranscriptTail.snapshot(from: first), TranscriptSnapshot(inFlightTool: nil, plan: [], contextTokens: nil, model: nil))
        XCTAssertEqual(TranscriptTail.snapshot(from: data).contextTokens, 347_406)
    }

    func testApiRequestBlobRecordsAreIgnored() {
        // 블롭 줄이 진짜 줄들 뒤에 온다. 걸러지지 않으면 도구 이름·작업 목록·컨텍스트가 모두 블롭 값으로 바뀐다.
        let real = line("assistant", #"[{"type":"tool_use","id":"t1","name":"Edit","input":{}}]"#, usage: #"{"input_tokens":1,"cache_creation_input_tokens":2,"cache_read_input_tokens":3}"#)
        let blob = line("api-request-blob",
                        #"[{"type":"tool_use","id":"b1","name":"Grep","input":{}},{"type":"tool_use","id":"b2","name":"mcp__ccd_turn__update_plan","input":{"items":[{"content":"x","status":"pending"}]}}]"#,
                        usage: #"{"input_tokens":100,"cache_creation_input_tokens":100,"cache_read_input_tokens":100}"#)
        let snap = TranscriptTail.snapshot(from: Data([real, blob].joined(separator: "\n").utf8))
        XCTAssertEqual(snap.inFlightTool, "Edit")
        XCTAssertEqual(snap.plan, [])
        XCTAssertEqual(snap.contextTokens, 6)
    }

    func testSidechainAndZeroUsageDoNotOverrideContext() {
        let main = line("assistant", #"[{"type":"text","text":"hi"}]"#, usage: #"{"input_tokens":1,"cache_creation_input_tokens":2,"cache_read_input_tokens":3}"#)
        let side = line("assistant", "[]", usage: #"{"input_tokens":50,"cache_read_input_tokens":50}"#, extra: #","isSidechain":true"#)
        let empty = line("assistant", "[]", usage: #"{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}"#)
        let snap = TranscriptTail.snapshot(from: Data([main, side, empty].joined(separator: "\n").utf8))
        XCTAssertEqual(snap.contextTokens, 6)
    }

    func testEmptyTailGivesEmptySnapshot() {
        XCTAssertEqual(TranscriptTail.snapshot(from: Data()), TranscriptSnapshot(inFlightTool: nil, plan: [], contextTokens: nil, model: nil))
    }

    /// 이어 읽는 쪽은 어디서 잘린 끝부분을 줘도 처음부터 푼 것과 같다.
    func testReaderMatchesFreshSnapshot() throws {
        let use = #"{"type":"assistant","timestamp":"2026-12-29T10:00:02Z","message":{"content":[{"type":"tool_use","id":"t9","name":"Edit"}]}}"#
        let result = #"{"type":"user","timestamp":"2026-12-29T10:00:03Z","message":{"content":[{"type":"tool_result","tool_use_id":"t9"}]}}"#
        let data = try transcriptFixture() + Data(("\n" + use + "\n" + result + "\n").utf8)
        var reader = TranscriptReader()
        for window in [data.count, 4096, 900] {
            for end in Array(stride(from: 0, through: data.count, by: 211)) + [data.count] {
                let tail = data.prefix(end).suffix(window)
                XCTAssertEqual(reader.snapshot(from: tail), TranscriptTail.snapshot(from: Data(tail)), "끝 \(end), 창 \(window)")
            }
        }
        XCTAssertEqual(reader.snapshot(from: Data()), TranscriptTail.snapshot(from: Data()))
    }

    func testReadTailReturnsLastBytesAndSnapshotSurvivesTheCut() throws {
        let file = tmp.appending(path: "t.jsonl")
        let full = try transcriptFixture()
        try full.write(to: file)
        XCTAssertEqual(try fs.readTail(file, maxBytes: 10_000_000), full)
        XCTAssertEqual(try fs.readTail(file, maxBytes: 5), full.suffix(5))
        // 마지막 두 줄만 남기도록 잘라도(첫 줄이 중간에서 끊김) 값은 읽힌다.
        let lastTwo = full.split(separator: 0x0A).suffix(2).reduce(into: Data()) { $0.append(Data($1)); $0.append(0x0A) }
        let cut = try fs.readTail(file, maxBytes: lastTwo.count + 20)
        XCTAssertNotEqual(cut.first, UInt8(ascii: "{"))
        let snap = TranscriptTail.snapshot(from: cut)
        XCTAssertEqual(snap.contextTokens, 347_406)
        XCTAssertEqual(snap.inFlightTool, "Bash")
    }

    /// 기본 꼬리는 256 KiB. 음수 한도는 멈추지 않고 빈 값이다.
    func testReadTailDefaultLimitAndNegativeLimit() throws {
        let file = tmp.appending(path: "big.jsonl")
        let full = Data((0..<(300 * 1024)).map { UInt8($0 % 251) })
        try full.write(to: file)
        let tail = try fs.readTail(file)
        XCTAssertEqual(tail.count, 256 * 1024)
        XCTAssertEqual(tail, full.suffix(256 * 1024))
        XCTAssertEqual(try fs.readTail(file, maxBytes: -1), Data())
    }
}
