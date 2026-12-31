import CoreGraphics
import Foundation

/// 접힌 노치에서 포인터가 멀리 있으면 이동 이벤트를 잠깐 받지 않고 쉰다. 이동 이벤트는 받는 것만으로 CPU 를 쓰고 초당 백 번 넘게 온다.
/// 쉬는 동안 아주 빠르게(`speed`) 움직여도 노치에 닿기 전에 다시 받는다.
public enum PointerRest {
    /// 쉴 시간. 가까워서 쉬면 안 되면 nil. `notch` 는 위성 거품까지 넣은 자리(화면 좌표).
    public static func duration(from pointer: CGPoint, to notch: CGRect) -> TimeInterval? {
        let dx = max(notch.minX - pointer.x, 0, pointer.x - notch.maxX)
        let dy = max(notch.minY - pointer.y, 0, pointer.y - notch.maxY)
        let wait = Double(hypot(dx, dy)) / speed
        return wait < shortest ? nil : min(wait, longest)
    }

    /// 초당 포인트. 트랙패드를 세게 튕긴 정도다.
    static let speed: Double = 6_000
    /// 이보다 짧게 쉬면 감시를 떼고 붙이는 값이 더 든다(240 pt 안쪽).
    static let shortest: TimeInterval = 0.04
    static let longest: TimeInterval = 0.2
}
