import CoreLocation
import XCTest
@testable import AchirdCore

/// 실제 TCC·SMAppService 를 부르지 않는 가짜. 요청·설정 열기 호출을 기록만 한다.
@MainActor
private final class FakePermissionSystem: PermissionSystem {
    var readings: [PermissionKind: PermissionReading] = [
        .location: .location(.notDetermined), .screenRecording: .flag(false), .accessibility: .flag(false),
        .inputMonitoring: .flag(false), .loginItem: .loginItem(.notRegistered),
        .systemAudio: .answer(nil),
    ]
    /// 요청하면 시스템이 바로 남기는 답(입력 모니터링은 요청 즉시 "거부"로 기억한다, tccd authValue=0).
    var answersOnRequest: [PermissionKind: PermissionReading] = [:]
    private(set) var requests: [PermissionKind] = []
    private(set) var opened: [PermissionKind] = []

    func read(_ kind: PermissionKind) -> PermissionReading { readings[kind]! }
    func request(_ kind: PermissionKind) {
        requests.append(kind)
        if let answer = answersOnRequest[kind] { readings[kind] = answer }
    }
    /// 실제 구현과 같은 계약: 목록에 다시 올릴 권한은 화면을 열기 전에 요청 API 를 부른다.
    func openSettings(_ kind: PermissionKind) {
        if kind.relistsBeforeOpeningSettings { request(kind) }
        opened.append(kind)
    }
}

@MainActor
final class PermissionTests: XCTestCase {
    // MARK: 상태 판정

    func testFlagReadingUsesAskedLedger() {
        XCTAssertEqual(PermissionState(.flag(true), asked: false), .granted)
        XCTAssertEqual(PermissionState(.flag(true), asked: true), .granted)
        XCTAssertEqual(PermissionState(.flag(false), asked: false), .notDetermined, "아직 요청한 적 없으면 묻지 않음")
        XCTAssertEqual(PermissionState(.flag(false), asked: true), .denied, "요청했는데 아직 없으면 허용 안 됨")
    }

    func testLocationReading() {
        XCTAssertEqual(PermissionState(.location(.notDetermined), asked: true), .notDetermined, "위치는 시스템 값이 진실")
        XCTAssertEqual(PermissionState(.location(.denied), asked: false), .denied)
        XCTAssertEqual(PermissionState(.location(.restricted), asked: false), .denied)
        XCTAssertEqual(PermissionState(.location(.authorizedAlways), asked: false), .granted)
    }

    func testLoginItemReading() {
        XCTAssertEqual(PermissionState(.loginItem(.enabled), asked: false), .granted)
        XCTAssertEqual(PermissionState(.loginItem(.requiresApproval), asked: false), .needsApproval)
        XCTAssertEqual(PermissionState(.loginItem(.notRegistered), asked: false), .notDetermined)
        XCTAssertEqual(PermissionState(.loginItem(.notFound), asked: false), .notDetermined)
    }

    func testLabels() {
        XCTAssertEqual(PermissionState.granted.label(for: .screenRecording), "허용됨")
        XCTAssertEqual(PermissionState.denied.label(for: .screenRecording), "허용 안 됨")
        XCTAssertEqual(PermissionState.notDetermined.label(for: .screenRecording), "아직 묻지 않음")
        XCTAssertEqual(PermissionState.needsApproval.label(for: .loginItem), "승인 필요")
        XCTAssertEqual(PermissionState.notDetermined.label(for: .loginItem), "꺼짐", "로그인 항목은 권한 요청이 아니라 켜기")
    }

    // MARK: 설정 창 단추

    func testSettingsAction() {
        for kind in PermissionKind.allCases {
            XCTAssertEqual(PermissionPolicy.action(for: kind, state: .granted), PermissionAction.none, "\(kind)")
            XCTAssertEqual(PermissionPolicy.action(for: kind, state: .denied), .openSettings, "\(kind)")
        }
        XCTAssertEqual(PermissionPolicy.action(for: .screenRecording, state: .notDetermined), .request)
        XCTAssertEqual(PermissionPolicy.action(for: .location, state: .notDetermined), .request)
        XCTAssertEqual(PermissionPolicy.action(for: .loginItem, state: .notDetermined), PermissionAction.none,
                       "로그인 항목은 일반 화면의 스위치로 켠다")
        XCTAssertEqual(PermissionPolicy.action(for: .loginItem, state: .needsApproval), .openSettings)
    }

