import Foundation

/// Antigravity 공식 번들 정보 및 경로.
public enum GeminiApp {
    public static let bundleID = "com.google.antigravity"
    public static let ideBundleID = "com.google.antigravity-ide"

    public static var databaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini/antigravity/conversation_summaries.db", directoryHint: .notDirectory)
    }

    public static var hooksURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini/config/hooks.json", directoryHint: .notDirectory)
    }

    public static var rootDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini", directoryHint: .isDirectory)
    }

    /// 대화 DB 와 사용량 집계에서 함께 읽는 알려진 데이터 폴더 이름.
    public static let knownAppDataDirs = ["antigravity", "antigravity-cli", "antigravity-ide"]

    /// 대화 DB 의 `app_data_dir` 별 기록 폴더. DB 값을 경로에 그대로 넣지 않고 아는 이름만 쓴다(그 밖은 앱 폴더).
    public static func brainDirectory(appDataDir: String = "antigravity", root: URL = rootDirectory) -> URL {
        let name = knownAppDataDirs.contains(appDataDir) ? appDataDir : knownAppDataDirs[0]
        return root.appending(path: "\(name)/brain", directoryHint: .isDirectory)
    }

    public static func transcriptURL(conversationId: String, brainDir: URL = brainDirectory()) -> URL {
        brainDir
            .appending(path: conversationId, directoryHint: .isDirectory)
            .appending(path: ".system_generated/logs/transcript.jsonl", directoryHint: .notDirectory)
    }

    /// 모델별 컨텍스트 창 크기(토큰). 알 수 없는 Gemini 모델은 표준 1M 으로 본다.
    public static func contextWindow(for model: String?) -> Int {
        guard let lower = model?.lowercased(), !lower.isEmpty else { return 1_000_000 }
        if lower.contains("claude") { return 200_000 }
        if lower.contains("gpt") { return 200_000 }
        return 1_000_000
    }

    /// 세션 줄에 보일 도구 이름. Claude 줄과 같은 말을 쓴다.
    public static func workLabel(_ tool: String) -> String {
        switch tool {
        case "run_command", "send_command_input", "command_status", "exec", "exec_command", "write_stdin", "shell", "wait", "Bash": String(localized: "명령 실행")
        case "view_file", "list_dir", "grep_search", "find_by_name", "read_file": String(localized: "파일 읽기")
        case "write_file", "edit_file", "write_to_file", "replace_file_content", "multi_replace_file_content", "apply_patch": String(localized: "파일 고치기")
        case "search_web", "read_url_content": String(localized: "웹 찾기")
        case "spawn_agent", "wait_agent", "followup_task", "list_agents": String(localized: "하위 작업")
        default: tool
        }
    }

    /// 설정에서 노치 승인 대상으로 고를 수 있는 대표 변경·실행 도구 목록.
    public static let configurableApprovalTools: [(id: String, title: String, detail: String)] = [
        ("run_command", String(localized: "터미널 명령 실행 (run_command)"), String(localized: "셸 명령을 실행하기 전에 노치에서 확인합니다")),
        ("write_file", String(localized: "파일 생성·덮어쓰기 (write_file)"), String(localized: "새 파일을 쓰거나 덮어쓰기 전에 노치에서 확인합니다")),
        ("edit_file", String(localized: "파일 수정 (edit_file)"), String(localized: "기존 파일을 편집하기 전에 변경 전·후를 비교하고 확인합니다")),
    ]
}

/// Antigravity 공식 훅 페이로드(camelCase protojson).
public struct GeminiHookEvent: Equatable, Sendable {
    public let name: String
    public let conversationId: String
    public let cwd: String?
    public let workspacePath: String?
    public let modelName: String?
    public let toolId: String?
    public let toolName: String?
    public let toolArgs: JSONValue?
    public let terminationReason: String?
    public let error: String?
    public let fullyIdle: Bool?

