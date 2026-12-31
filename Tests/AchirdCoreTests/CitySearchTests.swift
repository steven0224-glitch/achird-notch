import Foundation
import Synchronization
import XCTest
@testable import AchirdCore

private let seoulJSON = Data("""
{"results":[{"id":1,"name":"Seoul","latitude":37.566,"longitude":126.9784,"country":"South Korea","admin1":"Seoul"},
            {"id":2,"name":"Seoul","latitude":38.0,"longitude":-90.0,"country":"United States"}]}
""".utf8)
private let emptyJSON = Data(#"{"generationtime_ms":0.1}"#.utf8)

private final class Calls: Sendable {
    private let urls = Mutex<[URL]>([])
    var all: [URL] { urls.withLock { $0 } }
    func add(_ u: URL) { urls.withLock { $0.append(u) } }
}

final class CitySearchTests: XCTestCase {
    func testDecisionFoundWhenAnyResult() {
        XCTAssertEqual(geocodeDecision(resultCount: 3, language: "ko"), .found)
        XCTAssertEqual(geocodeDecision(resultCount: 1, language: "en"), .found)
    }

    func testDecisionRetriesInEnglishOnceThenGivesHint() {
        XCTAssertEqual(geocodeDecision(resultCount: 0, language: "ko"), .retry(language: "en"))
        XCTAssertEqual(geocodeDecision(resultCount: 0, language: "en"), .noMatch(hint: "영문 도시명으로 검색해 보세요"))
    }

    func testGeocodeURLLanguageParameterDefaultsToKorean() {
        XCTAssertTrue(OpenMeteo.geocodeURL(query: "Seoul").absoluteString.hasSuffix("&language=ko"))
        let en = OpenMeteo.geocodeURL(query: "서울", language: "en")
        XCTAssertTrue(en.absoluteString.hasSuffix("&language=en"))
        XCTAssertTrue(OpenMeteo.isAllowed(en))
    }

    func testDecodeResultsKeepsRegionForDisambiguation() throws {
        let results = try OpenMeteo.decodeGeocodeResults(seoulJSON)
        XCTAssertEqual(results.map(\.region), ["Seoul, South Korea", "United States"])
        XCTAssertEqual(results[0].city, City(name: "Seoul", latitude: 37.566, longitude: 126.9784))
        XCTAssertEqual(try OpenMeteo.decodeGeocodeResults(emptyJSON).count, 0)
    }

    func testSearchStopsAfterFirstHit() async {
        let calls = Calls()
        let outcome = await searchCities("  Seoul ") { url in calls.add(url); return seoulJSON }
        guard case .results(let r) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(calls.all.count, 1)
        XCTAssertTrue(calls.all[0].absoluteString.contains("name=Seoul&"), "앞뒤 공백은 보내지 않는다")
        XCTAssertTrue(calls.all[0].absoluteString.hasSuffix("language=ko"))
    }

    func testSearchRetriesInEnglishWhenKoreanHasNoResults() async {
        let calls = Calls()
        let outcome = await searchCities("Seoul") { url in
            calls.add(url)
            return url.absoluteString.hasSuffix("language=en") ? seoulJSON : emptyJSON
        }
        guard case .results = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(calls.all.map { $0.absoluteString.hasSuffix("language=en") }, [false, true])
    }

    func testSearchShowsHintAfterTwoEmptyAnswers() async {
        let calls = Calls()
        let outcome = await searchCities("서울") { url in calls.add(url); return emptyJSON }
        XCTAssertEqual(outcome, .noMatch(hint: "영문 도시명으로 검색해 보세요"))
        XCTAssertEqual(calls.all.count, 2, "다시 시도는 한 번뿐")
    }

    func testSearchFailsOnNetworkOrDecodeError() async {
        struct Boom: Error {}
        let net = await searchCities("Seoul") { _ in throw Boom() }
        XCTAssertEqual(net, .failed)
        let bad = await searchCities("Seoul") { _ in Data("not json".utf8) }
        XCTAssertEqual(bad, .failed)
    }

    func testNetworkErrorOnRetryAlsoFails() async {
        struct Boom: Error {}
        let outcome = await searchCities("Seoul") { url in
            if url.absoluteString.hasSuffix("language=en") { throw Boom() }
            return emptyJSON
        }
        XCTAssertEqual(outcome, .failed)
    }

    func testSearchNeverCallsForTooShortQuery() async {
        let calls = Calls()
        for q in ["", " ", "a", "  b "] {
            let outcome = await searchCities(q) { url in calls.add(url); return seoulJSON }
            XCTAssertEqual(outcome, .tooShort)
        }
        XCTAssertTrue(calls.all.isEmpty)
    }
}
