import XCTest
import CoreGraphics
@testable import AchirdCore

final class AudioPageTests: XCTestCase {
    private typealias H = WidgetHeights

    /// 꺼짐 → 권한 → 막힌 장치 → 준비 순서로 처음 맞는 것.
    func testPageStateOrder() {
        var off = AppSettings()
        off.audioEnabled = false
        var on = AppSettings()
        on.audioEnabled = true
        let aggregate = AudioBlock.unsupportedDevice(.aggregate)

        XCTAssertEqual(AudioPageState.make(settings: off, permission: .denied, block: aggregate), .off)
        XCTAssertEqual(AudioPageState.make(settings: on, permission: .denied, block: aggregate), .needsPermission(.denied))
        XCTAssertEqual(AudioPageState.make(settings: on, permission: .notDetermined, block: nil),
                       .needsPermission(.notDetermined))
        XCTAssertEqual(AudioPageState.make(settings: on, permission: .granted, block: aggregate), .unsupportedDevice)
        XCTAssertEqual(AudioPageState.make(settings: on, permission: .granted, block: nil), .ready)
        XCTAssertEqual(AudioPageState.make(settings: on, permission: .granted, block: .noOutput), .ready)
    }

    /// 앱 줄은 4개까지 키우고 넘치면 안쪽 스크롤.
    func testAudioHeightGrowsUpToFourRows() {
        XCTAssertEqual(H.audio(state: .ready, rows: 5), H.audio(state: .ready, rows: 4))
        XCTAssertEqual(H.audio(state: .ready, rows: 40), H.audio(state: .ready, rows: 4))
        XCTAssertLessThan(H.audio(state: .ready, rows: 2), H.audio(state: .ready, rows: 4))
        XCTAssertLessThan(H.audio(state: .ready, rows: 1), H.audio(state: .ready, rows: 2))
        XCTAssertEqual(H.audio(state: .ready, rows: -3), H.audio(state: .ready, rows: 0))
        XCTAssertEqual(H.audio(state: .off, rows: 3), H.audio(state: .off, rows: 0), "줄은 준비 상태에서만 센다")
    }

    /// Sapphire 경고 한 줄은 어느 상태에서든 높이를 더한다.
    func testSapphireWarningAddsALine() {
        for state in [AudioPageState.off, .needsPermission(.denied), .unsupportedDevice, .ready] {
            XCTAssertGreaterThan(H.audio(state: state, rows: 2, sapphireWarning: true), H.audio(state: state, rows: 2))
        }
    }

    func testTallestCoversAudio() {
        XCTAssertGreaterThanOrEqual(H.tallest, H.audioMax)
        XCTAssertEqual(H.audioMax, H.audio(state: .ready, rows: 4, sapphireWarning: true))
        XCTAssertEqual(H.audioMax, 214)
        for state in [AudioPageState.off, .needsPermission(.denied), .needsPermission(.notDetermined),
                      .unsupportedDevice, .ready] {
            for rows in 0...10 {
                for warning in [false, true] {
                    XCTAssertGreaterThanOrEqual(H.audioMax, H.audio(state: state, rows: rows, sapphireWarning: warning),
                                                "\(state) rows \(rows) warning \(warning)")
                }
            }
        }
    }

    /// 앱 목록 칸은 카드 높이 계산과 같은 값(뷰가 이 값으로 칸을 고정한다).
    func testAudioListHeight() {
        XCTAssertEqual(H.audioListHeight(rows: 0), H.audioNoticeHeight)
        XCTAssertEqual(H.audioListHeight(rows: -2), H.audioNoticeHeight)
        XCTAssertEqual(H.audioListHeight(rows: 1), 22)
        XCTAssertEqual(H.audioListHeight(rows: 4), 94)
        XCTAssertEqual(H.audioListHeight(rows: 9), 94)
        XCTAssertEqual(H.audio(state: .ready, rows: 2) - H.audio(state: .ready, rows: 0),
                       H.audioListHeight(rows: 2) - H.audioListHeight(rows: 0))
    }
}
