import AchirdCore
import Foundation
import SQLite3

/// `~/.codex/state_<판>.sqlite` 의 세션 표와 세션 기록(`rollout-*.jsonl`) 끝부분을 읽기 전용으로 본다. 로그인 파일은 읽지 않는다.
@MainActor
final class CodexReader {
    struct Snapshot: Sendable {
        var records: [GeminiDBRecord] = []
        var transcripts: [String: GeminiTranscriptSnapshot] = [:]
        var events: [(event: GeminiHookEvent, at: Date)] = []
        /// 지난번보다 새 측정이 있을 때만.
        var limits: [RateLimit]?
        var selfReviewed: Set<String> = []
    }

    private let worker: Worker
    private var inFlight = false

    init(root: URL = CodexApp.rootDirectory) { worker = Worker(root: root) }

    /// 앞선 읽기가 안 끝났으면 건너뛴다(2초 뒤에 다시 부른다).
    func refreshAsync(apply: @escaping @MainActor (Snapshot) -> Void, failed: @escaping @MainActor () -> Void) {
        guard !inFlight else { return }
        inFlight = true
        Task {
            let snap = await worker.read(now: Date())
            inFlight = false
            if let snap { apply(snap) } else { failed() }
        }
    }

    private actor Worker {
        private struct Thread { var record: GeminiDBRecord; var rollout: String; var model: String? }

        private let root: URL
        /// `~/.codex` 가 링크여도 폴더 자체의 도장을 찍게 푼 것.
        private let folder: URL
        private var database: (stamp: GeminiFileStamp?, url: URL?)?
        private var tableCache: (stamp: [GeminiFileStamp?], url: URL, threads: [Thread])?
        private var tails: [String: (stamp: GeminiFileStamp, tail: CodexTail)] = [:]
        private var turns = CodexTurns()
        private var limitsAt: Date?

        init(root: URL) {
            self.root = root
            folder = root.resolvingSymlinksInPath()
        }

        /// 폴더에 파일이 생기거나 없어졌을 때만 목록을 다시 훑는다.
        private func databaseURL() -> URL? {
            let stamp = GeminiFileStamp(folder)
            if let database, stamp != nil, database.stamp == stamp { return database.url }
            let url = CodexApp.databaseURL(root: root)
            database = (stamp, url)
            return url
        }

        /// Codex 를 쓴 적이 없으면 빈 목록, 표를 읽지 못하면 nil.
        func read(now: Date) -> Snapshot? {
            guard let url = databaseURL() else { return Snapshot() }
            let stamp = GeminiFileStamp.database(url)
            let threads: [Thread]
            if let cached = tableCache, cached.url == url, cached.stamp == stamp {
                threads = cached.threads
            } else {
                guard let read = Self.threads(url) else { return nil }
                threads = read
                tableCache = (stamp, url, read)
            }

            var snap = Snapshot(records: threads.map(\.record))
            var files: [(id: String, cwd: String?, tail: CodexTail, modified: Date)] = []
            let folder = root.path + "/"
            for thread in threads where thread.rollout.hasPrefix(folder) && !thread.rollout.contains("/../") {
                let id = thread.record.id
                guard let (tail, modified) = readTail(id, URL(fileURLWithPath: thread.rollout)) else { continue }
                snap.transcripts[id] = GeminiTranscriptSnapshot(model: tail.model ?? thread.model, context: tail.context)
                if tail.reviewsItself == true { snap.selfReviewed.insert(id) }
                files.append((id, thread.record.workspacePath, tail, modified))
            }
            let live = Set(files.map(\.id))
            tails = tails.filter { live.contains($0.key) }
            snap.events = turns.events(files, now: now)
            // 한도는 계정 하나의 값이라 가장 새 측정만 쓴다.
            if let newest = files.compactMap({ f in f.tail.limitsAt.map { (at: $0, limits: f.tail.limits) } }).max(by: { $0.at < $1.at }),
               limitsAt.map({ newest.at > $0 }) ?? true {
                limitsAt = newest.at
                snap.limits = newest.limits
            }
            return snap
        }

        private func readTail(_ id: String, _ url: URL) -> (CodexTail, Date)? {
            guard let stamp = GeminiFileStamp(url) else { return nil }
            let old = tails[id]
            if let old, old.stamp == stamp { return (old.tail, stamp.mtime) }
            guard let data = AgentDisk.readEnd(url, maxBytes: 131_072) else { return old.map { ($0.tail, $0.stamp.mtime) } }
            var tail = CodexTail.parse(data)
            // 긴 출력에 가려졌으면 한 번만 더 넓게 본다: 처음 보는 기록이거나, 끝난 뒤 새 작업의 시작 줄이 벌써 밀려났을 때.
            // 승인을 누가 심사하는지는 도는 작업에서만 쓴다.
            let running = tail.turn.map { !$0.isOver } ?? false
            let hidden = old == nil ? tail.turn == nil || tail.context == nil || running && tail.reviewsItself == nil
                : tail.turn == nil && old?.tail.turn?.isOver == true
            if hidden, stamp.size > 131_072,
               let more = AgentDisk.readEnd(url, maxBytes: 1_048_576) { tail = CodexTail.parse(more) }
            // 작업 시작 때만 적히는 값은 끝부분에서 밀려나도 이어 쓴다.
            tail.model = tail.model ?? old?.tail.model
            tail.reviewsItself = tail.reviewsItself ?? old?.tail.reviewsItself
            tail.context = tail.context ?? old?.tail.context
            if tail.limits == nil { (tail.limits, tail.limitsAt) = (old?.tail.limits, old?.tail.limitsAt) }
            tails[id] = (stamp, tail)
            return (tail, stamp.mtime)
        }

        /// 사용자가 연 대화만. 하위 작업·자동 심사 대화는 `source` 가 JSON 이다.
        private static func threads(_ url: URL) -> [Thread]? {
            guard let db = AgentDisk.openReadOnly(url) else { return nil }
            defer { sqlite3_close(db) }
            sqlite3_busy_timeout(db, 200)
            func query(_ names: String) -> OpaquePointer? {
                var stmt: OpaquePointer?
                let sql = """
                SELECT id, cwd, source, rollout_path, updated_at, substr(title, 1, 400), \(names)
                FROM threads WHERE archived = 0 AND source NOT LIKE '{%' ORDER BY updated_at DESC LIMIT 20
                """
                return sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK ? stmt : nil
            }
            // 예전 Codex 의 표에는 붙인 이름·미리보기·모델 열이 없다.
            guard let stmt = query("name, substr(preview, 1, 400), model") ?? query("'', '', ''") else { return nil }
            defer { sqlite3_finalize(stmt) }
            var out: [Thread] = []
            var code = sqlite3_step(stmt)
            while code == SQLITE_ROW {
                let text = { AgentDisk.columnText(stmt, $0) }
                let name = text(6), source = text(2), model = text(8)
                out.append(Thread(record: GeminiDBRecord(
                    id: text(0), title: name.isEmpty ? firstLine(text(5)) : name, preview: text(7), stepCount: 0,
                    lastModified: Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 4))), workspacePath: text(1),
                    isRunning: false, isCLI: source == "cli" || source == "exec"), rollout: text(3), model: model.isEmpty ? nil : model))
                code = sqlite3_step(stmt)
            }
            return code == SQLITE_DONE ? out : nil
        }

        private static func firstLine(_ text: String) -> String {
            text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
        }
    }
}
