import Foundation
import Synchronization
import XCTest
@testable import AchirdCore

private func np(_ source: MusicSourceKind, playing: Bool, title: String = "t") -> NowPlaying {
    NowPlaying(source: source, title: title, artist: "a", album: nil, isPlaying: playing, elapsed: 0,
               duration: 100, artworkURL: nil, artworkData: nil, appBundleID: nil)
}

final class MusicTests: XCTestCase {
    func testPrefersPlayingSourceInOrder() {
        let picked = chooseNowPlaying(pear: np(.pear, playing: false), system: np(.nowPlaying, playing: true),
                                      order: [.pear, .nowPlaying])
        XCTAssertEqual(picked?.source, .nowPlaying)
    }

    func testBothPausedTakesFirstInOrder() {
        let pear = np(.pear, playing: false), system = np(.nowPlaying, playing: false)
        XCTAssertEqual(chooseNowPlaying(pear: pear, system: system, order: [.pear, .nowPlaying])?.source, .pear)
        XCTAssertEqual(chooseNowPlaying(pear: pear, system: system, order: [.nowPlaying, .pear])?.source, .nowPlaying)
        XCTAssertNil(chooseNowPlaying(pear: nil, system: nil, order: [.pear, .nowPlaying]))
    }

    func testPausedVisibleSourceStaysUntilAnotherPlays() {
        let pear = np(.pear, playing: false), system = np(.nowPlaying, playing: false)
        let order: [MusicSourceKind] = [.pear, .nowPlaying]
        XCTAssertEqual(chooseNowPlaying(pear: pear, system: system, order: order, current: .nowPlaying)?.source,
                       .nowPlaying)
        XCTAssertEqual(chooseNowPlaying(pear: nil, system: system, order: order, current: .pear)?.source, .nowPlaying)
        XCTAssertEqual(chooseNowPlaying(pear: np(.pear, playing: true), system: system, order: order,
                                        current: .nowPlaying)?.source, .pear)
    }

    func testOrderExcludesSource() {
        let picked = chooseNowPlaying(pear: np(.pear, playing: true), system: nil, order: [.nowPlaying])
        XCTAssertNil(picked)
        let paused = chooseNowPlaying(pear: np(.pear, playing: true), system: np(.nowPlaying, playing: false),
                                      order: [.nowPlaying])
        XCTAssertEqual(paused?.source, .nowPlaying)
    }

    func testPausingPearIgnoresItsStaleSystemMirrorAndResumesAtTheSamePosition() {
        var direct = NowPlaying(source: .pear, title: "제목", artist: "가수", album: "앨범", isPlaying: false,
                                elapsed: 82, duration: 180, appBundleID: PearClient.bundleID)
        var mirror = NowPlaying(source: .nowPlaying, title: "Localized title", artist: "Artist", isPlaying: true,
                                elapsed: 180, duration: 180, appBundleID: PearClient.bundleID)
        let order: [MusicSourceKind] = [.pear, .nowPlaying]
        XCTAssertEqual(chooseNowPlaying(pear: direct, system: mirror, order: order), direct)
        direct.isPlaying = true
        mirror.isPlaying = false
        XCTAssertEqual(chooseNowPlaying(pear: direct, system: mirror, order: order), direct)
        XCTAssertEqual(chooseNowPlaying(pear: direct, system: mirror, order: [.nowPlaying, .pear]), mirror)
        XCTAssertEqual(chooseNowPlaying(pear: direct, system: mirror, order: [.nowPlaying]), mirror)
        XCTAssertEqual(chooseNowPlaying(pear: nil, system: mirror, order: order), mirror)
    }

    func testAnotherPlayingAppCanTakeOverEvenWithIdenticalSongMetadata() {
        var direct = np(.pear, playing: false)
        direct.appBundleID = PearClient.bundleID
        var spotify = np(.nowPlaying, playing: true)
        spotify.appBundleID = "com.spotify.client"
        XCTAssertEqual(chooseNowPlaying(pear: direct, system: spotify, order: [.pear, .nowPlaying]), spotify)
    }

    /// 출처만 바뀐 같은 곡(Pear ↔ 시스템 Now Playing)은 같은 곡이다.
    func testSameTrackIgnoresSource() {
        XCTAssertTrue(np(.pear, playing: true).isSameTrack(as: np(.nowPlaying, playing: false)))
        XCTAssertFalse(np(.pear, playing: true, title: "x").isSameTrack(as: np(.pear, playing: true, title: "y")))
    }

