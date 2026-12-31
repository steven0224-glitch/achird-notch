import Foundation

/// 디스크 읽기를 갈아 끼우는 자리. 시험은 임시 폴더나 가짜 구현을 넣는다.
public protocol ClaudeFileSystem: Sendable {
    func contents(of dir: URL) throws -> [URL]
    func read(_ url: URL) throws -> Data
    /// 파일 끝에서 최대 `maxBytes` 바이트. 파일이 더 작으면 전체. 첫 줄이 잘려 있을 수 있다.
    func readTail(_ url: URL, maxBytes: Int) throws -> Data
}

public extension ClaudeFileSystem {
    static var defaultTailBytes: Int { 256 * 1024 }

    func readTail(_ url: URL) throws -> Data { try readTail(url, maxBytes: Self.defaultTailBytes) }
}

public struct RealClaudeFileSystem: ClaudeFileSystem {
    public init() {}

    public func contents(of dir: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    }

    public func read(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    public func readTail(_ url: URL, maxBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        // 음수는 0 으로 본다(UInt64 변환이 멈추지 않게).
        let limit = UInt64(max(0, maxBytes))
        try handle.seek(toOffset: size > limit ? size - limit : 0)
        return try handle.read(upToCount: Int(min(limit, size))) ?? Data()
    }
}

/// `~/.claude/sessions/<pid>.json`. 상태가 바뀔 때만 다시 쓰인다.
public struct SessionFile: Sendable, Equatable, Decodable {
    public let pid: Int32
    public let sessionId: String
    public let cwd: String
    public let name: String?
    /// busy | waiting | idle
    public let status: String
    public let waitingFor: String?
    public let statusUpdatedAt: Date
    public let entrypoint: String?
    /// 데스크탑 세션 파일의 `sessionId`(`local_…`).
    public let hostSessionId: String?
    /// 세션이 시작한 시각. 그 pid 의 프로세스는 이보다 먼저 떴어야 한다(pid 재사용 판별).
    public let startedAt: Date?

    /// Memory Bank의 단발성 SDK 워커는 데스크탑 entrypoint도 물려받지만 전용 임시 폴더에서 실행된다.
    public var isMemoryBankWorker: Bool {
        guard hostSessionId?.isEmpty != false, cwd.hasPrefix("/"),
              (cwd as NSString).lastPathComponent == "memory-bank-llm" else { return false }
        let parent = URL(fileURLWithPath: cwd).deletingLastPathComponent().resolvingSymlinksInPath()
        return Self.temporaryRoots.contains(parent.path)
            || (parent.lastPathComponent.hasPrefix("tmp-") && Self.temporaryRoots.contains(parent.deletingLastPathComponent().path))
    }

    private static let temporaryRoots = Set([FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/tmp")]
        .map { $0.resolvingSymlinksInPath().path })

    public init(pid: Int32, sessionId: String, cwd: String, name: String? = nil, status: String, waitingFor: String? = nil,
                statusUpdatedAt: Date, entrypoint: String? = nil, hostSessionId: String? = nil, startedAt: Date? = nil) {
        self.pid = pid
        self.sessionId = sessionId
        self.cwd = cwd
        self.name = name
        self.status = status
        self.waitingFor = waitingFor
        self.statusUpdatedAt = statusUpdatedAt
        self.entrypoint = entrypoint
        self.hostSessionId = hostSessionId
        self.startedAt = startedAt
    }

    private enum CodingKeys: String, CodingKey {
        case pid, sessionId, cwd, name, status, waitingFor, statusUpdatedAt, entrypoint, hostSessionId, startedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pid = try c.decode(Int32.self, forKey: .pid)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        cwd = try c.decode(String.self, forKey: .cwd)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        status = try c.decode(String.self, forKey: .status)
        waitingFor = try c.decodeIfPresent(String.self, forKey: .waitingFor)
        statusUpdatedAt = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .statusUpdatedAt) / 1000)
        entrypoint = try c.decodeIfPresent(String.self, forKey: .entrypoint)
        hostSessionId = try c.decodeIfPresent(String.self, forKey: .hostSessionId)
        startedAt = try c.decodeIfPresent(Double.self, forKey: .startedAt).map { Date(timeIntervalSince1970: $0 / 1000) }
    }
}