    // MARK: 이번에 요청할지

    func testResponseGrantedProceeds() {
        for kind in PermissionKind.allCases {
            for trigger in [PermissionTrigger.featureUse, .userAction] {
                XCTAssertEqual(PermissionPolicy.response(for: kind, state: .granted, trigger: trigger, askedThisSession: true), .proceed)
            }
        }
    }

    func testResponseFirstTimePrompts() {
        for kind in [PermissionKind.location, .screenRecording, .accessibility, .inputMonitoring] {
            for trigger in [PermissionTrigger.featureUse, .userAction] {
                XCTAssertEqual(PermissionPolicy.response(for: kind, state: .notDetermined, trigger: trigger, askedThisSession: false),
                               .prompt, "\(kind) \(trigger)")
            }
        }
    }

    func testResponseRememberedDenialGuidesInsteadOfPrompting() {
        // 시스템이 거부를 기억해 요청 창이 다시 뜨지 않는 권한은 앱 안내 + 설정 열기로 대신한다.
        for kind in [PermissionKind.location, .screenRecording, .inputMonitoring] {
            for trigger in [PermissionTrigger.featureUse, .userAction] {
                XCTAssertEqual(PermissionPolicy.response(for: kind, state: .denied, trigger: trigger, askedThisSession: false),
                               .guide, "\(kind) \(trigger)")
            }
        }
    }

    func testResponseAccessibilityPromptsOncePerSession() {
        // 손쉬운 사용 요청 창은 시스템이 거부를 기억하지 않으므로 이번 실행에 한 번만 띄운다.
        XCTAssertEqual(PermissionPolicy.response(for: .accessibility, state: .denied, trigger: .featureUse, askedThisSession: false), .prompt)
        XCTAssertEqual(PermissionPolicy.response(for: .accessibility, state: .denied, trigger: .featureUse, askedThisSession: true), .quiet,
                       "기능을 쓸 때마다 창을 연타하지 않는다")
        XCTAssertEqual(PermissionPolicy.response(for: .accessibility, state: .denied, trigger: .userAction, askedThisSession: true), .guide,
                       "사용자가 직접 켠 경우엔 조용히 넘기지 않고 안내한다")
    }

    func testResponseLoginItemNeverPrompts() {
        XCTAssertEqual(PermissionPolicy.response(for: .loginItem, state: .needsApproval, trigger: .userAction, askedThisSession: false), .guide)
        XCTAssertEqual(PermissionPolicy.response(for: .loginItem, state: .notDetermined, trigger: .userAction, askedThisSession: false), .guide)
    }

    // MARK: PermissionCenter

    func testCenterPromptsScreenRecordingOnceThenGuides() throws {
        let fake = FakePermissionSystem()
        let center = PermissionCenter(system: fake, defaults: try makeTestDefaults("perm-screen"))
        XCTAssertEqual(center.need(.screenRecording, trigger: .featureUse), .prompt)
        XCTAssertEqual(fake.requests, [.screenRecording])
        XCTAssertEqual(center.state(.screenRecording), .denied, "요청 뒤에도 없으면 허용 안 됨")
        XCTAssertEqual(center.need(.screenRecording, trigger: .featureUse), .guide)
        XCTAssertEqual(fake.requests, [.screenRecording], "두 번째부터는 시스템 창을 부르지 않는다")
        fake.readings[.screenRecording] = .flag(true)
        XCTAssertEqual(center.need(.screenRecording, trigger: .featureUse), .proceed)
        XCTAssertEqual(center.state(.screenRecording), .granted)
    }

    func testCenterRemembersAskedAcrossLaunches() throws {
        let defaults = try makeTestDefaults("perm-ledger")
        let fake = FakePermissionSystem()
        _ = PermissionCenter(system: fake, defaults: defaults).need(.inputMonitoring, trigger: .userAction)
        let relaunched = PermissionCenter(system: fake, defaults: defaults)
        relaunched.refresh()
        XCTAssertEqual(relaunched.state(.inputMonitoring), .denied)
        XCTAssertEqual(relaunched.need(.inputMonitoring, trigger: .userAction), .guide)
        XCTAssertEqual(fake.requests, [.inputMonitoring])
    }

