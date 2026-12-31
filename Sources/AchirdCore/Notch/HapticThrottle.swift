// Adapted from Lakr233/NotchDrop @e70b3d7 NotchDrop/NotchViewModel+Events.swift (MIT) — 햅틱 중복 막기(throttle)
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/ContentView.swift (GPL-3.0) — 간격 300 ms
import Foundation

/// 트랙패드 햅틱 중복 막기: 마지막으로 친 뒤 `interval` 안의 요청은 버린다(펼침 직후 페이지 넘김·드롭 존 진입 직후 놓기 등).
public struct HapticThrottle: Sendable {
    private var last: TimeInterval?

    public init() {}

    /// `now` 에 쳐도 되는가. 되면 그 시각을 기억한다. `now` 는 단조 시계(`systemUptime`) 초.
    public mutating func allows(at now: TimeInterval) -> Bool {
        if let last, now >= last, now - last < Self.interval { return false }
        last = now
        return true
    }

    public static let interval: TimeInterval = 0.3
}