/// 데스크탑 앱의 `local_<id>.json` 중 노치가 쓰는 키만.
public struct DesktopSessionMeta: Sendable, Equatable {
    /// `local_…`
    public let hostSessionId: String
    /// 세션 파일의 `sessionId` 와 같다. 세션이 아직 시작되지 않았으면 없다.
    public let cliSessionId: String?
    public let title: String?
    public let permissionMode: String?
    public let model: String?

    public init(hostSessionId: String, cliSessionId: String? = nil, title: String? = nil, permissionMode: String? = nil, model: String? = nil) {
        self.hostSessionId = hostSessionId
        self.cliSessionId = cliSessionId
        self.title = title
        self.permissionMode = permissionMode
        self.model = model
    }
}

/// 안 바뀐 파일은 다시 읽지도 풀지도 않게, 지난번 결과를 파일 도장과 함께 들고 있는다. 2초마다 같은 파일 수십 개를 보는 읽기용.
public final class SessionFileCache {
    fileprivate let sessions = DecodedFiles<SessionFile>()
    fileprivate let desktop = DecodedFiles<SessionFiles.DesktopFile>()

    public init() {}
}

private final class DecodedFiles<Value: Decodable> {
    private var known: [URL: (stamp: GeminiFileStamp, value: Value?)] = [:]

    /// 받은 순서대로, 풀리지 않는 파일은 뺀다. 이번에 안 받은 파일은 잊는다.
    func decode(_ urls: [URL], _ fs: ClaudeFileSystem) -> [Value] {
        var next: [URL: (stamp: GeminiFileStamp, value: Value?)] = [:]
        defer { known = next }
        return urls.compactMap { url in
            // 도장을 먼저 찍는다. 읽는 사이에 바뀌면 다음번 도장이 달라 다시 읽는다.
            guard let stamp = GeminiFileStamp(url) else { return nil }
            if let old = known[url], old.stamp == stamp {
                next[url] = old
                return old.value
            }
            guard let data = try? fs.read(url) else { return nil }
            let value = try? JSONDecoder().decode(Value.self, from: data)
            next[url] = (stamp, value)
            return value
        }
    }
}

public enum SessionFiles {
    /// 살아 있는 데스크탑 세션과 Memory Bank 워커만 읽는다(`isLive`).
    /// `processStart(pid)` 는 그 pid 프로세스가 뜬 시각, 그런 프로세스가 없으면 nil.
    public static func load(dir: URL, fs: ClaudeFileSystem, cache: SessionFileCache = SessionFileCache(), processStart: (Int32) -> Date?) -> [SessionFile] {
        cache.sessions.decode(children(of: dir, fs) { $0.pathExtension == "json" }, fs)
            .filter { ($0.entrypoint == "claude-desktop" || $0.isMemoryBankWorker) && isLive($0, processStart: processStart) }
    }

    /// pid 가 살아 있는지만 아는 호출자용. 살아 있는 pid 는 아주 오래전에 뜬 것으로 친다(재사용 판별 없음).
    public static func load(dir: URL, fs: ClaudeFileSystem, isAlive: (Int32) -> Bool) -> [SessionFile] {
        load(dir: dir, fs: fs, processStart: { isAlive($0) ? .distantPast : nil })
    }

