// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/audio/PerAppVolume/AppVolumeTap.swift (GPL-3.0)
// 앱 하나의 tap·집합 장치·IOProc 생명주기(설계 §5.5). Atoll 에서 가져온 것: 집합 장치가 살아난 뒤 시작, 해체 순서.
// HAL 호출과 아래 HAL 상태(tap·집합 장치·IOProc ID·설명·리스너)는 `CoreAudioHAL.queue` 에서만 만진다.
// IOProc 블록은 `chain.render` 만 부른다(실시간 규칙은 `RenderChain.swift` 머리 주석). 그래서 `@unchecked Sendable`.
import AchirdCore
import CoreAudio
import Foundation
import Synchronization

final class TapSession: TapSessionHandle, @unchecked Sendable {
    static let aliveWaitSeconds = 2.0
    /// 렌더 밖 EQ 설계 큐.
    static let designQueue = DispatchQueue(label: "local.achird.notch.audio.eq", qos: .userInitiated)

    let formatSummary: String
    var stats: AudioRenderStats { chain.stats }
    var sampleRate: Double { device.withLock { $0.sampleRate } }
    var deviceLatencyFrames: Int { device.withLock { $0.latencyFrames } }

    private let chain: RenderChain
    private let ioQueue: DispatchQueue
    private let log: @Sendable (String, [String: String]) -> Void
    var needsRebuild: Bool { layoutChanged.load(ordering: .relaxed) }

    private let eqGains: Mutex<[Double]?>
    private let layoutChanged = Atomic<Bool>(false)
    /// 사슬을 만들 때의 첫 출력 스트림 형식.
    private let outputFormat: AudioBufferFormat
    private let device: Mutex<(sampleRate: Double, latencyFrames: Int)>

    // 아래는 HAL 큐 전용.
    private let tapDescription: CATapDescription
    private let tapID: AudioObjectID
    private let aggregateID: AudioObjectID
    private let procID: AudioDeviceIOProcID
    private var rateListener: AudioObjectPropertyListenerBlock?
    private var destroyed = false

    private init(spec: TapSpec, made: HALTap.Made, chain: RenderChain, procID: AudioDeviceIOProcID, ioQueue: DispatchQueue,
                 formatSummary: String, outputFormat: AudioBufferFormat, sampleRate: Double, log: @escaping @Sendable (String, [String: String]) -> Void) {
        tapDescription = made.description
        tapID = made.tapID
        aggregateID = made.aggregateID
        self.chain = chain
        self.procID = procID
        self.ioQueue = ioQueue
        self.formatSummary = formatSummary
        self.outputFormat = outputFormat
        self.log = log
        eqGains = Mutex(spec.eqGains)
        device = Mutex((sampleRate, 0))
    }

    // MARK: - Make

    static func make(spec: TapSpec, device: OutputDevice,
                     log: @escaping @Sendable (String, [String: String]) -> Void) async throws -> TapSession {
        let session = try await CoreAudioHAL.run { try build(spec: spec, outputUID: device.id, log: log) }
        do {
            try await session.waitUntilAlive()
            try await CoreAudioHAL.run { try session.start() }
        } catch {
            await session.destroy()
            throw error
        }
        return session
    }

