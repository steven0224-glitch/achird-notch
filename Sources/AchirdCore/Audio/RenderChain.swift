// 실시간 규칙: `RenderChain.render` 는 오디오 IOProc 스레드에서 돈다. 그 안에서는 메모리 할당, 막히는 잠금,
// Swift 동시성(await·actor), 로그 쓰기, Objective-C 메시지를 쓰지 않는다. 스크래치·처리기·리미터는 init 에서 모두 만든다.
// 매개변수는 `setParams` 가 잠금 아래 넣고, 렌더 쪽은 `withLockIfAvailable` 로 시도만 해 못 잡으면 지난 값을 쓴다.
// EQ 계수는 렌더 밖에서 설계해 `GraphicEQProcessor.post` 로 넘긴다. 렌더 상태는 IOProc 한 스레드만 만지므로 `@unchecked Sendable`.
// `setSampleRate` 는 IOProc 가 멈춘 동안만 부른다. `import CoreAudio` 는 `AudioBufferList` 와 그 포인터 감싸개만 쓴다.
import Foundation
import Accelerate
import CoreAudio
import os
import Synchronization

// MARK: - Format

/// 렌더 경로를 고르는 데 필요한 스트림 형식 요약.
public struct AudioBufferFormat: Sendable, Equatable {
    public var isFloat32: Bool
    public var channels: Int
    public var isInterleaved: Bool
    public var sampleRate: Double

    public init(formatID: UInt32, formatFlags: UInt32, bitsPerChannel: UInt32, channelsPerFrame: UInt32, sampleRate: Double) {
        isFloat32 = formatID == kAudioFormatLinearPCM && formatFlags & kAudioFormatFlagIsFloat != 0 && bitsPerChannel == 32
        channels = Int(channelsPerFrame)
        isInterleaved = formatFlags & kAudioFormatFlagIsNonInterleaved == 0
        self.sampleRate = sampleRate
    }
}

/// 버퍼 하나가 타는 길.
public enum RenderPath: Sendable, Equatable {
    /// 볼륨 → EQ → 공간 효과 → 리미터.
    case full
    /// 볼륨 램프 + 부드러운 상한만.
    case volumeOnly
    /// 바이트 복사.
    case passthrough

    public static func choose(input: AudioBufferFormat, output: AudioBufferFormat) -> RenderPath {
        guard input.isFloat32, output.isFloat32 else { return .passthrough }
        // tap 은 늘 스테레오 믹스다. 첫 출력 스트림이 3채널 이상이면 0·1 채널에 쓰고 나머지는 0 으로 채운다.
        if input.channels == 2, output.channels >= 2 { return .full }
        if input.channels == output.channels, input.isInterleaved == output.isInterleaved { return .volumeOnly }
        return .passthrough
    }

    /// 바이트 복사가 채널 배치를 깨면(채널 수·인터리브가 다름) false. 부르는 쪽은 tap 을 만들지 않아 원래 경로에 둔다.
    public static func canRender(input: AudioBufferFormat, output: AudioBufferFormat) -> Bool {
        choose(input: input, output: output) != .passthrough
            || (input.channels == output.channels && input.isInterleaved == output.isInterleaved)
    }
}

/// 렌더가 버퍼마다 집어 가는 처리 매개변수.
public struct RenderParams: Sendable, Equatable {
    public var gain: Float = 1
    public var spatial: SpatialMode = .off
    public var eightD = EightDSettings()
    public var surround = SurroundSettings()

    public init() {}
}

// MARK: - Stats

/// 렌더가 원자 변수에 적는 호출 수·입력 최댓값·렌더 시간. 읽는 쪽은 어느 스레드든 된다.
public final class AudioRenderStats: @unchecked Sendable {
    private let calls = Atomic<UInt64>(0)
    private let peakBits = Atomic<UInt32>(0)
    private let renderBits = Atomic<UInt64>(0)

    init() {}

    public var callCount: UInt64 { calls.load(ordering: .relaxed) }

