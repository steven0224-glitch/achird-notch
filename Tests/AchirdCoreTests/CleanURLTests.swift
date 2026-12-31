import XCTest
@testable import AchirdCore

final class CleanURLTests: XCTestCase {
    private func clean(_ s: String) -> String { CleanURL.clean(URL(string: s)!).absoluteString }

    func testStripsUTM() {
        XCTAssertEqual(clean("https://a.com/p?utm_source=x&id=3"), "https://a.com/p?id=3")
        XCTAssertEqual(clean("https://a.com/p?utm_source=x&utm_medium=y&utm_campaign=z&utm_term=t&utm_content=c&utm_id=1"),
                       "https://a.com/p", "남는 쿼리가 없으면 ? 도 지운다")
    }

    func testStripsFbclidKeepsFragment() {
        XCTAssertEqual(clean("https://a.com/p?fbclid=abc&q=1#sec"), "https://a.com/p?q=1#sec")
        XCTAssertEqual(clean("https://a.com/p?gclid=1#sec"), "https://a.com/p#sec")
    }

    func testStripsOtherTrackers() {
        for name in ["dclid", "msclkid", "mc_eid", "mc_cid", "igshid", "yclid", "_hsenc", "_hsmi", "ref_src"] {
            XCTAssertEqual(clean("https://a.com/?\(name)=1&k=v"), "https://a.com/?k=v", name)
        }
    }

    func testSiOnlyOnYouTube() {
        XCTAssertEqual(clean("https://youtu.be/abc?si=Q"), "https://youtu.be/abc")
        XCTAssertEqual(clean("https://www.youtube.com/watch?v=abc&si=Q"), "https://www.youtube.com/watch?v=abc")
        XCTAssertEqual(clean("https://music.youtube.com/watch?v=abc&si=Q"), "https://music.youtube.com/watch?v=abc")
        XCTAssertEqual(clean("https://open.spotify.com/track/1?si=Q"), "https://open.spotify.com/track/1")
        XCTAssertEqual(clean("https://example.com/?si=Q"), "https://example.com/?si=Q")
        XCTAssertEqual(clean("https://notyoutube.com/?si=Q"), "https://notyoutube.com/?si=Q")
    }

    func testNoQueryUnchanged() {
        XCTAssertEqual(clean("https://a.com/p"), "https://a.com/p")
        XCTAssertEqual(clean("https://a.com/p?id=3&x=%26y+z"), "https://a.com/p?id=3&x=%26y+z", "다른 매개변수는 바이트 그대로")
    }

    func testCleanIfURLReturnsNilWhenUnchanged() {
        XCTAssertNil(CleanURL.cleanIfURL("https://a.com/p?id=3"))
        XCTAssertEqual(CleanURL.cleanIfURL("  https://a.com/p?utm_source=x&id=3\n"), "https://a.com/p?id=3")
    }

    func testNonURLStringNil() {
        XCTAssertNil(CleanURL.cleanIfURL("hello utm_source=x"))
        XCTAssertNil(CleanURL.cleanIfURL("see https://a.com/?utm_source=x now"), "문장 속 URL 은 건드리지 않는다")
        XCTAssertNil(CleanURL.cleanIfURL("ftp://a.com/?utm_source=x"))
        XCTAssertNil(CleanURL.cleanIfURL(""))
    }

    func testKoreanPathPreserved() {
        XCTAssertEqual(clean("https://ko.wikipedia.org/wiki/%EC%84%9C%EC%9A%B8?utm_medium=x"),
                       "https://ko.wikipedia.org/wiki/%EC%84%9C%EC%9A%B8")
        XCTAssertEqual(CleanURL.cleanIfURL("https://ko.wikipedia.org/wiki/%EC%84%9C%EC%9A%B8?utm_medium=x"),
                       "https://ko.wikipedia.org/wiki/%EC%84%9C%EC%9A%B8")
    }

    func testNonASCIIPathKeptExactly() {
        XCTAssertEqual(CleanURL.cleanIfURL("https://ko.wikipedia.org/wiki/서울?utm_source=x"), "https://ko.wikipedia.org/wiki/서울")
        XCTAssertEqual(CleanURL.cleanIfURL("https://ko.wikipedia.org/wiki/서울?q=한글&utm_medium=x#절"),
                       "https://ko.wikipedia.org/wiki/서울?q=한글#절", "다른 매개변수·조각의 한글도 그대로")
        XCTAssertNil(CleanURL.cleanIfURL("https://ko.wikipedia.org/wiki/서울?q=한글"), "지울 게 없으면 nil")
    }

    func testIDNHostKeptExactly() {
        XCTAssertEqual(CleanURL.cleanIfURL("https://서울.kr/가?utm_source=x&id=1"), "https://서울.kr/가?id=1")
        XCTAssertEqual(CleanURL.cleanIfURL("https://bücher.example/?fbclid=1"), "https://bücher.example/")
        XCTAssertNil(CleanURL.cleanIfURL("https://서울.kr/가?id=1"))
    }

    func testNonASCIIHostStillGetsSiRuleByAsciiHostOnly() {
        XCTAssertNil(CleanURL.cleanIfURL("https://서울.kr/?si=Q&a=1"), "si 는 지정한 호스트에서만 지운다")
        XCTAssertEqual(CleanURL.cleanIfURL("https://youtu.be/가?si=Q"), "https://youtu.be/가")
    }

    func testSchemeAndHostCaseAndUserinfoPort() {
        XCTAssertEqual(CleanURL.cleanIfURL("HTTPS://YouTu.be/x?si=Q"), "HTTPS://YouTu.be/x")
        XCTAssertEqual(CleanURL.cleanIfURL("https://user:pw@www.youtube.com:443/watch?v=a&si=Q"), "https://user:pw@www.youtube.com:443/watch?v=a")
        XCTAssertNil(CleanURL.cleanIfURL("https:///p?utm_source=x"), "호스트가 없으면 주소가 아니다")
    }

    func testFragmentWithQuestionMarkIsNotAQuery() {
        XCTAssertNil(CleanURL.cleanIfURL("https://a.com/p#frag?utm_source=x"))
    }
}