    /// 곡 변경 띠: 재생 중인 다른 곡으로 바뀔 때만. 첫 로드·출처만 바뀜·일시정지 후 재생·멈춘 새 곡·곡 사라짐은 띄우지 않는다.
    func testTrackPeekOnlyForAnotherPlayingSong() {
        let a = np(.pear, playing: true, title: "a"), b = np(.pear, playing: true, title: "b")
        XCTAssertTrue(showsTrackPeek(previous: a, next: b))
        XCTAssertFalse(showsTrackPeek(previous: nil, next: b))
        XCTAssertFalse(showsTrackPeek(previous: a, next: nil))
        XCTAssertFalse(showsTrackPeek(previous: a, next: np(.nowPlaying, playing: true, title: "a")))
        XCTAssertFalse(showsTrackPeek(previous: np(.pear, playing: false, title: "a"), next: a))
        XCTAssertFalse(showsTrackPeek(previous: a, next: np(.pear, playing: false, title: "b")))
        XCTAssertFalse(showsTrackPeek(previous: a, next: np(.pear, playing: true, title: "")))
        // 일시정지 중 다른 곡으로 넘기고 재생해도 다른 곡이다.
        XCTAssertTrue(showsTrackPeek(previous: np(.pear, playing: false, title: "a"), next: b))
    }

    func testStallDetected() {
        var detector = StallDetector()
        let t0 = Date(timeIntervalSince1970: 1000)
        var stalled = false
        for s in 0...4 { stalled = detector.add(elapsed: 12.0, at: t0.addingTimeInterval(Double(s)), isPlaying: true) }
        XCTAssertTrue(stalled)
        // 일시정지는 멈춤이 아니다.
        XCTAssertFalse(detector.add(elapsed: 12.0, at: t0.addingTimeInterval(5), isPlaying: false))
    }

    func testNoStallWhenAdvancing() {
        var detector = StallDetector()
        let t0 = Date(timeIntervalSince1970: 1000)
        for s in 0...6 {
            XCTAssertFalse(detector.add(elapsed: 12.0 + Double(s), at: t0.addingTimeInterval(Double(s)), isPlaying: true))
        }
        // 2초만 고정이면 아직 멈춤이 아니다.
        XCTAssertFalse(detector.add(elapsed: 18.0, at: t0.addingTimeInterval(8), isPlaying: true))
    }

    func testArtworkHostAllowlist() throws {
        func allowed(_ s: String) throws -> Bool { isAllowedArtworkHost(try XCTUnwrap(URL(string: s))) }
        XCTAssertTrue(try allowed("https://i.ytimg.com/vi/x/hq.jpg"))
        XCTAssertTrue(try allowed("https://lh3.googleusercontent.com/a"))
        XCTAssertTrue(try allowed("https://yt3.ggpht.com/a"))
        XCTAssertTrue(try allowed("https://ytimg.com/a"))
        XCTAssertFalse(try allowed("http://i.ytimg.com/x"))
        XCTAssertFalse(try allowed("https://evil-ytimg.com/x"))
        XCTAssertFalse(try allowed("https://ytimg.com.evil.com/x"))
        XCTAssertFalse(try allowed("https://example.com"))
    }

    func testAutomaticLyricsForMusicAppsAndManualLookupForOtherPlayers() {
        var song = NowPlaying(source: .pear, title: "Fixture", artist: "Artist", isPlaying: true, elapsed: 0, duration: 120)
        XCTAssertTrue(song.looksUpLyricsAutomatically)
        song.source = .nowPlaying
        for id in ["com.apple.Music", "com.spotify.client", PearClient.bundleID] {
            song.appBundleID = id
            XCTAssertTrue(song.looksUpLyricsAutomatically)
        }
        for id in [nil, "com.apple.Safari", "com.apple.QuickTimePlayerX", "com.apple.podcasts"] {
            song.appBundleID = id
            XCTAssertFalse(song.looksUpLyricsAutomatically)
        }
    }

