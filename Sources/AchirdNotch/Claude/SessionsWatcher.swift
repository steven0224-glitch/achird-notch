import AchirdCore
import CoreServices
import Darwin
import Foundation

/// `~/.claude/sessions` 가 바뀌면(FSEvents, 지연 0.3초) `onChange` 를 부른다. FSEvents 를 놓쳐도 2초마다 한 번 더 부른다.
/// 대화 기록 꼬리(도구·작업 목록·토큰)는 세션 파일이 안 바뀌어도 자라므로 폴링이 그 갱신도 맡는다.
@MainActor
final class SessionsWatcher {
    private let directory: URL
    private let hasSessions: @MainActor () -> Bool
    private let onChange: @MainActor () -> Void
    private var stream: FSEventStreamRef?
    private var poll: Task<Void, Never>?
    private var started = false
    private var paused = false

    init(directory: URL, hasSessions: @escaping @MainActor () -> Bool = { true }, onChange: @escaping @MainActor () -> Void) {
        self.directory = directory
        self.hasSessions = hasSessions
        self.onChange = onChange
    }

    func start() {
        guard !started else { return }
        started = true
        onChange()
        startStream()
        if !paused { startPoll() }
    }

    func stop() {
        started = false
        poll?.cancel()
        poll = nil
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// 화면이 꺼지거나 잠긴 동안 주기 폴링만 멈춘다(FSEvents 와 HTTP 훅은 유지). 깨어나면 즉시 한 번 읽는다.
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
                // 세션이 없고 FSEvents 가 살아 있으면 새 파일은 0.3초 안에 잡히므로 폴링 주기를 늘린다.
                let interval = (self?.stream != nil && self?.hasSessions() == false) ? Self.idlePollSeconds : Self.pollSeconds
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval / 5))
                guard !Task.isCancelled else { return }
                self?.onChange()
            }
        }
    }

    /// 폴더가 없으면 스트림이 안 서거나 아무것도 안 보낸다. 그때는 폴링만으로 돈다.
    /// shortcut: 콜백은 self 를 붙잡지 않는다(앱 수명 동안 살고 종료 때 `stop`), 감시자를 자주 만들고 버리게 되면 retain 콜백을 단다.
    private func startStream() {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            MainActor.assumeIsolated { Unmanaged<SessionsWatcher>.fromOpaque(info).takeUnretainedValue().onChange() }
        }
        guard let s = FSEventStreamCreate(nil, callback, &context, [directory.path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), Self.latency,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    private static let latency: CFTimeInterval = 0.3
    private static let pollSeconds: Double = 2
    private static let idlePollSeconds: Double = 10
}

/// 실제 디스크에서 세션 파일·데스크탑 메타·대화 기록 꼬리를 읽는다(`ClaudeCenter` 의 `fileSource`·`transcriptTail`).
/// 주기 갱신(`loadSnapshotAsync`)은 백그라운드 액터에서 수행해 메인 스레드 I/O 블로킹을 피한다.
@MainActor
final class ClaudeDiskReader {
    private let fs = RealClaudeFileSystem()
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private let worker = DiskWorker()
    private var inFlight = false
    private var needsReload = false

    var sessionsDirectory: URL { home.appending(path: ".claude/sessions", directoryHint: .isDirectory) }
    nonisolated private var projectsDirectory: URL { home.appending(path: ".claude/projects", directoryHint: .isDirectory) }
    nonisolated private var desktopMetaRoot: URL {
        URL.applicationSupportDirectory.appending(path: "Claude/claude-code-sessions", directoryHint: .isDirectory)
    }

    func load() -> (files: [SessionFile], meta: [DesktopSessionMeta]) {
        let files = SessionFiles.load(dir: sessionsDirectory, fs: fs, processStart: Self.processStart)
        let hosts = SessionFiles.desktopHosts(for: files)
        let meta = SessionFiles.loadDesktopMeta(root: desktopMetaRoot, fs: fs, only: hosts)
        return (files, meta)
    }

