import Foundation

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/MediaControllers/NowPlayingController.swift (GPL-3.0):
//   `/usr/bin/perl <mediaremote-adapter.pl> <MediaRemoteAdapter.framework> stream` 를 Process 로 실행하고 stdout 의
//   JSON 줄을 읽어 title·artist·album·duration·elapsedTime·playing·bundleIdentifier·artworkData(base64) 를 상태로 옮기는 구조.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Music/NativeMediaController.swift, NowPlayingAdapterIO.swift (AGPL-3.0):
//   `stream --debounce=100 --micros` 인자, `send <id>`·`seek <마이크로초>` 명령 번호, 줄 단위 프레이밍(줄 길이 상한 16 MB),
//   프로세스가 죽으면 다시 띄우고 계속 죽으면 포기하는 재시작 정책. Sapphire 의 명령 채널 서버·절전 처리는 가져오지 않았다.
//   앱이 쥔 stdin 파이프로 부모가 죽은 것을 알리는 생각은 Sapphire 의 감시용 stdin 파이프에서 왔다(감시자 perl 코드는 새로 썼다).
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/MediaControllers/NowPlayingController.swift (GPL-3.0):
//   `--micros` 를 쓰는 이유(기본 `timestamp` 는 초 단위로 잘려 위치 추정이 그만큼 어긋난다)와 `elapsedTimeMicros` +
//   `timestampEpochMicros` 를 기준점으로 경과를 추정하는 방식.
// 실행하는 어댑터는 ungive/mediaremote-adapter v0.7.7 (BSD-3-Clause). 소스에서 직접 빌드한다(scripts/build-adapter.sh).

/// 시스템 Now Playing(MediaRemote) 을 `mediaremote-adapter` 로 읽고 제어한다.
/// macOS 15.4 부터 앱이 MediaRemote 를 직접 못 쓰므로, `com.apple.*` 번들 ID 를 가진 `/usr/bin/perl` 이 프레임워크를 로드해 대신 읽는다.
public final class NowPlayingAdapterClient: @unchecked Sendable {
    public typealias Log = @Sendable (_ event: String, _ fields: [String: String]) -> Void

    /// 번들한 어댑터 버전(`scripts/build-adapter.sh` 의 TAG 와 같아야 한다).
    public static let adapterVersion = "v0.7.7"
    /// 이만큼 연달아 쓸모없이 끝나면 포기하고 "사용 불가" 로 본다.
    public static let maxConsecutiveFailures = 3
    static let maxLineBytes = 16 * 1024 * 1024
    private static let perl = URL(filePath: "/usr/bin/perl")

    private let script: URL
    private let framework: URL
    private let restartDelay: TimeInterval
    private let silenceTimeout: TimeInterval
    private let log: Log?
    private let queue = DispatchQueue(label: "\(AchirdCore.bundleID).nowplaying-adapter")
    /// `send` 는 프로세스가 끝나길 기다리므로 스트림 큐와 분리한 직렬 큐에서 순서대로 돈다.
    private let commandQueue = DispatchQueue(label: "\(AchirdCore.bundleID).nowplaying-adapter.commands")

    private final class Run {
        let process = Process()
        let pipe = Pipe()
        /// 쓰기 끝은 앱만 쥔다. 앱이 어떻게 끝나든(크래시·SIGKILL 포함) 닫히고, 그러면 감시자가 어댑터를 끝낸다(`parentWatcher`).
        let stdin = Pipe()
        let startedAt = Date()
        var buffer = Data()
        var sawLine = false
    }

    // 아래 프로퍼티는 모두 `queue` 안에서만 만진다.
    private var onUpdate: (@Sendable (NowPlaying?) -> Void)?
    private var onAvailability: (@Sendable (Bool) -> Void)?
    private var started = false
    private var run: Run?
    private var generation = 0
    private var failures = 0
    private var reportedAvailable: Bool?
    private var lastArtwork: (song: NowPlaying, data: Data)?

    /// `silenceTimeout`: 띄운 뒤 이 시간 안에 해석 가능한 줄이 하나도 없으면 실패한 시도로 센다(정상 어댑터는 재생이 없어도
    /// 빈 payload 줄을 바로 내보낸다. 살아 있지만 말이 없는 프로세스가 영영 "연결 중" 에 머물지 않게 한다).
    public init(scriptURL: URL, frameworkURL: URL, restartDelay: TimeInterval = 5, silenceTimeout: TimeInterval = 10,
                log: Log? = nil) {
        script = scriptURL
        framework = frameworkURL
        self.restartDelay = restartDelay
        self.silenceTimeout = silenceTimeout
        self.log = log
    }