    /// 지난번 읽은 뒤 입력 최댓값. 읽으면 0 으로 돌린다.
    public func takeInputPeak() -> Float {
        Float(bitPattern: peakBits.exchange(0, ordering: .relaxed))
    }

    /// 지난번 `takeMaxRenderMicros` 뒤 가장 오래 걸린 렌더(µs).
    public var maxRenderMicros: Double { Double(bitPattern: renderBits.load(ordering: .relaxed)) }

    public func takeMaxRenderMicros() -> Double {
        Double(bitPattern: renderBits.exchange(0, ordering: .relaxed))
    }

    func countCall() { calls.add(1, ordering: .relaxed) }

    // 음이 아닌 Float·Double 은 비트 패턴 순서가 값 순서와 같아서 정수 비교로 최댓값을 잡는다.
    func notePeak(_ value: Float) {
        let bits = value.bitPattern
        var current = peakBits.load(ordering: .relaxed)
        while bits > current {
            let (done, original) = peakBits.compareExchange(expected: current, desired: bits, ordering: .relaxed)
            if done { break }
            current = original
        }
    }

    func noteRender(micros: Double) {
        let bits = micros.bitPattern
        var current = renderBits.load(ordering: .relaxed)
        while bits > current {
            let (done, original) = renderBits.compareExchange(expected: current, desired: bits, ordering: .relaxed)
            if done { break }
            current = original
        }
    }
}

// MARK: - Chain

/// tap 버퍼 하나를 처리하는 사슬.
public final class RenderChain: @unchecked Sendable {
    public static let scratchFrames = 4096
    public static let limiterLookahead = 0.002
    public static let crossfadeSeconds = 0.02
    static let ceiling: Float = 0.97

    public let path: RenderPath
    public let stats = AudioRenderStats()

    private let inputFormat: AudioBufferFormat
    private let outputFormat: AudioBufferFormat
    /// IOProc 입력 목록에서 tap 스트림이 시작하는 버퍼 번호. 집합 장치는 출력 장치의 입력(마이크) 스트림도 함께 내놓는다.
    private let tapBuffer: Int
    /// tap 스트림이 차지하는 버퍼 수.
    private let tapBufferCount: Int
    /// 첫 출력 스트림이 차지하는 버퍼 수.
    private let outputBufferCount: Int
    private let pendingParams = OSAllocatedUnfairLock(initialState: RenderParams())
    private let designRate: OSAllocatedUnfairLock<Double>

    // 아래는 렌더 스레드 전용(`setSampleRate` 는 IOProc 가 멈춘 동안만).
    private var params = RenderParams()
    private var lastGain: Float?
    private var activeMode: SpatialMode?
    private var fadingFrom: SpatialMode?
    private var fadePosition = 0
    private var crossfadeFrames: Int
    private let scratch: UnsafeMutablePointer<Float>
    private let fadeScratch: UnsafeMutablePointer<Float>
    private let eq = GraphicEQProcessor()
    private let eightD: EightDProcessor
    private let surround: SurroundProcessor
    private var limiter: LookaheadLimiter

    public init(input: AudioBufferFormat, output: AudioBufferFormat, tapBuffer: Int = 0) {
        inputFormat = input
        outputFormat = output
        self.tapBuffer = tapBuffer
        tapBufferCount = AudioTapStreams.bufferCount(input)
        outputBufferCount = AudioTapStreams.bufferCount(output)
        path = RenderPath.choose(input: input, output: output)
        let fs = input.sampleRate
        designRate = OSAllocatedUnfairLock(initialState: fs)
        crossfadeFrames = Self.crossfadeFrames(fs)
        scratch = .allocate(capacity: Self.scratchFrames * 2)
        scratch.initialize(repeating: 0, count: Self.scratchFrames * 2)
        fadeScratch = .allocate(capacity: Self.scratchFrames * 2)
        fadeScratch.initialize(repeating: 0, count: Self.scratchFrames * 2)
        eightD = EightDProcessor(sampleRate: fs)
        surround = SurroundProcessor(sampleRate: fs)
        limiter = LookaheadLimiter(sampleRate: fs, lookaheadSeconds: Self.limiterLookahead, ceiling: Self.ceiling)
    }

