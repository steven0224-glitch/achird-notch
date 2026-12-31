import Foundation
import XCTest
@testable import AchirdCore

private final class MetadataProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "www.youtube.com")
        XCTAssertEqual(url.path, "/oembed")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.map(\.name).sorted(), ["format", "hl", "url"])
        XCTAssertEqual(items.first { $0.name == "hl" }?.value, "en")
        XCTAssertEqual(items.first { $0.name == "format" }?.value, "json")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Accept-Language")?.hasPrefix("en") == true)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let watch = items.first { $0.name == "url" }?.value
        var item = ["type": "video", "provider_name": "YouTube", "title": "  Young Love ", "author_name": "The Black Skirts - Topic"]
        var status = 200
        switch watch {
        case "https://www.youtube.com/watch?v=PGvvGmOW4bw": break
        case "https://www.youtube.com/watch?v=nontopic123": item["author_name"] = "My Topic - Official"
        case "https://www.youtube.com/watch?v=badlabel123": item["title"] = "  "
        case "https://www.youtube.com/watch?v=missing0123": status = 404
        case "https://www.youtube.com/watch?v=offline0123": status = 503
        default: XCTFail("유효하지 않은 동영상 ID로 외부 조회함")
        }
        let data = try! JSONEncoder().encode(item)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class YouTubeTrackMetadataTests: XCTestCase {
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MetadataProtocol.self]
        return URLSession(configuration: config)
    }

    func testSameVideoGetsEnglishNamesAndOnlyRecognizedTopicSuffixIsTrimmed() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        let names = try await YouTubeTrackMetadata.englishNames(for: "PGvvGmOW4bw", session: session)
        XCTAssertEqual(names?.title, "Young Love")
        XCTAssertEqual(names?.artist, "The Black Skirts")
        let other = try await YouTubeTrackMetadata.englishNames(for: "nontopic123", session: session)
        XCTAssertEqual(other?.artist, "My Topic - Official")
    }

    func testInvalidIDsEmptyMetadataAndUnembeddableVideosHaveNoAlternateNames() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        for id in ["", "PGvvGmOW4bw&url=x", "abcdefghij/", "https://example.net", "한글bcdefghij", "badlabel123", "missing0123"] {
            let names = try await YouTubeTrackMetadata.englishNames(for: id, session: session)
            XCTAssertNil(names, id)
        }
    }

    func testTemporaryServiceErrorIsRetryable() async {
        let session = session()
        defer { session.invalidateAndCancel() }
        do {
            _ = try await YouTubeTrackMetadata.englishNames(for: "offline0123", session: session)
            XCTFail("일시 오류가 미등록으로 저장되지 않아야 한다")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .badServerResponse)
        }
    }
}
