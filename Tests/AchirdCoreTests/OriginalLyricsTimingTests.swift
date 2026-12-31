import XCTest
@testable import AchirdCore

final class OriginalLyricsTimingTests: XCTestCase {
    private func cue(_ at: Double, _ text: String) -> LyricLine { .init(time: at, text: text) }

    func testOnlyOriginalCharactersAreShownAndRepeatedLinesRetainTheirTimes() {
        let original = "바다 아래\n\nI love you!\n노래를 불러\n바다 아래"
        let romanized = [cue(1, ""), cue(3, "Bada arae"), cue(7, "I LOVE YOU"), cue(12, ""),
                         cue(18, "noraereul bulleo"), cue(22, "bada arae"), cue(25, "")]
        let result = OriginalLyricsTiming.applying(original, to: romanized)
        XCTAssertEqual(result, .synced([cue(1, ""), cue(3, "바다 아래"), cue(7, "I love you!"), cue(12, ""),
                                        cue(18, "노래를 불러"), cue(22, "바다 아래"), cue(25, "")]))
    }

    func testSoftWrappingAndUnambiguousOriginalWordBoundaryCanAlign() {
        let original = "하나 둘\n노래\n바다 구름"
        let result = OriginalLyricsTiming.applying(original, to: [cue(1, "hana dul norae"), cue(4, "bada"), cue(5, "gureum")])
        XCTAssertEqual(result, .synced([cue(1, "하나 둘 노래"), cue(4, "바다"), cue(5, "구름")]))
    }

    func testDisagreeingOrMissingLinesAndCreditsLeavePlainOriginalIntact() {
        let different = "바다 아래\n노래를 불러"
        XCTAssertEqual(OriginalLyricsTiming.applying(different, to: [cue(3, "bada arae"), cue(7, "goodbye")]), .plain(different))
        XCTAssertEqual(OriginalLyricsTiming.applying(different, to: [cue(3, "bada arae")]), .plain(different))
        XCTAssertEqual(OriginalLyricsTiming.applying(different, to: [cue(3, "bada arae"), cue(7, "noraereul bulleo"), cue(8, "Source credit")]), .plain(different))
        let english = "Run to the sea."
        XCTAssertEqual(OriginalLyricsTiming.applying(english, to: [cue(0, "run to the sea")]), .plain(english))
    }

    func testDistinguishesKoreanRomanizationFromEnglishAndMixedOriginals() {
        let rr = [cue(1, "naneun geu bame"), cue(4, "byeoreul gaseume aneul geoya"), cue(8, "Stay with me")]
        XCTAssertTrue(OriginalLyricsTiming.looksRomanized(.synced(rr)))
        XCTAssertTrue(OriginalLyricsTiming.looksRomanized(.plain("naneun geu bame\nbyeoreul gaseume aneul geoya")))
        XCTAssertFalse(OriginalLyricsTiming.looksRomanized(.plain("I dream of you\nPeople are together at the museum\nDarling, come closer")))
        XCTAssertFalse(OriginalLyricsTiming.looksRomanized(.plain("In Seoul are museums\nOutside a mausoleum, my sarang")))
        XCTAssertFalse(OriginalLyricsTiming.looksRomanized(.synced(rr + [cue(12, "널 안아")])))
        XCTAssertTrue(OriginalLyricsTiming.looksRomanized(.synced(rr + [cue(12, "작사: 연주자")])))
        XCTAssertFalse(OriginalLyricsTiming.looksRomanized(.instrumental))
        XCTAssertTrue(OriginalLyricsTiming.containsHangul("한".decomposedStringWithCanonicalMapping))
    }
}
