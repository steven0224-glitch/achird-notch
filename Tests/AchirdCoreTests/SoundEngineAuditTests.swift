import CoreAudio
import XCTest
@testable import AchirdCore

private final class AuditBufferList {
    let list: UnsafeMutableAudioBufferListPointer
    private var storage: [UnsafeMutableRawPointer] = []

    init(buffers: Int, channelsPerBuffer: Int, frames: Int, bytesPerSample: Int = 4) {
        list = AudioBufferList.allocate(maximumBuffers: max(buffers, 1))
        list.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(buffers)
        for i in 0..<buffers {
            let bytes = frames * channelsPerBuffer * bytesPerSample
            let p = UnsafeMutableRawPointer.allocate(byteCount: max(bytes, 16), alignment: 16)
            memset(p, 0, max(bytes, 16))
            storage.append(p)
            list[i] = AudioBuffer(mNumberChannels: UInt32(channelsPerBuffer), mDataByteSize: UInt32(bytes), mData: p)
        }
    }

    deinit {
        storage.forEach { $0.deallocate() }
        free(list.unsafeMutablePointer)
    }

    var pointer: UnsafeMutablePointer<AudioBufferList> { list.unsafeMutablePointer }

    func floats(_ i: Int) -> UnsafeMutableBufferPointer<Float> {
        let b = list[i]
        return UnsafeMutableBufferPointer(start: b.mData!.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4)
    }
}

private final class GatedSession: TapSessionHandle, @unchecked Sendable {
    let stats = AudioRenderStats()
    let formatSummary = "f32 2ch"
    let sampleRate = 48_000.0
    let deviceLatencyFrames = 512
    let needsRebuild = false

    private let lock = NSLock()
    private var _destroyed = false
    private let onDestroyStart: (@Sendable () async -> Void)?

    init(onDestroyStart: (@Sendable () async -> Void)? = nil) {
        self.onDestroyStart = onDestroyStart
    }

    var destroyed: Bool { lock.withLock { _destroyed } }

    func retarget(processObjects: [UInt32]) async throws {}
    func retune(render: RenderParams, eqGains: [Double]?) {}
    func destroy() async {
        if let onDestroyStart { await onDestroyStart() }
        lock.withLock { _destroyed = true }
    }
}

private final class GatedFactory: TapFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var _made: [(TapSpec, GatedSession)] = []
    private var _blockOwner: String?
    private var _destroyDidStart = false
    private var _destroyStarted: CheckedContinuation<Void, Never>?
    private var _destroyRelease: CheckedContinuation<Void, Never>?

    var made: [(TapSpec, GatedSession)] { lock.withLock { _made } }

    func blockFirstDestroy(for owner: String) {
        lock.withLock {
            _blockOwner = owner
            _destroyDidStart = false
        }
    }

    func waitDestroyStarted() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let already = lock.withLock { () -> Bool in
                if _destroyDidStart { return true }
                _destroyStarted = c
                return false
            }
            if already { c.resume() }
        }
    }

    func releaseDestroy() {
        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { _destroyRelease = nil }
            return _destroyRelease
        }
        c?.resume()
    }

    func makeSession(_ spec: TapSpec, device: OutputDevice) async throws -> any TapSessionHandle {
        let shouldBlock = lock.withLock { () -> Bool in
            guard _blockOwner == spec.ownerID else { return false }
            _blockOwner = nil
            return true
        }
        let onStart: (@Sendable () async -> Void)? = shouldBlock ? { @Sendable [weak self] in
            guard let self else { return }
            await withCheckedContinuation { (release: CheckedContinuation<Void, Never>) in
                let started = self.lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    self._destroyDidStart = true
                    self._destroyRelease = release
                    defer { self._destroyStarted = nil }
                    return self._destroyStarted
                }
                started?.resume()
            }
        } : nil
        let session = GatedSession(onDestroyStart: onStart)
        lock.withLock { _made.append((spec, session)) }
        return session
    }
}

private final class StaticHAL: AudioHAL, @unchecked Sendable {
    let snap: AudioSnapshot
    init(_ snap: AudioSnapshot) { self.snap = snap }
    func snapshot() async throws -> AudioSnapshot { snap }
    func setDefaultOutput(uid: String) async throws {}
    func removeLeftoverAggregates() async -> Int { 0 }
    func setChangeHandler(_ h: (@Sendable (AudioHALChange) -> Void)?) {}
}

