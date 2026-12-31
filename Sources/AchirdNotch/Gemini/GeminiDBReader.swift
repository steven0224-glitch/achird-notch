import AchirdCore
import Foundation
import SQLite3

/// `~/.gemini/antigravity/conversation_summaries.db`(CLI 대화도 들어 있다)를 읽기 전용으로 폴링해 최근 Antigravity 대화를 읽는다.
/// WAL 모드 DB 를 안전하게 읽기 위해 백그라운드 액터에서만 `SQLite3` 를 열고, 겹치는 갱신 요청은 한 번으로 합친다.
@MainActor
final class GeminiDBReader {
    private let databaseURL: URL
    private let geminiDirectory: URL
    private let worker = DBWorker()
    private var inFlight = false
    /// 겹친 갱신 요청 중 최신 표시 상태(한 번이라도 사용량 표시가 필요했으면 유지)와 콜백을 보관한다.
    private var pendingReload: (
        showsUsage: Bool,
        apply: @MainActor ([GeminiDBRecord], [String: GeminiTranscriptSnapshot], GeminiUsageSummary) -> Void,
        failed: @MainActor () -> Void
    )?

    init(databaseURL: URL = GeminiApp.databaseURL, geminiDirectory: URL = GeminiApp.rootDirectory) {
        self.databaseURL = databaseURL
        self.geminiDirectory = geminiDirectory
    }

    /// `showsUsage` 가 거짓이면(페이지가 안 보임) 사용량은 10분마다만 다시 센다. 보이기 시작하면 다음 갱신이 새로 센다.
    func refreshAsync(showsUsage: Bool, apply: @escaping @MainActor ([GeminiDBRecord], [String: GeminiTranscriptSnapshot], GeminiUsageSummary) -> Void,
                      failed: @escaping @MainActor () -> Void) {
        if inFlight {
            pendingReload = (showsUsage: showsUsage || (pendingReload?.showsUsage == true), apply: apply, failed: failed)
            return
        }
        inFlight = true
        let url = databaseURL
        let root = geminiDirectory
        let worker = worker
        Task { [weak self] in
            let snap = await worker.readSnapshot(from: url, root: root, usageEvery: showsUsage ? 30 : 600)
            guard let self else { return }
            if let records = snap.records { apply(records, snap.transcripts, snap.usage) } else { failed() }
            self.inFlight = false
            if let next = self.pendingReload {
                self.pendingReload = nil
                self.refreshAsync(showsUsage: next.showsUsage, apply: next.apply, failed: next.failed)
            }
        }
    }

