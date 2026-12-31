import XCTest
@testable import AchirdCore

final class LiveActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)
    private let priority: [ActivityKind] = [.fileDrag, .taskProgress, .batteryLow, .tempAlert, .power, .music]
    private func item(_ k: ActivityKind, exp: Date? = nil) -> LiveActivity {
        LiveActivity(kind: k, id: k.rawValue, expiresAt: exp)
    }

    func testPriorityOrder() {
        let r = selectActivity([item(.music), item(.power)], priority: priority, enabled: Set(ActivityKind.allCases), now: now)
        XCTAssertEqual(r?.kind, .power)
    }

    func testDisabledKindSkipped() {
        let r = selectActivity([item(.music), item(.power)], priority: priority,
                               enabled: Set(ActivityKind.allCases).subtracting([.power]), now: now)
        XCTAssertEqual(r?.kind, .music)
    }

    func testExpiredIgnored() {
        let r = selectActivity([item(.power, exp: now.addingTimeInterval(-1)), item(.music)],
                               priority: priority, enabled: Set(ActivityKind.allCases), now: now)
        XCTAssertEqual(r?.kind, .music)
    }

    /// 기본 순위: 곡 변경 띠는 음악 날개보다 위, 전원 변화보다 아래.
    func testDefaultPriorityPutsMusicPeekAboveMusic() {
        let p = AppSettings().activityPriority
        XCTAssertEqual(p, [.fileDrag, .taskProgress, .batteryLow, .tempAlert, .power, .earphone, .musicPeek, .music,
                           .claude, .gemini, .gpt, .camera, .microphone, .caffeine, .timer])
        let all = Set(ActivityKind.allCases)
        XCTAssertEqual(selectActivity([item(.music), item(.musicPeek)], priority: p, enabled: all, now: now)?.kind, .musicPeek)
        XCTAssertEqual(selectActivity([item(.musicPeek), item(.power)], priority: p, enabled: all, now: now)?.kind, .power)
        XCTAssertTrue(AppSettings().enabledActivities.contains(.musicPeek))
    }

    /// 펼친(큰) 동안 보인 곡 변경 띠는 접힌 뒤에도 버린다. 접힌 동안 새로 생긴 띠와 다른 종류는 그대로.
    func testPeekGateDropsPeeksSeenWhileLarge() {
        var gate = PeekGate()
        let music = item(.music)
        let first = LiveActivity(kind: .musicPeek, id: "peek-1", expiresAt: now.addingTimeInterval(3))
        XCTAssertEqual(gate.filter([music, first], notchIsLarge: false), [music, first])
        XCTAssertEqual(gate.filter([music, first], notchIsLarge: true), [music])
        XCTAssertEqual(gate.filter([music, first], notchIsLarge: false), [music])
        let second = LiveActivity(kind: .musicPeek, id: "peek-2", expiresAt: now.addingTimeInterval(3))
        XCTAssertEqual(gate.filter([music, second], notchIsLarge: false), [music, second])
        // 다른 종류는 큰 상태에서도 거르지 않는다.
        XCTAssertEqual(gate.filter([item(.power)], notchIsLarge: true), [item(.power)])
        // 사라진 띠는 잊는다(같은 id 가 다시 오면 새 띠).
        XCTAssertEqual(gate.filter([music], notchIsLarge: false), [music])
        XCTAssertEqual(gate.filter([first], notchIsLarge: false), [first])
    }

    /// 날개 교체 전환의 기준: 곡 변경 띠는 음악 날개를 그대로 쓰므로 같은 값, 나머지는 종류마다 다르다.
    func testWingsIdentityGroupsMusicPeekWithMusic() {
        XCTAssertEqual(ActivityKind.musicPeek.wingsIdentity, .music)
        XCTAssertEqual(ActivityKind.music.wingsIdentity, .music)
        let others = ActivityKind.allCases.filter { $0 != .musicPeek }
        XCTAssertEqual(Set(others.map(\.wingsIdentity)).count, others.count)
    }

    func testEmptyReturnsNil() {
        XCTAssertNil(selectActivity([], priority: priority, enabled: Set(ActivityKind.allCases), now: now))
    }

    /// 카메라·마이크·잠자기 방지는 첫 하나부터 위성 거품: 음악이 없어도 날개에 오르지 않고, 한 활동이 두 곳에 보이지 않는다.
    func testDisplayKeepsSatelliteKindsOutOfTheWing() {
        let p = AppSettings().activityPriority
        let all = Set(ActivityKind.allCases)
        let alone = selectDisplay([item(.caffeine), item(.microphone), item(.camera)], priority: p, enabled: all, now: now)
        XCTAssertNil(alone.wing)
        XCTAssertEqual(alone.satellites.map(\.kind), [.camera, .microphone, .caffeine])
        XCTAssertEqual(selectDisplay([item(.microphone)], priority: p, enabled: all, now: now),
                       ActivityDisplay(wing: nil, satellites: [item(.microphone)]))
        let withMusic = selectDisplay([item(.music), item(.microphone)], priority: p, enabled: all, now: now)
        XCTAssertEqual(withMusic, ActivityDisplay(wing: item(.music), satellites: [item(.microphone)]))
        let withPower = selectDisplay([item(.camera), item(.power), item(.music)], priority: p, enabled: all, now: now)
        XCTAssertEqual(withPower, ActivityDisplay(wing: item(.power), satellites: [item(.camera)]))
        XCTAssertEqual(ActivityKind.allCases.filter(\.isSatellite), [.camera, .microphone, .caffeine, .claude, .gemini, .gpt, .timer])
    }

    /// Claude 도 위성 거품: 날개에 오르지 않고, 기본 순위에서 카메라보다 노치에 가깝다. 순위에 없으면 기본 거품 순서의 끝.
    func testClaudeIsSatelliteKind() {
        XCTAssertEqual(ActivityKind.satelliteKinds, [.camera, .microphone, .caffeine, .claude, .gemini, .gpt, .timer])
        XCTAssertTrue(ActivityKind.claude.isSatellite)
        XCTAssertTrue(ActivityKind.gemini.isSatellite)
        let p = AppSettings().activityPriority
        let all = Set(ActivityKind.allCases)
        let claude = item(.claude)
        XCTAssertEqual(selectDisplay([claude], priority: p, enabled: all, now: now),
                       ActivityDisplay(wing: nil, satellites: [claude]))
        XCTAssertEqual(selectDisplay([item(.camera), claude, item(.music)], priority: p, enabled: all, now: now),
                       ActivityDisplay(wing: item(.music), satellites: [claude, item(.camera)]))
        XCTAssertEqual(selectDisplay([claude, item(.camera)], priority: [], enabled: all, now: now).satellites.map(\.kind),
                       [.camera, .claude])
    }

    /// 거품: 켠 것만, 만료 전인 것만, 종류마다 하나. 순서는 설정 순위(위에 있을수록 노치에 가깝다), 순위에 없는 종류는 뒤에.
    func testSatellitesFollowEnabledExpiryAndPriority() {
        let p = AppSettings().activityPriority
        let all = Set(ActivityKind.allCases)
        let kinds = { (items: [LiveActivity], priority: [ActivityKind], enabled: Set<ActivityKind>) in
            selectDisplay(items, priority: priority, enabled: enabled, now: self.now).satellites.map(\.kind)
        }
        let three = [item(.caffeine), item(.microphone), item(.camera)]
        XCTAssertEqual(kinds(three, p, all.subtracting([.microphone])), [.camera, .caffeine])
        // 시한이 지난 잠자기 방지는 빠지고, 남은 것은 만료 시각째 남는다(도움말의 남은 시간).
        let later = now.addingTimeInterval(60)
        XCTAssertEqual(kinds([item(.caffeine, exp: now.addingTimeInterval(-1)), item(.camera)], p, all), [.camera])
        XCTAssertEqual(selectDisplay([item(.caffeine, exp: later)], priority: p, enabled: all, now: now).satellites,
                       [item(.caffeine, exp: later)])
        // 사용자가 순위를 바꾸면 거품 순서도 따른다.
        XCTAssertEqual(kinds(three, [.caffeine, .music, .camera, .microphone], all), [.caffeine, .camera, .microphone])
        XCTAssertEqual(kinds(three, [.microphone], all), [.microphone, .camera, .caffeine])
        // 같은 종류가 둘이어도 거품은 하나(앞의 것).
        let second = LiveActivity(kind: .camera, id: "camera-2")
        XCTAssertEqual(selectDisplay([item(.camera), second], priority: p, enabled: all, now: now).satellites, [item(.camera)])
        XCTAssertLessThanOrEqual(kinds(three, p, all).count, SatelliteLayout.maxCount)
        XCTAssertEqual(kinds([], p, all), [])
    }

    func testNoticeKnowsWhichAgentSentIt() {
        func agent(_ kind: ActivityKind, _ id: String) -> ActivityKind? { LiveActivity(kind: kind, id: id).agent }
        XCTAssertEqual(agent(.taskProgress, "claude-done-1"), .claude)
        XCTAssertEqual(agent(.taskProgress, "gemini-limit-five_hour"), .gemini)
        XCTAssertEqual(agent(.taskProgress, "gpt-done-1"), .gpt)
        XCTAssertNil(agent(.taskProgress, "timer"))
        XCTAssertNil(agent(.fileDrag, "claude-1"))
    }
}