    /// 세션 파일의 pid 가 그 세션을 띄운 프로세스인가. 0·1(커널·launchd)은 아니다. 세션이 죽은 뒤(강제 종료·재부팅)
    /// 다른 프로세스가 그 pid 를 물려받으면 그 프로세스는 세션 `startedAt` 보다 늦게 떴으므로 뺀다(파일은 Claude Code 가 지우지 않는다).
    /// `startedAt` 이 없는 파일은 pid 가 있는지만 본다. 시계 반올림·작은 보정에 `processStartSlack` 만큼 여유를 둔다.
    public static func isLive(_ file: SessionFile, processStart: (Int32) -> Date?) -> Bool {
        guard file.pid > 1, let start = processStart(file.pid) else { return false }
        guard let startedAt = file.startedAt else { return true }
        return start <= startedAt.addingTimeInterval(processStartSlack)
    }

    public static let processStartSlack: TimeInterval = 2

    /// `root/<org>/<acct>/local_*.json`. 그보다 얕거나 깊은 곳, 이름이 다른 파일, 디코드되지 않는 파일은 무시한다.
    /// `only` 를 주면 그 호스트 id(`local_…`, 파일 이름에서 `.json` 을 뗀 것)의 파일만 읽는다. 파일 하나가 수백 KB 라 다 읽지 않으려는 것.
    public static func loadDesktopMeta(root: URL, fs: ClaudeFileSystem, only: Set<String>? = nil, cache: SessionFileCache = SessionFileCache()) -> [DesktopSessionMeta] {
        let files = children(of: root, fs)
            .flatMap { children(of: $0, fs) }
            .flatMap { folder in
                // 폴더에 수백 개가 쌓이므로 이름을 알면 목록을 훑지 않는다. 없는 파일은 읽을 때 빠진다.
                if let only {
                    return only.filter { $0.hasPrefix("local_") && !$0.contains("/") }.sorted()
                        .map { folder.appending(path: "\($0).json", directoryHint: .notDirectory) }
                }
                return children(of: folder, fs) { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
            }
        return cache.desktop.decode(files, fs)
            .map { DesktopSessionMeta(hostSessionId: $0.sessionId, cliSessionId: $0.cliSessionId, title: $0.title, permissionMode: $0.permissionMode, model: $0.model) }
    }

    /// `loadDesktopMeta(only:)` 에 넘길 호스트 id. 호스트 id 가 없거나 빈 세션 파일이 하나라도 있으면 nil(전부 읽는다):
    /// 그 세션은 메타의 `cliSessionId` 나 mod 가 알려 준 호스트 id 로만 제목을 찾을 수 있다.
    public static func desktopHosts(for files: [SessionFile]) -> Set<String>? {
        let sessions = files.filter { !$0.isMemoryBankWorker }
        return sessions.contains { ($0.hostSessionId ?? "").isEmpty } ? nil : Set(sessions.compactMap(\.hostSessionId))
    }

    /// 세션의 대화 기록 `projects/<폴더>/<세션 id>.jsonl`. 폴더 이름은 cwd 의 영문·숫자가 아닌 글자(UTF-16 단위)를 `-` 로 바꾼 것이다(Claude Code 규칙, 실측).
    public static func transcriptURL(projects: URL, cwd: String, sessionId: String) -> URL {
        let folder = String(decoding: cwd.utf16.map { unit -> UInt16 in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return unit
            default: return 0x2D
            }
        }, as: UTF16.self)
        return projects.appending(path: folder, directoryHint: .isDirectory).appending(path: "\(sessionId).jsonl", directoryHint: .notDirectory)
    }

    /// 읽지 못하는 폴더(파일이거나 없음)는 빈 목록. 이름순이라 결과 순서가 고정된다.
    private static func children(of url: URL, _ fs: ClaudeFileSystem, where keeps: (URL) -> Bool = { _ in true }) -> [URL] {
        ((try? fs.contents(of: url)) ?? []).filter(keeps).sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    fileprivate struct DesktopFile: Decodable {
        let sessionId: String
        let cliSessionId: String?
        let title: String?
        let permissionMode: String?
        let model: String?
    }
}
