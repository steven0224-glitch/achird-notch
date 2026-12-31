import XCTest
@testable import AchirdCore

final class SettingsOrderingTests: XCTestCase {
    func testDropOntoRowPutsDraggedRowInThatRowsPlace() {
        func dropped(_ from: Int, onto: Int) -> [String] {
            var rows = ["a", "b", "c", "d"]
            // `move(fromOffsets:toOffset:)` 은 SwiftUI 라 같은 뜻을 직접 쓴다(목적지는 빼기 전 기준 오프셋).
            let to = dropMoveOffset(from: from, onto: onto)
            rows.insert(rows.remove(at: from), at: to > from ? to - 1 : to)
            return rows
        }
        XCTAssertEqual(dropped(0, onto: 2), ["b", "c", "a", "d"], "아래로 끌면 놓은 줄 자리(그 줄 아래)로")
        XCTAssertEqual(dropped(3, onto: 0), ["d", "a", "b", "c"], "위로 끌면 놓은 줄 자리(그 줄 위)로")
        XCTAssertEqual(dropped(1, onto: 1), ["a", "b", "c", "d"], "제자리")
        XCTAssertEqual(dropped(0, onto: 3), ["b", "c", "d", "a"])
    }

    func testCompletedOrderKeepsStoredOrderAndAppendsMissing() {
        let stored: [ActivityKind] = [.music, .fileDrag]
        XCTAssertEqual(completedOrder(stored),
                       [.music, .fileDrag, .taskProgress, .batteryLow, .tempAlert, .power, .musicPeek,
                        .camera, .microphone, .caffeine, .claude, .gemini, .gpt, .timer, .earphone])
    }

    func testCompletedOrderDropsDuplicates() {
        XCTAssertEqual(completedOrder([ActivityKind.power, .power, .music, .power]).prefix(2), [.power, .music])
        XCTAssertEqual(Set(completedOrder([ActivityKind.power, .power])).count, ActivityKind.allCases.count)
        XCTAssertEqual(completedOrder([ActivityKind.power, .power]).count, ActivityKind.allCases.count)
    }

    func testCompletedOrderOfEmptyIsAllCases() {
        XCTAssertEqual(completedOrder([WidgetID]()), WidgetID.allCases)
    }

    func testMusicRowsListEnabledInStoredOrderThenDisabled() {
        XCTAssertEqual(musicSourceRows(from: [.nowPlaying, .pear]),
                       [MusicSourceRow(kind: .nowPlaying, isEnabled: true), MusicSourceRow(kind: .pear, isEnabled: true)])
        XCTAssertEqual(musicSourceRows(from: [.nowPlaying]),
                       [MusicSourceRow(kind: .nowPlaying, isEnabled: true), MusicSourceRow(kind: .pear, isEnabled: false)])
        XCTAssertEqual(musicSourceRows(from: []),
                       [MusicSourceRow(kind: .pear, isEnabled: false), MusicSourceRow(kind: .nowPlaying, isEnabled: false)])
    }

    func testMusicRowsIgnoreDuplicatesInStoredOrder() {
        XCTAssertEqual(musicSourceRows(from: [.pear, .pear]).map(\.kind), [.pear, .nowPlaying])
        XCTAssertEqual(musicSourceRows(from: [.pear, .pear]).map(\.isEnabled), [true, false])
    }

    func testMusicOrderFromRowsKeepsOnlyEnabledInRowOrder() {
        let rows = [MusicSourceRow(kind: .nowPlaying, isEnabled: true), MusicSourceRow(kind: .pear, isEnabled: false)]
        XCTAssertEqual(musicSourceOrder(from: rows), [.nowPlaying])
        XCTAssertEqual(musicSourceOrder(from: rows.reversed()), [.nowPlaying])
        XCTAssertEqual(musicSourceOrder(from: []), [])
    }

    func testMusicRowsRoundTrip() {
        for stored in [[MusicSourceKind.pear, .nowPlaying], [.nowPlaying, .pear], [.pear], [.nowPlaying], []] {
            XCTAssertEqual(musicSourceOrder(from: musicSourceRows(from: stored)), stored)
        }
    }
}