    deinit {
        scratch.deallocate()
        fadeScratch.deallocate()
    }

    private static func crossfadeFrames(_ fs: Double) -> Int { max(1, Int(crossfadeSeconds * max(fs, 8000))) }

    /// 사슬이 더하는 지연. `full` 만 리미터 앞보기만큼 늦다.
    public var addedLatencyFrames: Int { path == .full ? limiter.latencyFrames : 0 }

    public func setParams(_ p: RenderParams) {
        pendingParams.withLock { $0 = p }
    }

    /// 비실시간. nil 이거나 전부 0 이면 평탄 설계를 넘긴다.
    public func setEQ(gains: [Double]?) {
        guard let gains, gains.contains(where: { $0 != 0 }) else {
            eq.post(.flat)
            return
        }
        let fs = designRate.withLock { $0 }
        eq.post(GraphicEQDesigner.design(gains: gains, bass: 0, sampleRate: fs))
    }

    /// IOProc 가 멈춘 동안만. 지연선과 리미터를 새 샘플레이트로 다시 잡는다. EQ 는 부르는 쪽이 `setEQ` 로 다시 넘긴다.
    public func setSampleRate(_ fs: Double) {
        designRate.withLock { $0 = fs }
        crossfadeFrames = Self.crossfadeFrames(fs)
        eq.resetStates()
        eightD.setSampleRate(fs)
        surround.setSampleRate(fs)
        limiter = LookaheadLimiter(sampleRate: fs, lookaheadSeconds: Self.limiterLookahead, ceiling: Self.ceiling)
        fadingFrom = nil
        fadePosition = 0
    }

    // MARK: Render