    /// 만들기 1-4(HAL 큐). 실패하면 만든 것만 거꾸로 지우고 던진다.
    private static func build(spec: TapSpec, outputUID: String,
                              log: @escaping @Sendable (String, [String: String]) -> Void) throws -> TapSession {
        let made = try HALTap.create(.app(ownerID: spec.ownerID, processObjects: spec.processObjects), outputUID: outputUID)
        let ioQueue = DispatchQueue(label: "local.achird.notch.audio.io", qos: .userInteractive)
        func fail(_ stage: String, _ status: OSStatus) -> AudioHALError {
            HALTap.tearDown(tap: made.tapID, aggregate: made.aggregateID, proc: nil, ioQueue: ioQueue)
            return AudioHALError(stage: stage, status: status)
        }

        let input: AudioStreamBasicDescription
        let output: AudioStreamBasicDescription
        let aggregateInputs: [AudioBufferFormat]
        let deviceInputs: [AudioBufferFormat]
        do throws(AudioHALError) {
            input = try HALProp.get(made.tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription(), stage: "format")
            output = try firstOutputFormat(made.aggregateID)
            aggregateInputs = try HALTap.inputFormats(made.aggregateID)
            deviceInputs = try HALTap.inputFormats(try HALProp.device(uid: outputUID, stage: "format"))
        } catch {
            throw fail(error.stage, error.status)
        }
        // IO 는 집합 장치 시계로 돌므로 처리 사슬의 샘플레이트도 출력 쪽을 따른다.
        let inFormat = HALTap.streamFormat(input, sampleRate: output.mSampleRate)
        let outFormat = HALTap.streamFormat(output)
        // 출력 장치의 입력(마이크) 스트림을 tap 으로 읽으면 앱은 무음인데 원래 소리는 꺼져 있다. 못 가리면 만들지 않는다.
        guard let tapBuffer = AudioTapStreams.firstBuffer(aggregateInputs: aggregateInputs, deviceInputs: deviceInputs,
                                                          tap: inFormat) else { throw fail("format", 0) }
        let chain = RenderChain(input: inFormat, output: outFormat, tapBuffer: tapBuffer)
        if chain.path == .passthrough {
            log("format.passthrough", ["channels": "\(inFormat.channels)/\(outFormat.channels)",
                                       "flags": "\(input.mFormatFlags)/\(output.mFormatFlags)"])
            // 채널 배치가 다른 바이트 복사는 잡음이다. tap 을 만들지 않아 원래 경로에 둔다.
            guard RenderPath.canRender(input: inFormat, output: outFormat) else { throw fail("format", 0) }
        }
        chain.setParams(spec.render)
        chain.setEQ(gains: spec.eqGains)

        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, made.aggregateID, ioQueue) { [chain] _, input, _, output, _ in
            chain.render(input: input, output: output)
        }
        guard status == noErr, let procID else { throw fail("ioproc", status) }
        return TapSession(spec: spec, made: made, chain: chain, procID: procID, ioQueue: ioQueue,
                          formatSummary: "\(describe(inFormat)) → \(describe(outFormat)) · \(chain.path)",
                          outputFormat: outFormat, sampleRate: output.mSampleRate, log: log)
    }

    /// 첫 출력 스트림 형식(HAL 큐).
    private static func firstOutputFormat(_ aggregate: AudioObjectID) throws(AudioHALError) -> AudioStreamBasicDescription {
        let streams: [AudioStreamID] = try HALProp.array(aggregate, kAudioDevicePropertyStreams,
                                                         scope: kAudioObjectPropertyScopeOutput, stage: "format")
        guard let first = streams.first else { throw AudioHALError(stage: "format", status: 0) }
        return try HALProp.get(first, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription(), stage: "format")
    }

    private static func describe(_ f: AudioBufferFormat) -> String {
        "\(f.isFloat32 ? "f32" : "pcm") \(f.channels)ch\(f.isInterleaved ? "" : " planar")"
    }

    /// 집합 장치가 살아나기 전에 시작하면 원래 소리는 이미 꺼졌는데 무음만 온다(F9).
    private func waitUntilAlive() async throws {
        let aggregate = aggregateID
        let deadline = ContinuousClock.now + .seconds(Self.aliveWaitSeconds)
        while true {
            let alive = try await CoreAudioHAL.run {
                ((try? HALProp.get(aggregate, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) ?? 0) != 0
            }
            if alive { return }
            guard ContinuousClock.now < deadline else { throw AudioHALError(stage: "alive", status: 0) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 만들기 5(HAL 큐).
    private func start() throws {
        let status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw AudioHALError(stage: "start", status: status) }
        device.withLock { $0.latencyFrames = readLatency() }
        var address = HALProp.address(kAudioDevicePropertyNominalSampleRate)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.sampleRateChanged() }
        if AudioObjectAddPropertyListenerBlock(aggregateID, &address, CoreAudioHAL.queue, block) == noErr {
            rateListener = block
        }
    }

    /// 버퍼 + 지연 + 안전 여유(HAL 큐).
    private func readLatency() -> Int {
        let out = kAudioObjectPropertyScopeOutput
        let buffer = (try? HALProp.get(aggregateID, kAudioDevicePropertyBufferFrameSize, UInt32(0))) ?? 0
        let latency = (try? HALProp.get(aggregateID, kAudioDevicePropertyLatency, UInt32(0), scope: out)) ?? 0
        let safety = (try? HALProp.get(aggregateID, kAudioDevicePropertySafetyOffset, UInt32(0), scope: out)) ?? 0
        return Int(buffer) + Int(latency) + Int(safety)
    }

    /// 집합 장치 공칭 샘플레이트가 바뀌었다(HAL 큐): 정지 → 사슬 다시 잡기 → EQ 다시 → 시작.
    private func sampleRateChanged() {
        guard !destroyed,
              let fs = try? HALProp.get(aggregateID, kAudioDevicePropertyNominalSampleRate, Float64(0)), fs > 0,
              fs != device.withLock({ $0.sampleRate }) else { return }
        AudioDeviceStop(aggregateID, procID)
        ioQueue.sync {}
        // 채널 배치까지 바뀌면 사슬이 맞지 않는다. 멈춘 채(소리는 원래 경로) 두고 `AudioCenter` 가 다시 만들게 한다.
        if let now = try? Self.firstOutputFormat(aggregateID),
           !AudioTapStreams.sameLayout(HALTap.streamFormat(now), outputFormat) {
            layoutChanged.store(true, ordering: .relaxed)
            return
        }
        chain.setSampleRate(fs)
        // 설계 큐를 거쳐 `retune` 이 먼저 올린 설계보다 뒤에 놓이게 하고, 게인은 큐 안에서 읽어 늘 최신 값을 쓴다
        // (밖에서 읽으면 그사이 `retune` 이 올린 새 설계 뒤에 옛 게인이 놓인다).
        Self.designQueue.sync { chain.setEQ(gains: eqGains.withLock { $0 }) }
        device.withLock { $0 = (fs, readLatency()) }
        let status = AudioDeviceStart(aggregateID, procID)
        if status != noErr {
            // 멈춘 채 두면 원래 소리도 꺼져 있다. 다음 틱에 다시 만들게 한다.
            layoutChanged.store(true, ordering: .relaxed)
            log("tap.error", ["stage": "samplerate", "status": String(status)])
        }
    }

    // MARK: - TapSessionHandle

    func retarget(processObjects: [UInt32]) async throws {
        try await CoreAudioHAL.run { [self] in
            guard !destroyed else { return }
            let old = tapDescription.processes
            tapDescription.processes = processObjects
            var address = HALProp.address(kAudioTapPropertyDescription)
            var ref = Unmanaged.passUnretained(tapDescription).toOpaque()
            let status = AudioObjectSetPropertyData(tapID, &address, 0, nil,
                                                    UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &ref)
            guard status == noErr else {
                tapDescription.processes = old
                throw AudioHALError(stage: "retarget", status: status)
            }
        }
    }

    func retune(render: RenderParams, eqGains gains: [Double]?) {
        chain.setParams(render)
        let changed = eqGains.withLock { old in
            defer { old = gains }
            return old != gains
        }
        if changed { Self.designQueue.async { [chain] in chain.setEQ(gains: gains) } }
    }

    func destroy() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            CoreAudioHAL.queue.async { [self] in
                destroyOnQueue()
                c.resume()
            }
        }
    }

    /// 한 번만. HAL 큐에서.
    func destroyOnQueue() {
        guard !destroyed else { return }
        destroyed = true
        if let rateListener {
            var address = HALProp.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(aggregateID, &address, CoreAudioHAL.queue, rateListener)
            self.rateListener = nil
        }
        HALTap.tearDown(tap: tapID, aggregate: aggregateID, proc: procID, ioQueue: ioQueue)
    }
}

