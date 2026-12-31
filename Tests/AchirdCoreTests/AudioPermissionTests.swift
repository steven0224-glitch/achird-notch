import XCTest
@testable import AchirdCore

/// "시스템 오디오 녹음" 권한. 시스템 API 가 없어 시험 tap 결과를 UserDefaults 에 남긴 값이 권한 상태다(실제 tap 은 돌리지 않는다).
@MainActor
final class AudioPermissionTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func state(_ store: SystemAudioPermissionStore) -> PermissionState {
        PermissionState(.answer(store.answer), asked: false)
    }

    func testSystemAudioCopy() {
        XCTAssertEqual(PermissionKind.systemAudio.title, "시스템 오디오 녹음")
        XCTAssertEqual(PermissionKind.systemAudio.usedBy, "오디오(앱별 볼륨·EQ·서라운드·8D)")
        XCTAssertEqual(PermissionKind.systemAudio.settingsURL?.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")
        XCTAssertFalse(PermissionKind.systemAudio.relistsBeforeOpeningSettings)
        XCTAssertTrue(PermissionKind.systemAudio.hasSystemPrompt)
        XCTAssertTrue(PermissionKind.systemAudio.systemRemembersAnswer)
        XCTAssertEqual(PermissionKind.screenRecording.title, "화면 및 시스템 오디오 녹음", "화면 기록 권한은 그대로")
        XCTAssertEqual(PermissionKind.allCases.last, .systemAudio, "병합 규칙: 새 값은 끝에")
    }

    func testNoRecordIsNotDetermined() throws {
        let store = SystemAudioPermissionStore(defaults: try makeTestDefaults("audio-perm-none"))
        XCTAssertNil(store.answer)
        XCTAssertNil(store.lastResult)
        XCTAssertNil(store.lastAt)
        XCTAssertEqual(state(store), .notDetermined)
    }

    func testGrantedProbeIsGranted() throws {
        let store = SystemAudioPermissionStore(defaults: try makeTestDefaults("audio-perm-granted"))
        store.record(.granted, at: t0)
        XCTAssertEqual(store.answer, true)
        XCTAssertEqual(store.lastResult, .granted)
        XCTAssertEqual(store.lastAt, t0)
        XCTAssertEqual(state(store), .granted)
    }

    func testTimedOutProbeIsDenied() throws {
        let store = SystemAudioPermissionStore(defaults: try makeTestDefaults("audio-perm-timeout"))
        store.record(.timedOut, at: t0)
        XCTAssertEqual(store.answer, false)
        XCTAssertEqual(store.lastResult, .timedOut)
        XCTAssertEqual(state(store), .denied)
    }

    func testFailedProbeIsDenied() throws {
        let store = SystemAudioPermissionStore(defaults: try makeTestDefaults("audio-perm-failed"))
        store.record(.granted, at: t0)
        store.record(.failed(stage: "start", status: -50), at: t0.addingTimeInterval(5))
        XCTAssertEqual(store.answer, false)
        XCTAssertEqual(store.lastResult, .failed(stage: "start", status: -50))
        XCTAssertEqual(store.lastAt, t0.addingTimeInterval(5))
        XCTAssertEqual(state(store), .denied)
    }

    func testSilenceDenialOverridesGrant() throws {
        let store = SystemAudioPermissionStore(defaults: try makeTestDefaults("audio-perm-silence"))
        store.record(.granted, at: t0)
        store.recordSilenceDenial(at: t0.addingTimeInterval(60))
        XCTAssertEqual(store.answer, false)
        XCTAssertNil(store.lastResult, "무음 감시는 시험 결과가 아니다")
        XCTAssertEqual(store.lastAt, t0.addingTimeInterval(60))
        XCTAssertEqual(state(store), .denied)
        store.record(.granted, at: t0.addingTimeInterval(120))
        XCTAssertEqual(store.answer, true, "다시 확인한 시험이 성공하면 허용")
    }

    func testTwoStoresShareDefaults() throws {
        let defaults = try makeTestDefaults("audio-perm-shared")
        let a = SystemAudioPermissionStore(defaults: defaults)
        let b = SystemAudioPermissionStore(defaults: defaults)
        a.record(.granted, at: t0)
        XCTAssertEqual(b.answer, true)
        XCTAssertEqual(b.lastResult, .granted)
        b.record(.failed(stage: "create", status: 1852797029), at: t0.addingTimeInterval(1))
        XCTAssertEqual(a.answer, false)
        XCTAssertEqual(a.lastResult, .failed(stage: "create", status: 1852797029))
        XCTAssertNotNil(defaults.data(forKey: SystemAudioPermissionStore.key))
        XCTAssertEqual(SystemAudioPermissionStore.key, "SystemAudioProbe.v1")
    }

    func testCorruptRecordIsNotDetermined() throws {
        let defaults = try makeTestDefaults("audio-perm-corrupt")
        defaults.set(Data("nope".utf8), forKey: SystemAudioPermissionStore.key)
        XCTAssertNil(SystemAudioPermissionStore(defaults: defaults).answer)
    }

    func testLogNames() {
        XCTAssertEqual(SystemAudioProbeResult.granted.logName, "granted")
        XCTAssertEqual(SystemAudioProbeResult.failed(stage: "start", status: 1).logName, "failed")
        XCTAssertEqual(SystemAudioProbeResult.timedOut.logName, "timedOut")
    }

    func testDeniedSystemAudioGuides() {
        XCTAssertEqual(PermissionPolicy.response(for: .systemAudio, state: .denied, trigger: .userAction, askedThisSession: false),
                       .guide)
        XCTAssertEqual(PermissionPolicy.action(for: .systemAudio, state: .notDetermined), .request)
    }
}