    private actor DBWorker {
        private var tailCache: [String: (stamp: GeminiFileStamp, snap: GeminiTranscriptSnapshot?)] = [:]
        private var usageCache = GeminiUsageFileCache()
        private var recordCache: (stamp: [GeminiFileStamp?], records: [GeminiDBRecord])?
        private var usageSummary: (at: Date, value: GeminiUsageSummary)?

        func readSnapshot(from url: URL, root: URL, usageEvery: TimeInterval) -> (records: [GeminiDBRecord]?, transcripts: [String: GeminiTranscriptSnapshot], usage: GeminiUsageSummary) {
            // 조회 전에 찍어야 조회 중 바뀐 내용을 다음 폴링에서 다시 읽는다.
            let stamp = GeminiFileStamp.database(url)
            let records: [GeminiDBRecord]?
            if let cached = recordCache, cached.stamp == stamp {
                records = cached.records
            } else {
                records = readRecords(from: url)
                if let records { recordCache = (stamp, records) }
            }
            let now = Date()
            var transcripts: [String: GeminiTranscriptSnapshot] = [:]
            if let records {
                let liveIDs = Set(records.map(\.id))
                tailCache = tailCache.filter { liveIDs.contains($0.key) }
                for rec in records {
                    let brain = GeminiApp.brainDirectory(appDataDir: rec.appDataDir, root: root)
                    let fileURL = GeminiApp.transcriptURL(conversationId: rec.id, brainDir: brain)
                    if let snap = readTranscriptTail(id: rec.id, url: fileURL) {
                        transcripts[rec.id] = snap
                    }
                }
            }
            // CLI 폴더는 대화가 수천 개라 2초마다 훑지 않는다(5시간·7일 창에 30초 지연은 무시할 만하다). 안 보일 때는 더 드물게.
            if usageSummary.map({ now.timeIntervalSince($0.at) >= usageEvery }) ?? true {
                let brains = GeminiApp.knownAppDataDirs.map { GeminiApp.brainDirectory(appDataDir: $0, root: root) }
                usageSummary = (now, readUsage(brainDirs: brains, now: now))
            }
            let usage = usageSummary?.value ?? .zero
            return (records, transcripts, usage)
        }

        private func readTranscriptTail(id: String, url: URL) -> GeminiTranscriptSnapshot? {
            guard let stamp = GeminiFileStamp(url) else {
                tailCache.removeValue(forKey: id)
                return nil
            }
            if let cached = tailCache[id], cached.stamp == stamp {
                return cached.snap
            }
            // 마지막 128 KB 에서 최신 PLANNER_RESPONSE 를 찾는다(긴 도구 출력이 있으면 512 KB 까지 한 번 더).
            var snap = AgentDisk.readEnd(url, maxBytes: 131_072).flatMap(GeminiTranscriptSnapshot.parseTail)
            if snap == nil, stamp.size > 131_072 {
                snap = AgentDisk.readEnd(url, maxBytes: 524_288).flatMap(GeminiTranscriptSnapshot.parseTail)
            }
            // 방금 추가된 줄이 도구 결과뿐이라 꼬리에 PLANNER_RESPONSE 가 없으면 이전 스냅숏 유지.
            let resolved = snap ?? tailCache[id]?.snap
            tailCache[id] = (stamp, resolved)
            return resolved
        }

        private func readUsage(brainDirs: [URL], now: Date) -> GeminiUsageSummary {
            usageCache.readUsage(brainDirs: brainDirs, now: now)
        }

        /// 파일이 없으면 `[]`, 일시적 열기·조회 오류면 `nil`(기존 목록 유지).
        func readRecords(from url: URL) -> [GeminiDBRecord]? {
            guard FileManager.default.fileExists(atPath: url.path) else { return [] }
            guard let db = AgentDisk.openReadOnly(url) else { return nil }
            defer { sqlite3_close(db) }
            sqlite3_busy_timeout(db, 200)

            let sql = """
            SELECT conversation_id, title, preview, step_count, last_modified_time, workspace_uris, status, source, app_data_dir
            FROM conversation_summaries
            WHERE parent_conversation_id = '' AND killed = 0
            ORDER BY last_modified_time DESC
            LIMIT 20
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return nil
            }
            defer { sqlite3_finalize(stmt) }

            var results: [GeminiDBRecord] = []
            var stepCode: Int32 = SQLITE_OK
            while true {
                stepCode = sqlite3_step(stmt)
                if stepCode != SQLITE_ROW { break }
                let id = AgentDisk.columnText(stmt, 0)
                guard !id.isEmpty else { continue }
                let title = AgentDisk.columnText(stmt, 1)
                let preview = AgentDisk.columnText(stmt, 2)
                let stepCount = Int(sqlite3_column_int64(stmt, 3))
                let modifiedRaw = AgentDisk.columnText(stmt, 4)
                let workspaceRaw = AgentDisk.columnText(stmt, 5)
                let statusRaw = AgentDisk.columnText(stmt, 6)
                let sourceRaw = AgentDisk.columnText(stmt, 7)

                results.append(GeminiDBRecord(
                    id: id,
                    title: title,
                    preview: preview,
                    stepCount: stepCount,
                    lastModified: Self.parseTimestamp(modifiedRaw) ?? .distantPast,
                    workspacePath: Self.parseFirstWorkspacePath(workspaceRaw),
                    isRunning: statusRaw == "CASCADE_RUN_STATUS_RUNNING",
                    isCLI: sourceRaw == "CORTEX_TRAJECTORY_SOURCE_CLI",
                    appDataDir: AgentDisk.columnText(stmt, 8)
                ))
            }
            return stepCode == SQLITE_DONE ? results : nil
        }

        /// `"2026-12-09 07:56:54.938294+00:00"` 및 ISO8601 변형을 Date 로 변환한다.
        private static func parseTimestamp(_ raw: String) -> Date? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let iso = trimmed.replacingOccurrences(of: " ", with: "T")
            return GeminiTimestamp.parse(iso)
        }

        /// `'["file:///Users/..."]'` 에서 첫 번째 로컬 경로를 퍼센트 디코딩해 꺼낸다.
        private static func parseFirstWorkspacePath(_ raw: String) -> String? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let data = trimmed.data(using: .utf8),
               let arr = (try? JSONSerialization.jsonObject(with: data)) as? [String],
               let first = arr.first {
                if let url = URL(string: first), url.isFileURL { return url.path }
                return first
            }
            if let url = URL(string: trimmed), url.isFileURL { return url.path }
            return nil
        }
    }
}

/// 다른 앱의 기록을 고치지 않고 읽는다(Gemini·Codex 공용).
enum AgentDisk {
    static func readEnd(_ url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // seek 실패 시 0으로 폴백해 큰 대화 기록 전체를 읽지 않게 바로 중단한다.
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil else { return nil }
        return try? handle.readToEnd()
    }

    /// WAL 모드 DB 는 `-wal`/`-shm` 이 없을 때 `SQLITE_OPEN_READONLY` 로 열면 `ENOENT(14)` 가 난다.
    /// `SQLITE_OPEN_CREATE` 없는 `READWRITE` + `PRAGMA query_only = ON` 으로 안전하게 열고, 읽기 전용 파일은 `immutable=1` 로 폴백한다.
    static func openReadOnly(_ url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db {
            sqlite3_exec(db, "PRAGMA query_only = ON;", nil, nil, nil)
            return db
        }
        if let db { sqlite3_close(db) }
        var ro: OpaquePointer?
        let uri = url.absoluteString + "?mode=ro&immutable=1"
        if sqlite3_open_v2(uri, &ro, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let ro {
            return ro
        }
        if let ro { sqlite3_close(ro) }
        return nil
    }

    static func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }
}

/// 2초 간격으로 `GeminiDBReader`·`CodexReader` 를 깨우는 경량 폴링 감시자.
@MainActor
final class GeminiWatcher {
    private let onChange: @MainActor () -> Void
    private var poll: Task<Void, Never>?
    private var started = false
    private var paused = false

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard !started else { return }
        started = true
        onChange()
        if !paused { startPoll() }
    }

    func stop() {
        started = false
        poll?.cancel()
        poll = nil
    }

    /// 화면이 꺼지거나 잠긴 동안 DB 폴링을 멈추고, 깨어나면 즉시 한 번 읽는다.
    func setPaused(_ on: Bool) {
        guard paused != on else { return }
        paused = on
        guard started else { return }
        if on {
            poll?.cancel()
            poll = nil
        } else {
            onChange()
            startPoll()
        }
    }

    private func startPoll() {
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.pollSeconds), tolerance: .seconds(Self.pollSeconds / 5))
                guard !Task.isCancelled else { return }
                self?.onChange()
            }
        }
    }

    private static let pollSeconds: Double = 2
}