    public init(name: String, conversationId: String, cwd: String? = nil, workspacePath: String? = nil,
                modelName: String? = nil, toolId: String? = nil, toolName: String? = nil,
                toolArgs: JSONValue? = nil, terminationReason: String? = nil, error: String? = nil,
                fullyIdle: Bool? = nil) {
        self.name = name
        self.conversationId = conversationId
        self.cwd = cwd
        self.workspacePath = workspacePath
        self.modelName = modelName
        self.toolId = toolId
        self.toolName = toolName
        self.toolArgs = toolArgs
        self.terminationReason = terminationReason
        self.error = error
        self.fullyIdle = fullyIdle
    }

    public static func parse(_ data: Data, fallbackEvent: String? = nil) -> GeminiHookEvent? {
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let map) = root,
              let cid = map["conversationId"]?.string, !cid.isEmpty else { return nil }
        let name = map["hookEventName"]?.string ?? fallbackEvent
        guard let name, !name.isEmpty else { return nil }
        let workspaces: [String]
        if case .array(let arr) = map["workspacePaths"] {
            workspaces = arr.compactMap(\.string)
        } else {
            workspaces = []
        }
        let toolCall = map["toolCall"]
        let toolName = toolCall?["name"]?.string
        let toolId = toolCall?["id"]?.string
        let toolArgs = toolCall?["args"]
        let rawError = map["error"]?.string
        let error = rawError?.isEmpty == true ? nil : rawError
        let fullyIdle: Bool?
        if case .bool(let b) = map["fullyIdle"] { fullyIdle = b } else { fullyIdle = nil }

        return GeminiHookEvent(
            name: name,
            conversationId: cid,
            cwd: map["cwd"]?.string,
            workspacePath: workspaces.first ?? map["cwd"]?.string,
            modelName: map["modelName"]?.string,
            toolId: toolId,
            toolName: toolName,
            toolArgs: toolArgs,
            terminationReason: map["terminationReason"]?.string,
            error: error,
            fullyIdle: fullyIdle
        )
    }
}

/// Antigravity 훅 stdout 응답(엄격한 protojson 규격).
public enum GeminiHookResponse {
    public static let notchDenyMessage = String(localized: "사용자가 노치에서 거절함. 다른 방법을 쓰거나 멈추고 사용자에게 물을 것")
    public static let empty = Data("{}".utf8)