// MARK: - Factory

final class CoreAudioTapFactory: TapFactory, @unchecked Sendable {
    private struct Weak {
        weak var session: TapSession?
    }

    private let log: @Sendable (String, [String: String]) -> Void
    private let sessions = Mutex<[Weak]>([])

    init(log: @escaping @Sendable (String, [String: String]) -> Void) {
        self.log = log
    }

    func makeSession(_ spec: TapSpec, device: OutputDevice) async throws -> any TapSessionHandle {
        let session = try await TapSession.make(spec: spec, device: device, log: log)
        sessions.withLock { list in
            list.removeAll { $0.session == nil }
            list.append(Weak(session: session))
        }
        return session
    }

    /// 종료용, 동기. HAL 큐에서 살아 있는 세션을 모두 부수고 `timeout` 초까지만 기다린다.
    /// 비공개 tap 은 프로세스와 함께 사라지므로 상한을 넘겨도 종료를 막지 않는다.
    func tearDownAllNow(timeout: TimeInterval) {
        let live = sessions.withLock { list in list.compactMap(\.session) }
        let done = DispatchSemaphore(value: 0)
        CoreAudioHAL.queue.async {
            for session in live { session.destroyOnQueue() }
            done.signal()
        }
        _ = done.wait(timeout: .now() + timeout)
    }
}