private struct GrantedProbe: SystemAudioProbing {
    func run(ownPID: Int32) async -> SystemAudioProbeResult { .granted }
}

final class SoundEngineAuditTests: XCTestCase {
    private let fs = 48_000.0

    private func float32(_ channels: Int, interleaved: Bool = true, sampleRate: Double = 48_000) -> AudioBufferFormat {
        AudioBufferFormat(
            formatID: kAudioFormatLinearPCM,
            formatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | (interleaved ? 0 : kAudioFormatFlagIsNonInterleaved),
            bitsPerChannel: 32,
            channelsPerFrame: UInt32(channels),
            sampleRate: sampleRate
        )
    }

    func testRenderChainPeakDoesNotCrashWhenTapBufferExceedsInputCount() {
        let c1 = RenderChain(input: float32(2), output: float32(2), tapBuffer: 1)
        let emptyIn = AuditBufferList(buffers: 0, channelsPerBuffer: 2, frames: 256)
        let out1 = AuditBufferList(buffers: 1, channelsPerBuffer: 2, frames: 256)
        for i in 0..<out1.floats(0).count { out1.floats(0)[i] = 0.5 }
        c1.render(input: UnsafePointer(emptyIn.pointer), output: out1.pointer)
        XCTAssertTrue(out1.floats(0).allSatisfy { $0 == 0 })

        let c2 = RenderChain(input: float32(2), output: float32(2), tapBuffer: 2)
        let shortIn = AuditBufferList(buffers: 1, channelsPerBuffer: 2, frames: 256)
        let out2 = AuditBufferList(buffers: 1, channelsPerBuffer: 2, frames: 256)
        for i in 0..<out2.floats(0).count { out2.floats(0)[i] = 0.5 }
        c2.render(input: UnsafePointer(shortIn.pointer), output: out2.pointer)
        XCTAssertTrue(out2.floats(0).allSatisfy { $0 == 0 })
    }

    func testRenderChainFullZeroesExtraOutputBuffers() {
        let c = RenderChain(input: float32(2), output: float32(2))
        let inp = AuditBufferList(buffers: 1, channelsPerBuffer: 2, frames: 256)
        for i in 0..<inp.floats(0).count { inp.floats(0)[i] = 0.3 }
        // 출력 스트림이 2개인 장치: 0번 버퍼만 스테레오 출력, 1번 버퍼는 0으로 비워져야 한다.
        let out = AuditBufferList(buffers: 2, channelsPerBuffer: 2, frames: 256)
        for i in 0..<out.floats(1).count { out.floats(1)[i] = 0.25 }
        c.render(input: UnsafePointer(inp.pointer), output: out.pointer)
        XCTAssertTrue(out.floats(1).allSatisfy { $0 == 0 })
    }

    func testRenderChainSetSampleRateClearsEQState() {
        let c = RenderChain(input: float32(2), output: float32(2))
        var gains = AudioEQ.flat
        gains[3] = 12
        c.setEQ(gains: gains)

        let inp = AuditBufferList(buffers: 1, channelsPerBuffer: 2, frames: 512)
        let out = AuditBufferList(buffers: 1, channelsPerBuffer: 2, frames: 512)
        for f in 0..<512 {
            let v = 0.5 * sinf(2 * .pi * 40 * Float(f) / 48_000)
            inp.floats(0)[2 * f] = v
            inp.floats(0)[2 * f + 1] = v
        }
        for _ in 0..<10 { c.render(input: UnsafePointer(inp.pointer), output: out.pointer) }

        c.setSampleRate(96_000)
        c.setEQ(gains: gains)
        let silence = AuditBufferList(buffers: 1, channelsPerBuffer: 2, frames: 512)
        c.render(input: UnsafePointer(silence.pointer), output: out.pointer)
        XCTAssertTrue(out.floats(0).allSatisfy { $0 == 0 }, "샘플레이트 변경 뒤 이전 필터 지연 잔향이 남아 있으면 안 된다")
    }

