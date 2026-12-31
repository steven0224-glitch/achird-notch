import Foundation

/// 지금 재생 정보 한 벌. `elapsed` 는 값을 받은 순간의 경과 시간(초)이다.
public struct NowPlaying: Equatable, Sendable {
    public var source: MusicSourceKind
    public var title: String
    public var artist: String
    public var album: String?
    public var isPlaying: Bool
    public var playbackRate: Double
    public var elapsed: Double
    public var duration: Double?
    public var artworkURL: URL?
    public var artworkData: Data?
    public var appBundleID: String?
    public var youtubeVideoID: String?

    public init(source: MusicSourceKind, title: String, artist: String, album: String? = nil, isPlaying: Bool,
                elapsed: Double, duration: Double?, artworkURL: URL? = nil, artworkData: Data? = nil,
                appBundleID: String? = nil, playbackRate: Double = 1, youtubeVideoID: String? = nil) {
        self.source = source
        self.title = title
        self.artist = artist
        self.album = album
        self.isPlaying = isPlaying
        self.playbackRate = playbackRate
        self.elapsed = elapsed
        self.duration = duration
        self.artworkURL = artworkURL
        self.artworkData = artworkData
        self.appBundleID = appBundleID
        self.youtubeVideoID = youtubeVideoID
    }

    /// 같은 곡인지: 제목·아티스트·앨범. 출처(Pear ↔ 시스템 Now Playing)·경과·재생 상태·앨범아트 바이트는 보지 않는다.
    public func isSameTrack(as other: NowPlaying) -> Bool {
        title == other.title && artist == other.artist && album == other.album
    }

    public func playbackPosition(after interval: TimeInterval, stalled: Bool = false) -> Double {
        let advance = isPlaying && !stalled ? max(0, interval) * playbackRate : 0
        return min(max(0, elapsed + advance), duration ?? .infinity)
    }

    var hasPlausibleElapsedTime: Bool {
        // Pear는 곡 길이를 정수 초로 내림하므로 마지막 1초 미만의 차이는 허용한다.
        elapsed.isFinite && elapsed >= 0 && duration.map { elapsed < $0 + 1 } != false
    }

    /// 두 경로의 앨범 표기는 다를 수 있다. 현재 곡과 재생 상태가 일치할 때만 시각을 공유한다.
    func sharesPlaybackClock(with system: NowPlaying) -> Bool {
        guard system.source == .nowPlaying, system.appBundleID == PearClient.bundleID,
              system.hasPlausibleElapsedTime, isPlaying == system.isPlaying,
              !title.isEmpty, title == system.title, artist == system.artist,
              let duration, let otherDuration = system.duration else { return false }
        return abs(duration - otherDuration) < 1
    }

    /// 일반 시스템 출처에는 브라우저 동영상이나 로컬 녹음도 섞인다. 이 경우 사용자가 곡별로 조회한다.
    public var looksUpLyricsAutomatically: Bool {
        source == .pear || [PearClient.bundleID, "com.apple.Music", "com.spotify.client"].contains(appBundleID ?? "")
    }
}

/// 곡 변경 띠를 띄울지: 앞 곡이 있고 지금 재생 중인 다른 곡일 때만. 앱 시작 직후 첫 곡(`previous == nil`)·출처만 바뀐 같은 곡·
/// 일시정지 후 다시 재생은 띄우지 않는다.
public func showsTrackPeek(previous: NowPlaying?, next: NowPlaying?) -> Bool {
    guard let previous, let next, next.isPlaying, !next.title.isEmpty else { return false }
    return !next.isSameTrack(as: previous)
}

/// 곡 변경 띠가 떠 있는 시간(MewNotch 기본 3초, harvest F7).
public enum TrackPeek {
    public static let duration: TimeInterval = 3
}

/// `order` 순서에서 재생 중인 첫 출처, 없으면 지금 보이는 출처(`current`), 그것도 없으면 `order` 순서에서 값이 있는
/// 첫 출처. `order` 에 없는 출처는 무시한다.
public func chooseNowPlaying(pear: NowPlaying?, system: NowPlaying?, order: [MusicSourceKind],
                             current: MusicSourceKind? = nil) -> NowPlaying? {
    let candidates = order.compactMap { kind -> NowPlaying? in
        switch kind {
        case .pear: pear
        case .nowPlaying: system
        }
    }
    // 같은 YouTube Music을 두 경로로 읽을 때는 설정에서 앞선 경로가 재생·일시정지를 모두 담당한다.
    // 곡이 바뀌거나 멈춘 직후에는 시스템 경로가 이전 곡이나 이전 재생 상태를 잠시 보고할 수 있다.
    if pear != nil, system?.appBundleID == PearClient.bundleID { return candidates.first }
    // 멈췄다고 다른 앱의 멈춘 옛 곡으로 넘어가지 않는다.
    return candidates.first(where: \.isPlaying) ?? candidates.first { $0.source == current } ?? candidates.first
}

/// 재생 중이라는데 경과 시간이 3초 넘게 그대로면 멈춤으로 본다.
/// Pear 는 재실행 직후 `isPaused: false` 인데 경과가 0 에 고정될 수 있다(lessons 2026-11-02).
public struct StallDetector: Sendable {
    public static let threshold: TimeInterval = 3

    private var lastElapsed: Double?
    private var unchangedSince: Date?

    public init() {}

    /// true = 멈춤.
    public mutating func add(elapsed: Double, at date: Date, isPlaying: Bool) -> Bool {
        guard isPlaying else {
            lastElapsed = nil
            unchangedSince = nil
            return false
        }
        if elapsed != lastElapsed || unchangedSince == nil {
            lastElapsed = elapsed
            unchangedSince = date
            return false
        }
        return date.timeIntervalSince(unchangedSince ?? date) >= Self.threshold
    }
}

/// 앨범아트를 받아도 되는 주소: https 이고 호스트가 `ytimg.com`·`googleusercontent.com`·`ggpht.com` 이거나 그 하위 도메인.
public func isAllowedArtworkHost(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return false }
    return ["ytimg.com", "googleusercontent.com", "ggpht.com"].contains { host == $0 || host.hasSuffix("." + $0) }
}
