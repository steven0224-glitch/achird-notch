// Adapted from cshariq/Sapphire @45341a6 Sapphire/Notch/TrackpadGestureMonitor.swift (AGPL-3.0) — 제스처(시작~끝)당 한 번만 처리
// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/extensions/PanGesture.swift (GPL-3.0) — 위상 없는 휠은 300 ms 조용하면 끝
import CoreGraphics
import Foundation

/// 펼친 노치의 스크롤(트랙패드 가로·세로, 마우스 휠) → 페이지 넘김 판정.
/// 한 동작(시작~끝, 관성 포함)에 문턱을 넘으면 한 페이지만 넘기고, 나머지는 동작이 끝날 때까지 삼킨다(잠금).
/// 델타는 `NSEvent.scrollingDelta` 그대로 받는다. 시스템 "자연스러운 스크롤" 설정이 이미 반영된 내용 이동 방향이라
/// 음수(내용이 왼쪽·위로 감 = 아래로 스크롤) = 다음 페이지다.
public struct WheelPager: Sendable {
    public enum Phase: Sendable {
        /// 트랙패드 손가락이 닿음(`began`·`mayBegin`).
        case began, changed, ended
        /// 손을 뗀 뒤 관성. 넘기지 않는다.
        case momentum
        /// 위상 없는 휠(일반 마우스). 조용한 틈으로 동작을 나눈다.
        case none
    }

    public enum Outcome: Equatable, Sendable {
        /// 페이지와 상관없음: 이벤트를 그대로 보낸다(포인터 아래 목록이 스크롤).
        case pass
        /// 페이지 동작이지만 넘기지 않음(문턱 전이거나 이미 넘김): 이벤트를 삼킨다.
        case hold
        /// +1 다음, −1 이전.
        case turn(Int)
    }

    private enum Owner: Sendable { case pager, list }

    private var owner: Owner?
    private var turned = false
    private var accumX: CGFloat = 0
    private var accumY: CGFloat = 0
    private var lastWheel: TimeInterval = -.infinity

    public init() {}

    /// `listCanScroll`: 포인터 아래 세로 목록이 이 이벤트의 세로 방향으로 더 움직일 수 있는가.
    /// 동작의 첫 움직임이 세로이고 목록이 움직일 수 있으면 그 동작 전체를 목록에 넘긴다.
    public mutating func feed(dx: CGFloat, dy: CGFloat, precise: Bool, phase: Phase, time: TimeInterval,
                              listCanScroll: Bool) -> Outcome {
        switch phase {
        case .momentum:
            return owner == .pager ? .hold : .pass
        case .began:
            reset()
        case .none:
            if !(time - lastWheel < Self.wheelGestureGap) { reset() }
            lastWheel = time
        case .changed, .ended:
            break
        }
        let x = dx.isFinite ? dx : 0, y = dy.isFinite ? dy : 0
        if owner == nil {
            guard x != 0 || y != 0 else { return .pass }
            owner = abs(y) > abs(x) && listCanScroll ? .list : .pager
        }
        guard owner == .pager else { return .pass }
        guard !turned else { return .hold }
        accumX += x
        accumY += y
        let value = abs(accumX) >= abs(accumY) ? accumX : accumY
        guard abs(value) >= (precise ? Self.preciseThreshold : Self.lineThreshold) else { return .hold }
        turned = true
        return .turn(value < 0 ? 1 : -1)
    }

    /// 세로 목록이 `deltaY` 쪽으로 더 스크롤되는가. `visible` 은 클립 뷰 bounds, `document` 는 문서 뷰 frame(같은 좌표).
    /// `deltaY` 양수 = 내용이 아래로 = 문서 위쪽을 보러 감.
    public static func listCanScroll(visible: CGRect, document: CGRect, flipped: Bool, deltaY: CGFloat) -> Bool {
        guard deltaY.isFinite, deltaY != 0 else { return false }
        let towardTop = deltaY > 0
        let e: CGFloat = 0.5
        if flipped {
            return towardTop ? visible.minY > document.minY + e : visible.maxY < document.maxY - e
        }
        return towardTop ? visible.maxY < document.maxY - e : visible.minY > document.minY + e
    }

    /// 손가락이 닿은 채 다른 쪽이 열렸다. 남은 동작은 새 쪽을 넘기지 않게 삼킨다.
    public mutating func consume() {
        owner = .pager
        turned = true
    }

    private mutating func reset() {
        owner = nil
        turned = false
        accumX = 0
        accumY = 0
    }
}

// MARK: - 값

extension WheelPager {
    /// 트랙패드·정밀 휠 누적 문턱(pt). Task 4 가로 휠과 같은 값.
    public static let preciseThreshold: CGFloat = 30
    /// 줄 단위 휠 문턱: 한 칸.
    public static let lineThreshold: CGFloat = 1
    /// 위상 없는 휠에서 이만큼 조용하면 새 동작(boringNotch extensions/PanGesture.swift:75 의 300 ms).
    public static let wheelGestureGap: TimeInterval = 0.3
}
