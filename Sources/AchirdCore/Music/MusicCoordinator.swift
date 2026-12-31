import Foundation
import Observation

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/MediaControllers/YouTube Music Controller/YouTubeMusicController.swift
//   (GPL-3.0): 주기적으로 `/song` 을 읽어 상태를 바꾸고, 401 이면 토큰을 버리고 다시 인증하는 흐름, 명령 뒤 곧바로 다시 읽기(150 ms).
//   WebSocket·앱 실행 감시·좋아요는 가져오지 않았다.

/// 설정 화면에 보일 Pear 연결 요약(자세한 문장은 `MusicCoordinator.pearState`).
public enum PearSummary: Equatable, Sendable {
    case connected, needsApproval, off
    case error(Int)

    public var label: String {
        switch self {
        case .connected: String(localized: "연결됨")
        case .needsApproval: String(localized: "승인 필요")
        case .off: String(localized: "꺼짐")
        case .error(let code): String(localized: "응답 오류 (\(String(code)))")
        }
    }
}

/// 음악 출처들을 모아 지금 보일 곡 하나(`current`)를 고른다. 노치가 접혀 있어도 계속 돈다(날개가 최신 값을 읽음).
/// 시스템 Now Playing 출처(`mediaremote-adapter`)는 `system` 으로 받는다. 없으면 Pear 만 쓴다.
@MainActor @Observable
public final class MusicCoordinator {
    public private(set) var current: NowPlaying?
    /// 음악 카드 높이를 정하는 값(곡 있음 · 진행 막대가 보이는 길이 있음). `current` 는 경과 때문에 매초 바뀌므로
    /// 이 둘은 따로 두고 바뀔 때만 써서, 높이 관찰이 매초 다시 돌지 않게 한다.
    public private(set) var hasSong = false
    public private(set) var hasDuration = false
    /// Pear 연결 상태(사용자에게 보일 한국어).
    public private(set) var pearState: String = PearState.idle.label
    /// `pearState` 의 세 갈래 요약(연결됨 / 승인 필요 / 꺼짐).
    public private(set) var pearSummary: PearSummary = PearState.idle.summary
    /// 거절했거나 승인 창에 답이 없어 더 묻지 않는다. `reauthorize()` 로 다시 묻는다.
    public private(set) var pearNeedsReapproval = false
    /// Pear 인증 토큰이 있는가(마지막 폴링 기준). 값은 읽지 않고 있는지만 안다.
    public private(set) var pearHasToken = false
    public private(set) var lastSourceSwitch: Date?
    /// 곡 변경을 본 폴링의 요청 시작 → `current` 반영까지 걸린 시간(ms).
    public private(set) var reflectLatencyMs: Double?
    /// 재생 중인 다른 곡으로 바뀐 시각(`showsTrackPeek`). 곡 변경 띠가 이 시각부터 `TrackPeek.duration` 동안 뜬다.
    public private(set) var trackChangedAt: Date?
    /// 재생 중이라는데 경과가 3초 넘게 그대로(Pear 곡에만 해당).
    public private(set) var isStalled = false
    /// `current.elapsed` 를 받은 시각. 진행 막대가 이 시각부터 보간한다.
    public private(set) var elapsedReceivedAt = Date.distantPast
    private var pausedPosition: Double?
    public private(set) var hasPlaybackPosition = false

    /// 가사와 진행 막대가 공유하는 재생 위치. 화면의 애니메이션 시각은 미디어 시계로 쓰지 않는다.
    public var playbackPosition: Double {
        guard hasPlaybackPosition, let current else { return 0 }
        return pausedPosition ?? current.playbackPosition(after: now().timeIntervalSince(elapsedReceivedAt), stalled: isStalled)
    }
    /// 노치에서 직접 탐색하면 같은 구절 안의 짧은 이동도 화면에서 즉시 따라간다.
    public private(set) var seekGeneration: UInt = 0
    /// Pear 에서 마지막으로 곡 정보를 받은 시각.
    public private(set) var pearUpdatedAt: Date?
    /// 시스템 Now Playing 에서 마지막으로 곡 정보를 받은 시각.
    public private(set) var systemUpdatedAt: Date?
    /// 시스템 Now Playing 을 쓸 수 있는가(어댑터가 첫 유효한 줄을 받았고 포기하지 않은 상태). 개발자 탭용.
    public private(set) var systemSourceAvailable = false
    /// 시스템 Now Playing 상태(사용자에게 보일 한국어).
    public private(set) var systemState: String = SystemState.missing.label

