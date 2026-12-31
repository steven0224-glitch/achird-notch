import Foundation

/// 시스템 Now Playing 으로 읽는 재생 앱. 번들 ID 는 Homebrew cask 정의에서 확인했다(2026-12-31).
/// Pear(YouTube Music)는 따로 연결하므로 여기 없다.
public struct MusicApp: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// 음악 앱이면 가사를 스스로 찾는다. 영상·팟캐스트는 찾지 않는다.
    public let isMusic: Bool
}

public enum MusicApps {
    /// 브라우저와 목록에 없는 앱.
    public static let other = "other"

    public static let known: [MusicApp] = [
        ("com.apple.Music", "Apple Music"), ("com.spotify.client", "Spotify"), ("com.tidal.desktop", "TIDAL"),
        ("com.amazon.music", "Amazon Music"), ("com.deezer.deezer-desktop", "Deezer"), ("com.qobuz.desktop", "Qobuz"),
        ("com.netease.163music", "NetEase Cloud Music"), ("com.tencent.QQMusicMac", "QQ Music"), ("tv.plex.plexamp", "Plexamp"),
        ("com.roon.Roon", "Roon"), ("com.swinsian.Swinsian", "Swinsian"), ("com.coppertino.Vox", "VOX"), ("com.foobar2000.mac", "foobar2000"),
    ].map { MusicApp(id: $0.0, name: $0.1, isMusic: true) } + [
        ("com.apple.podcasts", "Podcasts"), ("com.colliderli.iina", "IINA"), ("org.videolan.vlc", "VLC"), ("com.apple.QuickTimePlayerX", "QuickTime Player"),
    ].map { MusicApp(id: $0.0, name: $0.1, isMusic: false) }

    static let musicIDs = Set(known.filter(\.isMusic).map(\.id))
    private static let ids = Set(known.map(\.id))

    /// Pear 가 시스템에도 알리는 곡은 Pear 출처의 거울이라 끄지 않는다.
    static func allows(_ bundleID: String?, muted: Set<String>) -> Bool {
        guard bundleID != PearClient.bundleID else { return true }
        return !muted.contains(bundleID.flatMap { ids.contains($0) ? $0 : nil } ?? other)
    }
}