    func testCenterAccessibilitySessionGate() throws {
        let defaults = try makeTestDefaults("perm-ax")
        let fake = FakePermissionSystem()
        let center = PermissionCenter(system: fake, defaults: defaults)
        XCTAssertEqual(center.need(.accessibility, trigger: .featureUse), .prompt)
        XCTAssertEqual(center.need(.accessibility, trigger: .featureUse), .quiet)
        XCTAssertEqual(center.need(.accessibility, trigger: .userAction), .guide)
        XCTAssertEqual(fake.requests, [.accessibility])
        // 다음 실행에서는 다시 한 번 묻는다.
        XCTAssertEqual(PermissionCenter(system: fake, defaults: defaults).need(.accessibility, trigger: .featureUse), .prompt)
        XCTAssertEqual(fake.requests, [.accessibility, .accessibility])
    }

    func testCenterRefreshReadsEveryKind() throws {
        let fake = FakePermissionSystem()
        fake.readings[.location] = .location(.denied)
        fake.readings[.loginItem] = .loginItem(.requiresApproval)
        fake.readings[.accessibility] = .flag(true)
        let center = PermissionCenter(system: fake, defaults: try makeTestDefaults("perm-refresh"))
        center.refresh()
        XCTAssertEqual(center.state(.location), .denied)
        XCTAssertEqual(center.state(.loginItem), .needsApproval)
        XCTAssertEqual(center.state(.accessibility), .granted)
        XCTAssertEqual(center.state(.screenRecording), .notDetermined)
        XCTAssertTrue(fake.requests.isEmpty, "상태 읽기는 요청하지 않는다")
        // 시스템 설정에서 바뀐 값은 다음 refresh 에 보인다.
        fake.readings[.location] = .location(.authorizedAlways)
        center.refresh()
        XCTAssertEqual(center.state(.location), .granted)
    }

    func testCenterPerformSettingsButtons() throws {
        let fake = FakePermissionSystem()
        let center = PermissionCenter(system: fake, defaults: try makeTestDefaults("perm-perform"))
        center.perform(.request, for: .location)
        XCTAssertEqual(fake.requests, [.location])
        center.perform(.openSettings, for: .loginItem)
        center.perform(.none, for: .screenRecording)
        XCTAssertEqual(fake.opened, [.loginItem])
        XCTAssertEqual(fake.requests, [.location], "설정 열기·없음은 요청하지 않는다")
        center.perform(.request, for: .screenRecording)
        XCTAssertEqual(center.state(.screenRecording), .denied, "단추로 요청한 것도 기록한다")
    }

    // MARK: 시스템이 답을 기억하는지 (Task 22)

    func testAnswerReadingIgnoresLedger() {
        // 입력 모니터링은 시스템이 "아직 묻지 않음"까지 알려 준다. 앱의 요청 기록이 시스템과 어긋나도 시스템 값을 따른다.
        XCTAssertEqual(PermissionState(.answer(nil), asked: true), .notDetermined, "기록만 남고 시스템엔 답이 없음(tccutil reset 뒤)")
        XCTAssertEqual(PermissionState(.answer(nil), asked: false), .notDetermined)
        XCTAssertEqual(PermissionState(.answer(false), asked: false), .denied, "시스템이 거부를 기억함")
        XCTAssertEqual(PermissionState(.answer(true), asked: false), .granted)
    }

    func testCenterPromptsWhenLedgerSaysAskedButSystemHasNoAnswer() throws {
        let defaults = try makeTestDefaults("perm-stale")
        defaults.set(["inputMonitoring"], forKey: "PermissionsAsked.v1")
        let fake = FakePermissionSystem()
        fake.readings[.inputMonitoring] = .answer(nil)
        var logged: [[String: String]] = []
        let center = PermissionCenter(system: fake, defaults: defaults, log: { _, fields in logged.append(fields) })
        XCTAssertEqual(center.need(.inputMonitoring, trigger: .userAction), .prompt, "시스템이 답을 모르면 시스템 요청 창")
        XCTAssertEqual(fake.requests, [.inputMonitoring])
        XCTAssertEqual(logged, [["kind": "inputMonitoring", "response": "prompt"]])
    }