    /// 재인증 시도 사이 최소 간격(초). 승인 창이 연달아 뜨지 않게 한다.
    static let authorizeThrottle: TimeInterval = 30
    /// Pear 가 꺼져 있을 때 다시 읽어 보는 간격(초).
    static let unavailableRetry: TimeInterval = 5
    /// 앨범아트를 못 받은 뒤 같은 주소를 다시 받기까지(초).
    static let artworkRetry: TimeInterval = 30

    enum PearState: Equatable {
        case idle, off, connected, unavailable, authorizing, forbidden, approvalTimedOut, error(Int)

        var label: String {
            switch self {
            case .idle: String(localized: "연결 안 됨")
            case .off: String(localized: "사용 안 함")
            case .connected: String(localized: "연결됨")
            case .unavailable: String(localized: "Pear 가 꺼져 있음")
            case .authorizing: String(localized: "Pear 에서 승인 대기 중")
            case .forbidden: String(localized: "Pear 에서 거절됨")
            case .approvalTimedOut: String(localized: "Pear 승인 응답 없음 — 설정에서 다시 요청")
            case .error(let code): String(localized: "Pear 응답 오류 (\(String(code)))")
            }
        }

        var summary: PearSummary {
            switch self {
            case .connected: .connected
            case .authorizing, .forbidden, .approvalTimedOut: .needsApproval
            case .idle, .off, .unavailable: .off
            case .error(let code): .error(code)
            }
        }

        var logKind: String {
            switch self {
            case .idle: "idle"
            case .off: "off"
            case .connected: "connected"
            case .unavailable: "unavailable"
            case .authorizing: "authorizing"
            case .forbidden: "forbidden"
            case .approvalTimedOut: "approvalTimeout"
            case .error(let code): "error\(code)"
            }
        }
    }

    enum SystemState: Equatable {
        case missing, off, connecting, available, unavailable

        var label: String {
            switch self {
            case .missing: String(localized: "Now Playing 어댑터 없음")
            case .off: String(localized: "Now Playing 사용 안 함")
            case .connecting: String(localized: "Now Playing 연결 중")
            case .available: String(localized: "Now Playing 사용 가능")
            case .unavailable: String(localized: "Now Playing 사용 불가(\(Self.osName), adapter \(NowPlayingAdapterClient.adapterVersion))")
            }
        }

        private static var osName: String {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            return "macOS \(v.majorVersion).\(v.minorVersion)"
        }

        var logKind: String {
            switch self {
            case .missing: "missing"
            case .off: "off"
            case .connecting: "connecting"
            case .available: "available"
            case .unavailable: "unavailable"
            }
        }
    }

    @ObservationIgnored private let client: PearClient
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let artwork: ArtworkCache
    @ObservationIgnored private let eventLog: EventLog?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let system: NowPlayingAdapterClient?
    @ObservationIgnored private var pear: NowPlaying?
    @ObservationIgnored private var systemSong: NowPlaying?
    @ObservationIgnored var systemRunning = false
    @ObservationIgnored var systemGap: Task<Void, Never>?
    static let systemGapGrace: Duration = .milliseconds(700)
    @ObservationIgnored private var systemKind = SystemState.missing
    @ObservationIgnored private var pearStalled = false
    @ObservationIgnored private var state = PearState.idle
    @ObservationIgnored private var stall = StallDetector()
    /// 거절했거나 승인 창에 답이 없었다. 이번 실행에서는 `reauthorize()` 전까지 다시 묻지 않는다.
    @ObservationIgnored private var declined: PearState?
    @ObservationIgnored private var lastAuthorizeAttempt: Date?
    /// 진행 중인 승인 요청(Pear 승인 창, 최대 120초). 한 번에 하나만.
    @ObservationIgnored private var authorization: Task<Void, Never>?
    @ObservationIgnored private var pearGeneration = 0
    @ObservationIgnored private var artworkURL: URL?
    @ObservationIgnored private var artworkBytes: Data?
    @ObservationIgnored private var artworkFailedAt: Date?
    @ObservationIgnored private var lastLoopPoll: Date?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var paused = false