    public static func allow() -> Data {
        Data(#"{"decision":"allow"}"#.utf8)
    }

    public static func ask() -> Data {
        Data(#"{"decision":"ask"}"#.utf8)
    }

    public static func deny(reason: String = notchDenyMessage) -> Data {
        let obj: [String: String] = ["decision": "deny", "reason": reason]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? empty
    }
}

/// `PreToolUse` 승인 카드용 요약.
public struct GeminiToolSummary: Equatable, Sendable {
    public struct EditComparison: Equatable, Sendable {
        public let before: String
        public let after: String
        public init(before: String, after: String) {
            self.before = before
            self.after = after
        }
    }

    public let title: String
    public let detail: String?
    public let body: String
    public let editComparison: EditComparison?
    /// `detail` 이 경로가 아닐 때 따로 보이는 폴더.
    public var place: String?
    /// `body` 의 줄이 `-`·`+` 로 바뀐 줄을 나타낸다.
    public var isDiff = false

    public static func make(toolName: String, args: JSONValue?) -> GeminiToolSummary {
        switch toolName {
        case "run_command":
            let cmd = args?["CommandLine"]?.string ?? args?["command"]?.string ?? ""
            let summary = args?["toolSummary"]?.string
            return GeminiToolSummary(title: "run_command", detail: summary, body: cmd, editComparison: nil)
        case "write_file":
            let path = args?["Path"]?.string ?? args?["path"]?.string ?? ""
            let content = args?["Content"]?.string ?? args?["content"]?.string ?? ""
            let base = path.isEmpty ? "write_file" : "write_file · \(URL(fileURLWithPath: path).lastPathComponent)"
            return GeminiToolSummary(title: base, detail: path.isEmpty ? nil : path, body: content, editComparison: nil)
        case "edit_file":
            let path = args?["Path"]?.string ?? args?["path"]?.string ?? ""
            let base = path.isEmpty ? "edit_file" : "edit_file · \(URL(fileURLWithPath: path).lastPathComponent)"
            if let before = args?["Target"]?.string, let after = args?["Replacement"]?.string {
                return GeminiToolSummary(title: base, detail: path.isEmpty ? nil : path, body: after,
                                         editComparison: EditComparison(before: before, after: after))
            }
            if case .array(let edits) = args?["Edits"], !edits.isEmpty {
                let befores = edits.compactMap { $0["Target"]?.string }
                let afters = edits.compactMap { $0["Replacement"]?.string }
                if befores.count == edits.count, afters.count == edits.count {
                    // 보지 못한 변경을 승인하지 않게 모든 곳을 번호를 붙여 이어 보인다.
                    let joined = { (texts: [String]) in
                        texts.count == 1 ? texts[0]
                            : texts.enumerated().map { "[\($0.offset + 1)/\(texts.count)]\n\($0.element)" }.joined(separator: "\n")
                    }
                    let extra = edits.count > 1 ? String(localized: " (\(edits.count)곳)") : ""
                    let after = joined(afters)
                    return GeminiToolSummary(title: base + extra, detail: path.isEmpty ? nil : path, body: after,
                                             editComparison: EditComparison(before: joined(befores), after: after))
                }
            }
            return GeminiToolSummary(title: base, detail: path.isEmpty ? nil : path, body: summarizeArgs(args), editComparison: nil)
        case "Bash", "apply_patch":
            // Codex 는 셸 명령과 패치를 모두 `command` 에 담고, 승인받는 까닭을 `description` 에 적는다.
            let command = args?["command"]?.string ?? summarizeArgs(args), reason = args?["description"]?.string
            return toolName == "Bash" ? GeminiToolSummary(title: "Bash", detail: reason, body: command, editComparison: nil)
                : CodexPatch.summary(command, reason: reason)
        default:
            return GeminiToolSummary(title: toolName, detail: nil, body: summarizeArgs(args), editComparison: nil)
        }
    }

    /// 허용 단추가 있는 카드의 본문이라 값을 자르지 않는다(넘치면 카드 안에서 스크롤한다).
    private static func summarizeArgs(_ args: JSONValue?) -> String {
        guard case .object(let map) = args, !map.isEmpty else { return "" }
        return map.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.string ?? $0.value.canonicalString())" }.joined(separator: "\n")
    }
}

/// SQLite `conversation_summaries` 테이블에서 읽은 대화 레코드.
public struct GeminiDBRecord: Equatable, Sendable {
    public let id: String
    public let title: String
    public let preview: String
    public let stepCount: Int
    public let lastModified: Date
    public let workspacePath: String?
    public let isRunning: Bool
    public let isCLI: Bool
    public let appDataDir: String

    public init(id: String, title: String, preview: String, stepCount: Int, lastModified: Date,
                workspacePath: String?, isRunning: Bool, isCLI: Bool, appDataDir: String = "") {
        self.id = id
        self.title = title
        self.preview = preview
        self.stepCount = stepCount
        self.lastModified = lastModified
        self.workspacePath = workspacePath
        self.isRunning = isRunning
        self.isCLI = isCLI
        self.appDataDir = appDataDir
    }

    /// 표시 제목: 사용자/요약 제목 → 프리뷰 앞부분 → 폴더명 → "Antigravity 대화".
    public var displayTitle: String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        let trimmedPreview = preview.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if !trimmedPreview.isEmpty { return trimmedPreview }
        if let folder = workspaceName { return folder }
        return String(localized: "Antigravity 대화")
    }

