import XCTest
import CoreGraphics
@testable import AchirdCore

final class PagingTests: XCTestCase {
    func testDefaultTaskPagesFitTheAvailableWidthAndSplitOnlyWhereNeeded() {
        let widths: [WidgetID: CGFloat] = [.claude: 480, .gemini: 480, .gpt: 480, .shelf: 300, .clipboard: 260, .music: 444,
                                           .system: 200, .storage: 180, .battery: 180, .weather: 200]
        func pages(_ widgets: [WidgetID], available: CGFloat = 620) -> [[WidgetID]] {
            paginate(widgets, widths: widths, available: available, spacing: 12, groupByTask: true)
        }
        let expected: [[WidgetID]] = [[.claude], [.gemini], [.gpt], [.shelf, .clipboard], [.music], [.system, .storage], [.battery], [.weather]]
        XCTAssertEqual(pages(WidgetID.defaultOrder), expected)
        XCTAssertEqual(WidgetID.defaultOrder.count, WidgetID.allCases.count)
        XCTAssertEqual(Set(WidgetID.defaultOrder), Set(WidgetID.allCases))
        XCTAssertEqual(pages([.shelf, .clipboard], available: 560), [[.shelf], [.clipboard]])
        XCTAssertEqual(pages([.clipboard, .music, .battery]), [[.clipboard], [.music], [.battery]])
        XCTAssertEqual(pages([]), [])
    }

    func testFitsOnePage() {
        let w: [WidgetID] = [.music, .battery, .shelf]
        let p = paginate(w, widths: [.music: 100, .battery: 100, .shelf: 100], available: 400, spacing: 10)
        XCTAssertEqual(p, [w])
    }

    func testSplits() {
        let w: [WidgetID] = [.music, .battery, .shelf, .clipboard, .weather]
        let p = paginate(w, widths: Dictionary(uniqueKeysWithValues: w.map { ($0, CGFloat(150)) }), available: 400, spacing: 10)
        XCTAssertEqual(p, [[.music, .battery], [.shelf, .clipboard], [.weather]])
    }

    func testWiderThanAvailableGetsOwnPage() {
        let p = paginate([.music, .battery, .shelf], widths: [.music: 100, .battery: 500, .shelf: 100], available: 400, spacing: 10)
        XCTAssertEqual(p, [[.music], [.battery], [.shelf]])
    }

    func testInitialPageForMusic() {
        XCTAssertEqual(initialPage(for: .music, pages: Self.pages), 4)
    }

    func testInitialPageMapsEveryKindToDistinctPage() {
        let expected: [ActivityKind: Int] = [
            .power: 1, .batteryLow: 1, .fileDrag: 2, .taskProgress: 2, .tempAlert: 3, .music: 4, .musicPeek: 4, .earphone: 4,
            .camera: 0, .microphone: 0, .caffeine: 0, .timer: 0, .claude: 5, .gemini: 6, .gpt: 7,
        ]
        for k in ActivityKind.allCases {
            XCTAssertEqual(initialPage(for: k, pages: Self.pages), expected[k], "\(k)")
        }
    }

    /// Claude 거품·승인 카드는 Claude 페이지로 펼친다. 페이지를 꺼 두었으면 0.
    func testInitialPageForClaude() {
        XCTAssertEqual(initialPage(for: .claude, pages: [[.music, .battery], [.claude]]), 1)
        XCTAssertEqual(initialPage(for: .claude, pages: [[.music, .claude]]), 0)
        XCTAssertEqual(initialPage(for: .claude, pages: [[.music], [.shelf]]), 0)
    }

    func testInitialPageFallsBackToZero() {
        XCTAssertEqual(initialPage(for: nil, pages: Self.pages), 0)
        // target widget (.shelf for fileDrag) absent -> 0
        XCTAssertEqual(initialPage(for: .fileDrag, pages: [[.clipboard], [.music]]), 0)
        XCTAssertEqual(initialPage(for: .music, pages: []), 0)
    }

