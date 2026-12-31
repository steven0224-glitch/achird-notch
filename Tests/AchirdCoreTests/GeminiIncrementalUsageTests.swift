import XCTest
@testable import AchirdCore

final class GeminiIncrementalUsageTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("GeminiIncrementalUsageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: 증분 사용량 읽기

    func testIncrementalUsageMatchesFullReadAcrossAppendsPartialLinesTruncateAndReplace() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-26T12:00:00Z"))
        let brain = GeminiApp.brainDirectory(appDataDir: "antigravity", root: root)
        let transcript = GeminiApp.transcriptURL(conversationId: "conv-1", brainDir: brain)
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)

        var cache = GeminiUsageFileCache()
        func fullSummary() throws -> GeminiUsageSummary {
            let data = try Data(contentsOf: transcript)
            return GeminiUsageSummary.aggregate(entries: GeminiTranscriptSnapshot.parseUsageEntries(data), now: now)
        }
        func append(_ text: String) throws {
            let handle = try FileHandle(forWritingTo: transcript)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        }

        // 1) 초기 기록: 전체 읽기 1회
        let line1 = #"{"type":"PLANNER_RESPONSE","created_at":"2026-12-26T10:00:00Z","input_tokens":1000,"output_tokens":200,"cache_read_tokens":5000}"# + "\n"
        try Data(line1.utf8).write(to: transcript)
        XCTAssertEqual(cache.readUsage(brainDirs: [brain], now: now), try fullSummary())
        XCTAssertEqual(cache.stats.fullReads, 1)
        XCTAssertEqual(cache.stats.incrementalReads, 0)
        XCTAssertEqual(cache.stats.bytesRead, UInt64(line1.utf8.count))

        // 2) 변경 없으면 캐시 적중(추가 읽기 0바이트)
        let bytesAfterFirst = cache.stats.bytesRead
        XCTAssertEqual(cache.readUsage(brainDirs: [brain], now: now), try fullSummary())
        XCTAssertEqual(cache.stats.cacheHits, 1)
        XCTAssertEqual(cache.stats.bytesRead, bytesAfterFirst)

        // 3) 새 줄 append: 늘어난 부분만 증분 읽기
        let line2 = #"{"type":"PLANNER_RESPONSE","created_at":"2026-12-25T12:00:00Z","input_tokens":3000,"output_tokens":400,"cache_read_tokens":10000}"# + "\n"
        try append(line2)
        XCTAssertEqual(cache.readUsage(brainDirs: [brain], now: now), try fullSummary())
        XCTAssertEqual(cache.stats.fullReads, 1)
        XCTAssertEqual(cache.stats.incrementalReads, 1)
        XCTAssertEqual(cache.stats.bytesRead - bytesAfterFirst, UInt64(line2.utf8.count))

        // 4) 끝이 잘린 줄(멀티바이트 한글 포함) append 후 나머지를 이어 붙임
        let line3Full = #"{"type":"PLANNER_RESPONSE","note":"한글중간","created_at":"2026-12-26T11:30:00Z","input_tokens":700,"output_tokens":150,"cache_read_tokens":2000}"# + "\n"
        let line3Bytes = Data(line3Full.utf8)
        let cut = 40
        let firstHalf = line3Bytes.prefix(cut)
        let secondHalf = line3Bytes.dropFirst(cut)
        do {
            let handle = try FileHandle(forWritingTo: transcript)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: firstHalf)
        }
        let bytesBeforePartial = cache.stats.bytesRead
        XCTAssertEqual(cache.readUsage(brainDirs: [brain], now: now), try fullSummary())
        XCTAssertEqual(cache.stats.incrementalReads, 2)
        XCTAssertEqual(cache.stats.bytesRead - bytesBeforePartial, UInt64(firstHalf.count))

        do {
            let handle = try FileHandle(forWritingTo: transcript)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: secondHalf)
        }
        let bytesBeforeCompletion = cache.stats.bytesRead
        let afterPartialSummary = cache.readUsage(brainDirs: [brain], now: now)
        XCTAssertEqual(afterPartialSummary, try fullSummary())
        XCTAssertEqual(afterPartialSummary.fiveHour, GeminiUsageWindow(inputTokens: 1700, outputTokens: 350, cacheReadTokens: 7000))
        XCTAssertEqual(afterPartialSummary.weekly, GeminiUsageWindow(inputTokens: 4700, outputTokens: 750, cacheReadTokens: 17000))
        XCTAssertEqual(cache.stats.incrementalReads, 3)
        // 잘린 줄은 마지막 개행 뒤부터 다시 읽으므로 line3 전체 길이만큼만 읽는다.
        XCTAssertEqual(cache.stats.bytesRead - bytesBeforeCompletion, UInt64(line3Bytes.count))

        // 5) 개행 없는 완전한 JSON 줄이 끝에 있다가 뒤에 개행과 다음 줄이 이어 붙어도 중복·누락 없음
        let line4NoLF = #"{"type":"PLANNER_RESPONSE","created_at":"2026-12-26T11:40:00Z","input_tokens":100,"output_tokens":20,"cache_read_tokens":300}"#
        try append(line4NoLF)
        XCTAssertEqual(cache.readUsage(brainDirs: [brain], now: now), try fullSummary())
        let line5 = "\n" + #"{"type":"PLANNER_RESPONSE","created_at":"2026-12-26T11:45:00Z","input_tokens":50,"output_tokens":10,"cache_read_tokens":40}"# + "\n"
        try append(line5)
        let afterNoLF = cache.readUsage(brainDirs: [brain], now: now)
        XCTAssertEqual(afterNoLF, try fullSummary())
        XCTAssertEqual(afterNoLF.fiveHour, GeminiUsageWindow(inputTokens: 1850, outputTokens: 380, cacheReadTokens: 7340))

        // 6) 파일 크기 감소(truncate): 처음부터 다시 읽음
        let shrunk = #"{"type":"PLANNER_RESPONSE","created_at":"2026-12-26T11:50:00Z","input_tokens":11,"output_tokens":22,"cache_read_tokens":33}"# + "\n"
        do {
            let handle = try FileHandle(forWritingTo: transcript)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data(shrunk.utf8))
        }
        let fullReadsBeforeShrink = cache.stats.fullReads
        let afterShrink = cache.readUsage(brainDirs: [brain], now: now)
        XCTAssertEqual(afterShrink, try fullSummary())
        XCTAssertEqual(afterShrink.fiveHour, GeminiUsageWindow(inputTokens: 11, outputTokens: 22, cacheReadTokens: 33))
        XCTAssertEqual(cache.stats.fullReads, fullReadsBeforeShrink + 1)

        // 7) inode 교체(크기가 더 커져도 새 파일이면 처음부터 읽음)
        let oldStamp = try XCTUnwrap(GeminiFileStamp(transcript))
        let replacement = root.appendingPathComponent("replacement.jsonl")
        let replacedContent = """
        {"type":"PLANNER_RESPONSE","created_at":"2026-12-26T11:55:00Z","input_tokens":500,"output_tokens":60,"cache_read_tokens":700}
        {"type":"PLANNER_RESPONSE","created_at":"2026-12-26T11:56:00Z","input_tokens":800,"output_tokens":90,"cache_read_tokens":1000}
        """ + "\n"
        try Data(replacedContent.utf8).write(to: replacement)
        try FileManager.default.removeItem(at: transcript)
        try FileManager.default.moveItem(at: replacement, to: transcript)
        let newStamp = try XCTUnwrap(GeminiFileStamp(transcript))
        XCTAssertNotEqual(oldStamp.inode, newStamp.inode)
        XCTAssertGreaterThan(newStamp.size, oldStamp.size)

        let fullReadsBeforeReplace = cache.stats.fullReads
        let afterReplace = cache.readUsage(brainDirs: [brain], now: now)
        XCTAssertEqual(afterReplace, try fullSummary())
        XCTAssertEqual(afterReplace.fiveHour, GeminiUsageWindow(inputTokens: 1300, outputTokens: 150, cacheReadTokens: 1700))
        XCTAssertEqual(cache.stats.fullReads, fullReadsBeforeReplace + 1)
    }

    // MARK: 목록 유지·새 승인 전환·onAnswered 순서

    @MainActor
    func testListSelectionStaysForExistingRequestButShowsNewApproval() {
        var clock = Date(timeIntervalSince1970: 20_000)
        let center = GeminiCenter(now: { clock }, approvalTools: { ["run_command"] })
        center.pageVisible = true

        let idA = UUID()
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c1", toolName: "run_command"),
                           requestId: idA) { _ in }
        XCTAssertEqual(center.displayedRequest?.id, idA)
        XCTAssertNotNil(center.armedAt(idA))

        // 목록 보기로 전환하면 displayedRequest 와 무장이 함께 비워져 hold 와 화면이 일치한다.
        center.selectRequest(nil)
        XCTAssertNil(center.displayedRequest)
        XCTAssertNil(center.armedAt(idA))

        // 기존 요청이 그대로면 DB 갱신·틱·일반 훅이 와도 목록을 유지한다.
        center.applyDBSnapshot([])
        center.tick()
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c1", toolName: "read_file"),
                           requestId: UUID()) { _ in }
        XCTAssertNil(center.displayedRequest)

        // 목록을 보던 중 새 승인 요청이 오면 그 카드를 보인다.
        let idB = UUID()
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c2", toolName: "run_command"),
                           requestId: idB) { _ in }
        XCTAssertEqual(center.displayedRequest?.id, idB)
        XCTAssertNotNil(center.armedAt(idB))

        // 새 요청에 답하면 남은 기존 요청으로 넘어간다.
        clock = clock.addingTimeInterval(0.4)
        center.choose(idB, .allowOnce)
        XCTAssertEqual(center.displayedRequest?.id, idA)

        // 다시 목록으로 갔다가 페이지를 떠나면 다음 진입에서는 카드를 보인다.
        center.selectRequest(nil)
        XCTAssertNil(center.displayedRequest)
        center.pageVisible = false
        center.pageVisible = true
        XCTAssertEqual(center.displayedRequest?.id, idA)
    }

    @MainActor
    func testOnAnsweredFiresBeforeQueueEmptyAndNotOnTimeoutOrDisconnect() {
        var clock = Date(timeIntervalSince1970: 30_000)
        var trace: [String] = []
        let center = GeminiCenter(now: { clock }, approvalTools: { ["run_command"] })
        center.onAnswered = { trace.append($0 ? "deny" : "allow") }
        center.onQueueEmptyChanged = { trace.append($0 ? "empty" : "nonEmpty") }

        let id1 = UUID()
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c1", toolName: "run_command"),
                           requestId: id1) { _ in }
        center.choose(id1, .allowOnce)
        XCTAssertEqual(trace, ["nonEmpty", "allow", "empty"])

        trace.removeAll()
        let id2 = UUID()
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c2", toolName: "run_command"),
                           requestId: id2) { _ in }
        center.choose(id2, .deny)
        XCTAssertEqual(trace, ["nonEmpty", "deny", "empty"])

        // 타임아웃과 연결 끊김은 onAnswered 를 부르지 않는다.
        trace.removeAll()
        let id3 = UUID()
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c3", toolName: "run_command"),
                           requestId: id3) { _ in }
        clock = clock.addingTimeInterval(GeminiCenter.approvalTimeout + 1)
        center.tick()
        XCTAssertEqual(trace, ["nonEmpty", "empty"])

        trace.removeAll()
        let id4 = UUID()
        center.receiveHook(GeminiHookEvent(name: "PreToolUse", conversationId: "c4", toolName: "run_command"),
                           requestId: id4) { _ in }
        center.hookConnectionClosed(id4)
        XCTAssertEqual(trace, ["nonEmpty", "empty"])
    }
}
