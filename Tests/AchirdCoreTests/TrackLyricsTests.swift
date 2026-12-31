import Foundation
import Synchronization
import XCTest
@testable import AchirdCore

final class TrackLyricsTests: XCTestCase {
    private func song(title: String = "둘 + 셋", artist: String = "Achird", album: String? = "저녁", duration: Double? = 180) -> NowPlaying {
        NowPlaying(source: .pear, title: title, artist: artist, album: album, isPlaying: true, elapsed: 7, duration: duration)
    }

    private func record(title: String = "둘 + 셋", artist: String = "Achird", album: String = "저녁", duration: Int = 180,
                        synced: String? = "[00:02.35]첫 번째 줄", plain: String? = "첫 번째 줄", instrumental: Bool = false) -> [String: Any] {
        ["trackName": title, "artistName": artist, "albumName": album, "duration": duration,
         "syncedLyrics": synced as Any, "plainLyrics": plain as Any, "instrumental": instrumental]
    }

    private struct Reply: Sendable {
        let status: Int
        let data: Data
        let retry: String?
        init(_ status: Int, _ body: Any = [], retry: String? = nil) throws {
            self.status = status
            self.data = try JSONSerialization.data(withJSONObject: body)
            self.retry = retry
        }
    }

    private final class Stub: Sendable {
        let calls = Mutex<[URLRequest]>([])
        private let replies: Mutex<[Reply]>
        init(_ replies: [Reply]) { self.replies = Mutex(replies) }
        func fetch(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
            calls.withLock { $0.append(req) }
            let response = replies.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            let reply = try XCTUnwrap(response)
            let url = try XCTUnwrap(req.url)
            let headers = reply.retry.map { ["Retry-After": $0] }
            return (reply.data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: headers)))
        }
    }

    func testTrackKeyIgnoresPlayerAndPositionRejectsEmptyMetadataAndInvalidLength() {
        var other = song()
        other.source = .nowPlaying
        other.isPlaying = false
        other.elapsed = 99
        XCTAssertEqual(LyricsTrack(song: other), LyricsTrack(song: song()))
        XCTAssertEqual(LyricsTrack(song: song(duration: 180.2)), LyricsTrack(song: song()))
        XCTAssertNil(LyricsTrack(song: song(artist: "  ")))
        XCTAssertNil(LyricsTrack(song: song(title: "\n")))
        XCTAssertEqual(LyricsTrack(song: song(artist: "Achird - Topic"))?.artist, "Achird")
        other.artist = "Achird - Topic"
        XCTAssertEqual(LyricsTrack(song: other)?.artist, "Achird - Topic")
        XCTAssertNil(LyricsTrack(song: song(duration: 3601)))
        XCTAssertNil(LyricsTrack(song: song(album: "  ", duration: .nan))?.album)
        XCTAssertNil(LyricsTrack(song: song(duration: nil))?.duration)
    }

    func testLRCOffsetsFractionsMetadataRepeatedTagsBreaksAndWordTimestamps() {
        let input = "\u{FEFF}[ar:테스트]\r\n[00:12.02][0:16.125]<00:12.02>같은 <00:12.8>말\r\n[00:03.5]첫 줄\r\n[00:09] \r\n[00:99.4]무시\r\n[offset:+250]"
        let lines = LRC.parse(input)
        XCTAssertEqual(lines, [LyricLine(time: 3.25, text: "첫 줄"), LyricLine(time: 8.75, text: ""),
                               LyricLine(time: 11.77, text: "같은 말"), LyricLine(time: 15.875, text: "같은 말")])
        XCTAssertNil(currentLyricIndex(in: lines, at: 0))
        XCTAssertEqual(currentLyricIndex(in: lines, at: 8.75), 1)
        XCTAssertEqual(currentLyricIndex(in: lines, at: 15.88), 3)
        XCTAssertEqual(currentLyricIndex(in: lines, at: 3.25), 0)
        XCTAssertNil(currentLyricIndex(in: lines, at: .nan))
        XCTAssertNil(currentLyricIndex(in: [], at: 2))
        XCTAssertEqual(LRC.parse("[00:00.25]반주\n[offset:-500]").first?.time, 0.75)
        XCTAssertTrue(LRC.parse("[00:00]\n[ti:없음]").isEmpty)
    }

    func testExactRequestEncodesMetadataAndReturnsCachedSyncedLyricsWhenPaused() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song()))
        let stub = try Stub([Reply(200, record())])
        let client = LyricsClient(fetch: stub.fetch)
        let first = try await client.lyrics(for: track)
        let second = try await client.lyrics(for: track)
        XCTAssertEqual(first, .synced([LyricLine(time: 2.35, text: "첫 번째 줄")]))
        XCTAssertEqual(first, second)
        let requests = stub.calls.withLock { $0 }
        XCTAssertEqual(requests.count, 1)
        let req = try XCTUnwrap(requests.first)
        let url = try XCTUnwrap(req.url)
        XCTAssertEqual(url.host(), "lrclib.net")
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.path(), "/api/get")
        XCTAssertTrue(url.absoluteString.contains("%2B"))
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }),
                       ["track_name": "둘 + 셋", "artist_name": "Achird", "album_name": "저녁", "duration": "180"])
        XCTAssertTrue(req.value(forHTTPHeaderField: "User-Agent")?.contains("Achird Notch") == true)
    }

    func testLyricsRequestCarriesNoAccountName() async throws {
        let stub = try Stub([Reply(200, record())])
        _ = try await LyricsClient(fetch: stub.fetch).lyrics(for: XCTUnwrap(LyricsTrack(song: song())))
        let agent = try XCTUnwrap(stub.calls.withLock { $0 }.first?.value(forHTTPHeaderField: "User-Agent"))
        XCTAssertNotNil(agent.wholeMatch(of: /Achird Notch v[0-9.]+/), agent)
    }

    func testFallbackSearchRejectsWrongTakesAndPrefersClosestDuration() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song()))
        let candidates = [record(artist: "다른 이"), record(album: "다른 판"), record(duration: 184),
                          record(title: "둘 + 셋 (Live)"), record(duration: 182), record(artist: "ACHIRD", duration: 179,
                                                                                      synced: nil, plain: "첫 줄\n다음 줄")]
        let stub = try Stub([Reply(404), Reply(200, candidates)])
        let client = LyricsClient(fetch: stub.fetch)
        let result = try await client.lyrics(for: track)
        XCTAssertEqual(result, .plain("첫 줄\n다음 줄"))
        XCTAssertEqual(stub.calls.withLock { $0.compactMap { $0.url?.path() } }, ["/api/get", "/api/search"])
        XCTAssertFalse(stub.calls.withLock { $0.last?.url?.query()?.contains("album_name") == true })
    }

    func testMissingSignatureNeverChoosesDifferentPerformancesFromFirstSearchHit() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song(album: nil, duration: nil)))
        let stub = try Stub([Reply(200, record()), Reply(200, [record(), record(album: "콘서트", duration: 250, synced: "[00:50]다른 버전")])])
        let client = LyricsClient(fetch: stub.fetch)
        let result = try await client.lyrics(for: track)
        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(stub.calls.withLock { $0.compactMap { $0.url?.path() } }, ["/api/get", "/api/search"])
    }

    func testMissingAlbumDoesNotPreventExactLookupAndCompilationFallbackNeedsAgreement() async throws {
        let withoutAlbum = try XCTUnwrap(LyricsTrack(song: song(album: nil)))
        let signature = try XCTUnwrap(LyricsTrack(song: song()))
        let exact = try Stub([Reply(200, record())])
        let compilationOnly = try Stub([Reply(404), Reply(200, [record(album: "합본", duration: 182)])])
        let ambiguous = try Stub([Reply(404), Reply(200, [record(album: "싱글"),
                                                         record(album: "합본", duration: 181, synced: "[00:15]다른 버전")])])
        let result = try await LyricsClient(fetch: exact.fetch).lyrics(for: withoutAlbum)
        let compilation = try await LyricsClient(fetch: compilationOnly.fetch).lyrics(for: signature)
        let rejected = try await LyricsClient(fetch: ambiguous.fetch).lyrics(for: signature)
        XCTAssertEqual(result, .synced([LyricLine(time: 2.35, text: "첫 번째 줄")]))
        XCTAssertEqual(exact.calls.withLock { $0.compactMap { $0.url?.path() } }, ["/api/get"])
        XCTAssertEqual(compilation, result)
        XCTAssertEqual(rejected, .unavailable)
    }

    func testLocalizedPearTrackRetriesTheSameRecordingAndCachesByVideoID() async throws {
        let id = "PGvvGmOW4bw"
        let album = "Don't You Worry Baby (I'm Only Swimming)"
        var media = song(title: "젊은 우리 사랑", artist: "검정치마", album: album, duration: 232)
        media.youtubeVideoID = id
        let track = try XCTUnwrap(LyricsTrack(song: media))
        let metadataRequests = Mutex<[String]>([])
        let catalog = try Stub([Reply(404), Reply(200, []),
                                Reply(200, record(title: "Young Love", artist: "The Black Skirts", album: album, duration: 232))])
        let client = LyricsClient(englishNames: { video in
            metadataRequests.withLock { $0.append(video) }
            return ("Young Love", "The Black Skirts")
        }, fetch: catalog.fetch)
        let first = try await client.lyrics(for: track)
        let again = try await client.lyrics(for: track)
        XCTAssertEqual(first, .synced([LyricLine(time: 2.35, text: "첫 번째 줄")]))
        XCTAssertEqual(again, first)
        XCTAssertEqual(metadataRequests.withLock { $0 }, [id])
        XCTAssertEqual(catalog.calls.withLock { $0.count }, 3)
        let request = try XCTUnwrap(catalog.calls.withLock { $0.last?.url })
        let items = URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(items.contains(URLQueryItem(name: "duration", value: "232")))
        XCTAssertTrue(items.contains(URLQueryItem(name: "album_name", value: album)))
        media.youtubeVideoID = "different_1"
        XCTAssertNotEqual(track, LyricsTrack(song: media))
        media.source = .nowPlaying
        XCTAssertNil(LyricsTrack(song: media)?.youtubeVideoID)
    }

    func testEnglishNamesDoNotRepeatSameLookupOrOverrideAnExistingResult() async throws {
        var media = song()
        media.youtubeVideoID = "abcdEFGH123"
        let track = try XCTUnwrap(LyricsTrack(song: media))
        let existing = try Stub([Reply(200, record())])
        let hit = LyricsClient(englishNames: { _ in XCTFail("기존 가사를 찾으면 영상 조회 생략"); return nil }, fetch: existing.fetch)
        _ = try await hit.lyrics(for: track)
        let empty = try Stub([Reply(404), Reply(200, [])])
        let missing = LyricsClient(englishNames: { _ in (track.title, track.artist.uppercased()) }, fetch: empty.fetch)
        let lyrics = try await missing.lyrics(for: track)
        XCTAssertEqual(lyrics, .unavailable)
        XCTAssertEqual(empty.calls.withLock { $0.count }, 2)
    }

    func testUnusableTimeTagsFallBackToPlainAndInstrumentalIsExplicit() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song(album: nil)))
        let plain = try Stub([Reply(200, record(synced: "[00:00]\n[ti:metadata]", plain: "단어\n다음 줄"))])
        let instrumental = try Stub([Reply(200, record(instrumental: true))])
        let readPlain = try await LyricsClient(fetch: plain.fetch).lyrics(for: track)
        let readInstrumental = try await LyricsClient(fetch: instrumental.fetch).lyrics(for: track)
        XCTAssertEqual(readPlain, .plain("단어\n다음 줄"))
        XCTAssertEqual(readInstrumental, .instrumental)
    }

    private let romanization = "[00:06]Oneul geu maeumeul\n[00:14]Neoneun geureoke"

    func testVisibleLyricsPreserveOriginalLinesAndRejectPronunciationOnly() {
        let korean = "첫 줄\n둘째 줄"
        XCTAssertEqual(TrackLyrics.visibleOriginal("  " + korean + "\n", needsHangul: true), .plain(korean))
        XCTAssertEqual(TrackLyrics.visibleOriginal("Open the window\nHear the rain", needsHangul: false),
                       .plain("Open the window\nHear the rain"))
        XCTAssertNil(TrackLyrics.visibleOriginal("Oneul geu maeumeul\nNeoneun geureoke", needsHangul: false))
        XCTAssertNil(TrackLyrics.visibleOriginal("English edition", needsHangul: true))
        XCTAssertNil(TrackLyrics.visibleOriginal(" ", needsHangul: false))
    }

    func testMissingYouTubeRecordingUsesOriginalMetadataAfterLocalizedAndEnglishMisses() async throws {
        var media = song(title: "가깝고도 먼", artist: "나상현씨밴드", album: "2021", duration: 178)
        media.youtubeVideoID = "wZdlTF2JYMc"
        let track = try XCTUnwrap(LyricsTrack(song: media))
        let stub = try Stub([Reply(404), Reply(200, []), Reply(404), Reply(200, [])])
        let native: TrackLyrics = .synced([LyricLine(time: 95, text: "검증용 구절")])
        let client = LyricsClient(englishNames: { _ in ("Close Yet Far", "Sanghyun Nah") },
                                  koreanOriginal: { key in XCTAssertEqual(key, track); return native }, fetch: stub.fetch)
        let result = try await client.lyrics(for: track)
        XCTAssertEqual(result, native)
        XCTAssertEqual(stub.calls.withLock { $0.count }, 4)
    }

    func testPlainKoreanUpgradesToTimedOriginalAndSurvivesSecondServiceFailure() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song()))
        let plain = record(synced: nil, plain: "원문 첫 줄\n다음 줄")
        let stub = try Stub([Reply(200, plain), Reply(200, plain)])
        let native: TrackLyrics = .synced([LyricLine(time: 2, text: "원문 첫 줄"), LyricLine(time: 6, text: "다음 줄")])
        let upgraded = try await LyricsClient(koreanOriginal: { _ in native }, fetch: stub.fetch).lyrics(for: track)
        XCTAssertEqual(upgraded, native)
        let fallback = try await LyricsClient(koreanOriginal: { _ in throw URLError(.timedOut) },
                                              fetch: stub.fetch).lyrics(for: track)
        XCTAssertEqual(fallback, .plain("원문 첫 줄\n다음 줄"))
    }

    func testRomanizedRecordingUsesNativeCuesAndPreservesEnglishPassage() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song(title: "Darling", artist: "도경수", album: "Darling", duration: 248)))
        let guide = record(title: "Darling", artist: "도경수", album: "Darling", duration: 248,
                           synced: romanization, plain: nil)
        let stub = try Stub([Reply(200, guide), Reply(200, [guide])])
        let original: TrackLyrics = .synced([LyricLine(time: 6.2, text: "가상의 한글 구절"), LyricLine(time: 14.5, text: "An original English line")])
        let calls = Mutex<[LyricsTrack]>([])
        let client = LyricsClient(koreanOriginal: { key in calls.withLock { $0.append(key) }; return original }, fetch: stub.fetch)
        let loaded = try await client.lyrics(for: track)
        let cached = try await client.lyrics(for: track)
        XCTAssertEqual(loaded, original)
        XCTAssertEqual(cached, original)
        XCTAssertEqual(calls.withLock { $0 }, [track])
    }

    func testNativeRecordingInSearchWinsOverExactRomanization() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song()))
        let guide = record(synced: romanization, plain: nil)
        let original = record(synced: "[00:05]테스트 문구", plain: nil)
        let stub = try Stub([Reply(200, guide), Reply(200, [guide, original])])
        let client = LyricsClient(koreanOriginal: { _ in XCTFail("같은 판본의 한글 원문을 이미 찾았다"); return nil }, fetch: stub.fetch)
        let result = try await client.lyrics(for: track)
        XCTAssertEqual(result, .synced([LyricLine(time: 5, text: "테스트 문구")]))
    }

    func testNativePlainHasPriorityWhenRomanizedTimingsAreIncompatible() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song()))
        let stub = try Stub([Reply(200, record(synced: romanization, plain: "한글 세 줄\n새 시각이 필요한 원문\n마지막"))])
        let result = try await LyricsClient(fetch: stub.fetch).lyrics(for: track)
        XCTAssertEqual(result, .plain("한글 세 줄\n새 시각이 필요한 원문\n마지막"))
    }

    func testRomanizedOnlyResponseIsNotShownAsOriginal() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song()))
        let stub = try Stub([Reply(200, record(synced: romanization, plain: nil)), Reply(200, [])])
        let result = try await LyricsClient(fetch: stub.fetch).lyrics(for: track)
        XCTAssertEqual(result, .koreanOriginalUnavailable)
    }

    func testEnglishVersionByKoreanArtistDoesNotTriggerKoreanLookup() async throws {
        let title = "Darling (English Ver.)"
        let track = try XCTUnwrap(LyricsTrack(song: song(title: title, artist: "도경수")))
        let words = "Meet me where the morning light begins"
        let stub = try Stub([Reply(200, record(title: title, artist: "도경수", synced: "[00:38]" + words, plain: nil))])
        let client = LyricsClient(koreanOriginal: { _ in XCTFail("영어 가사를 한글로 바꾸면 안 된다"); return nil }, fetch: stub.fetch)
        let result = try await client.lyrics(for: track)
        XCTAssertEqual(result, .synced([LyricLine(time: 38, text: words)]))
    }

    func testNegativeCacheExpiresAndTransientFailureCanRetry() async throws {
        let clock = Mutex(Date(timeIntervalSinceReferenceDate: 1000))
        let track = try XCTUnwrap(LyricsTrack(song: song(album: nil)))
        let stub = try Stub([Reply(404), Reply(200, []), Reply(500), Reply(200, record())])
        let client = LyricsClient(now: { clock.withLock { $0 } }, fetch: stub.fetch)
        for _ in 0..<2 {
            let result = try await client.lyrics(for: track)
            XCTAssertEqual(result, .unavailable)
        }
        XCTAssertEqual(stub.calls.withLock { $0.count }, 2)
        clock.withLock { $0.addTimeInterval(301) }
        do { _ = try await client.lyrics(for: track); XCTFail("500 응답") } catch is URLError { }
        let next = try await client.lyrics(for: track)
        XCTAssertEqual(next, .synced([LyricLine(time: 2.35, text: "첫 번째 줄")]))
        XCTAssertEqual(stub.calls.withLock { $0.count }, 4)
    }

    func testRateLimitIsSharedAcrossTracksAndExpires() async throws {
        let clock = Mutex(Date(timeIntervalSinceReferenceDate: 2000))
        let track = try XCTUnwrap(LyricsTrack(song: song()))
        let other = try XCTUnwrap(LyricsTrack(song: song(title: "다음 곡")))
        let stub = try Stub([Reply(429, [], retry: "30"), Reply(200, record(title: "다음 곡"))])
        let client = LyricsClient(now: { clock.withLock { $0 } }, fetch: stub.fetch)
        for key in [track, other] {
            do { _ = try await client.lyrics(for: key); XCTFail("재시도 대기") } catch is URLError { }
        }
        XCTAssertEqual(stub.calls.withLock { $0.count }, 1)
        clock.withLock { $0.addTimeInterval(32) }
        _ = try await client.lyrics(for: other)
        XCTAssertEqual(stub.calls.withLock { $0.count }, 2)
    }

    func testCancelledRequestCannotPopulateCacheEvenIfTransportCompletes() async throws {
        let track = try XCTUnwrap(LyricsTrack(song: song()))
        let (started, signalStart) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let stub = try Stub([Reply(200, record(synced: "[00:00]이전 응답")), Reply(200, record())])
        let client = LyricsClient { request in
            let response = try await stub.fetch(request)
            if stub.calls.withLock({ $0.count }) == 1 {
                signalStart.yield(())
                for await _ in gate { break }
            }
            return response
        }
        let pending = Task { try await client.lyrics(for: track) }
        for await _ in started { break }
        pending.cancel()
        release.finish()
        do { _ = try await pending.value; XCTFail("취소한 응답") } catch is CancellationError { }
        let next = try await client.lyrics(for: track)
        XCTAssertEqual(next, .synced([LyricLine(time: 2.35, text: "첫 번째 줄")]))
        XCTAssertEqual(stub.calls.withLock { $0.count }, 2)
    }
}
