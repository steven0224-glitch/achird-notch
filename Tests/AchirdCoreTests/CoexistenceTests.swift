import XCTest
@testable import AchirdCore

final class CoexistenceTests: XCTestCase {
    func testDetectsBoth() {
        let running = ["theboringteam.boringnotch", "com.apple.finder", "com.cshariq.sapphire"]
        XCTAssertEqual(Coexistence.conflicts(running: running), ["Sapphire", "boringNotch"])
    }

    func testNoneRunning() {
        XCTAssertEqual(Coexistence.conflicts(running: ["com.apple.finder"]), [])
    }

    func testNoticeOnlyForNewlyAppearedAppsAndOnlyWhenWarningIsOn() {
        // 시작할 때 이미 떠 있으면 한 번 알린다.
        XCTAssertEqual(Coexistence.notice(previous: [], current: ["boringNotch"], warn: true), "boringNotch 겹침")
        // 같은 앱이 계속 떠 있으면(다른 앱이 실행·종료될 때마다 목록을 다시 읽는다) 다시 알리지 않는다.
        XCTAssertNil(Coexistence.notice(previous: ["boringNotch"], current: ["boringNotch"], warn: true))
        // 하나가 꺼지는 것도 알림 거리가 아니다.
        XCTAssertNil(Coexistence.notice(previous: ["Sapphire", "boringNotch"], current: ["boringNotch"], warn: true))
        // 새로 나타난 것만 이름을 댄다.
        XCTAssertEqual(Coexistence.notice(previous: ["boringNotch"], current: ["Sapphire", "boringNotch"], warn: true), "Sapphire 겹침")
        XCTAssertEqual(Coexistence.notice(previous: [], current: ["Sapphire", "boringNotch"], warn: true), "노치 앱 2개 겹침")
        // 껐다가 다시 켜면 새로 나타난 것이다.
        XCTAssertEqual(Coexistence.notice(previous: [], current: ["Sapphire"], warn: true), "Sapphire 겹침")
        // 경고 설정이 꺼져 있으면 알리지 않는다.
        XCTAssertNil(Coexistence.notice(previous: [], current: ["boringNotch"], warn: false))
        XCTAssertNil(Coexistence.notice(previous: [], current: [], warn: true))
    }
}