    /// 마지막으로 보던 위젯의 페이지로 돌아간다. 알림 중이거나, 처음이거나, 그 위젯을 껐으면 원래 고르던 페이지다.
    func testReopeningPageFollowsLastWidgetExceptDuringNotices() {
        let pages: [[WidgetID]] = [[.music, .battery], [.shelf], [.weather]]
        for kind: ActivityKind? in [nil, .music, .musicPeek, .claude, .timer] {
            XCTAssertEqual(reopeningPage(last: .weather, activity: kind, pages: pages), 2)
        }
        for kind: ActivityKind in [.taskProgress, .batteryLow, .tempAlert, .fileDrag] {
            XCTAssertNil(reopeningPage(last: .weather, activity: kind, pages: pages))
        }
        XCTAssertNil(reopeningPage(last: nil, activity: .music, pages: pages))
        XCTAssertNil(reopeningPage(last: .claude, activity: nil, pages: pages))
        XCTAssertEqual(reopeningPage(last: .weather, activity: nil, pages: [[.weather], [.music]]), 0, "순서를 바꿔도 위젯을 따라간다")
    }

    /// 펼친 동안 돌릴 위젯: 보이는 페이지만, 끄는 동안은 끌려 들어오는 이웃 페이지도. 접혀 있거나 범위 밖이면 없다.
    func testVisibleWidgetsFollowPageAndDrag() {
        let pages: [[WidgetID]] = [[.music, .battery], [.shelf], [.weather]]
        XCTAssertEqual(visibleWidgets(pages: pages, page: 0, drag: nil, expanded: true), [.music, .battery])
        XCTAssertEqual(visibleWidgets(pages: pages, page: 1, drag: nil, expanded: true), [.shelf])
        XCTAssertEqual(visibleWidgets(pages: pages, page: 1, drag: -40, expanded: true), [.shelf, .weather])
        XCTAssertEqual(visibleWidgets(pages: pages, page: 1, drag: 40, expanded: true), [.shelf, .music, .battery])
        XCTAssertEqual(visibleWidgets(pages: pages, page: 1, drag: 0, expanded: true), [.shelf])
        XCTAssertEqual(visibleWidgets(pages: pages, page: 2, drag: -40, expanded: true), [.weather, .music, .battery])
        XCTAssertEqual(visibleWidgets(pages: pages, page: 0, drag: 40, expanded: true), [.music, .battery, .weather])
        XCTAssertEqual(visibleWidgets(pages: [[.shelf]], page: 0, drag: -40, expanded: true), [.shelf])
        XCTAssertEqual(visibleWidgets(pages: pages, page: 0, drag: nil, expanded: false), [])
        XCTAssertEqual(visibleWidgets(pages: pages, page: 5, drag: nil, expanded: true), [])
        XCTAssertEqual(visibleWidgets(pages: [], page: 0, drag: nil, expanded: true), [])
    }

    func testWheelStepWrapsForTheActualPageCount() {
        XCTAssertEqual(adjacentPage(to: 0, step: -1, count: 5), 4)
        XCTAssertEqual(adjacentPage(to: 4, step: 1, count: 5), 0)
        XCTAssertEqual(adjacentPage(to: 3, step: 1, count: 5), 4)
        XCTAssertEqual(adjacentPage(to: 0, step: -1, count: 2), 1)
        XCTAssertEqual(adjacentPage(to: 0, step: 1, count: 1), 0)
        XCTAssertEqual(adjacentPage(to: 0, step: -1, count: 0), 0)
    }

    /// Claude 카드가 보이는 것은 펼친 노치의 지금 페이지가 Claude 페이지일 때만이다(이웃 페이지·접힘·범위 밖은 아니다).
    func testCurrentPageShowsOnlyTheCurrentExpandedPage() {
        let pages: [[WidgetID]] = [[.music, .battery], [.claude]]
        XCTAssertTrue(currentPageShows(.claude, pages: pages, page: 1, expanded: true))
        XCTAssertFalse(currentPageShows(.claude, pages: pages, page: 0, expanded: true))
        XCTAssertFalse(currentPageShows(.claude, pages: pages, page: 1, expanded: false))
        XCTAssertFalse(currentPageShows(.claude, pages: pages, page: 2, expanded: true))
        XCTAssertFalse(currentPageShows(.claude, pages: [], page: 0, expanded: true))
    }

    // every target widget sits on a distinct non-zero page
    private static let pages: [[WidgetID]] = [[.clipboard], [.battery], [.shelf], [.system], [.music], [.claude], [.gemini], [.gpt]]
}