    /// 앱 번들 `Contents/Resources` 에 `scripts/install.sh` 가 복사해 둔 어댑터를 가리키는 클라이언트. 없으면 nil.
    public static func bundled(resourceURL: URL? = Bundle.main.resourceURL, log: Log? = nil) -> NowPlayingAdapterClient? {
        guard let dir = resourceURL else { return nil }
        let script = dir.appending(path: "mediaremote-adapter.pl")
        let framework = dir.appending(path: "MediaRemoteAdapter.framework")
        guard FileManager.default.fileExists(atPath: script.path), FileManager.default.fileExists(atPath: framework.path) else { return nil }
        return NowPlayingAdapterClient(scriptURL: script, frameworkURL: framework, log: log)
    }

    // MARK: 수명

    /// 스트림을 시작한다. `onUpdate` 는 재생 정보(nil = 재생 없음)가 바뀔 때, `onAvailability` 는 첫 유효한 줄을 받았을 때(true)와
    /// 포기했을 때(false) 한 번씩 불린다. 둘 다 내부 큐에서 불리므로 받는 쪽이 스레드를 옮겨야 한다.
    public func start(onUpdate: @escaping @Sendable (NowPlaying?) -> Void,
                      onAvailability: @escaping @Sendable (Bool) -> Void = { _ in }) {
        queue.async {
            guard !self.started else { return }
            self.started = true
            self.onUpdate = onUpdate
            self.onAvailability = onAvailability
            self.failures = 0
            self.reportedAvailable = nil
            self.lastArtwork = nil
            self.launch()
        }
    }

    /// 어댑터 프로세스에 SIGTERM 을 보내고 stdin 을 닫은 뒤 돌아온다(끝나길 기다리지는 않는다. 2초 안에 안 끝나면 감시자가 SIGKILL).
    /// 둘 다 부르는 순간 동기로 일어나므로 앱이 종료되는 도중에도 프로세스가 남지 않는다.
    public func stop() {
        queue.sync {
            self.started = false
            self.generation += 1
            if let run = self.run { Self.terminate(run) }
            self.run = nil
            self.onUpdate = nil
            self.onAvailability = nil
        }
    }

    /// 지금 재생 중인 앱에 명령을 보낸다(어댑터를 한 번 실행하고 끝). 결과는 스트림으로 돌아온다.
    public func send(_ c: PearCommand) {
        let arguments = [script.path, framework.path] + Self.arguments(for: c)
        commandQueue.async {
            let process = Process()
            process.executableURL = Self.perl
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch {
                self.log?("adapterCommand", ["kind": c.logKind, "ok": "no"])
                return
            }
            let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
            process.waitUntilExit()
            watchdog.cancel()
            if process.terminationStatus != 0 { self.log?("adapterCommand", ["kind": c.logKind, "ok": "no"]) }
        }
    }

    // MARK: 스트림 프로세스 (queue 안)