    public var workspaceName: String? {
        guard let workspacePath, !workspacePath.isEmpty else { return nil }
        // URL 로 바꾸면 폴더인지 보느라 디스크를 두드린다(2초마다 대화 수만큼 부른다).
        return (workspacePath as NSString).lastPathComponent
    }
}

public enum GeminiSessionStatus: Equatable, Sendable {
    case approval
    case working
    case failed(Date)
    case done(Date)
    case idle(stale: Bool)

    var sortRank: Int {
        switch self {
        case .approval: 0
        case .working: 1
        case .failed: 2
        case .done: 3
        case .idle(false): 4
        case .idle(true): 5
        }
    }
}

/// 세션별 컨텍스트 창 점유량·잔여량.
public struct GeminiContextFill: Equatable, Sendable {
    public let usedTokens: Int
    public let windowTokens: Int

    public init(usedTokens: Int, windowTokens: Int) {
        self.usedTokens = max(0, usedTokens)
        self.windowTokens = max(1, windowTokens)
    }

    public var remainingTokens: Int { max(0, windowTokens - usedTokens) }

    public var usedPercent: Int {
        let pct = Int((Double(usedTokens) / Double(windowTokens) * 100).rounded())
        return min(max(pct, 0), 100)
    }
}

/// 일정 기간(5시간·7일) 동안 로컬 `transcript.jsonl` 에서 집계한 토큰 사용량.
public struct GeminiUsageWindow: Equatable, Sendable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int

    public static let zero = GeminiUsageWindow(inputTokens: 0, outputTokens: 0, cacheReadTokens: 0)

    public init(inputTokens: Int, outputTokens: Int, cacheReadTokens: Int) {
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
    }

    /// 캐시 읽기를 제외한 신규 입력 + 출력 토큰.
    public var directTokens: Int { inputTokens + outputTokens }
    /// 캐시 읽기를 포함한 전체 처리 토큰.
    public var totalTokens: Int { inputTokens + outputTokens + cacheReadTokens }
}

public struct GeminiUsageSummary: Equatable, Sendable {
    public let fiveHour: GeminiUsageWindow
    public let weekly: GeminiUsageWindow

    public static let zero = GeminiUsageSummary(fiveHour: .zero, weekly: .zero)

    public init(fiveHour: GeminiUsageWindow, weekly: GeminiUsageWindow) {
        self.fiveHour = fiveHour
        self.weekly = weekly
    }

    public static func aggregate(entries: [GeminiUsageEntry], now: Date) -> GeminiUsageSummary {
        let cut5h = now.addingTimeInterval(-5 * 3600)
        let cut7d = now.addingTimeInterval(-7 * 86_400)
        var in5 = 0, out5 = 0, cache5 = 0
        var in7 = 0, out7 = 0, cache7 = 0
        for e in entries where e.at >= cut7d {
            in7 += e.inputTokens
            out7 += e.outputTokens
            cache7 += e.cacheReadTokens
            if e.at >= cut5h {
                in5 += e.inputTokens
                out5 += e.outputTokens
                cache5 += e.cacheReadTokens
            }
        }
        return GeminiUsageSummary(
            fiveHour: GeminiUsageWindow(inputTokens: in5, outputTokens: out5, cacheReadTokens: cache5),
            weekly: GeminiUsageWindow(inputTokens: in7, outputTokens: out7, cacheReadTokens: cache7)
        )
    }
}

public struct GeminiUsageEntry: Equatable, Sendable {
    public let at: Date
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheReadTokens: Int

    public init(at: Date, inputTokens: Int, outputTokens: Int, cacheReadTokens: Int) {
        self.at = at
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
    }
}

/// `transcript.jsonl` 꼬리에서 꺼낸 세션별 최신 모델·컨텍스트 점유량.
public struct GeminiTranscriptSnapshot: Equatable, Sendable {
    public let model: String?
    public let context: GeminiContextFill?