    public init(client: PearClient, settings: SettingsStore, artwork: ArtworkCache, eventLog: EventLog? = nil,
                system: NowPlayingAdapterClient? = nil, now: @escaping () -> Date = { Date() }) {
        self.client = client
        self.settings = settings
        self.artwork = artwork
        self.eventLog = eventLog
        self.system = system
        self.now = now
        if system != nil { systemKind = .off }
        systemState = systemKind.label
    }

    // MARK: 수명

    /// 1초마다 Pear 를 읽고, 시스템 Now Playing 어댑터를 설정에 맞춰 켜고 끈다(어댑터는 스트림이라 폴링하지 않는다).
    /// Pear WebSocket(`/api/v1/ws`) 전환은 하지 않았다(1초 폴링 유지).
    public func start() {
        guard !started else { return }
        started = true
        syncSystemSource()
        if !paused { startLoop() }
    }

    public func stop() {
        started = false
        loop?.cancel()
        loop = nil
        pearGeneration += 1
        authorization?.cancel()
        authorization = nil
        pearCommandTask?.cancel()
        pearCommandTask = nil
        if systemRunning {
            systemRunning = false
            systemGap?.cancel()
            systemGap = nil
            system?.stop()
            setSystemState(.off)
        }
    }

    /// 화면이 꺼지거나 잠긴 동안 Pear HTTP 폴링만 쉰다(시스템 어댑터 스트림은 유지). 깨어나면 즉시 다시 읽는다.
    public func setPaused(_ on: Bool) {
        guard paused != on else { return }
        paused = on
        guard started else { return }
        if on {
            loop?.cancel()
            loop = nil
            pearGeneration += 1 // 끊긴 요청을 Pear 가 꺼진 것으로 읽지 않는다.
        } else {
            lastLoopPoll = nil
            startLoop()
        }
    }

    private func startLoop() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.syncSystemSource()
                // 승인 창을 기다리느라 루프(시스템 출처 켜고 끄기)가 멈추지 않게 한다.
                await self?.pollFromLoop()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// 거절 뒤 사용자가 다시 승인을 요청할 때(설정의 재인증 버튼).
    public func reauthorize() {
        declined = nil
        lastAuthorizeAttempt = nil
        Task { await pollOnce() }
    }

    // MARK: 명령

    /// 지금 출처에 명령을 보낸다. 탐색은 막대가 되돌아가지 않게 먼저 화면에 반영한다.
    public func send(_ c: PearCommand) {
        if case .seek = c, current != nil { seekGeneration &+= 1 }
        switch current?.source {
        case .pear: sendToPear(c)
        case .nowPlaying:
            if case .seek(let seconds) = c, systemSong != nil {
                systemSong?.elapsed = seconds
                publish(requestStarted: nil, explicitSeek: true)
            }
            system?.send(c) // 결과는 스트림으로 돌아온다.
        case nil: break
        }
    }

    @ObservationIgnored private var pearCommandTask: Task<Void, Never>?

