import XCTest
@testable import AchirdCore

/// 실제 CoreAudio·CoreMediaIO 대신 값을 손으로 바꾸고 알림을 직접 쏘는 가짜.
@MainActor
private final class FakePrivacySource: PrivacyDeviceSource {
    var camera = false
    var microphone = false
    var observeCalls = 0
    private var onChange: (@MainActor () -> Void)?

    func cameraInUse() -> Bool { camera }
    func microphoneInUse() -> Bool { microphone }

    func startObserving(_ onChange: @escaping @MainActor () -> Void) {
        observeCalls += 1
        self.onChange = onChange
    }

    func fire() { onChange?() }
}

@MainActor
final class PrivacyMonitorTests: XCTestCase {
    func testStartReadsCurrentStateAndFollowsChanges() {
        let source = FakePrivacySource()
        source.microphone = true
        let monitor = PrivacyMonitor(source: source)
        XCTAssertFalse(monitor.microphone) // start 전에는 읽지 않는다.
        monitor.start()
        XCTAssertFalse(monitor.camera)
        XCTAssertTrue(monitor.microphone)
        source.camera = true
        source.microphone = false
        source.fire()
        XCTAssertTrue(monitor.camera)
        XCTAssertFalse(monitor.microphone)
    }

    /// 도우미 프로세스는 바깥 앱 이름으로, 앱이 아닌 프로세스는 이름 없이.
    func testRecorderNameIsTheOuterApp() {
        XCTAssertEqual(HostPrivacySource.appName(executablePath:
            "/Applications/None Such.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"), "None Such")
        XCTAssertNil(HostPrivacySource.appName(executablePath: "/usr/libexec/corespeechd"))
        let named = LiveActivity(kind: .microphone, id: "m", detail: "None Such")
        XCTAssertEqual(SatelliteTooltip.text(for: named, now: Date()), "마이크 사용 중 · None Such")
    }

    func testStartTwiceObservesOnce() {
        let source = FakePrivacySource()
        let monitor = PrivacyMonitor(source: source)
        monitor.start()
        monitor.start()
        XCTAssertEqual(source.observeCalls, 1)
    }

    /// 없음·카메라·마이크·둘 다 → 활동은 카메라, 마이크 순.
    func testActivitiesForEachCombination() {
        let source = FakePrivacySource()
        let monitor = PrivacyMonitor(source: source)
        monitor.start()
        func kinds(camera: Bool, microphone: Bool) -> [ActivityKind] {
            source.camera = camera
            source.microphone = microphone
            source.fire()
            return monitor.activities.map(\.kind)
        }
        XCTAssertEqual(kinds(camera: false, microphone: false), [])
        XCTAssertEqual(kinds(camera: true, microphone: false), [.camera])
        XCTAssertEqual(kinds(camera: false, microphone: true), [.microphone])
        XCTAssertEqual(kinds(camera: true, microphone: true), [.camera, .microphone])
        XCTAssertTrue(monitor.activities.allSatisfy { $0.expiresAt == nil })
        XCTAssertEqual(Set(monitor.activities.map(\.id)).count, 2)
    }

    /// 기본 순위: 카메라 → 마이크 → 잠자기 방지, 셋 다 음악 아래이고 기본 켬. 이 순위가 이제 위성 거품끼리의 순서다
    /// (앞이 노치에 가깝다). `pick` 은 `selectActivity` 단독 순위만 본다 — 앱 화면은 `selectDisplay` 가 위성 종류를 먼저 빼므로
    /// 이 셋은 음악이 없어도 날개에 오르지 않는다(아래 `display` 단언, Task 29).
    func testDefaultPriorityPutsNewKindsBelowMusic() {
        let s = AppSettings()
        XCTAssertEqual(Array(s.activityPriority.suffix(8)), [.music, .claude, .gemini, .gpt, .camera, .microphone, .caffeine, .timer])
        XCTAssertTrue(s.enabledActivities.isSuperset(of: [.camera, .microphone, .caffeine]))
        let now = Date()
        func pick(_ kinds: [ActivityKind]) -> ActivityKind? {
            selectActivity(kinds.map { LiveActivity(kind: $0, id: $0.rawValue) }, priority: s.activityPriority,
                           enabled: s.enabledActivities, now: now)?.kind
        }
        XCTAssertEqual(pick([.caffeine, .microphone, .camera, .music]), .music)
        XCTAssertEqual(pick([.caffeine, .microphone, .camera]), .camera)
        XCTAssertEqual(pick([.caffeine, .microphone]), .microphone)
        XCTAssertEqual(pick([.caffeine]), .caffeine)
        XCTAssertEqual(pick([.caffeine, .power]), .power)
        func display(_ kinds: [ActivityKind]) -> (wing: ActivityKind?, bubbles: [ActivityKind]) {
            let d = selectDisplay(kinds.map { LiveActivity(kind: $0, id: $0.rawValue) }, priority: s.activityPriority,
                                  enabled: s.enabledActivities, now: now)
            return (d.wing?.kind, d.satellites.map(\.kind))
        }
        XCTAssertNil(display([.caffeine, .microphone, .camera]).wing)
        XCTAssertEqual(display([.caffeine, .microphone, .camera]).bubbles, [.camera, .microphone, .caffeine])
        XCTAssertNil(display([.caffeine]).wing)
        XCTAssertEqual(display([.caffeine, .microphone, .camera, .music]).wing, .music)
        XCTAssertEqual(display([.caffeine, .microphone, .camera, .music]).bubbles, [.camera, .microphone, .caffeine])
        XCTAssertEqual(display([.caffeine, .power]).wing, .power)
        XCTAssertEqual(display([.caffeine, .power]).bubbles, [.caffeine])
    }
}