    @MainActor func testWakeDuringSleepDestroyDoesNotDropSecondSession() async throws {
        let defaults = try makeTestDefaults("r11-sleep-wake-race")
        let settings = SettingsStore(defaults: defaults)
        settings.settings.audioEnabled = true
        settings.settings.setAppVolume(0.5, for: "com.a")
        settings.settings.setAppVolume(0.5, for: "com.b")
        let perm = SystemAudioPermissionStore(defaults: defaults)
        perm.record(.granted, at: Date(timeIntervalSince1970: 1_000))

        let dev = AudioDeviceRecord(id: 1, uid: "A", name: "Speaker", transport: .builtIn,
                                    outputChannels: 2, isHidden: false, nominalSampleRate: 48_000)
        let snap = AudioSnapshot(
            processes: [
                AudioProcessRecord(objectID: 10, pid: 100, bundleID: "com.a", isRunningOutput: true, deviceUIDs: []),
                AudioProcessRecord(objectID: 11, pid: 101, bundleID: "com.b", isRunningOutput: true, deviceUIDs: []),
            ],
            devices: [dev], defaultOutputUID: "A", parents: [:], ownPID: 1
        )
        let factory = GatedFactory()
        let center = AudioCenter(
            hal: StaticHAL(snap), taps: factory, probe: GrantedProbe(), settings: settings, permission: perm,
            runningApps: {
                [RunningAppRecord(pid: 100, bundleID: "com.a", name: "A", isRegular: true),
                 RunningAppRecord(pid: 101, bundleID: "com.b", name: "B", isRegular: true)]
            },
            now: { Date(timeIntervalSince1970: 2_000) }, log: { _, _ in }
        )

        factory.blockFirstDestroy(for: "com.a")
        await center.refresh()
        XCTAssertEqual(center.sessions.map(\.id.ownerID), ["com.a", "com.b"])

        let sleepTask = Task { await center.willSleep() }
        await factory.waitDestroyStarted()

        // 첫 세션 해체가 끝나기 전에 깨어나도 두 번째 앱의 구 세션을 살아 있다고 착각해 빠뜨리지 않는다.
        let wakeTask = Task { await center.didWake() }
        await wakeTask.value
        factory.releaseDestroy()
        await sleepTask.value

        XCTAssertEqual(center.sessions.map(\.id.ownerID), ["com.a", "com.b"])
        let oldSessions = factory.made.prefix(2).map(\.1)
        let newSessions = factory.made.suffix(2).map(\.1)
        XCTAssertEqual(factory.made.count, 4)
        XCTAssertTrue(oldSessions.allSatisfy(\.destroyed))
        XCTAssertTrue(newSessions.allSatisfy { !$0.destroyed })
    }

    @MainActor func testRapidDisableThenEnableDuringDestroyKeepsAllSessions() async throws {
        let defaults = try makeTestDefaults("r11-toggle-race")
        let settings = SettingsStore(defaults: defaults)
        settings.settings.audioEnabled = true
        settings.settings.setAppVolume(0.5, for: "com.a")
        settings.settings.setAppVolume(0.5, for: "com.b")
        let perm = SystemAudioPermissionStore(defaults: defaults)
        perm.record(.granted, at: Date(timeIntervalSince1970: 1_000))

        let dev = AudioDeviceRecord(id: 1, uid: "A", name: "Speaker", transport: .builtIn,
                                    outputChannels: 2, isHidden: false, nominalSampleRate: 48_000)
        let snap = AudioSnapshot(
            processes: [
                AudioProcessRecord(objectID: 10, pid: 100, bundleID: "com.a", isRunningOutput: true, deviceUIDs: []),
                AudioProcessRecord(objectID: 11, pid: 101, bundleID: "com.b", isRunningOutput: true, deviceUIDs: []),
            ],
            devices: [dev], defaultOutputUID: "A", parents: [:], ownPID: 1
        )
        let factory = GatedFactory()
        let center = AudioCenter(
            hal: StaticHAL(snap), taps: factory, probe: GrantedProbe(), settings: settings, permission: perm,
            runningApps: {
                [RunningAppRecord(pid: 100, bundleID: "com.a", name: "A", isRegular: true),
                 RunningAppRecord(pid: 101, bundleID: "com.b", name: "B", isRegular: true)]
            },
            now: { Date(timeIntervalSince1970: 2_000) }, log: { _, _ in }
        )

        factory.blockFirstDestroy(for: "com.a")
        await center.refresh()
        let disableTask = Task { await center.disableAudio() }
        await factory.waitDestroyStarted()

        let enableTask = Task { await center.enableAudio() }
        await enableTask.value
        factory.releaseDestroy()
        await disableTask.value

        XCTAssertEqual(center.sessions.map(\.id.ownerID), ["com.a", "com.b"])
        XCTAssertEqual(factory.made.count, 4)
        XCTAssertTrue(factory.made.prefix(2).allSatisfy { $0.1.destroyed })
        XCTAssertTrue(factory.made.suffix(2).allSatisfy { !$0.1.destroyed })
    }
}