    func testCenterGuidesOnlyWhenSystemRemembersAnswer() throws {
        let fake = FakePermissionSystem()
        fake.readings[.inputMonitoring] = .answer(false)
        let center = PermissionCenter(system: fake, defaults: try makeTestDefaults("perm-remembered"))
        XCTAssertEqual(center.need(.inputMonitoring, trigger: .userAction), .guide, "요청 기록이 없어도 시스템이 거부를 기억하면 안내")
        XCTAssertTrue(fake.requests.isEmpty)
    }

    func testSettingsButtonRequestLeavesNeedLine() throws {
        // 2026-11-06 실사용: 권한 화면 "요청"이 입력 모니터링을 요청하고 기록했지만 로그엔 아무 줄도 없었다.
        // 그 뒤 스니펫을 켜면 시스템이 거부를 기억하므로 안내가 맞다. 두 번 다 `need` 줄이 남아야 한다.
        let fake = FakePermissionSystem()
        fake.readings[.inputMonitoring] = .answer(nil)
        fake.answersOnRequest[.inputMonitoring] = .answer(false)
        var logged: [[String: String]] = []
        let center = PermissionCenter(system: fake, defaults: try makeTestDefaults("perm-button-log"),
                                      log: { _, fields in logged.append(fields) })
        center.perform(.request, for: .inputMonitoring)
        XCTAssertEqual(center.state(.inputMonitoring), .denied)
        XCTAssertEqual(center.need(.inputMonitoring, trigger: .userAction), .guide)
        XCTAssertEqual(fake.requests, [.inputMonitoring])
        XCTAssertEqual(logged, [["kind": "inputMonitoring", "response": "prompt"], ["kind": "inputMonitoring", "response": "guide"]])
    }

    func testOpenSettingsMayRequestButIsNotRecorded() throws {
        let fake = FakePermissionSystem()
        let center = PermissionCenter(system: fake, defaults: try makeTestDefaults("perm-open"))
        for kind in [PermissionKind.screenRecording, .accessibility, .inputMonitoring] {
            center.perform(.openSettings, for: kind)
            center.refresh()
            XCTAssertEqual(center.state(kind), .notDetermined, "\(kind): 설정 열기의 요청은 요청 기록에 남기지 않는다")
            XCTAssertEqual(center.need(kind, trigger: .userAction), .prompt, "\(kind)")
        }
        XCTAssertEqual(fake.opened, [.screenRecording, .accessibility, .inputMonitoring])
        XCTAssertEqual(fake.requests, [.screenRecording, .screenRecording, .accessibility, .accessibility,
                                       .inputMonitoring, .inputMonitoring], "목록에 다시 올리는 요청 + need 의 요청")
        XCTAssertFalse(PermissionKind.location.relistsBeforeOpeningSettings)
        XCTAssertFalse(PermissionKind.loginItem.relistsBeforeOpeningSettings)
    }

    func testOpenSettingsLeavesLogLine() throws {
        // 설정 열기는 목록에 다시 올리려고 요청 API 를 부를 수 있다(손쉬운 사용은 실제 요청 창이 뜬다). 그 흔적을 남긴다.
        var events: [String] = []
        var logged: [[String: String]] = []
        let center = PermissionCenter(system: FakePermissionSystem(), defaults: try makeTestDefaults("perm-open-log"),
                                      log: { event, fields in events.append(event); logged.append(fields) })
        center.perform(.openSettings, for: .accessibility)
        center.perform(.openSettings, for: .loginItem)
        XCTAssertEqual(events, ["openSettings", "openSettings"])
        XCTAssertEqual(logged, [["kind": "accessibility"], ["kind": "loginItem"]])
    }

    func testCenterLogsKindAndResponseOnly() throws {
        var logged: [[String: String]] = []
        let center = PermissionCenter(system: FakePermissionSystem(), defaults: try makeTestDefaults("perm-log"),
                                      log: { _, fields in logged.append(fields) })
        _ = center.need(.screenRecording, trigger: .featureUse)
        XCTAssertEqual(logged, [["kind": "screenRecording", "response": "prompt"]])
    }
}