    func testArtworkCacheFetchesAllowedOnceAndSkipsOthers() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "achird-artwork-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let fetched = Mutex<[URL]>([])
        let cache = ArtworkCache(directory: dir) { url in
            fetched.withLock { $0.append(url) }
            return Data([1, 2, 3])
        }
        let good = try XCTUnwrap(URL(string: "https://i.ytimg.com/vi/x/hq.jpg"))
        let first = await cache.image(for: good)
        let second = await cache.image(for: good)
        XCTAssertEqual(first, Data([1, 2, 3]))
        XCTAssertEqual(second, Data([1, 2, 3]))
        XCTAssertEqual(fetched.withLock { $0 }, [good])
        // 파일 이름은 URL 의 SHA256(16진 64자).
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.count, 1)
        XCTAssertEqual(names.first?.count, 64)

        let bad = await cache.image(for: try XCTUnwrap(URL(string: "https://example.com/a.jpg")))
        XCTAssertNil(bad)
        XCTAssertEqual(fetched.withLock { $0.count }, 1)
    }

    // MARK: 앨범아트 평균색

    private func assertColor(_ c: TintColor?, _ r: Double, _ g: Double, _ b: Double,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let c else { return XCTFail("nil", file: file, line: line) }
        XCTAssertEqual(c.red, r, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(c.green, g, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(c.blue, b, accuracy: 0.01, file: file, line: line)
    }

    func testAverageOfOpaquePixels() {
        // 빨강 한 칸 + 파랑 한 칸 → 반반.
        let rgba: [UInt8] = [255, 0, 0, 255, 0, 0, 255, 255]
        assertColor(ArtworkTint.average(rgba: rgba), 0.5, 0, 0.5)
    }

    func testAverageIgnoresTransparentPixels() {
        // 투명 칸(미리 곱한 0)은 평균을 검게 끌어내리지 않는다. 반투명 칸은 알파만큼 센다.
        let rgba: [UInt8] = [200, 100, 0, 255, 0, 0, 0, 0, 100, 50, 0, 128]
        assertColor(ArtworkTint.average(rgba: rgba), (200 + 100) / (255 + 128.0), (100 + 50) / (255 + 128.0), 0)
        XCTAssertNil(ArtworkTint.average(rgba: [0, 0, 0, 0]))
        XCTAssertNil(ArtworkTint.average(rgba: []))
        XCTAssertNil(ArtworkTint.average(rgba: [1, 2, 3]))
    }

    func testAverageOfImageDownsamples() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0.6, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let image = try XCTUnwrap(ctx.makeImage())
        assertColor(ArtworkTint.average(of: image), 0, 0.6, 0.4)
    }

    func testAccentLiftsDarkAndReplacesNearBlack() {
        // 거의 검정 → 회색 0.5.
        assertColor(ArtworkTint.accent(TintColor(red: 0.02, green: 0.01, blue: 0.029)), 0.5, 0.5, 0.5)
        // 한 채널이라도 0.03 이상이면 검정이 아니다: 가장 밝은 채널이 0.5 가 되게 끌어올리고 채널 차이는 둔다(색상 유지).
        assertColor(ArtworkTint.accent(TintColor(red: 0.2, green: 0.1, blue: 0.0)), 0.5, 0.4, 0.3)
        // 이미 밝으면 그대로.
        assertColor(ArtworkTint.accent(TintColor(red: 0.9, green: 0.2, blue: 0.1)), 0.9, 0.2, 0.1)
    }

    func testEnsuringLuminanceOnlyRaises() {
        let bright = TintColor(red: 0.9, green: 0.9, blue: 0.9)
        XCTAssertEqual(ArtworkTint.ensuringLuminance(bright, atLeast: 0.6), bright)
        let mid = ArtworkTint.ensuringLuminance(TintColor(red: 0.5, green: 0.25, blue: 0.1), atLeast: 0.6)
        XCTAssertEqual(mid.luminance, 0.6, accuracy: 0.001)
        XCTAssertGreaterThan(mid.red, mid.green)  // 색상 순서 유지
    }

    func testEnsuringLuminanceReachesTargetForSaturatedColors() {
        // 순수 파랑은 곱해도 휘도가 0.07 에 머문다. 흰색을 섞어 목표에 닿게 한다(검은 노치 위에서 읽히도록).
        let blue = ArtworkTint.ensuringLuminance(TintColor(red: 0, green: 0, blue: 1), atLeast: 0.6)
        XCTAssertEqual(blue.luminance, 0.6, accuracy: 0.001)
        XCTAssertGreaterThan(blue.blue, blue.red)
        let black = ArtworkTint.ensuringLuminance(TintColor(red: 0, green: 0, blue: 0), atLeast: 0.8)
        XCTAssertEqual(black.luminance, 0.8, accuracy: 0.001)
    }

    func testCardTextColorsReadableForEveryAverage() {
        // 어떤 평균색이 와도 아티스트·시간 글자는 0.6, 진행 막대는 0.8 이상 밝다.
        let samples = stride(from: 0.0, through: 1.0, by: 0.25)
        for r in samples { for g in samples { for b in samples {
            let accent = ArtworkTint.accent(TintColor(red: r, green: g, blue: b))
            XCTAssertGreaterThanOrEqual(accent.brightness, 0.5 - 1e-9)
            let text = ArtworkTint.ensuringLuminance(accent, atLeast: ArtworkTint.textLuminance)
            let bar = ArtworkTint.ensuringLuminance(accent, atLeast: ArtworkTint.barLuminance)
            XCTAssertGreaterThanOrEqual(text.luminance, ArtworkTint.textLuminance - 1e-6)
            XCTAssertGreaterThanOrEqual(bar.luminance, ArtworkTint.barLuminance - 1e-6)
            for c in [text.red, text.green, text.blue, bar.red, bar.green, bar.blue] { XCTAssertTrue((0...1).contains(c)) }
        } } }
    }
}