    private func launch() {
        guard started else { return }
        generation += 1
        let gen = generation
        let run = Run()
        run.process.executableURL = Self.perl
        run.process.arguments = Self.streamArguments(script: script, framework: framework)
        run.process.standardInput = run.stdin
        run.process.standardOutput = run.pipe
        run.process.standardError = FileHandle.nullDevice
        run.pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            // 읽는 동안 `handle` 을 이 클로저가 붙들고 있고, 파이프 파일은 명시적으로 닫지 않는다(`terminate` 참고).
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            guard let self else { return }
            self.queue.async { self.consume(data, generation: gen) }
        }
        run.process.terminationHandler = { [weak self] process in
            guard let self else { return }
            let status = process.terminationStatus
            self.queue.async { self.exited(status: status, generation: gen) }
        }
        do {
            try run.process.run()
            self.run = run
            queue.asyncAfter(deadline: .now() + silenceTimeout) { self.silenceExpired(generation: gen) }
        } catch {
            Self.terminate(run)
            log?("adapterExit", ["status": "launchFailed"])
            scheduleRestartOrGiveUp(healthy: false, generation: gen)
        }
    }

    private func consume(_ data: Data, generation gen: Int) {
        guard started, gen == generation, let run else { return }
        run.buffer.append(data)
        while let newline = run.buffer.firstIndex(of: 0x0A) {
            let lineData = run.buffer[run.buffer.startIndex..<newline]
            run.buffer.removeSubrange(run.buffer.startIndex...newline)
            if let line = String(data: lineData, encoding: .utf8) { handle(line, run: run) }
        }
        if run.buffer.count > Self.maxLineBytes { run.buffer.removeAll() }
    }

    private func handle(_ line: String, run: Run) {
        guard var song = Self.decodeLine(line) else { return }
        run.sawLine = true
        setAvailable(true)
        if let current = song {
            // 앨범아트는 곡이 같아도 잠깐 비어 올 수 있다. 같은 곡이면 직전 것을 쓴다.
            if let data = current.artworkData {
                lastArtwork = (current, data)
            } else if let last = lastArtwork, last.song.isSameTrack(as: current) {
                song?.artworkData = last.data
            }
        } else {
            lastArtwork = nil
        }
        onUpdate?(song)
    }

    private func silenceExpired(generation gen: Int) {
        guard started, gen == generation, let run, !run.sawLine else { return }
        self.run = nil
        Self.terminate(run)
        log?("adapterExit", ["status": "silent", "healthy": "no"])
        scheduleRestartOrGiveUp(healthy: false, generation: gen)
    }

    private func exited(status: Int32, generation gen: Int) {
        guard started, gen == generation, let run else { return }
        self.run = nil
        Self.terminate(run)
        // 죽은 스트림의 마지막 곡이 화면에 남지 않게 한다.
        lastArtwork = nil
        onUpdate?(nil)
        let healthy = run.sawLine && Date().timeIntervalSince(run.startedAt) >= restartDelay
        log?("adapterExit", ["status": String(status), "healthy": healthy ? "yes" : "no"])
        scheduleRestartOrGiveUp(healthy: healthy, generation: gen)
    }

    private func scheduleRestartOrGiveUp(healthy: Bool, generation gen: Int) {
        failures = healthy ? 0 : failures + 1
        if failures >= Self.maxConsecutiveFailures {
            setAvailable(false)
            return
        }
        queue.asyncAfter(deadline: .now() + restartDelay) {
            guard self.started, gen == self.generation else { return }
            self.launch()
        }
    }

    private func setAvailable(_ ok: Bool) {
        guard reportedAvailable != ok else { return }
        reportedAvailable = ok
        onAvailability?(ok)
    }

    /// 파이프 읽기 끝은 일부러 `close()` 하지 않는다: 다른 스레드의 읽기 핸들러가 `availableData` 를 부르는 중이면 닫힌 fd 에서
    /// Objective-C 예외가 나는데 Swift 로는 못 잡는다. 핸들러만 떼고 `Run` 이 풀리면 `Pipe` 가 닫는다(핸들러가 도는 동안은
    /// 핸들러가 `handle` 을 붙들고 있어 닫히지 않는다).
    /// stdin 쓰기 끝도 닫는다: 어댑터가 이미 끝났으면 감시자도 그걸 보고 끝나고, 아직 돌면 감시자가 SIGTERM → 2초 뒤 SIGKILL 한다
    /// (아래 asyncAfter 는 앱이 바로 끝나면 돌지 못하므로 감시자가 그 몫을 한다).
    private static func terminate(_ run: Run) {
        run.pipe.fileHandleForReading.readabilityHandler = nil
        let process = run.process
        defer { try? run.stdin.fileHandleForWriting.close() }
        guard process.isRunning else { return }
        process.terminate()
        // SIGTERM 을 무시하면 2초 뒤 강제로 끝낸다.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    // MARK: 부모 감시

    /// 어댑터의 stream 모드는 SIGINT·SIGTERM 만 처리하고 부모가 죽은 것을 알아채지 못한다(stdin 을 읽지 않는다). 그래서 앱이
    /// SIGTERM 처리 없이 끝나면(크래시·SIGKILL) launchd 밑의 고아로 남았다. 벤더링한 어댑터는 고치지 않고 같은 `/usr/bin/perl` 로
    /// 작은 감시자를 먼저 돌린다: fork 한 자식이 stdin(앱이 쥔 파이프)을 EOF 까지 읽고, EOF 가 오면 부모가 아직 그 어댑터일 때만
    /// SIGTERM, 2초 안에 안 끝나면 SIGKILL 한다(실행 루프가 돌기 전에 온 SIGTERM 은 어댑터가 놓친다). 부모 쪽은 stdin 을
    /// /dev/null 로 바꾸고 원래 인자로 exec 하므로 pid·실행 파일(`com.apple.perl`)·stdout 은 그대로다. fork 가 실패하면 감시자 없이 실행한다.
    static let parentWatcher = """
        my $p = $$;
        my $w = fork;
        if (defined $w && $w == 0) {
            close STDOUT; close STDERR;
            1 while sysread(STDIN, my $b, 512);
            exit 0 if getppid() != $p;
            kill 'TERM', $p;
            for (1 .. 20) { select(undef, undef, undef, 0.1); exit 0 if getppid() != $p; }
            kill 'KILL', $p;
            exit 0;
        }
        open(STDIN, '<', '/dev/null');
        exec { '/usr/bin/perl' } '/usr/bin/perl', @ARGV or exit 127;
        """

    /// 스트림 프로세스의 `/usr/bin/perl` 인자. `--` 뒤가 어댑터 원래 인자다.
    /// --no-diff: 줄마다 전체 상태를 준다(diff 병합 상태가 필요 없다). --micros: 시간을 마이크로초 정수로 받는다.
    static func streamArguments(script: URL, framework: URL) -> [String] {
        ["-e", parentWatcher, "--", script.path, framework.path, "stream", "--no-diff", "--debounce=100", "--micros"]
    }

    // MARK: 해석

    /// 어댑터 명령 인자. `send` 번호: 0 재생 · 1 일시정지 · 2 토글 · 4 다음 · 5 이전. `seek` 는 마이크로초.
    static func arguments(for c: PearCommand) -> [String] {
        switch c {
        case .play: ["send", "0"]
        case .pause: ["send", "1"]
        case .togglePlay: ["send", "2"]
        case .next: ["send", "4"]
        case .previous: ["send", "5"]
        case .seek(let seconds): ["seek", String(Int((max(0, seconds) * 1_000_000).rounded()))]
        }
    }

    /// `stream --no-diff --micros` 한 줄을 해석한다. `.none` = 해석 불가, `.some(nil)` = 재생 없음.
    /// `elapsed` 는 `now` 시점 값이다: 어댑터가 주는 경과는 타임스탬프 시점 값이라 재생 중이면 흐른 시간(× 재생 속도)을 더한다.
    public static func decodeLine(_ line: String, now: Date = Date()) -> NowPlaying?? {
        guard let data = line.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              root["type"] as? String == "data",
              root["diff"] as? Bool != true,
              let payload = root["payload"] as? [String: Any] else { return .none }
        // 제목이 없으면 보여 줄 게 없다(어댑터는 제목 없는 미디어를 내보내지 않는다).
        guard let title = payload["title"] as? String, !title.isEmpty else { return .some(nil) }

        func number(_ key: String) -> Double? { (payload[key] as? NSNumber)?.doubleValue }
        let isPlaying = (payload["playing"] as? Bool) ?? ((number("playbackRate") ?? 0) > 0)
        let playbackRate = number("playbackRate") ?? 1
        let duration = number("durationMicros").map { $0 / 1_000_000 }.flatMap { $0 > 0 ? $0 : nil }
        var elapsed = (number("elapsedTimeMicros") ?? 0) / 1_000_000
        if isPlaying, let stamp = number("timestampEpochMicros") {
            elapsed += playbackRate * max(0, now.timeIntervalSince1970 - stamp / 1_000_000)
        }
        elapsed = max(0, duration.map { min(elapsed, $0) } ?? elapsed)
        let artwork = (payload["artworkData"] as? String).flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }

        return .some(NowPlaying(
            source: .nowPlaying, title: title, artist: payload["artist"] as? String ?? "",
            album: payload["album"] as? String, isPlaying: isPlaying, elapsed: elapsed, duration: duration,
            artworkData: artwork?.isEmpty == false ? artwork : nil,
            appBundleID: (payload["parentApplicationBundleIdentifier"] as? String) ?? (payload["bundleIdentifier"] as? String),
            playbackRate: playbackRate))
    }
}
