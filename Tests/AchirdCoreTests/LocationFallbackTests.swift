import CoreLocation
import XCTest
@testable import AchirdCore

@MainActor
final class LocationFallbackTests: XCTestCase {
    /// 2026-12-22 실사용: 위치를 5시간 반 못 찾는 동안 날씨가 한 번도 갱신되지 않았다.
    func testRecentLocationIsUsedOldOneIsNot() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func place(_ age: TimeInterval) -> CLLocation {
            CLLocation(coordinate: .init(latitude: 1, longitude: 2), altitude: 0, horizontalAccuracy: 1, verticalAccuracy: 1,
                       timestamp: now.addingTimeInterval(-age))
        }
        XCTAssertEqual(LocationResolver.fallback(place(6 * 3600), now: now)?.lat, 1)
        XCTAssertEqual(LocationResolver.fallback(place(6 * 3600), now: now)?.lon, 2)
        XCTAssertNil(LocationResolver.fallback(place(13 * 3600), now: now))
        XCTAssertNil(LocationResolver.fallback(nil, now: now))
    }
}
