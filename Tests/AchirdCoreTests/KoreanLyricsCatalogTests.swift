import Foundation
import XCTest
@testable import AchirdCore

private final class NativeCatalogProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "music.163.com")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        func value(_ key: String) -> String? { items.first { $0.name == key }?.value }
        let body: [String: Any]
        switch url.path {
        case "/api/search/get":
            XCTAssertEqual(Set(items.map(\.name)), ["s", "type", "limit", "offset"])
            let title = value("s")!.components(separatedBy: " ").last!
            func song(_ id: Int, _ name: String, _ album: String = "연습", _ duration: Int = 248000,
                      _ artists: [String] = ["가수 (Singer)"]) -> [String: Any] {
                ["id": id, "name": name, "album": ["name": album], "duration": duration,
                 "artists": artists.map { ["name": $0, "alias": []] }]
            }
            var tracks = [song(98, title + " (English Ver.)"), song(99, title + " (Live)"),
                          song(100, title, "다른 앨범"), song(101, title, "연습", 255000),
                          song(102, title, "연습", 248000, ["가수 (Singer)", "다른 사람"])]
            switch title {
            case "sample": tracks.append(song(1, title))
            case "plain": tracks.append(song(2, title))
            case "roman": tracks.append(song(3, title))
            case "ambiguous": tracks += [song(4, title), song(5, title)]
            case "retry":
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!,
                                    cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
                return
            default: break
            }
            body = ["code": 200, "result": ["songs": tracks]]
        case "/api/song/lyric":
            XCTAssertEqual(Set(items.map(\.name)), ["id", "lv"])
            let original: String
            switch value("id") {
            case "1": original = "[00:00.00] 作词 : 시험용\n[00:01] 作曲：Test\n[00:37.796]한글로 쓴 테스트\n[00:44.00]Second line"
            case "2": original = "테스트 첫째\r\n\r\n둘째"
            case "3": original = "[00:00] 작사: 한글 이름\n[00:03]Romanized"
            default: XCTFail("약한 일치로 가사를 조회함"); original = ""
            }
            body = ["code": 200, "lrc": ["lyric": original], "tlyric": ["lyric": "[00:03]번역 필드"],
                    "romalrc": ["lyric": "[00:03]romanization"]]
        default:
            XCTFail("예상 밖의 API"); body = [:]
        }
        let data = try! JSONSerialization.data(withJSONObject: body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class KoreanLyricsCatalogTests: XCTestCase {
    private func read(_ title: String, artist: String = "가수") async throws -> TrackLyrics? {
        let track = try XCTUnwrap(LyricsTrack(song: NowPlaying(source: .pear, title: title, artist: artist, album: "연습",
                                                               isPlaying: true, elapsed: 38, duration: 248)))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NativeCatalogProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return try await KoreanLyricsCatalog.original(for: track, session: session)
    }

    func testMatchedRecordingUsesKoreanOriginalTimestampsAndSkipsCredits() async throws {
        let expected = TrackLyrics.synced([LyricLine(time: 37.796, text: "한글로 쓴 테스트"), LyricLine(time: 44, text: "Second line")])
        let localized = try await read("sample")
        let publicAlias = try await read("sample", artist: "Singer")
        XCTAssertEqual(localized, expected)
        XCTAssertEqual(publicAlias, expected)
    }

    func testRejectsOtherVersionsAmbiguousIDsAndPartialArtistName() async throws {
        let otherVersions = try await read("missing")
        let ambiguous = try await read("ambiguous")
        let partial = try await read("sample", artist: "Sing")
        XCTAssertNil(otherVersions)
        XCTAssertNil(ambiguous)
        XCTAssertNil(partial)
    }

    func testPlainKeepsLineBreaksAndTranslationCannotSupplyMissingHangul() async throws {
        let plain = try await read("plain")
        let romanized = try await read("roman")
        XCTAssertEqual(plain, .plain("테스트 첫째\n\n둘째"))
        XCTAssertNil(romanized)
    }

    func testTransientServiceFailureRemainsRetryable() async {
        do { _ = try await read("retry"); XCTFail("503을 빈 결과로 저장하면 안 됩니다") }
        catch { XCTAssertEqual((error as? URLError)?.code, .badServerResponse) }
    }
}
