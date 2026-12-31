import XCTest
import CoreGraphics
@testable import AchirdCore

final class WidgetHeightsTests: XCTestCase {
    private typealias H = WidgetHeights

    func testMusicFitsWhatIsShown() {
        XCTAssertEqual(H.music(hasSong: false, hasDuration: false), 80)
        XCTAssertEqual(H.music(hasSong: false, hasDuration: true), 80, "곡이 없으면 길이는 무시")
        XCTAssertEqual(H.music(hasSong: true, hasDuration: false), 162)
        XCTAssertEqual(H.music(hasSong: true, hasDuration: true), 178)
        XCTAssertEqual(H.music(hasSong: true, hasDuration: true, showsLyrics: true), 194)
        XCTAssertEqual(H.music(hasSong: true, hasDuration: false, showsLyrics: true), 178)
        XCTAssertEqual(H.music(hasSong: false, hasDuration: false, showsLyrics: true), 80)
    }

    func testBatteryAddsAdapterRowOnlyWhenPluggedIn() {
        XCTAssertEqual(H.battery(hasInfo: false, pluggedIn: true), 37)
        XCTAssertEqual(H.battery(hasInfo: true, pluggedIn: false), 127)
        XCTAssertEqual(H.battery(hasInfo: true, pluggedIn: true), 143)
    }

    /// 선반은 4열 격자. 비면 안내, 한 줄이면 한 줄, 두 줄부터는 두 줄 높이에서 안쪽 스크롤.
    func testShelfGrowsByRowsUpToTwo() {
        XCTAssertEqual(H.shelf(itemCount: 0), 80)
        XCTAssertEqual(H.shelf(itemCount: 1), 87)
        XCTAssertEqual(H.shelf(itemCount: 4), 87)
        XCTAssertEqual(H.shelf(itemCount: 5), 143)
        XCTAssertEqual(H.shelf(itemCount: 40), 143)
        XCTAssertEqual(H.shelf(itemCount: -3), 80)
    }

    func testClipboardGrowsPerRowUpToSix() {
        XCTAssertEqual(H.clipboard(itemCount: 0), 47)
        XCTAssertEqual(H.clipboard(itemCount: 1), 51)
        XCTAssertEqual(H.clipboard(itemCount: 3), 87)
        XCTAssertEqual(H.clipboard(itemCount: 6), 141)
        XCTAssertEqual(H.clipboard(itemCount: 50), 141)
    }

    func testWeatherLoadingErrorAndForecast() {
        XCTAssertEqual(H.weather(hasForecast: false, hasError: false), 61)
        XCTAssertEqual(H.weather(hasForecast: false, hasError: true), 75)
        XCTAssertEqual(H.weather(hasForecast: true, hasError: true), 147, "이전 값을 보이는 중이면 예보 높이")
    }

    func testSystemAndStorage() {
        XCTAssertEqual(H.system(visibleRows: 6), 114)
        XCTAssertEqual(H.system(visibleRows: 1), 34)
        XCTAssertEqual(H.system(visibleRows: 0), 20)
        XCTAssertEqual(H.system(visibleRows: -2), 20)
        XCTAssertEqual(H.storage(hasCapacity: true), 99)
        XCTAssertEqual(H.storage(hasCapacity: false), 82)
    }

    /// 패널은 `tallest` 로 크기를 잡으므로 어떤 상태도 그보다 높으면 안 된다.
    func testTallestBoundsEveryState() {
        let all: [CGFloat] = [
            H.music(hasSong: true, hasDuration: true, showsLyrics: true), H.battery(hasInfo: true, pluggedIn: true),
            H.shelf(itemCount: 99), H.clipboard(itemCount: 99), H.weather(hasForecast: true, hasError: false),
            H.system(visibleRows: SystemItem.allCases.count), H.storage(hasCapacity: true),
            H.audio(state: .off, rows: 0), H.audio(state: .needsPermission(.notDetermined), rows: 0),
            H.audio(state: .needsPermission(.denied), rows: 0), H.audio(state: .unsupportedDevice, rows: 0),
            H.audio(state: .ready, rows: 0), H.audio(state: .ready, rows: 4), H.audio(state: .ready, rows: 99),
            H.audio(state: .off, rows: 0, sapphireWarning: true), H.audio(state: .ready, rows: 99, sapphireWarning: true),
            H.claude(rows: 99, card: nil), H.claude(rows: 0, card: .approval), H.claude(rows: 0, card: .question),
            H.claude(rows: 0, card: .summary), H.claudeReadingHeight + H.claudeButtonsHeight,
        ]
        XCTAssertEqual(all.max(), H.tallest)
    }