    /// 백그라운드에서 세션·메타·변경된 대화 꼬리를 읽어 `apply` 로 전달한다. 겹치는 요청은 한 번으로 합친다.
    func refreshAsync(apply: @escaping @MainActor ([SessionFile], [DesktopSessionMeta], [String: TranscriptSnapshot]) -> Void) {
        if inFlight { needsReload = true; return }
        inFlight = true
        let sessionsDir = sessionsDirectory
        let projectsDir = projectsDirectory
        let metaRoot = desktopMetaRoot
        let worker = worker
        Task { [weak self] in
            let snap = await worker.readSnapshot(sessionsDir: sessionsDir, projectsDir: projectsDir, metaRoot: metaRoot)
            guard let self else { return }
            apply(snap.files, snap.meta, snap.tails)
            self.inFlight = false
            if self.needsReload {
                self.needsReload = false
                self.refreshAsync(apply: apply)
            }
        }
    }

    nonisolated func conversationTail(_ file: SessionFile) throws -> Data {
        guard !file.sessionId.isEmpty, !file.sessionId.contains("/"), !file.sessionId.contains("\0") else { return Data() }
        return try fs.readTail(SessionFiles.transcriptURL(projects: projectsDirectory, cwd: file.cwd, sessionId: file.sessionId))
    }

    /// 대화 기록이 지난번 뒤로 바뀌었을 때만 꼬리를 읽는다. 그대로면 nil(센터는 아는 값을 둔다).
    func tail(_ file: SessionFile) -> TranscriptSnapshot? {
        let url = SessionFiles.transcriptURL(projects: projectsDirectory, cwd: file.cwd, sessionId: file.sessionId)
        guard let data = try? fs.readTail(url) else { return nil }
        return TranscriptTail.snapshot(from: data)
    }

    private actor DiskWorker {
        private let fs = RealClaudeFileSystem()
        private var meta: [DesktopSessionMeta] = []
        private var metaHosts: Set<String>? = []
        private var metaReadAt = Date.distantPast
        private var tailStamps: [String: Date] = [:]
        private let cache = SessionFileCache()
        private var readers: [String: TranscriptReader] = [:]

        func readSnapshot(sessionsDir: URL, projectsDir: URL, metaRoot: URL) -> (files: [SessionFile], meta: [DesktopSessionMeta], tails: [String: TranscriptSnapshot]) {
            let files = SessionFiles.load(dir: sessionsDir, fs: fs, cache: cache, processStart: ClaudeDiskReader.processStart)
            let hosts = SessionFiles.desktopHosts(for: files)
            // shortcut: 데스크탑 제목은 세션이 바뀌거나 10초가 지나야 다시 본다(도는 세션의 local_*.json 은 수백 KB 가 계속 바뀐다), 제목 바뀜이 늦다고 하면 줄인다.
            if hosts != metaHosts || Date().timeIntervalSince(metaReadAt) > ClaudeDiskReader.metaRefreshSeconds {
                meta = SessionFiles.loadDesktopMeta(root: metaRoot, fs: fs, only: hosts, cache: cache)
                metaHosts = hosts
                metaReadAt = Date()
            }
            let liveIDs = Set(files.map(\.sessionId))
            if !tailStamps.isEmpty {
                tailStamps = tailStamps.filter { liveIDs.contains($0.key) }
                readers = readers.filter { liveIDs.contains($0.key) }
            }
            var tails: [String: TranscriptSnapshot] = [:]
            for file in files where !file.isMemoryBankWorker {
                let url = SessionFiles.transcriptURL(projects: projectsDir, cwd: file.cwd, sessionId: file.sessionId)
                guard let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      stamp != tailStamps[file.sessionId],
                      let data = try? fs.readTail(url) else { continue }
                tailStamps[file.sessionId] = stamp
                tails[file.sessionId] = readers[file.sessionId, default: TranscriptReader()].snapshot(from: data)
            }
            return (files, meta, tails)
        }
    }

    /// pid 프로세스가 뜬 시각. 그런 프로세스가 없으면 nil. sysctl 은 다른 사용자의 프로세스도 읽는다(kill 의 EPERM 과 같은 범위).
    nonisolated private static func processStart(_ pid: Int32) -> Date? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_usec) / 1_000_000)
    }

    nonisolated private static let metaRefreshSeconds: TimeInterval = 10
}