    @_optimize(speed)
    public func render(input: UnsafePointer<AudioBufferList>?, output: UnsafeMutablePointer<AudioBufferList>) {
        let started = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        stats.countCall()
        if let p = pendingParams.withLockIfAvailable({ $0 }) { params = p }

        let out = UnsafeMutableAudioBufferListPointer(output)
        let inp = input.map { UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: $0)) }
        if let inp, inputFormat.isFloat32 {
            let peak = Self.peak(inp, from: tapBuffer, count: tapBufferCount)
            // NaN·inf 한 샘플이 EQ·공간 효과 되먹임 상태에 들어가면 세션이 끝날 때까지 무음이다. 버퍼를 버리고 상태를 비운다.
            guard peak.isFinite else {
                Self.zero(out)
                resetStates()
                stats.noteRender(micros: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- started) / 1000)
                return
            }
            stats.notePeak(peak)
        }

        switch path {
        case .full: renderFull(inp, out)
        case .volumeOnly: renderVolumeOnly(inp, out)
        case .passthrough: Self.copyBytes(inp, from: tapBuffer, count: tapBufferCount, out)
        }
        stats.noteRender(micros: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- started) / 1000)
    }

    /// 이번 버퍼의 시작·끝 게인. 첫 버퍼는 램프 없이 그 게인.
    private func nextGain() -> (from: Float, to: Float) {
        let to = params.gain
        let from = lastGain ?? to
        lastGain = to
        return (from, to)
    }

    /// 처리기·리미터 상태를 비운다(렌더 스레드, 할당 없음). EQ 설계와 매개변수는 그대로.
    private func resetStates() {
        eq.resetStates()
        eightD.reset()
        surround.reset()
        limiter.reset()
        fadingFrom = nil
        fadePosition = 0
    }

    private func renderFull(_ inp: UnsafeMutableAudioBufferListPointer?, _ out: UnsafeMutableAudioBufferListPointer) {
        guard let dst = StereoView(out, interleaved: outputFormat.isInterleaved) else {
            Self.zero(out)
            return
        }
        // 0·1 채널과 첫 출력 스트림 말고는 쓰지 않으므로 나머지는 0 으로 둔다.
        if outputFormat.channels > 2 || out.count > outputBufferCount { Self.zero(out) }
        let src = inp.flatMap { StereoView($0, interleaved: inputFormat.isInterleaved, first: tapBuffer) }
        let frames = min(src?.frames ?? 0, dst.frames)
        guard dst.frames > 0 else { return }
        dst.zero(from: frames)
        guard let src, frames > 0 else { return }

        let (gainFrom, gainTo) = nextGain()
        let mode = params.spatial
        if let active = activeMode, active != mode {
            // shortcut: 교차 중에 또 바뀌면 지금 목표에서 새로 교차한다(섞인 몫만큼 작은 단차), 잦은 전환이 들리면 3자 교차로.
            fadingFrom = active
            fadePosition = 0
            reset(mode)
        }
        activeMode = mode

        var offset = 0
        while offset < frames {
            let n = min(Self.scratchFrames, frames - offset)
            src.read(into: scratch, from: offset, frames: n)
            let g0 = gainFrom + (gainTo - gainFrom) * Float(offset) / Float(frames)
            let g1 = gainFrom + (gainTo - gainFrom) * Float(offset + n) / Float(frames)
            GainRamp.apply(input: scratch, output: scratch, frames: n, channels: 2, from: g0, to: g1)
            eq.process(scratch, frames: n) // 투명하면 안에서 바로 돌아온다(대기 중인 설계는 먼저 집는다).

            if let old = fadingFrom {
                fadeScratch.update(from: scratch, count: n * 2)
                applySpatial(old, fadeScratch, frames: n)
                applySpatial(mode, scratch, frames: n)
                let total = Float(crossfadeFrames)
                for i in 0..<n {
                    let t = min(Float(fadePosition + i + 1) / total, 1)
                    scratch[2 * i] = fadeScratch[2 * i] * (1 - t) + scratch[2 * i] * t
                    scratch[2 * i + 1] = fadeScratch[2 * i + 1] * (1 - t) + scratch[2 * i + 1] * t
                }
                fadePosition += n
                if fadePosition >= crossfadeFrames { fadingFrom = nil }
            } else {
                applySpatial(mode, scratch, frames: n)
            }

            limiter.process(scratch, frames: n, channels: 2)
            dst.write(from: scratch, at: offset, frames: n)
            offset += n
        }
    }

    /// 새로 켜는 처리기를 비운다.
    private func reset(_ mode: SpatialMode) {
        switch mode {
        case .off: break
        case .eightD: eightD.reset()
        case .surround: surround.reset()
        }
    }

    @inline(__always)
    private func applySpatial(_ mode: SpatialMode, _ samples: UnsafeMutablePointer<Float>, frames: Int) {
        switch mode {
        case .off: break
        case .eightD: eightD.process(samples, frames: frames, settings: params.eightD)
        case .surround: surround.process(samples, frames: frames, settings: params.surround)
        }
    }

    private func renderVolumeOnly(_ inp: UnsafeMutableAudioBufferListPointer?, _ out: UnsafeMutableAudioBufferListPointer) {
        var gain: (from: Float, to: Float)?
        for b in 0..<out.count {
            let o = out[b]
            guard let oData = o.mData else { continue }
            let channels = Int(o.mNumberChannels)
            let outFloats = Int(o.mDataByteSize) / 4
            var done = 0
            let ib = tapBuffer + b
            if let inp, b < tapBufferCount, ib < inp.count, channels > 0, inp[ib].mNumberChannels == o.mNumberChannels,
               let iData = inp[ib].mData {
                let frames = min(Int(inp[ib].mDataByteSize), Int(o.mDataByteSize)) / (4 * channels)
                if frames > 0 {
                    if gain == nil { gain = nextGain() }
                    let samples = oData.assumingMemoryBound(to: Float.self)
                    GainRamp.apply(input: iData.assumingMemoryBound(to: Float.self), output: samples,
                                   frames: frames, channels: channels, from: gain!.from, to: gain!.to)
                    for i in 0..<(frames * channels) {
                        samples[i] = LookaheadLimiter.softKnee(samples[i], ceiling: Self.ceiling)
                    }
                    done = frames * channels
                }
            }
            if done < outFloats {
                memset(oData + done * 4, 0, Int(o.mDataByteSize) - done * 4)
            }
        }
    }

    // MARK: Buffer helpers

    private static func copyBytes(_ inp: UnsafeMutableAudioBufferListPointer?, from first: Int, count: Int,
                                  _ out: UnsafeMutableAudioBufferListPointer) {
        for b in 0..<out.count {
            let o = out[b]
            guard let oData = o.mData else { continue }
            let size = Int(o.mDataByteSize)
            var copied = 0
            if let inp, b < count, first + b < inp.count, let iData = inp[first + b].mData {
                copied = min(Int(inp[first + b].mDataByteSize), size)
                memcpy(oData, iData, copied)
            }
            if copied < size { memset(oData + copied, 0, size - copied) }
        }
    }

    private static func zero(_ out: UnsafeMutableAudioBufferListPointer) {
        for b in 0..<out.count {
            if let data = out[b].mData { memset(data, 0, Int(out[b].mDataByteSize)) }
        }
    }

    /// tap 스트림 버퍼만. NaN 이 있으면 NaN(`vDSP_maxmgv` 가 퍼뜨린다, 시험이 고정).
    private static func peak(_ list: UnsafeMutableAudioBufferListPointer, from first: Int, count: Int) -> Float {
        // 장치가 바뀌는 순간 버퍼가 줄어 오면 범위가 뒤집혀 앱이 멈춘다.
        guard first < list.count else { return 0 }
        var result: Float = 0
        for b in first..<min(first + count, list.count) {
            guard let data = list[b].mData else { continue }
            let count = Int(list[b].mDataByteSize) / 4
            guard count > 0 else { continue }
            var m: Float = 0
            vDSP_maxmgv(data.assumingMemoryBound(to: Float.self), 1, &m, vDSP_Length(count))
            if !m.isFinite { return m }
            result = max(result, m)
        }
        return result
    }
}

