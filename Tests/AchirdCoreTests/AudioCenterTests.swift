import XCTest
@testable import AchirdCore

// MARK: - Fakes

/// 테스트가 손으로 돌리는 시계.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date

    init(_ t: Date) { self.t = t }

    var now: Date { lock.withLock { t } }

    func advance(_ seconds: TimeInterval) { lock.withLock { t = t.addingTimeInterval(seconds) } }
}

private final class FakeHAL: AudioHAL, @unchecked Sendable {
    private let lock = NSLock()
    private var _snap: AudioSnapshot
    private var _defaults: [String] = []
    private var _leftoverCalls = 0
    private var _snapshots = 0
    private var _handler: (@Sendable (AudioHALChange) -> Void)?

    init(_ snap: AudioSnapshot) { _snap = snap }

    var snap: AudioSnapshot {
        get { lock.withLock { _snap } }
        set { lock.withLock { _snap = newValue } }
    }
    var defaults: [String] { lock.withLock { _defaults } }
    var snapshots: Int { lock.withLock { _snapshots } }
    var leftoverCalls: Int { lock.withLock { _leftoverCalls } }
    var changeHandler: (@Sendable (AudioHALChange) -> Void)? { lock.withLock { _handler } }

    func snapshot() async throws -> AudioSnapshot {
        lock.withLock {
            _snapshots += 1
            return _snap
        }
    }
    func setDefaultOutput(uid: String) async throws { lock.withLock { _defaults.append(uid) } }
    func removeLeftoverAggregates() async -> Int {
        lock.withLock { _leftoverCalls += 1 }
        return 0
    }
    func setChangeHandler(_ h: (@Sendable (AudioHALChange) -> Void)?) { lock.withLock { _handler = h } }
}

private final class FakeSession: TapSessionHandle, @unchecked Sendable {
    let spec: TapSpec
    let device: OutputDevice
    let stats = AudioRenderStats()
    let formatSummary = "f32 2ch"
    let sampleRate = 48_000.0
    let deviceLatencyFrames = 512

    private let lock = NSLock()
    private var _destroyed = false
    private var _retunes: [RenderParams] = []
    private var _retargets: [[UInt32]] = []
    private var _peak: Float
    private var _countsUp: Bool

    init(spec: TapSpec, device: OutputDevice, peak: Float, countsUp: Bool) {
        self.spec = spec
        self.device = device
        _peak = peak
        _countsUp = countsUp
    }

    var destroyed: Bool { lock.withLock { _destroyed } }
    var retunes: [RenderParams] { lock.withLock { _retunes } }
    var retargets: [[UInt32]] { lock.withLock { _retargets } }
    /// 틱마다 호출 수가 느는지. 도중에 끄면 렌더가 멈춘 세션이 된다.
    var countsUp: Bool {
        get { lock.withLock { _countsUp } }
        set { lock.withLock { _countsUp = newValue } }
    }
    var peak: Float {
        get { lock.withLock { _peak } }
        set { lock.withLock { _peak = newValue } }
    }

    /// 렌더 한 틱 분량: 호출 수를 올리고 입력 최댓값을 남긴다.
    func prime() {
        if lock.withLock({ _countsUp }) { stats.countCall() }
        stats.notePeak(peak)
    }

    private var _needsRebuild = false
    var needsRebuild: Bool {
        get { lock.withLock { _needsRebuild } }
        set { lock.withLock { _needsRebuild = newValue } }
    }

    func retarget(processObjects: [UInt32]) async throws { lock.withLock { _retargets.append(processObjects) } }
    func retune(render: RenderParams, eqGains: [Double]?) { lock.withLock { _retunes.append(render) } }
    func destroy() async { lock.withLock { _destroyed = true } }
}

private struct FakeCreateError: Error {}

private final class FakeTapFactory: TapFactory, @unchecked Sendable {
    enum Mode { case ok, fail(AudioHALError), hang, late(TimeInterval) }

    private let lock = NSLock()
    private var _mode: Mode = .ok
    private var _made: [FakeSession] = []
    private var _attempts = 0
    private var _hung: [CheckedContinuation<any TapSessionHandle, any Error>] = []
    private var _hungSpecs: [(TapSpec, OutputDevice)] = []
    private var _peak: Float = 0.5
    private var _countsUp = true

    var mode: Mode {
        get { lock.withLock { _mode } }
        set { lock.withLock { _mode = newValue } }
    }
    var made: [FakeSession] { lock.withLock { _made } }
    var attempts: Int { lock.withLock { _attempts } }
    /// 새로 만드는 세션의 입력 최댓값.
    var peak: Float {
        get { lock.withLock { _peak } }
        set { lock.withLock { _peak = newValue } }
    }
    /// 새로 만드는 세션의 호출 수가 틱마다 느는지.
    var countsUp: Bool {
        get { lock.withLock { _countsUp } }
        set { lock.withLock { _countsUp = newValue } }
    }