    private func sendToPear(_ c: PearCommand) {
        if case .seek(let seconds) = c, pear != nil {
            // 탐색 전에 출발한 폴링 응답이 방금 옮긴 위치를 되돌리지 않게 한다.
            pearGeneration += 1
            pear?.elapsed = seconds
            publish(requestStarted: nil, explicitSeek: true)
        }
        let previous = pearCommandTask
        pearCommandTask = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                try await client.send(c)
            } catch {
                eventLog?.log("music", "command", ["kind": c.logKind, "ok": "no"])
            }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await pollOnce(waitForAuthorization: false)
        }
    }

    // MARK: 폴링

    /// Pear 를 한 번 읽는다. 순서에 Pear 가 없거나 음악 위젯·액티비티가 모두 꺼져 있으면 읽지 않는다.
    public func pollOnce() async { await pollOnce(waitForAuthorization: true) }

    /// 1초 루프의 Pear 읽기. 꺼져 있던 Pear 는 `unavailableRetry` 마다만 읽는다.
    func pollFromLoop() async {
        if state == .unavailable, let last = lastLoopPoll, now().timeIntervalSince(last) < Self.unavailableRetry { return }
        lastLoopPoll = now()
        await pollOnce(waitForAuthorization: false)
    }

    /// `waitForAuthorization == false` 면 승인 요청을 띄우기만 하고 끝나길 기다리지 않는다(1초 루프).
    func pollOnce(waitForAuthorization: Bool) async {
        await poll(waitForAuthorization: waitForAuthorization)
        let has = await client.hasToken
        if has != pearHasToken { pearHasToken = has }
    }

    private func poll(waitForAuthorization: Bool) async {
        pearGeneration += 1
        let generation = pearGeneration
        let s = settings.settings
        guard s.musicSourceOrder.contains(.pear), Self.wantsMusic(s) else {
            authorization?.cancel()
            authorization = nil
            apply(pear: nil, state: .off, requestStarted: nil)
            return
        }
        let started = now()
        do {
            let song = try await client.song()
            // 명령·새 폴링·중단 뒤에 늦게 돌아온 이전 응답은 버린다.
            guard generation == pearGeneration else { return }
            apply(pear: song, state: .connected, requestStarted: started)
        } catch let error as PearError {
            guard generation == pearGeneration else { return }
            switch error {
            case .unauthorized:
                apply(pear: nil, state: state, requestStarted: nil)
                let pending = authorization ?? startAuthorization()
                if waitForAuthorization { await pending.value }
            case .unavailable: apply(pear: nil, state: .unavailable, requestStarted: nil)
            case .forbidden: apply(pear: nil, state: .forbidden, requestStarted: nil)
            case .approvalTimedOut: apply(pear: nil, state: .approvalTimedOut, requestStarted: nil)
            case .badResponse(let code): apply(pear: nil, state: .error(code), requestStarted: nil)
            }
        } catch {
            guard generation == pearGeneration else { return }
            apply(pear: nil, state: .error(0), requestStarted: nil)
        }
    }

    private func startAuthorization() -> Task<Void, Never> {
        let task = Task { [weak self] in
            await self?.authorizeIfAllowed()
            if !Task.isCancelled { self?.authorization = nil }
        }
        authorization = task
        return task
    }

    private func authorizeIfAllowed() async {
        if let declined { return setState(declined) }
        if let last = lastAuthorizeAttempt, now().timeIntervalSince(last) < Self.authorizeThrottle { return }
        lastAuthorizeAttempt = now()
        setState(.authorizing)
        do {
            try await client.authorize()
            guard !Task.isCancelled else { return }
            setState(.connected)
        } catch PearError.forbidden {
            guard !Task.isCancelled else { return }
            declined = .forbidden
            setState(.forbidden)
        } catch PearError.approvalTimedOut {
            guard !Task.isCancelled else { return }
            declined = .approvalTimedOut
            setState(.approvalTimedOut)
        } catch PearError.unavailable {
            guard !Task.isCancelled else { return }
            setState(.unavailable)
        } catch PearError.badResponse(let code) {
            guard !Task.isCancelled else { return }
            setState(.error(code))
        } catch {
            guard !Task.isCancelled else { return }
            setState(.error(0))
        }
    }

    private func setState(_ new: PearState) {
        guard new != state else { return }
        state = new
        pearState = new.label
        pearSummary = new.summary
        pearNeedsReapproval = new == .forbidden || new == .approvalTimedOut
        eventLog?.log("music", "pear", ["state": new.logKind])
    }

    private func apply(pear song: NowPlaying?, state new: PearState, requestStarted: Date?) {
        setState(new)
        let wasPlaying = pear != nil // 읽지 않는 Pear 는 매초 nil 이 온다. 그때마다 곡 사이 유예를 끊지 않는다.
        pear = song
        if song != nil {
            pearUpdatedAt = now()
        } else if wasPlaying, systemGap != nil, systemSong?.appBundleID == PearClient.bundleID {
            // Pear 가 꺼지면서 시스템 미러도 이미 nil 을 보내 유예 중이면 옛 미러로 잠깐 넘어가지 않는다.
            systemGap?.cancel()
            systemGap = nil
            systemSong = nil
        }
        pearStalled = stall.add(elapsed: song?.elapsed ?? 0, at: now(), isPlaying: song?.isPlaying ?? false)
        publish(requestStarted: requestStarted)
    }

    // MARK: 시스템 Now Playing

    /// 곡 정보를 읽을 이유: 음악 위젯, 음악 날개, 곡 변경 띠 중 하나라도 켜져 있다.
    private static func wantsMusic(_ s: AppSettings) -> Bool {
        s.enabledWidgets.contains(.music) || !s.enabledActivities.isDisjoint(with: [.music, .musicPeek])
    }

    /// 순서에 시스템 출처가 있고 음악 위젯·액티비티가 하나라도 켜져 있을 때만 어댑터 프로세스를 돌린다.
    private func syncSystemSource() {
        guard let system else { return }
        let s = settings.settings
        let wanted = s.musicSourceOrder.contains(.nowPlaying) && Self.wantsMusic(s)
        guard wanted != systemRunning else { return }
        systemRunning = wanted
        if wanted {
            setSystemState(.connecting)
            // 어댑터 큐에서 불리므로 메인 큐로 옮긴다(순서 보존).
            system.start(
                onUpdate: { [weak self] song in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(system: song) } }
                },
                onAvailability: { [weak self] ok in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.systemAvailabilityChanged(ok) } }
                })
        } else {
            system.stop()
            setSystemState(.off)
            systemGap?.cancel()
            systemGap = nil
            apply(system: nil)
        }
    }

    /// 스트림에서 온 값. 곡이 바뀌는 순간 "재생 없음"이 수십 ms 끼어들어(2026-12-21 기록 164번) 멈춰 있던 다른 출처의 옛 곡이나
    /// 빈 화면이 번쩍이므로, 비었다는 소식은 잠시 뒤에도 그대로일 때만 받아들인다.
    func receive(system song: NowPlaying?) {
        guard systemRunning else { return } // 꺼진 뒤 늦게 도착한 값은 유예도 걸지 않고 버린다.
        systemGap?.cancel()
        systemGap = nil
        guard song == nil, systemSong != nil else { return apply(system: song) }
        systemGap = Task { [weak self] in
            try? await Task.sleep(for: Self.systemGapGrace)
            guard !Task.isCancelled, let self else { return }
            self.systemGap = nil
            self.apply(system: nil)
        }
    }

    private func apply(system song: NowPlaying?) {
        guard systemRunning || song == nil else { return } // 꺼진 뒤 늦게 온 값은 버린다.
        systemSong = song
        if song != nil { systemUpdatedAt = now() }
        publish(requestStarted: nil)
    }

    private func systemAvailabilityChanged(_ ok: Bool) {
        guard systemRunning else { return }
        setSystemState(ok ? .available : .unavailable)
    }

    private func setSystemState(_ new: SystemState) {
        guard new != systemKind else { return }
        systemKind = new
        systemState = new.label
        systemSourceAvailable = new == .available
        eventLog?.log("music", "system", ["state": new.logKind])
    }

    /// 출처를 다시 고르고, 바뀐 것만 게시한다. 로그에는 출처 종류와 지연만 남긴다(제목·아티스트 없음).
    private func publish(requestStarted: Date?, explicitSeek: Bool = false) {
        let at = now()
        let order = settings.settings.musicSourceOrder
        let systemSong = systemSong.flatMap { MusicApps.allows($0.appBundleID, muted: settings.settings.mutedMusicApps) ? $0 : nil }
        var next = chooseNowPlaying(pear: pear, system: systemSong, order: order, current: current?.source)
        var knowsPosition = next != nil
        var stalled = pearStalled && next?.source == .pear
        if var song = next, song.source == .pear, !song.hasPlausibleElapsedTime {
            // Pear의 progress-bar 값은 일시정지 시 실제 곡 길이를 크게 초과할 수 있다.
            if order.contains(.nowPlaying), let systemSong, let systemUpdatedAt,
               song.sharesPlaybackClock(with: systemSong) {
                song.elapsed = systemSong.playbackPosition(after: at.timeIntervalSince(systemUpdatedAt))
                stalled = false
            } else if hasPlaybackPosition, let previous = current, previous.source == .pear,
                      previous.youtubeVideoID == song.youtubeVideoID, previous.isSameTrack(as: song) {
                song.elapsed = previous.isPlaying == song.isPlaying ? previous.elapsed : playbackPosition
            } else {
                // 아직 확인된 시각이 없는 곡은 제목과 재생 버튼만 먼저 표시한다.
                song.elapsed = 0
                knowsPosition = false
            }
            next = song
        }
        if next?.artworkData == nil, let url = next?.artworkURL, url == artworkURL { next?.artworkData = artworkBytes }
        // 멈춘 곡은 아래에서 걸러지므로 실패한 앨범아트를 다시 받으려면 그 전에 부른다.
        loadArtworkIfNeeded(for: next)
        let hadPosition = hasPlaybackPosition
        let wasStalled = isStalled
        if stalled != wasStalled { isStalled = stalled }
        let previous = current
        guard next != previous || stalled != wasStalled || knowsPosition != hadPosition || explicitSeek else { return }

        if next?.source != previous?.source {
            lastSourceSwitch = at
            eventLog?.log("music", "source", ["to": next?.source.rawValue ?? "none"])
        }
        if let next, previous.map({ !next.isSameTrack(as: $0) }) ?? true {
            let ms = requestStarted.map { at.timeIntervalSince($0) * 1000 }
            reflectLatencyMs = ms
            eventLog?.log("music", "song", ["src": next.source.rawValue, "ms": ms.map { String(Int($0.rounded())) } ?? "-"])
        }
        if showsTrackPeek(previous: previous, next: next) { trackChangedAt = at }
        var anchor = at
        var held: Double?
        if !explicitSeek, hadPosition, knowsPosition, !wasStalled, !stalled, let previous, let next,
           next.isSameTrack(as: previous), next.source == previous.source, next.youtubeVideoID == previous.youtubeVideoID {
            let predicted = pausedPosition ?? previous.playbackPosition(after: at.timeIntervalSince(elapsedReceivedAt))
            if previous.isPlaying, next.isPlaying, next.elapsed == previous.elapsed, next.playbackRate == previous.playbackRate {
                anchor = elapsedReceivedAt
            } else if next.source == .pear, next.elapsed >= previous.elapsed, next.elapsed.rounded(.down) == next.elapsed {
                // Pear의 일시정지·재개 응답은 정수 초다. 같은 초 안에서 가사를 되감지 않는다.
                let lead = predicted - next.elapsed
                if lead > 0, lead < 1 {
                    if !next.isPlaying { held = predicted }
                    else if next.playbackRate > 0 { anchor = at.addingTimeInterval(-lead / next.playbackRate) }
                }
            }
        }
        current = next
        pausedPosition = held
        elapsedReceivedAt = anchor
        if hadPosition != knowsPosition { hasPlaybackPosition = knowsPosition }
        if hasSong != (next != nil) { hasSong = next != nil }
        if hasDuration != (next?.duration != nil) { hasDuration = next?.duration != nil }
    }

    private func loadArtworkIfNeeded(for song: NowPlaying?) {
        guard song?.artworkData == nil, let url = song?.artworkURL else { return }
        let retry = artworkFailedAt.map { now().timeIntervalSince($0) >= Self.artworkRetry } ?? false
        guard url != artworkURL || retry else { return }
        artworkURL = url
        artworkBytes = nil
        artworkFailedAt = nil
        Task { [weak self, artwork] in
            let data = await artwork.image(for: url)
            guard let self, self.artworkURL == url else { return }
            guard let data else {
                self.artworkFailedAt = self.now()
                return
            }
            self.artworkBytes = data
            self.publish(requestStarted: nil)
        }
    }
}

extension PearCommand {
    var logKind: String { path }
}