/// 인터리브(버퍼 하나, 2채널 이상) 또는 버퍼 두 개로 된 스테레오의 왼쪽·오른쪽 보기.
private struct StereoView {
    let left: UnsafeMutablePointer<Float>
    let right: UnsafeMutablePointer<Float>
    let leftStride: Int
    let rightStride: Int
    let frames: Int

    /// `first` 는 왼쪽 채널이 든 버퍼 번호.
    init?(_ list: UnsafeMutableAudioBufferListPointer, interleaved: Bool, first: Int = 0) {
        if interleaved {
            guard list.count >= first + 1, let data = list[first].mData, list[first].mNumberChannels >= 2 else { return nil }
            let stride = Int(list[first].mNumberChannels)
            left = data.assumingMemoryBound(to: Float.self)
            right = left + 1
            leftStride = stride; rightStride = stride
            frames = Int(list[first].mDataByteSize) / (4 * stride)
        } else {
            guard list.count >= first + 2, let l = list[first].mData, let r = list[first + 1].mData,
                  list[first].mNumberChannels >= 1, list[first + 1].mNumberChannels >= 1 else { return nil }
            left = l.assumingMemoryBound(to: Float.self)
            right = r.assumingMemoryBound(to: Float.self)
            leftStride = Int(list[first].mNumberChannels); rightStride = Int(list[first + 1].mNumberChannels)
            frames = min(Int(list[first].mDataByteSize) / (4 * leftStride),
                         Int(list[first + 1].mDataByteSize) / (4 * rightStride))
        }
    }

    @inline(__always)
    func read(into scratch: UnsafeMutablePointer<Float>, from start: Int, frames n: Int) {
        for i in 0..<n {
            scratch[2 * i] = left[(start + i) * leftStride]
            scratch[2 * i + 1] = right[(start + i) * rightStride]
        }
    }

    @inline(__always)
    func write(from scratch: UnsafePointer<Float>, at start: Int, frames n: Int) {
        for i in 0..<n {
            left[(start + i) * leftStride] = scratch[2 * i]
            right[(start + i) * rightStride] = scratch[2 * i + 1]
        }
    }

    func zero(from start: Int) {
        guard start < frames else { return }
        for i in start..<frames {
            left[i * leftStride] = 0
            right[i * rightStride] = 0
        }
    }
}
