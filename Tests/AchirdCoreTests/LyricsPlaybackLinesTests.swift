import XCTest
@testable import AchirdCore

final class LyricsPlaybackLinesTests: XCTestCase {
    func testUpcomingVerseStarts350MillisecondsEarlyWithoutMovingPlayback() throws {
        let original = [LyricLine(time: 5, text: "첫 줄"), LyricLine(time: 10, text: "다음 줄")]
        let estimated = try XCTUnwrap(TrackLyrics.plain("가\n나\n다").playbackLines(duration: 30))
        for lines in [original, estimated] {
            XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 9.649), 0)
            XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 9.65), 1)
            XCTAssertEqual(currentLyricIndex(in: lines, at: 9.65), 0)
            XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 10), 1)
            XCTAssertEqual(LyricDisplayTiming.nextStart(in: lines, after: 0), 9.65)
            XCTAssertEqual(lines[1].time, 10)
        }
        XCTAssertNil(LyricDisplayTiming.index(in: original, at: 4.649))
        XCTAssertEqual(LyricDisplayTiming.index(in: original, at: 4.65), 0)
        XCTAssertEqual(LyricDisplayTiming.index(in: original, at: 100), 1)
        XCTAssertEqual(LyricDisplayTiming.index(in: original, at: 5), 0)
    }

    func testShortVersesInstrumentalBreaksAndSimultaneousCuesKeepTheirOrder() {
        let lines = [LyricLine(time: 0, text: "아"), LyricLine(time: 0.2, text: "예"),
                     LyricLine(time: 4, text: ""), LyricLine(time: 8, text: "동시 구절"),
                     LyricLine(time: 8, text: "합쳐진 구절")]
        XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 0), 0)
        XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 0.1), 1)
        XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 3.9), 1)
        XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 4), 2)
        XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 7.25), 2)
        XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 7.65), 4)
        XCTAssertEqual(LyricDisplayTiming.index(in: lines, at: 8), 4)
        XCTAssertNil(LyricDisplayTiming.nextStart(in: lines, after: 4))
        XCTAssertNil(LyricDisplayTiming.nextStart(in: lines, after: -1))
        XCTAssertNil(LyricDisplayTiming.index(in: lines, at: .nan))
        XCTAssertNil(LyricDisplayTiming.index(in: lines, at: -0.1))
        XCTAssertNil(LyricDisplayTiming.index(in: [], at: 20))
    }

    func testKnownTimesAlwaysTakePrecedenceAndNeedNoDuration() {
        let cues = [LyricLine(time: 3.56, text: "원문"), LyricLine(time: 11.22, text: "실제 다음 줄")]
        XCTAssertEqual(TrackLyrics.synced(cues).playbackLines(duration: nil), cues)
        XCTAssertEqual(TrackLyrics.synced(cues).playbackLines(duration: 100), cues)
    }

    func testPlainEstimatesPreserveOrderRepeatsAndProportionalProgress() throws {
        let text = "톡\r\n\r\n한 글 줄 을 조 금 길 게\n톡\n"
        let cues = try XCTUnwrap(TrackLyrics.plain(text).playbackLines(duration: 90))
        XCTAssertEqual(cues.map(\.text), ["톡", "한 글 줄 을 조 금 길 게", "톡"])
        XCTAssertEqual(cues.first?.time, 0)
        XCTAssertGreaterThan(cues[2].time - cues[1].time, cues[1].time)
        XCTAssertLessThan(cues[2].time, 90)
        XCTAssertEqual(currentLyricIndex(in: cues, at: 46), 1)
        XCTAssertEqual(currentLyricIndex(in: cues, at: 89), 2)
    }

    func testOnlyUsableMultiLineOriginalsReceiveAnEstimate() {
        let plain = TrackLyrics.plain("가\n나\n다")
        for unknown: Double? in [nil, 0, -1, .infinity, .nan, 0.5] {
            XCTAssertNil(plain.playbackLines(duration: unknown))
        }
        XCTAssertNil(TrackLyrics.plain("두 줄\n\n뿐").playbackLines(duration: 180))
        XCTAssertNil(TrackLyrics.instrumental.playbackLines(duration: 180))
        XCTAssertNil(TrackLyrics.unavailable.playbackLines(duration: 180))
        XCTAssertNil(TrackLyrics.koreanOriginalUnavailable.playbackLines(duration: 180))
    }

    func testWakesAtTheNextLineOrOnceASecond() {
        let lines = [LyricLine(time: 5, text: "가"), LyricLine(time: 7, text: "나")]
        // 다음 구절이 1초 안이면 그 순간(0.35초 먼저 보인다), 멀면 1초 뒤에 깬다.
        XCTAssertEqual(LyricDisplayTiming.nextWake(in: lines, at: 4.15), 0.505, accuracy: 0.001)
        XCTAssertEqual(LyricDisplayTiming.nextWake(in: lines, at: 0), 1)
        XCTAssertEqual(LyricDisplayTiming.nextWake(in: lines, at: 6.15, rate: 2), 0.255, accuracy: 0.001)
        XCTAssertEqual(LyricDisplayTiming.nextWake(in: lines, at: 20), 1)
        // 깬 뒤에는 반드시 새 구절을 가리킨다.
        var at = 0.0
        var seen: [Int?] = []
        for _ in 0..<12 {
            at += LyricDisplayTiming.nextWake(in: lines, at: at)
            let index = LyricDisplayTiming.index(in: lines, at: at)
            if seen.last != .some(index) { seen.append(index) }
        }
        XCTAssertEqual(seen, [nil, 0, 1])
    }
}