    public init(model: String?, context: GeminiContextFill?) {
        self.model = model
        self.context = context
    }

    private struct PlannerLine: Decodable {
        let type: String?
        let created_at: String?
        let model: String?
        let input_tokens: Int?
        let cache_read_tokens: Int?
        let output_tokens: Int?
    }

    /// 파일 끝부분(최대 수십 KB)에서 마지막 `PLANNER_RESPONSE` 의 모델·컨텍스트 사용량을 읽는다.
    public static func parseTail(_ data: Data) -> GeminiTranscriptSnapshot? {
        guard !data.isEmpty else { return nil }
        let marker = Data("PLANNER_RESPONSE".utf8)
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        let decoder = JSONDecoder()
        for line in lines.reversed() {
            guard line.range(of: marker) != nil,
                  let decoded = try? decoder.decode(PlannerLine.self, from: Data(line)),
                  decoded.type == "PLANNER_RESPONSE" else { continue }
            let input = decoded.input_tokens ?? 0
            let cache = decoded.cache_read_tokens ?? 0
            let used = input + cache
            let window = GeminiApp.contextWindow(for: decoded.model)
            let context = used > 0 ? GeminiContextFill(usedTokens: used, windowTokens: window) : nil
            return GeminiTranscriptSnapshot(model: decoded.model, context: context)
        }
        return nil
    }

    /// `transcript.jsonl` 전체에서 모든 `PLANNER_RESPONSE` 토큰 항목을 뽑는다.
    public static func parseUsageEntries(_ data: Data) -> [GeminiUsageEntry] {
        guard !data.isEmpty else { return [] }
        let marker = Data("PLANNER_RESPONSE".utf8)
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        let decoder = JSONDecoder()

        var result: [GeminiUsageEntry] = []
        for line in lines {
            guard line.range(of: marker) != nil,
                  let decoded = try? decoder.decode(PlannerLine.self, from: Data(line)),
                  decoded.type == "PLANNER_RESPONSE",
                  let rawAt = decoded.created_at,
                  let at = GeminiTimestamp.parse(rawAt) else { continue }
            let input = max(0, decoded.input_tokens ?? 0)
            let output = max(0, decoded.output_tokens ?? 0)
            let cache = max(0, decoded.cache_read_tokens ?? 0)
            guard input + output + cache > 0 else { continue }
            result.append(GeminiUsageEntry(at: at, inputTokens: input, outputTokens: output, cacheReadTokens: cache))
        }
        return result
    }
}

/// ISO8601(소수 초 유무) 해석. 2초마다 줄·행마다 부르므로 포매터를 다시 만들지 않는다.
public enum GeminiTimestamp {
    // 설정이 끝난 뒤에는 읽기만 하며 ISO8601DateFormatter 는 스레드에 안전하다.
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func parse(_ raw: String) -> Date? {
        fractional.date(from: raw) ?? plain.date(from: raw)
    }
}

/// 파일이 바뀌었는지 보는 수정 시각·크기·inode.
public struct GeminiFileStamp: Equatable, Sendable {
    public let mtime: Date
    public let size: UInt64
    public let inode: UInt64

    /// `URL.resourceValues` 는 같은 URL 값에 캐시돼 갱신을 놓치고, `attributesOfItem` 은 소유자 이름까지 찾아 느리다(수천 번 부른다).
    public init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(statInfo: info)
    }

    init?(fileDescriptor: Int32) {
        var info = stat()
        guard fstat(fileDescriptor, &info) == 0 else { return nil }
        self.init(statInfo: info)
    }

    private init(statInfo info: stat) {
        mtime = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
        size = UInt64(max(0, info.st_size))
        inode = UInt64(info.st_ino)
    }

    /// SQLite DB 본체와 `-wal`. WAL 모드에서는 새 내용이 `-wal` 에만 쌓일 수 있다.
    public static func database(_ url: URL) -> [GeminiFileStamp?] {
        [GeminiFileStamp(url), GeminiFileStamp(URL(fileURLWithPath: url.path + "-wal"))]
    }
}