    func makeSession(_ spec: TapSpec, device: OutputDevice) async throws -> any TapSessionHandle {
        let mode = lock.withLock { () -> Mode in
            _attempts += 1
            return _mode
        }
        switch mode {
        case .ok: break
        case .fail(let e): throw e
        case .hang:
            return try await withCheckedThrowingContinuation { c in
                lock.withLock {
                    _hung.append(c)
                    _hungSpecs.append((spec, device))
                }
            }
        case .late(let seconds):
            try await Task.sleep(for: .seconds(seconds))
        }
        let s = lock.withLock { FakeSession(spec: spec, device: device, peak: _peak, countsUp: _countsUp) }
        lock.withLock { _made.append(s) }
        return s
    }

    /// 끝나지 않던 만들기를 오류로 끝낸다(테스트 끝 정리).
    func releaseHung() {
        let hung = lock.withLock { () -> [CheckedContinuation<any TapSessionHandle, any Error>] in
            defer {
                _hung = []
                _hungSpecs = []
            }
            return _hung
        }
        hung.forEach { $0.resume(throwing: FakeCreateError()) }
    }

    /// 끝나지 않던 만들기를 성공으로 끝낸다(느린 HAL 이 끝내 세션을 돌려준 경우).
    func finishHung() {
        let hung = lock.withLock { () -> [(CheckedContinuation<any TapSessionHandle, any Error>, FakeSession)] in
            defer {
                _hung = []
                _hungSpecs = []
            }
            let sessions = _hungSpecs.map { FakeSession(spec: $0.0, device: $0.1, peak: _peak, countsUp: _countsUp) }
            _made.append(contentsOf: sessions)
            return Array(zip(_hung, sessions))
        }
        hung.forEach { $0.0.resume(returning: $0.1) }
    }
}

private struct FakeProbe: SystemAudioProbing {
    let result: SystemAudioProbeResult
    func run(ownPID: Int32) async -> SystemAudioProbeResult { result }
}

/// 권한 창을 기다리는 것처럼 느린 시험. 몇 번 돌았는지 센다.
private final class SlowProbe: SystemAudioProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var _runs = 0
    var runs: Int { lock.withLock { _runs } }

    func run(ownPID: Int32) async -> SystemAudioProbeResult {
        lock.withLock { _runs += 1 }
        try? await Task.sleep(for: .milliseconds(100))
        return .granted
    }
}

@MainActor
private final class LogBox {
    var lines: [(event: String, fields: [String: String])] = []

    func events(_ name: String) -> [[String: String]] { lines.filter { $0.event == name }.map(\.fields) }
}

// MARK: - Tests