    /// 답 읽기 화면은 짧은 답에서 줄고, 긴 답에서는 전과 같은 상한에서 멈춘다.
    func testClaudeReadingFitsAnswer() {
        XCTAssertEqual(H.claudeReading(body: 100, followUp: false), 144)
        XCTAssertEqual(H.claudeReading(body: 100, followUp: true), 176)
        XCTAssertEqual(H.claudeReading(body: 5, followUp: true), 130, "하한은 세 줄")
        XCTAssertEqual(H.claudeReading(body: 9_000, followUp: false), H.claudeReadingHeight)
    }

    /// Claude 페이지는 세션 줄 수(4줄까지)와 카드에 따라 자라고, 어떤 경우도 `claudeMax` 와 패널 높이(`tallest`)를 넘지 않는다.
    func testTallestCoversClaude() {
        XCTAssertLessThan(H.claude(rows: 1, card: nil), H.claude(rows: 4, card: nil))
        XCTAssertEqual(H.claude(rows: 4, card: nil), H.claude(rows: 50, card: nil), "4줄을 넘으면 안쪽 스크롤")
        XCTAssertEqual(H.claude(rows: 0, card: nil), H.claude(rows: 1, card: nil), "빈 목록은 안내 한 줄")
        for rows in 0...10 {
            for card: CardKind? in [nil, .approval, .question, .summary] {
                XCTAssertLessThanOrEqual(H.claude(rows: rows, card: card), H.claudeMax, "\(rows) \(String(describing: card))")
            }
        }
        XCTAssertGreaterThanOrEqual(H.tallest, H.claudeMax)
        XCTAssertGreaterThan(H.tallest, 152, "Claude 페이지가 음악 카드보다 높다")
    }

    /// 뷰가 고정해 그리는 칸 높이의 합: 여백 10·10, 간격 6, 머리 18, 제목 16(질문 없음), 본문 상한 64(요약 48, 질문 144), 단추 26, 한도 30, 줄 36.
    func testClaudeHeightsMatchFixedLayout() {
        XCTAssertEqual(H.claude(rows: 0, card: .approval), 162)
        XCTAssertEqual(H.claude(rows: 3, card: .question), 208)
        XCTAssertEqual(H.claude(rows: 0, card: .summary), 146)
        XCTAssertEqual(H.claude(rows: 1, card: nil), 92)
        XCTAssertEqual(H.claude(rows: 4, card: nil), 200)
        XCTAssertEqual(H.claudeReadingHeight, 226)
        XCTAssertEqual(H.claudeMax, 226 + H.claudeButtonsHeight)
    }

    /// 질문 카드 본문은 질문 두 줄과 설명 달린 선택지 3개를 잘림 없이 담는다(넘는 선택지만 안쪽 스크롤).
    func testQuestionBodyFitsTextAndThreeOptions() {
        let needed = H.claudeQuestionTextHeight
            + CGFloat(H.claudeQuestionVisibleOptions) * (H.claudeOptionHeight + H.claudeOptionSpacing)
        XCTAssertGreaterThanOrEqual(H.claudeQuestionBodyHeight, needed)
        XCTAssertEqual(H.claudeQuestionBodyHeight, 132)
        XCTAssertGreaterThan(H.claudeQuestionBodyHeight, H.claudeBodyHeight, "질문 카드는 승인 본문 높이를 빌려 쓰지 않는다")
    }

    /// 본문 칸은 내용만큼만 자란다: 한 줄 명령은 한 줄 칸, 상한을 넘으면 상한.
    func testCardBodyFollowsContent() {
        XCTAssertEqual(H.claudeCode(lines: 0), 23)
        XCTAssertEqual(H.claudeCode(lines: 1), 23)
        XCTAssertEqual(H.claudeCode(lines: 4), 62)
        XCTAssertEqual(H.claudeCode(lines: 90), 64)
        XCTAssertEqual(H.claudeCode(lines: 90, max: H.claudeSummaryBodyHeight), 48)
        XCTAssertEqual(H.claude(rows: 0, card: .approval, body: H.claudeCode(lines: 1)), 121)
        XCTAssertEqual(H.claude(rows: 0, card: .approval, body: 999), H.claude(rows: 0, card: .approval))

        XCTAssertEqual(H.claudeQuestionBody(textLines: 1, described: [false, false]), 55)
        XCTAssertEqual(H.claudeQuestionBody(textLines: 2, described: [true, true, true, true]), H.claudeQuestionBodyHeight)
    }

    /// 펼친 동안에는 커지기만: 줄어든 값은 붙잡고, 커진 값·새 위젯은 받고, 빠진 위젯은 버린다.
    func testGrownHeightsNeverShrink() {
        let old: [WidgetID: CGFloat] = [.music: 152, .battery: 125, .shelf: 81]
        let new: [WidgetID: CGFloat] = [.music: 80, .battery: 141, .clipboard: 45]
        XCTAssertEqual(NotchLayout.grownHeights(new, keeping: old), [.music: 152, .battery: 141, .clipboard: 45])
        XCTAssertEqual(NotchLayout.grownHeights(new, keeping: [:]), new)
    }
}