/// 자라는 `transcript.jsonl` 의 늘어난 부분만 이어 읽어 사용량을 집계한다.
public struct GeminiUsageFileCache: Sendable {
    public struct Stats: Equatable, Sendable {
        public var fullReads = 0
        public var incrementalReads = 0
        public var cacheHits = 0
        public var bytesRead: UInt64 = 0

        public init() {}
    }

    private struct FileState: Sendable {
        var stamp: GeminiFileStamp
        /// 마지막 개행(`\n`) 바로 다음 바이트 오프셋. 끝이 잘린 줄은 여기서부터 다시 읽는다.
        var consumedOffset: UInt64
        var committedEntries: [GeminiUsageEntry]
        var trailingEntries: [GeminiUsageEntry]
    }

    private var files: [String: FileState] = [:]
    public private(set) var stats = Stats()

    public init() {}

    public mutating func readUsage(brainDirs: [URL], now: Date) -> GeminiUsageSummary {
        let fm = FileManager.default
        let cut7d = now.addingTimeInterval(-7 * 86_400)
        var activeKeys = Set<String>()
        var allEntries: [GeminiUsageEntry] = []

        for brainDir in brainDirs {
            let dirs = (try? fm.contentsOfDirectory(at: brainDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for dir in dirs {
                let fileURL = GeminiApp.transcriptURL(conversationId: dir.lastPathComponent, brainDir: brainDir)
                guard let stamp = GeminiFileStamp(fileURL), stamp.mtime >= cut7d else { continue }
                activeKeys.insert(fileURL.path)
                if let entries = readEntries(at: fileURL, precheckedStamp: stamp) {
                    allEntries.append(contentsOf: entries)
                }
            }
        }
        files = files.filter { activeKeys.contains($0.key) }
        return GeminiUsageSummary.aggregate(entries: allEntries, now: now)
    }

    public mutating func readEntries(at url: URL) -> [GeminiUsageEntry]? {
        guard let stamp = GeminiFileStamp(url) else {
            files.removeValue(forKey: url.path)
            return nil
        }
        return readEntries(at: url, precheckedStamp: stamp)
    }

    private mutating func readEntries(at url: URL, precheckedStamp stamp: GeminiFileStamp) -> [GeminiUsageEntry]? {
        let key = url.path
        if let cached = files[key], cached.stamp == stamp {
            stats.cacheHits += 1
            return cached.committedEntries + cached.trailingEntries
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // 열린 디스크립터 기준으로 확인해 stat 과 읽기 사이의 파일 교체·축소를 놓치지 않는다.
        guard let openStamp = GeminiFileStamp(fileDescriptor: handle.fileDescriptor) else { return nil }

        let canResume: Bool
        if let cached = files[key],
           cached.stamp.inode == openStamp.inode,
           openStamp.size > cached.stamp.size,
           openStamp.size >= cached.consumedOffset {
            canResume = true
        } else {
            canResume = false
        }

        let startOffset: UInt64 = canResume ? (files[key]?.consumedOffset ?? 0) : 0
        let committed = canResume ? (files[key]?.committedEntries ?? []) : []
        let expectedBytes = openStamp.size - startOffset
        guard let chunk = Self.readBytes(from: handle, offset: startOffset, count: expectedBytes) else {
            // 읽기 도중 파일이 줄었으면 처음부터 다시 읽는다.
            guard startOffset > 0,
                  let retryStamp = GeminiFileStamp(fileDescriptor: handle.fileDescriptor),
                  let full = Self.readBytes(from: handle, offset: 0, count: retryStamp.size) else { return nil }
            stats.fullReads += 1
            stats.bytesRead += UInt64(full.count)
            return store(key: key, stamp: retryStamp, startOffset: 0, committed: [], chunk: full)
        }

        if canResume { stats.incrementalReads += 1 } else { stats.fullReads += 1 }
        stats.bytesRead += UInt64(chunk.count)
        return store(key: key, stamp: openStamp, startOffset: startOffset, committed: committed, chunk: chunk)
    }

    private mutating func store(key: String, stamp: GeminiFileStamp, startOffset: UInt64,
                                committed: [GeminiUsageEntry], chunk: Data) -> [GeminiUsageEntry] {
        var entries = committed
        let consumedOffset: UInt64
        let trailing: [GeminiUsageEntry]
        if let lastLF = chunk.lastIndex(of: 0x0A) {
            let split = chunk.index(after: lastLF)
            entries.append(contentsOf: GeminiTranscriptSnapshot.parseUsageEntries(chunk[chunk.startIndex ..< split]))
            consumedOffset = startOffset + UInt64(chunk.distance(from: chunk.startIndex, to: split))
            let tail = chunk[split ..< chunk.endIndex]
            trailing = tail.isEmpty ? [] : GeminiTranscriptSnapshot.parseUsageEntries(tail)
        } else {
            consumedOffset = startOffset
            trailing = chunk.isEmpty ? [] : GeminiTranscriptSnapshot.parseUsageEntries(chunk)
        }
        files[key] = FileState(stamp: stamp, consumedOffset: consumedOffset, committedEntries: entries, trailingEntries: trailing)
        return entries + trailing
    }

    private static func readBytes(from handle: FileHandle, offset: UInt64, count: UInt64) -> Data? {
        if count == 0 { return Data() }
        do {
            try handle.seek(toOffset: offset)
            var result = Data()
            var remaining = Int(min(count, UInt64(Int.max)))
            result.reserveCapacity(remaining)
            while remaining > 0 {
                guard let part = try handle.read(upToCount: remaining), !part.isEmpty else { return nil }
                result.append(part)
                remaining -= part.count
            }
            return result
        } catch {
            return nil
        }
    }
}

public struct GeminiSessionRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let status: GeminiSessionStatus
    public let waitingSince: Date?
    public let tool: String?
    public let model: String?
    public let stepCount: Int
    public let workspaceName: String?
    public let isCLI: Bool
    public let lastModified: Date
    public let context: GeminiContextFill?
    /// 일하는 중이면 이 작업이 시작된 시각, 끝났으면 걸린 시간. 훅이 없으면 nil.
    public let workingSince: Date?
    public let took: TimeInterval?

    public init(id: String, title: String, status: GeminiSessionStatus, waitingSince: Date?,
                tool: String?, model: String?, stepCount: Int, workspaceName: String?,
                isCLI: Bool, lastModified: Date, context: GeminiContextFill? = nil,
                workingSince: Date? = nil, took: TimeInterval? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.waitingSince = waitingSince
        self.tool = tool
        self.model = model
        self.stepCount = stepCount
        self.workspaceName = workspaceName
        self.isCLI = isCLI
        self.lastModified = lastModified
        self.context = context
        self.workingSince = workingSince
        self.took = took
    }
}

public struct GeminiBubbleSummary: Equatable, Sendable {
    public let urgent: GeminiSessionStatus
    public let count: Int
    public let tooltip: String
}

public struct GeminiPendingRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let event: GeminiHookEvent
    public let summary: GeminiToolSummary
    public let receivedAt: Date
    public let deadline: Date
    /// 셸 명령이면 카드 본문에 `$` 를 붙인다.
    public var isShell: Bool { ["run_command", "Bash"].contains(event.toolName) }

    public init(id: UUID, event: GeminiHookEvent, summary: GeminiToolSummary, receivedAt: Date, deadline: Date) {
        self.id = id
        self.event = event
        self.summary = summary
        self.receivedAt = receivedAt
        self.deadline = deadline
    }
}

public enum GeminiApprovalChoice: Equatable, Sendable {
    case allowOnce
    case allowForSession
    case askInApp
    case deny
}
