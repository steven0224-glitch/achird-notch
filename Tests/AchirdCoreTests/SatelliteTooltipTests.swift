import XCTest
import CoreGraphics
@testable import AchirdCore

final class SatelliteTooltipTests: XCTestCase {
    /// 같은 거품 위에 0.5 초 머물면 뜬다. 그 전에는 뜰 때까지 남은 시간을 알려 준다(컨트롤러 타이머).
    func testShowsAfterDwell() {
        XCTAssertEqual(SatelliteTooltip.dwell, 0.5)
        var tip = SatelliteTooltip()
        XCTAssertTrue(tip.pointer(over: .camera, at: 10))
        XCTAssertNil(tip.shown(at: 10.3))
        XCTAssertEqual(tip.untilShown(at: 10.3)!, 0.2, accuracy: 1e-9)
        XCTAssertEqual(tip.shown(at: 10.5), .camera)
        XCTAssertNil(tip.untilShown(at: 10.5), "이미 떴으면 더 기다리지 않는다")
    }

    /// 거품을 떠나면 바로 숨는다(기다림 없음).
    func testHidesAtOnceWhenPointerLeaves() {
        var tip = SatelliteTooltip()
        tip.pointer(over: .camera, at: 10)
        XCTAssertEqual(tip.shown(at: 11), .camera)
        XCTAssertTrue(tip.pointer(over: nil, at: 11.01))
        XCTAssertNil(tip.shown(at: 11.01))
        XCTAssertNil(tip.untilShown(at: 11.01))
        XCTAssertNil(tip.shown(at: 20))
    }

    /// 같은 거품 안의 작은 움직임은 머문 시간을 다시 재지 않는다.
    func testMovesWithinSameBubbleKeepTiming() {
        var tip = SatelliteTooltip()
        tip.pointer(over: .microphone, at: 10)
        XCTAssertFalse(tip.pointer(over: .microphone, at: 10.4))
        XCTAssertEqual(tip.shown(at: 10.5), .microphone)
    }

    /// 다른 거품으로 옮기면 처음부터 다시 잰다(앞 거품 도움말은 바로 사라진다).
    func testMovingToAnotherBubbleRestarts() {
        var tip = SatelliteTooltip()
        tip.pointer(over: .camera, at: 10)
        XCTAssertEqual(tip.shown(at: 10.6), .camera)
        XCTAssertTrue(tip.pointer(over: .microphone, at: 10.6))
        XCTAssertNil(tip.shown(at: 10.6))
        XCTAssertEqual(tip.untilShown(at: 10.6)!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(tip.shown(at: 11.1), .microphone)
    }

    /// 거품 글자: 카메라·마이크, 잠자기 방지는 남은 분(올림)이나 무기한. 위성 종류가 아니면 없다.
    func testText() {
        let now = Date(timeIntervalSince1970: 1_000)
        func text(_ kind: ActivityKind, _ minutes: Double? = nil) -> String? {
            SatelliteTooltip.text(for: LiveActivity(kind: kind, id: kind.rawValue,
                                                    expiresAt: minutes.map { now.addingTimeInterval($0 * 60) }),
                                  now: now)
        }
        XCTAssertEqual(text(.camera), "카메라 사용 중")
        XCTAssertEqual(text(.microphone), "마이크 사용 중")
        XCTAssertEqual(text(.caffeine), "잠자기 방지 · 무기한")
        XCTAssertEqual(text(.caffeine, 42), "잠자기 방지 · 42분 남음")
        XCTAssertEqual(text(.caffeine, 41.5), "잠자기 방지 · 42분 남음")
        XCTAssertEqual(text(.caffeine, 90), "잠자기 방지 · 1시간 30분 남음")
        XCTAssertEqual(text(.timer, 4.5), "타이머 · 5분 남음")
        XCTAssertNil(text(.music))
        XCTAssertNil(text(.fileDrag))
    }

    /// Claude 거품 글자는 활동이 실어 온 요약(`detail`)을 그대로 쓴다. 요약이 없으면 없다.
    func testTooltipUsesDetail() {
        let now = Date(timeIntervalSince1970: 1_000)
        let claude = LiveActivity(kind: .claude, id: "claude", detail: "Claude 작업 2 · 승인 1")
        XCTAssertEqual(SatelliteTooltip.text(for: claude, now: now), "Claude 작업 2 · 승인 1")
        XCTAssertNil(SatelliteTooltip.text(for: LiveActivity(kind: .claude, id: "claude"), now: now))
        let gemini = LiveActivity(kind: .gemini, id: "gemini", detail: "Gemini 작업 1")
        XCTAssertEqual(SatelliteTooltip.text(for: gemini, now: now), "Gemini 작업 1")
        XCTAssertNil(SatelliteTooltip.text(for: LiveActivity(kind: .gemini, id: "gemini"), now: now))
        XCTAssertNil(LiveActivity(kind: .camera, id: "camera").detail)
        XCTAssertNotEqual(claude, LiveActivity(kind: .claude, id: "claude", detail: "Claude 작업 1"), "요약이 바뀌면 거품을 다시 그린다")
    }
}