/// `AudioCenter`: 스냅숏 → 계획 → 적용, 감시, 권한 시험, 볼륨 묶어 저장. 실제 HAL 은 부르지 않는다(모두 가짜).
@MainActor
final class AudioCenterTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 2_000_000)

    private struct Env {
        let center: AudioCenter
        let hal: FakeHAL
        let factory: FakeTapFactory
        let settings: SettingsStore
        let permission: SystemAudioPermissionStore
        let logs: LogBox
        let clock: TestClock
    }

    private static let deviceA = AudioDeviceRecord(id: 1, uid: "A", name: "내장 스피커", transport: .builtIn,
                                                   outputChannels: 2, isHidden: false, nominalSampleRate: 48_000)
    private static let deviceB = AudioDeviceRecord(id: 2, uid: "B", name: "USB DAC", transport: .usb,
                                                   outputChannels: 2, isHidden: false, nominalSampleRate: 44_100)
    private static let deviceAgg = AudioDeviceRecord(id: 3, uid: "Agg", name: "다중 출력", transport: .aggregate,
                                                     outputChannels: 2, isHidden: false, nominalSampleRate: 48_000)

    /// 앱마다 프로세스 하나(objectID 10, 11, …, pid 100, 101, …).
    private static func snapshot(_ ids: [String], running: Bool = true, defaultUID: String? = "A") -> AudioSnapshot {
        let processes = ids.enumerated().map { i, id in
            AudioProcessRecord(objectID: UInt32(10 + i), pid: Int32(100 + i), bundleID: id, isRunningOutput: running,
                               deviceUIDs: [])
        }
        return AudioSnapshot(processes: processes, devices: [deviceA, deviceB, deviceAgg], defaultOutputUID: defaultUID,
                             parents: [:], ownPID: 1)
    }

    private func makeEnv(_ name: String, apps ids: [String] = ["com.x"], defaultUID: String = "A",
                         granted: Bool? = true, enabled: Bool = true, volume: Double? = 0.5,
                         probe: SystemAudioProbeResult = .granted, prober: (any SystemAudioProbing)? = nil,
                         halTimeout: Double = AudioDeadline.halSeconds,
                         saveDelay: Duration = .seconds(60)) throws -> Env {
        let defaults = try makeTestDefaults("audio-center-\(name)")
        let settings = SettingsStore(defaults: defaults)
        settings.settings.audioEnabled = enabled
        if let volume { for id in ids { settings.settings.setAppVolume(volume, for: id) } }
        let permission = SystemAudioPermissionStore(defaults: defaults)
        if let granted { permission.record(granted ? .granted : .timedOut, at: t0) }
        let hal = FakeHAL(Self.snapshot(ids, defaultUID: defaultUID))
        let factory = FakeTapFactory()
        let clock = TestClock(t0)
        let logs = LogBox()
        let running = ids.enumerated().map { i, id in
            RunningAppRecord(pid: Int32(100 + i), bundleID: id, name: id, isRegular: true)
        }
        let center = AudioCenter(hal: hal, taps: factory, probe: prober ?? FakeProbe(result: probe), settings: settings,
                                 permission: permission, runningApps: { running }, now: { clock.now },
                                 log: { logs.lines.append(($0, $1)) }, halTimeout: halTimeout, saveDelay: saveDelay)
        return Env(center: center, hal: hal, factory: factory, settings: settings, permission: permission, logs: logs,
                   clock: clock)
    }

    /// 시계를 1초 올리고, 살아 있는 가짜 세션에 렌더 한 틱 분량을 남긴 뒤 `tick`.
    private func tick(_ env: Env) async {
        env.clock.advance(1)
        env.factory.made.filter { !$0.destroyed }.forEach { $0.prime() }
        await env.center.tick()
    }

    private func waitUntil(_ cond: () -> Bool) async {
        for _ in 0..<200 where !cond() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testNoMutingTapBeforeProbeSucceeds() async throws {
        let env = try makeEnv("no-probe", granted: nil)
        await env.center.refresh()
        XCTAssertTrue(env.factory.made.isEmpty, "시험 tap 이 성공하기 전에는 소리 끄는 tap 을 만들지 않는다")
        XCTAssertEqual(env.factory.attempts, 0)
        XCTAssertEqual(env.center.plan.block, .permission(.notDetermined))
    }

    func testEnableRunsProbeThenCreatesTap() async throws {
        let env = try makeEnv("enable", granted: nil, enabled: false, probe: .granted)
        await env.center.enableAudio()
        XCTAssertTrue(env.settings.settings.audioEnabled)
        XCTAssertEqual(env.permission.answer, true)
        XCTAssertEqual(env.center.permissionState, .granted)
        XCTAssertEqual(env.factory.made.count, 1)
        XCTAssertEqual(env.factory.made.first?.spec.render.gain, 0.5)
        XCTAssertEqual(env.center.sessions.map(\.id), [TapKey(ownerID: "com.x", deviceUID: "A")])
    }

    func testFailedProbeDeniesAndCreatesNothing() async throws {
        let env = try makeEnv("probe-fail", granted: nil, enabled: false, probe: .timedOut)
        await env.center.enableAudio()
        XCTAssertEqual(env.center.permissionState, .denied)
        XCTAssertTrue(env.factory.made.isEmpty)
        XCTAssertTrue(env.center.sessions.isEmpty)
        let probe = try XCTUnwrap(env.logs.events("probe").first)
        XCTAssertEqual(probe["result"], "timedOut")
        XCTAssertNotNil(probe["ms"])
        XCTAssertEqual(Set(probe.keys), ["result", "ms"])
    }

    func testNoOutputProbeLeavesPermissionAlone() async throws {
        let env = try makeEnv("probe-no-output", granted: nil, probe: .failed(stage: "noOutput", status: 0))
        let result = await env.center.runProbe()
        XCTAssertEqual(result, .failed(stage: "noOutput", status: 0))
        XCTAssertNil(env.permission.answer, "기본 출력이 없어 못 돌린 시험은 권한과 무관하다")
        XCTAssertEqual(env.center.permissionState, .notDetermined)
    }

    func testVolumeChangeRetunesWithoutRecreating() async throws {
        let env = try makeEnv("retune")
        await env.center.refresh()
        XCTAssertEqual(env.factory.made.count, 1)
        env.center.setVolume(0.3, for: "com.x")
        XCTAssertEqual(env.center.volume("com.x"), 0.3, accuracy: 1e-9)
        await waitUntil { env.factory.made.first?.retunes.last?.gain == 0.3 }
        XCTAssertEqual(env.factory.made.first?.retunes.last?.gain, 0.3, "볼륨은 세션을 다시 만들지 않고 매개변수만 넘긴다")
        XCTAssertEqual(env.factory.made.count, 1)
        XCTAssertFalse(env.factory.made[0].destroyed)
    }

    func testVolumeSaveIsCoalesced() async throws {
        let env = try makeEnv("save", volume: 0.8)
        await env.center.refresh()
        for v in [0.3, 0.4, 0.5] { env.center.setVolume(v, for: "com.x") }
        XCTAssertEqual(env.settings.settings.appVolumes["com.x"], 0.8, "묶음 시간 전에는 저장값 그대로")
        XCTAssertEqual(env.center.volume("com.x"), 0.5, accuracy: 1e-9, "화면과 계획은 초안을 본다")
        env.center.flushPendingSettings()
        XCTAssertEqual(env.settings.settings.appVolumes["com.x"], 0.5)
    }

    func testVolumeSaveHappensAfterSaveDelay() async throws {
        let env = try makeEnv("save-delay", volume: 0.8, saveDelay: .milliseconds(30))
        env.center.setVolume(0.4, for: "com.x")
        env.center.setMuted(true, for: "com.x")
        XCTAssertEqual(env.settings.settings.appVolumes["com.x"], 0.8)
        await waitUntil { env.settings.settings.appVolumes["com.x"] == 0.4 }
        XCTAssertEqual(env.settings.settings.appVolumes["com.x"], 0.4)
        XCTAssertTrue(env.settings.settings.mutedApps.contains("com.x"))
    }

    func testResetClearsVolumeAndMute() async throws {
        let env = try makeEnv("reset")
        await env.center.refresh()
        env.center.setMuted(true, for: "com.x")
        env.center.reset("com.x")
        XCTAssertNil(env.settings.settings.appVolumes["com.x"])
        XCTAssertFalse(env.settings.settings.mutedApps.contains("com.x"))
        XCTAssertEqual(env.center.volume("com.x"), 1)
        await env.center.settingsChanged()
        XCTAssertTrue(env.factory.made.allSatisfy(\.destroyed), "100% 로 돌린 앱은 tap 이 필요 없다")
    }

    func testDefaultOutputChangeRecreatesOnNewDevice() async throws {
        let env = try makeEnv("default-change")
        await env.center.refresh()
        XCTAssertEqual(env.factory.made.map(\.device.id), ["A"])
        env.hal.snap = Self.snapshot(["com.x"], defaultUID: "B")
        await env.center.handle(.defaultOutput)
        XCTAssertTrue(env.factory.made[0].destroyed, "옛 장치의 tap 은 부순다")
        XCTAssertEqual(env.factory.made.map(\.device.id), ["A", "B"])
        XCTAssertEqual(env.center.sessions.map(\.id), [TapKey(ownerID: "com.x", deviceUID: "B")])
        XCTAssertEqual(env.logs.events("tap.destroy").first?["reason"], "device")
    }

    func testSelectOutputWritesDefault() async throws {
        let env = try makeEnv("select")
        await env.center.refresh()
        let b = try XCTUnwrap(env.center.devices.first { $0.id == "B" })
        await env.center.selectOutput(b)
        XCTAssertEqual(env.hal.defaults, ["B"], "ID 가 아니라 UID 로 쓴다(다시 꽂으면 ID 가 바뀜)")
        XCTAssertEqual(env.logs.events("device.switch"), [["transport": "usb", "ok": "true"]])
    }

    func testCreateFailureRetriesOnceThenHolds() async throws {
        let env = try makeEnv("create-fail")
        env.factory.mode = .fail(AudioHALError(stage: "aggregate.create", status: -50))
        await env.center.refresh()
        XCTAssertEqual(env.factory.attempts, 1)
        XCTAssertNil(env.center.holds.held["com.x"], "첫 실패는 다음 계획 때 한 번 더 시도한다")
        await env.center.refresh()
        XCTAssertEqual(env.factory.attempts, 2)
        XCTAssertEqual(env.center.holds.held["com.x"], .createFailed)
        await env.center.refresh()
        XCTAssertEqual(env.factory.attempts, 2, "보류한 앱은 다시 시도하지 않는다")
        XCTAssertEqual(env.logs.events("tap.error").first, ["stage": "aggregate.create", "status": "-50"])
        XCTAssertEqual(env.logs.events("tap.error").count, 2)
    }

    func testWatchdogRebuildsThenFailsOpen() async throws {
        let env = try makeEnv("watchdog")
        env.factory.countsUp = false
        env.factory.peak = 0.5
        await env.center.refresh()
        for _ in 1...3 { await tick(env) }
        XCTAssertEqual(env.factory.made.count, 2, "두 번 연속 멈추면 한 번 다시 만든다")
        XCTAssertTrue(env.factory.made[0].destroyed)
        XCTAssertFalse(env.factory.made[1].destroyed)
        XCTAssertEqual(env.factory.made.filter(\.destroyed).count, 1)
        for _ in 4...7 { await tick(env) }
        XCTAssertTrue(env.factory.made[1].destroyed, "또 멈추면 부수고 원래 경로로")
        XCTAssertEqual(env.factory.made.count, 2)
        XCTAssertEqual(env.center.holds.held["com.x"], .stalled)
        XCTAssertTrue(env.center.sessions.isEmpty)
        XCTAssertEqual(env.logs.events("watchdog"), [["owner": "com.x", "state": "rebuild"],
                                                     ["owner": "com.x", "state": "failOpen"]])
    }

    /// 첫 세션이 호출 수를 쌓다 멈추면, 다시 만든 세션(호출 수 0 부터)은 첫 감시부터 멈춤으로 센다.
    /// 감시 기준을 0 으로 되돌리지 않으면 첫 관찰이 "늘었음"으로 읽혀 원래 경로로 돌아가는 게 감시 한 번 늦다.
    func testRebuiltSessionIsJudgedStalledFromItsFirstCheck() async throws {
        let env = try makeEnv("watchdog-reset")
        env.factory.countsUp = true
        await env.center.refresh()
        for _ in 1...3 { await tick(env) }
        XCTAssertEqual(env.factory.made[0].stats.callCount, 3)
        env.factory.made[0].countsUp = false
        env.factory.countsUp = false
        for _ in 4...6 { await tick(env) }
        XCTAssertEqual(env.factory.made.count, 1, "한 번 멈춤은 기다린다")
        await tick(env)  // 7: 두 번째 멈춤
        XCTAssertEqual(env.factory.made.count, 2, "두 번 연속 멈추면 한 번 다시 만든다")
        XCTAssertTrue(env.factory.made[0].destroyed)
        for _ in 8...10 { await tick(env) }
        XCTAssertFalse(env.factory.made[1].destroyed)
        await tick(env)  // 11: 새 세션의 두 번째 감시
        XCTAssertTrue(env.factory.made[1].destroyed, "새 세션도 감시 두 번 연속 멈추면 원래 경로로")
        XCTAssertEqual(env.center.holds.held["com.x"], .stalled)
        XCTAssertEqual(env.logs.events("watchdog"), [["owner": "com.x", "state": "rebuild"],
                                                     ["owner": "com.x", "state": "failOpen"]])
    }

    /// 프로세스와 볼륨이 함께 바뀌면 세션을 다시 만들지 않고 retarget 한 뒤 새 매개변수를 넘긴다.
    func testRetargetAlsoAppliesNewParams() async throws {
        let env = try makeEnv("retarget")
        await env.center.refresh()
        XCTAssertEqual(env.factory.made.count, 1)
        var snap = Self.snapshot(["com.x"])
        snap.processes.append(AudioProcessRecord(objectID: 20, pid: 100, bundleID: "com.x", isRunningOutput: true,
                                                 deviceUIDs: []))
        env.hal.snap = snap
        env.settings.settings.setAppVolume(0.3, for: "com.x")
        await env.center.refresh()
        let session = env.factory.made[0]
        XCTAssertEqual(env.factory.made.count, 1)
        XCTAssertFalse(session.destroyed)
        XCTAssertEqual(session.retargets, [[10, 20]])
        XCTAssertEqual(session.retunes.last?.gain, 0.3)
    }

    func testSilenceTripDestroysAndHolds() async throws {
        let env = try makeEnv("silence")
        env.factory.countsUp = true
        env.factory.peak = 0
        await env.center.refresh()
        await tick(env)
        XCTAssertFalse(env.factory.made[0].destroyed)
        await tick(env)
        XCTAssertTrue(env.factory.made[0].destroyed, "소리 내는 중 입력 0 이 2초 이어지면 부순다")
        XCTAssertEqual(env.center.holds.held["com.x"], .silence)
        XCTAssertEqual(env.logs.events("silence"), [["owner": "com.x"]])
        XCTAssertEqual(env.permission.answer, true, "한 앱만으로는 권한을 바꾸지 않는다")
        await tick(env)
        XCTAssertEqual(env.factory.made.count, 1, "보류한 앱은 다시 만들지 않는다")
    }

    /// 일시정지한 동영상처럼 소리를 낸 적 있는 앱의 0 은 권한 문제가 아니다.
    func testSessionThatHeardInputIsNotTrippedBySilence() async throws {
        let env = try makeEnv("silence-after-sound")
        env.factory.peak = 0.5
        await env.center.refresh()
        await tick(env)
        env.factory.made[0].peak = 0
        for _ in 1...4 { await tick(env) }
        XCTAssertFalse(env.factory.made[0].destroyed)
        XCTAssertNil(env.center.holds.held["com.x"])
    }

    func testOutputDeviceChangeReleasesCreateFailedHold() async throws {
        let env = try makeEnv("hold-device-change")
        env.factory.mode = .fail(AudioHALError(stage: "aggregate.create", status: -50))
        await env.center.refresh()
        await env.center.refresh()
        XCTAssertEqual(env.center.holds.held["com.x"], .createFailed)
        env.factory.mode = .ok
        env.hal.snap = Self.snapshot(["com.x"], defaultUID: nil)
        await env.center.refresh()
        XCTAssertEqual(env.center.holds.held["com.x"], .createFailed, "장치가 잠깐 없는 것은 바뀐 것이 아니다")
        env.hal.snap = Self.snapshot(["com.x"], defaultUID: "B")
        await env.center.refresh()
        XCTAssertNil(env.center.holds.held["com.x"])
        XCTAssertEqual(env.factory.made.map(\.device.id), ["B"])
    }

    func testSessionNeedingRebuildIsRecreated() async throws {
        let env = try makeEnv("rebuild-format")
        await env.center.refresh()
        env.factory.made[0].needsRebuild = true
        await tick(env)
        XCTAssertTrue(env.factory.made[0].destroyed)
        XCTAssertEqual(env.factory.made.count, 2)
        XCTAssertNil(env.center.holds.held["com.x"])
        XCTAssertEqual(env.logs.events("tap.destroy").first?["reason"], "format")
    }

    /// 오래 소리 내던 앱이 멈춘 순간부터 유예를 잰다.
    func testGraceStartsWhenSoundStops() async throws {
        let env = try makeEnv("grace-stop")
        await env.center.refresh()
        env.clock.advance(AudioPlanner.graceSeconds * 2)
        await tick(env) // 소리 나는 동안 매초 도는 틱이 마지막 소리 시각을 민다.
        env.hal.snap = Self.snapshot(["com.x"], running: false)
        await env.center.refresh()
        XCTAssertFalse(env.factory.made[0].destroyed)
        env.clock.advance(AudioPlanner.graceSeconds + 1)
        await env.center.refresh()
        XCTAssertTrue(env.factory.made[0].destroyed)
    }

    func testTwoSilentAppsDenyPermission() async throws {
        let env = try makeEnv("silence-two", apps: ["com.x", "com.y"])
        env.factory.peak = 0
        var denials = 0
        env.center.onPermissionDenied = { denials += 1 }
        await env.center.refresh()
        XCTAssertEqual(env.factory.made.count, 2)
        for _ in 1...4 { await tick(env) }
        XCTAssertEqual(env.permission.answer, false)
        XCTAssertEqual(env.center.permissionState, .denied)
        XCTAssertEqual(denials, 1)
        XCTAssertTrue(env.center.sessions.isEmpty)
        XCTAssertTrue(env.factory.made.allSatisfy(\.destroyed))
    }

    /// "다시 확인" 이 권한을 확인해 준 뒤에도 조용한 앱은 권한 문제가 아니다. 안내가 되풀이되지 않는다.
    func testSilentAppsAfterGrantedProbeDoNotDenyAgain() async throws {
        let env = try makeEnv("silence-reprobe", apps: ["com.x", "com.y"])
        env.factory.peak = 0
        var denials = 0
        env.center.onPermissionDenied = { denials += 1 }
        await env.center.refresh()
        for _ in 1...4 { await tick(env) }
        XCTAssertEqual(denials, 1)
        await env.center.runProbe()
        XCTAssertTrue(env.center.holds.ids.isEmpty)
        for _ in 1...5 { await tick(env) }
        XCTAssertEqual(env.factory.made.count, 4, "두 앱 모두 한 번 더 시도한다")
        XCTAssertEqual(env.center.holds.held, ["com.x": .silence, "com.y": .silence])
        XCTAssertTrue(env.center.isBypassed("com.x"))
        XCTAssertEqual(env.permission.answer, true)
        XCTAssertEqual(denials, 1)
    }

    func testNonZeroPeakKeepsPermission() async throws {
        let env = try makeEnv("silence-mixed", apps: ["com.x", "com.y"])
        env.factory.peak = 0
        var denials = 0
        env.center.onPermissionDenied = { denials += 1 }
        await env.center.refresh()
        try XCTUnwrap(env.factory.made.first { $0.spec.ownerID == "com.y" }).peak = 0.3
        for _ in 1...4 { await tick(env) }
        XCTAssertEqual(env.center.holds.held["com.x"], .silence)
        XCTAssertNil(env.center.holds.held["com.y"])
        XCTAssertEqual(env.permission.answer, true)
        XCTAssertEqual(denials, 0)
        XCTAssertEqual(env.center.sessions.map(\.id.ownerID), ["com.y"])
    }

    /// 같은 틱에 두 앱이 무음으로 걸려도 다른 앱 입력이 0 이 아니면 권한은 살아 있다. 0 이 아닌 앱이 앞이든 뒤든.
    func testTwoSilentAppsWithOneSoundingAppKeepPermission() async throws {
        for sounding in ["com.a", "com.zz"] {
            let env = try makeEnv("silence-three-\(sounding)", apps: ["com.a", "com.y", "com.z", "com.zz"].filter {
                $0 == sounding || $0 == "com.y" || $0 == "com.z"
            })
            env.factory.peak = 0
            var denials = 0
            env.center.onPermissionDenied = { denials += 1 }
            await env.center.refresh()
            XCTAssertEqual(env.factory.made.count, 3)
            try XCTUnwrap(env.factory.made.first { $0.spec.ownerID == sounding }).peak = 0.3
            for _ in 1...4 { await tick(env) }
            XCTAssertEqual(env.permission.answer, true, sounding)
            XCTAssertEqual(denials, 0, sounding)
            XCTAssertEqual(env.center.holds.held["com.y"], .silence, sounding)
            XCTAssertEqual(env.center.holds.held["com.z"], .silence, sounding)
            XCTAssertNil(env.center.holds.held[sounding], sounding)
            XCTAssertEqual(env.center.sessions.map(\.id.ownerID), [sounding])
        }
    }

    func testProcessChangesAreSkippedWhileAudioIsOff() async throws {
        let env = try makeEnv("off-processes", enabled: false)
        await env.center.refresh()
        let before = env.hal.snapshots
        await env.center.handle(.processes)
        XCTAssertEqual(env.hal.snapshots, before, "꺼져 있으면 프로세스 변화로 스냅숏을 다시 읽지 않는다")
        await env.center.handle(.devices)
        XCTAssertEqual(env.hal.snapshots, before + 1, "장치 줄은 꺼져 있어도 보이므로 장치 변화는 읽는다")
        await env.center.enableAudio()
        XCTAssertEqual(env.factory.made.count, 1)
        let afterEnable = env.hal.snapshots
        await env.center.handle(.processes)
        XCTAssertEqual(env.hal.snapshots, afterEnable + 1)
    }

    /// 켜기가 부른 시험이 권한 창을 기다리는 동안 "다시 확인" 을 눌러도 시험 장치는 하나다.
    func testConcurrentProbesShareOneRun() async throws {
        let probe = SlowProbe()
        let env = try makeEnv("probe-coalesce", granted: nil, prober: probe)
        async let first = env.center.runProbe()
        async let second = env.center.runProbe()
        let results = await [first, second]
        XCTAssertEqual(results, [.granted, .granted])
        XCTAssertEqual(probe.runs, 1)
        XCTAssertFalse(env.center.probing)
        XCTAssertEqual(env.logs.events("probe").count, 1)
        await env.center.runProbe()
        XCTAssertEqual(probe.runs, 2, "끝난 뒤에 부르면 새로 돈다")
    }

    func testSleepDestroysAllAndWakeReplans() async throws {
        let env = try makeEnv("sleep", apps: ["com.x", "com.y"])
        await env.center.refresh()
        XCTAssertEqual(env.factory.made.count, 2)
        await env.center.willSleep()
        XCTAssertTrue(env.factory.made.allSatisfy(\.destroyed))
        XCTAssertTrue(env.center.sessions.isEmpty)
        XCTAssertEqual(env.logs.events("tap.destroy").filter { $0["reason"] == "sleep" }.count, 2)
        await env.center.didWake()
        XCTAssertEqual(env.factory.made.count, 4)
        XCTAssertEqual(env.center.sessions.count, 2)
    }

    func testDisablingAudioDestroysEverySession() async throws {
        let env = try makeEnv("disable", apps: ["com.x", "com.y"])
        await env.center.refresh()
        XCTAssertEqual(env.factory.made.count, 2)
        await env.center.disableAudio()
        XCTAssertTrue(env.factory.made.allSatisfy(\.destroyed), "끄면 모든 앱 소리가 원래 경로로")
        XCTAssertFalse(env.settings.settings.audioEnabled)
        XCTAssertTrue(env.center.sessions.isEmpty)
        XCTAssertEqual(env.logs.events("tap.destroy").filter { $0["reason"] == "disable" }.count, 2)
        await env.center.refresh()
        XCTAssertEqual(env.factory.made.count, 2)
        XCTAssertEqual(env.center.plan.block, .disabled)
    }

    func testStopDestroysAllSessions() async throws {
        let env = try makeEnv("stop", apps: ["com.x", "com.y"])
        await env.center.start()
        XCTAssertNotNil(env.hal.changeHandler)
        XCTAssertEqual(env.factory.made.count, 2)
        await env.center.stop()
        XCTAssertTrue(env.factory.made.allSatisfy(\.destroyed))
        XCTAssertNil(env.hal.changeHandler)
        XCTAssertTrue(env.center.sessions.isEmpty)
    }

    /// 만들기가 걸린 사이 우편함에 쌓인 옛 계획이 `cut` 뒤에 다시 적용되면 안 된다(끄기·잠자기 때 소리는 원래 경로로).
    private func assertQueuedPlanDiscarded(_ name: String, cut: (AudioCenter) async -> Void) async throws {
        let env = try makeEnv(name)
        env.factory.mode = .hang
        defer { env.factory.releaseHung() }
        let first = Task { await env.center.refresh() }
        await waitUntil { env.factory.attempts == 1 }
        XCTAssertEqual(env.factory.attempts, 1)
        await env.center.refresh()  // 적용 중이라 우편함에만 쌓인다
        await cut(env.center)
        env.factory.mode = .ok
        env.factory.finishHung()
        await first.value
        XCTAssertEqual(env.factory.made.filter { !$0.destroyed }.count, 0, "살아 있는 세션이 없어야 한다")
        XCTAssertTrue(env.center.sessions.isEmpty)
        XCTAssertEqual(env.factory.attempts, 1, "옛 계획으로 다시 만들지 않는다")
    }

    func testQueuedPlanNotAppliedAfterDisable() async throws {
        try await assertQueuedPlanDiscarded("queued-disable") { await $0.disableAudio() }
    }

    func testQueuedPlanNotAppliedAfterSleep() async throws {
        try await assertQueuedPlanDiscarded("queued-sleep") { await $0.willSleep() }
    }

    func testQueuedPlanNotAppliedAfterStop() async throws {
        try await assertQueuedPlanDiscarded("queued-stop") { await $0.stop() }
    }

    func testNoTapsAfterStopEvenOnLateTickOrChange() async throws {
        let env = try makeEnv("stop-late-tick")
        await env.center.start()
        XCTAssertEqual(env.factory.made.count, 1)
        await env.center.stop()
        await tick(env)
        await env.center.handle(.processes)
        XCTAssertEqual(env.factory.made.count, 1, "멈춘 뒤 틱·HAL 변화로 tap 이 되살아나지 않는다")
        XCTAssertTrue(env.center.sessions.isEmpty)
        await env.center.start()
        XCTAssertEqual(env.factory.made.count, 2, "다시 시작하면 만든다")
    }

    func testHungCreationTimesOut() async throws {
        let env = try makeEnv("hung", halTimeout: 0.1)
        env.factory.mode = .hang
        defer { env.factory.releaseHung() }
        await env.center.refresh()
        XCTAssertEqual(env.factory.attempts, 1)
        XCTAssertEqual(env.logs.events("tap.error").first, ["stage": "timeout", "status": "0"])
        await env.center.refresh()
        XCTAssertEqual(env.center.holds.held["com.x"], .createFailed)
        XCTAssertTrue(env.center.sessions.isEmpty)
    }

    func testLateSessionAfterTimeoutIsDestroyed() async throws {
        let env = try makeEnv("late", halTimeout: 0.1)
        env.factory.mode = .late(0.3)
        await env.center.refresh()
        XCTAssertTrue(env.center.sessions.isEmpty)
        try await Task.sleep(for: .milliseconds(500))
        let late = try XCTUnwrap(env.factory.made.first, "가짜 팩토리는 늦게라도 세션을 돌려줬다")
        XCTAssertTrue(late.destroyed, "시간 초과 뒤 만들어진 세션은 추적 없이 남지 않는다")
        XCTAssertTrue(env.center.sessions.isEmpty)
    }

    func testDeadlineReturnsFastResult() async throws {
        let v = try await AudioDeadline.run(seconds: 1, stage: "test") { 7 }
        XCTAssertEqual(v, 7)
        do {
            _ = try await AudioDeadline.run(seconds: 1, stage: "test") { () async throws -> Int in
                throw AudioHALError(stage: "start", status: -1)
            }
            XCTFail("오류가 그대로 와야 한다")
        } catch let e as AudioHALError {
            XCTAssertEqual(e, AudioHALError(stage: "start", status: -1))
        }
    }

    func testPlannerGetsNonVisibleAppsSoGraceApplies() async throws {
        let env = try makeEnv("grace", volume: 1.0)
        var eq = DeviceEQ()
        eq.enabled = true
        eq.setGain(3, band: 5)
        env.settings.settings.eqByDevice["A"] = eq
        await env.center.refresh()
        XCTAssertEqual(env.factory.made.count, 1)
        env.hal.snap = Self.snapshot(["com.x"], running: false)
        env.clock.advance(29)
        await env.center.refresh()
        XCTAssertTrue(env.center.apps.isEmpty, "소리를 멈춘 100% 앱은 화면 목록에서 빠진다")
        XCTAssertFalse(env.factory.made[0].destroyed, "유예 30초 안에는 tap 을 남긴다")
        XCTAssertEqual(env.center.sessions.count, 1)
        env.clock.advance(2)
        await env.center.refresh()
        XCTAssertTrue(env.factory.made[0].destroyed)
        XCTAssertTrue(env.center.sessions.isEmpty)
    }

    func testStartRemovesLeftovers() async throws {
        let env = try makeEnv("leftovers")
        await env.center.start()
        XCTAssertEqual(env.hal.leftoverCalls, 1)
    }

    func testUnsupportedDeviceBlocks() async throws {
        let env = try makeEnv("aggregate", defaultUID: "Agg")
        await env.center.refresh()
        XCTAssertEqual(env.center.plan.block, .unsupportedDevice(.aggregate))
        XCTAssertTrue(env.factory.made.isEmpty)
        XCTAssertTrue(env.center.sessions.isEmpty)
    }

    func testLifecycleLogs() async throws {
        let env = try makeEnv("lifecycle")
        await env.center.refresh()
        XCTAssertEqual(env.logs.events("tap.create"), [["owner": "com.x", "device": "A"]])
        env.center.reset("com.x")
        await env.center.settingsChanged()
        XCTAssertEqual(env.logs.events("tap.destroy"), [["owner": "com.x", "device": "A", "reason": "plan"]])
    }

    func testLogNeverHasVolumeOrPeakValues() async throws {
        let env = try makeEnv("log-privacy", granted: nil, enabled: false, volume: 0.3)
        env.factory.peak = 0.8
        await env.center.enableAudio()
        env.center.setVolume(0.5, for: "com.x")
        await env.center.settingsChanged()
        env.center.flushPendingSettings()
        for _ in 1...3 { await tick(env) }
        env.hal.snap = Self.snapshot(["com.x"], defaultUID: "B")
        await env.center.handle(.defaultOutput)
        let b = try XCTUnwrap(env.center.devices.first { $0.id == "B" })
        await env.center.selectOutput(b)
        env.factory.mode = .fail(AudioHALError(stage: "start", status: -10))
        env.center.setVolume(0.3, for: "com.y")
        await env.center.willSleep()
        await env.center.didWake()
        await env.center.stop()

        XCTAssertFalse(env.logs.lines.isEmpty)
        // 설계 §5.12·Global Constraints 의 이벤트별 키.
        let allowed: [String: Set<String>] = [
            "probe": ["result", "ms"], "tap.create": ["owner", "device"], "tap.destroy": ["owner", "device", "reason"],
            "tap.error": ["stage", "status"], "watchdog": ["owner", "state"], "silence": ["owner"],
            "device.switch": ["transport", "ok"], "format.passthrough": ["channels", "flags"],
        ]
        for line in env.logs.lines {
            XCTAssertTrue(Set(line.fields.keys).isSubset(of: allowed[line.event] ?? []),
                          "\(line.event): \(line.fields.keys.sorted())")
            for value in line.fields.values {
                XCTAssertFalse(["0.3", "0.5", "0.8"].contains(value), "\(line.event) 에 볼륨·피크 값")
            }
        }
    }
}
