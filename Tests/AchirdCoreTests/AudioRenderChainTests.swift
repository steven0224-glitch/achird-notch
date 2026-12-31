import XCTest
import CoreAudio
@testable import AchirdCore

/// 시험용 `AudioBufferList`. 버퍼 메모리와 목록을 함께 쥐고 있다가 해제한다.
private final class TestBufferList {
    let list: UnsafeMutableAudioBufferListPointer
    private var storage: [UnsafeMutableRawPointer] = []

    init(buffers: Int, channelsPerBuffer: Int, frames: Int, bytesPerSample: Int = 4) {
        list = AudioBufferList.allocate(maximumBuffers: buffers)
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

    func bytes(_ i: Int) -> UnsafeMutableRawBufferPointer {
        let b = list[i]
        return UnsafeMutableRawBufferPointer(start: b.mData, count: Int(b.mDataByteSize))
    }
}

/// 고정 시드 잡음, [-1, 1].
private struct SeededNoise {
    var state: UInt64
    mutating func next() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: state) >> 40) / Float(1 << 23)
    }
}

final class AudioRenderChainTests: XCTestCase {

    private let fs = 48000.0
    private let block = 512
    private let delay = 96

    private func float32(_ channels: Int, interleaved: Bool = true) -> AudioBufferFormat {
        AudioBufferFormat(
            formatID: kAudioFormatLinearPCM,
            formatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | (interleaved ? 0 : kAudioFormatFlagIsNonInterleaved),
            bitsPerChannel: 32,
            channelsPerFrame: UInt32(channels),
            sampleRate: fs
        )
    }

    private func chain(_ params: RenderParams = RenderParams()) -> RenderChain {
        let c = RenderChain(input: float32(2), output: float32(2))
        c.setParams(params)
        return c
    }

    private func sine(frequency: Double, amplitude: Float, frames: Int) -> [Float] {
        (0..<frames).map { amplitude * Float(sin(2 * .pi * frequency * Double($0) / fs)) }
    }

    private func stereo(_ mono: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: mono.count * 2)
        for (i, v) in mono.enumerated() { out[2 * i] = v; out[2 * i + 1] = v }
        return out
    }

    /// 인터리브 스테레오 신호를 `bufferFrames` 씩 흘리고 이어 붙인 출력을 돌려준다. `before(k)` 는 k번째 버퍼 직전에 부른다.
    private func run(_ c: RenderChain, _ interleaved: [Float], bufferFrames: Int = 512, before: (Int) -> Void = { _ in }) -> [Float] {
        let frames = interleaved.count / 2
        var out: [Float] = []
        out.reserveCapacity(interleaved.count)
        var start = 0
        var k = 0
        while start < frames {
            let n = min(bufferFrames, frames - start)
            let input = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: n)
            let output = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: n)
            let src = input.floats(0)
            for i in 0..<(n * 2) { src[i] = interleaved[start * 2 + i] }
            before(k)
            c.render(input: UnsafePointer(input.pointer), output: output.pointer)
            out.append(contentsOf: output.floats(0))
            start += n
            k += 1
        }
        return out
    }

    private func left(_ interleaved: [Float]) -> [Float] {
        stride(from: 0, to: interleaved.count, by: 2).map { interleaved[$0] }
    }

    private func rms(_ x: ArraySlice<Float>) -> Double {
        (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
    }

    private func db(_ ratio: Double) -> Double { 20 * log10(ratio) }

    // MARK: - Gain

    func testZeroGainOutputsSilence() {
        var p = RenderParams(); p.gain = 0
        let out = run(chain(p), [Float](repeating: 0.5, count: block * 2))
        XCTAssertTrue(out.allSatisfy { $0 == 0 })
    }

    func testMuteRampEndsAtZero() {
        // 버퍼 k 직전 게인: 1, 0, 0, 0. 둘째 버퍼가 1 → 0 램프를 탄다.
        let gains: [Float] = [1, 0, 0, 0]
        let c = chain()
        let out = left(run(c, [Float](repeating: 0.5, count: block * 2 * 4)) { k in
            var p = RenderParams(); p.gain = gains[k]; c.setParams(p)
        })
        let second = Array(out[block..<(2 * block)])
        let third = Array(out[(2 * block)..<(3 * block)])
        let fourth = Array(out[(3 * block)..<(4 * block)])

        for n in (delay + 1)..<block { XCTAssertLessThanOrEqual(second[n], second[n - 1], "second[\(n)]") }
        for n in 0..<delay { XCTAssertGreaterThanOrEqual(third[n], 0) }
        for n in 1..<delay { XCTAssertLessThanOrEqual(third[n], third[n - 1], "third[\(n)]") }
        for n in delay..<block { XCTAssertEqual(third[n], 0, "third[\(n)]") }
        XCTAssertTrue(fourth.allSatisfy { $0 == 0 })
    }

    func testUnityGainIsDelayedCopy() {
        let c = chain()
        let input = stereo(sine(frequency: 440, amplitude: 0.5, frames: block * 8))
        let out = run(c, input)
        XCTAssertEqual(c.addedLatencyFrames, delay)
        for n in (delay * 2)..<out.count {
            XCTAssertEqual(out[n], input[n - delay * 2], accuracy: 1e-6)
        }
    }

    func testDoubleGainNeverExceedsCeiling() {
        var p = RenderParams(); p.gain = 2
        let out = run(chain(p), stereo(sine(frequency: 440, amplitude: 0.9, frames: 96000)))
        XCTAssertLessThanOrEqual(out.map(abs).max()!, 0.97 + 1e-5)
    }

    // MARK: - Spatial

    func testEightDOutputStaysUnderCeiling() {
        var p = RenderParams(); p.spatial = .eightD; p.eightD.intensity = 1
        var noise = SeededNoise(state: 42)
        let input = (0..<(96000 * 2)).map { _ in noise.next() }
        let out = run(chain(p), input)
        XCTAssertLessThanOrEqual(out.map(abs).max()!, 0.97 + 1e-5)
    }

    func testDeinterleavedStereoGetsFullChain() {
        let format = float32(2, interleaved: false)
        let c = RenderChain(input: format, output: format)
        XCTAssertEqual(c.path, .full)
        var p = RenderParams(); p.spatial = .eightD
        c.setParams(p)

        let mono = sine(frequency: 440, amplitude: 0.5, frames: block * 94)
        var lastDiff: Float = 0
        for k in 0..<94 {
            let input = TestBufferList(buffers: 2, channelsPerBuffer: 1, frames: block)
            let output = TestBufferList(buffers: 2, channelsPerBuffer: 1, frames: block)
            for ch in 0..<2 {
                let b = input.floats(ch)
                for i in 0..<block { b[i] = mono[k * block + i] }
            }
            c.render(input: UnsafePointer(input.pointer), output: output.pointer)
            let l = output.floats(0), r = output.floats(1)
            lastDiff = (0..<block).map { abs(l[$0] - r[$0]) }.max()!
        }
        XCTAssertGreaterThan(lastDiff, 0.01)
    }

    func testSpatialModeSwitchHasNoStep() {
        let c = chain()
        let input = stereo(sine(frequency: 440, amplitude: 0.5, frames: block * 20))
        let out = run(c, input) { k in
            // 9번째 버퍼 첫 프레임은 사인 봉우리 근처(sin ≈ 0.998)라 단차가 가장 크게 날 자리다.
            if k == 9 { var p = RenderParams(); p.spatial = .eightD; c.setParams(p) }
        }
        for ch in 0..<2 {
            var maxStep: Float = 0
            for n in stride(from: 2 + ch, to: out.count, by: 2) { maxStep = max(maxStep, abs(out[n] - out[n - 2])) }
            XCTAssertLessThan(maxStep, 0.1, "channel \(ch)")
        }
    }

    /// 바꾼 직후 출력은 옛 모드(끔) 출력에서 시작한다. 교차 없이 바꾸면 8D 첫 출력이 원음의 약 0.84배라 0.08 가까이 벌어져
    /// 위 단차 시험(0.1)으로는 못 잡는다.
    func testSpatialSwitchCrossfadesFromOldOutput() {
        let switched = chain(), dry = chain()
        let input = stereo(sine(frequency: 440, amplitude: 0.5, frames: block * 12))
        let a = run(switched, input) { k in
            if k == 9 { var p = RenderParams(); p.spatial = .eightD; switched.setParams(p) }
        }
        let b = run(dry, input)
        let first = (9 * block + delay) * 2
        XCTAssertEqual(a[first], b[first], accuracy: 0.005)
        XCTAssertEqual(a[first + 1], b[first + 1], accuracy: 0.005)
        let late = (11 * block) * 2
        XCTAssertGreaterThan(abs(a[late] - b[late]), 1e-3, "교차가 끝나면 8D 가 들린다")
    }

    // MARK: - EQ

    func testEQStageIsWired() {
        var gains = AudioEQ.flat
        gains[AudioEQ.frequencies.firstIndex(of: 1000)!] = 6
        let high = chain(), low = chain()
        high.setEQ(gains: gains); low.setEQ(gains: gains)
        let oneSecond = 48128
        let highTone = stereo(sine(frequency: 1000, amplitude: 0.1, frames: oneSecond))
        let lowTone = stereo(sine(frequency: 100, amplitude: 0.1, frames: oneSecond))

        let highOut = left(run(high, highTone))
        let lowOut = left(run(low, lowTone))
        let boosted = db(rms(highOut.suffix(block)) / rms(lowOut.suffix(block)))
        XCTAssertGreaterThanOrEqual(boosted, 4, "1 kHz − 100 Hz = \(boosted) dB")

        high.setEQ(gains: nil); low.setEQ(gains: nil)
        let highFlat = left(run(high, highTone))
        let lowFlat = left(run(low, lowTone))
        XCTAssertEqual(db(rms(highFlat.suffix(block)) / rms(lowFlat.suffix(block))), 0, accuracy: 0.5)
    }

    func testFlatEQGainsSkipStage() {
        let a = chain(), b = chain()
        a.setEQ(gains: AudioEQ.flat)
        b.setEQ(gains: nil)
        let input = stereo(sine(frequency: 440, amplitude: 0.5, frames: block * 8))
        XCTAssertEqual(run(a, input), run(b, input))
        // 평탄 이득을 받은 사슬은 EQ 를 한 번도 받지 않은 사슬과 출력이 같아야 한다(새 사슬끼리 잰다).
        // 이 비교는 `setEQ` 의 전부-0 가드를 잡지 못한다: 가드를 빼도 전부 0 이득 설계가 항등 필터·preamp 1 이라
        // 출력이 비트 단위로 같다. 가드는 비실시간 설계 비용만 줄이고, 출력으로는 시험할 수 없다.
        let flat = chain()
        flat.setEQ(gains: AudioEQ.flat)
        XCTAssertEqual(run(flat, input), run(chain(), input))
    }

    // MARK: - Formats

    func testNonFloatIsCopiedUnchanged() {
        let int16 = AudioBufferFormat(
            formatID: kAudioFormatLinearPCM,
            formatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            bitsPerChannel: 16, channelsPerFrame: 2, sampleRate: fs
        )
        let c = RenderChain(input: int16, output: int16)
        XCTAssertEqual(c.path, .passthrough)
        var p = RenderParams(); p.gain = 0.3
        c.setParams(p)
        let input = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: block, bytesPerSample: 2)
        let output = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: block, bytesPerSample: 2)
        let src = input.bytes(0)
        for i in 0..<src.count { src[i] = UInt8(truncatingIfNeeded: i &* 37 &+ 11) }
        c.render(input: UnsafePointer(input.pointer), output: output.pointer)
        XCTAssertEqual(Array(output.bytes(0)), Array(src))
    }

    func testFourChannelFloatGetsVolumeOnly() {
        let c = RenderChain(input: float32(4), output: float32(4))
        XCTAssertEqual(c.path, .volumeOnly)
        XCTAssertEqual(c.addedLatencyFrames, 0)
        var p = RenderParams(); p.gain = 0.5
        c.setParams(p)
        let input = TestBufferList(buffers: 1, channelsPerBuffer: 4, frames: block)
        let output = TestBufferList(buffers: 1, channelsPerBuffer: 4, frames: block)
        let src = input.floats(0)
        for i in 0..<src.count { src[i] = Float(sin(Double(i) * 0.01)) * 0.8 }
        c.render(input: UnsafePointer(input.pointer), output: output.pointer)
        let dst = output.floats(0)
        for i in 0..<src.count { XCTAssertEqual(dst[i], src[i] * 0.5, accuracy: 1e-7) }
    }

    func testPathChoice() {
        XCTAssertEqual(RenderPath.choose(input: float32(2), output: float32(2, interleaved: false)), .full)
        XCTAssertEqual(RenderPath.choose(input: float32(1), output: float32(1)), .volumeOnly)
        XCTAssertEqual(RenderPath.choose(input: float32(4), output: float32(4, interleaved: false)), .passthrough)
        XCTAssertEqual(RenderPath.choose(input: float32(4), output: float32(6)), .passthrough)
        let f64 = AudioBufferFormat(formatID: kAudioFormatLinearPCM, formatFlags: kAudioFormatFlagIsFloat,
                                    bitsPerChannel: 64, channelsPerFrame: 2, sampleRate: fs)
        XCTAssertFalse(f64.isFloat32)
        XCTAssertEqual(RenderPath.choose(input: f64, output: f64), .passthrough)
    }

    func testRenderableFormats() {
        XCTAssertEqual(RenderPath.choose(input: float32(2), output: float32(8)), .full)
        XCTAssertEqual(RenderPath.choose(input: float32(2), output: float32(6, interleaved: false)), .full)
        XCTAssertTrue(RenderPath.canRender(input: float32(2), output: float32(8)))
        XCTAssertTrue(RenderPath.canRender(input: float32(4), output: float32(4)))
        XCTAssertFalse(RenderPath.canRender(input: float32(2), output: float32(1)), "스테레오를 모노 스트림에 바이트 복사하지 않는다")
        XCTAssertFalse(RenderPath.canRender(input: float32(4), output: float32(6)))
        XCTAssertFalse(RenderPath.canRender(input: float32(4), output: float32(4, interleaved: false)))
        let int16 = AudioBufferFormat(formatID: kAudioFormatLinearPCM,
                                      formatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                      bitsPerChannel: 16, channelsPerFrame: 2, sampleRate: fs)
        XCTAssertTrue(RenderPath.canRender(input: int16, output: int16))
    }

    /// HDMI 수신기·USB 인터페이스처럼 첫 출력 스트림이 8채널이면 0·1 채널에 스테레오, 나머지는 0.
    func testStereoIntoEightChannelOutput() {
        let c = RenderChain(input: float32(2), output: float32(8))
        XCTAssertEqual(c.path, .full)
        let signal = stereo(sine(frequency: 440, amplitude: 0.5, frames: block * 4))
        var out: [Float] = []
        for k in 0..<4 {
            let input = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: block)
            let output = TestBufferList(buffers: 1, channelsPerBuffer: 8, frames: block)
            let src = input.floats(0)
            for i in 0..<(block * 2) { src[i] = signal[k * block * 2 + i] }
            let dst = output.floats(0)
            for i in 0..<dst.count { dst[i] = 0.25 }
            c.render(input: UnsafePointer(input.pointer), output: output.pointer)
            out.append(contentsOf: dst)
        }
        for frame in 0..<(block * 4) {
            for ch in 2..<8 { XCTAssertEqual(out[frame * 8 + ch], 0, "frame \(frame) ch \(ch)") }
            guard frame >= delay else { continue }
            XCTAssertEqual(out[frame * 8], signal[(frame - delay) * 2], accuracy: 1e-6)
            XCTAssertEqual(out[frame * 8 + 1], signal[(frame - delay) * 2 + 1], accuracy: 1e-6)
        }
    }

    /// 마이크가 있는 출력 장치: 집합 장치 입력 목록 앞에 장치 입력 스트림이 오면 tap 은 그 뒤 버퍼다.
    func testTapBufferAfterDeviceInput() {
        let c = RenderChain(input: float32(2), output: float32(2), tapBuffer: 1)
        let signal = stereo(sine(frequency: 440, amplitude: 0.5, frames: block * 4))
        var out: [Float] = []
        for k in 0..<4 {
            let input = TestBufferList(buffers: 2, channelsPerBuffer: 2, frames: block)
            for i in 0..<(block * 2) {
                input.floats(0)[i] = 0.9 // 마이크
                input.floats(1)[i] = signal[k * block * 2 + i]
            }
            let output = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: block)
            c.render(input: UnsafePointer(input.pointer), output: output.pointer)
            out.append(contentsOf: output.floats(0))
        }
        for n in (delay * 2)..<out.count { XCTAssertEqual(out[n], signal[n - delay * 2], accuracy: 1e-6) }
        XCTAssertEqual(c.stats.takeInputPeak(), 0.5, accuracy: 1e-3, "마이크 값은 무음 감시에 들어가지 않는다")
    }

    func testTapBufferIndexWithVolumeOnlyAndPassthrough() {
        let v = RenderChain(input: float32(1), output: float32(1), tapBuffer: 1)
        var p = RenderParams(); p.gain = 0.5
        v.setParams(p)
        let input = TestBufferList(buffers: 2, channelsPerBuffer: 1, frames: block)
        for i in 0..<block { input.floats(0)[i] = 0.9; input.floats(1)[i] = 0.4 }
        let output = TestBufferList(buffers: 1, channelsPerBuffer: 1, frames: block)
        v.render(input: UnsafePointer(input.pointer), output: output.pointer)
        XCTAssertTrue(output.floats(0).allSatisfy { abs($0 - 0.2) < 1e-6 })

        let int16 = AudioBufferFormat(formatID: kAudioFormatLinearPCM,
                                      formatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                      bitsPerChannel: 16, channelsPerFrame: 2, sampleRate: fs)
        let copy = RenderChain(input: int16, output: int16, tapBuffer: 1)
        let raw = TestBufferList(buffers: 2, channelsPerBuffer: 2, frames: block, bytesPerSample: 2)
        for i in 0..<raw.bytes(0).count { raw.bytes(0)[i] = 0xAA; raw.bytes(1)[i] = UInt8(truncatingIfNeeded: i) }
        let dst = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: block, bytesPerSample: 2)
        copy.render(input: UnsafePointer(raw.pointer), output: dst.pointer)
        XCTAssertEqual(Array(dst.bytes(0)), Array(raw.bytes(1)))
    }

    func testTapStreamResolution() {
        let tap = float32(2), mic = float32(1), stereoIn = float32(2), planar = float32(2, interleaved: false)
        // 하위 장치에 입력이 없으면 하나뿐인 스트림.
        XCTAssertEqual(AudioTapStreams.firstBuffer(aggregateInputs: [tap], deviceInputs: [], tap: tap), 0)
        // 1ch 마이크(AirPods·USB 헤드셋): 형식으로 어느 쪽인지 가린다.
        XCTAssertEqual(AudioTapStreams.firstBuffer(aggregateInputs: [mic, tap], deviceInputs: [mic], tap: tap), 1)
        XCTAssertEqual(AudioTapStreams.firstBuffer(aggregateInputs: [tap, mic], deviceInputs: [mic], tap: tap), 0)
        // 비인터리브 장치 입력은 채널마다 버퍼 하나를 차지한다.
        XCTAssertEqual(AudioTapStreams.firstBuffer(aggregateInputs: [planar, tap], deviceInputs: [planar], tap: tap), 2)
        // 장치 입력이 tap 과 같은 배치면 가리지 못한다 → 만들지 않는다.
        XCTAssertNil(AudioTapStreams.firstBuffer(aggregateInputs: [stereoIn, tap], deviceInputs: [stereoIn], tap: tap))
        // 집합 장치 입력이 하나뿐인데 장치 입력이 있으면 그 하나는 마이크일 수 있다(tap 스트림 없음) → 만들지 않는다.
        XCTAssertNil(AudioTapStreams.firstBuffer(aggregateInputs: [mic], deviceInputs: [mic], tap: tap))
        XCTAssertNil(AudioTapStreams.firstBuffer(aggregateInputs: [stereoIn], deviceInputs: [stereoIn], tap: tap))
        // 수가 맞지 않으면 만들지 않는다.
        XCTAssertNil(AudioTapStreams.firstBuffer(aggregateInputs: [mic, mic, tap], deviceInputs: [mic], tap: tap))
        XCTAssertNil(AudioTapStreams.firstBuffer(aggregateInputs: [], deviceInputs: [], tap: tap))
    }

    // MARK: - Non-finite input

    /// NaN·inf 한 샘플이 EQ·8D 되먹임 상태를 영구히 망가뜨리지 않는다.
    func testNonFiniteInputDoesNotPoisonState() {
        var gains = AudioEQ.flat
        gains[AudioEQ.frequencies.firstIndex(of: 1000)!] = 6
        for bad in [Float.nan, .infinity] {
            var p = RenderParams(); p.spatial = .eightD
            let c = chain(p)
            c.setEQ(gains: gains)
            let signal = stereo(sine(frequency: 440, amplitude: 0.3, frames: block * 20))
            var poisoned = signal
            poisoned[5 * block * 2 + 7] = bad
            let out = run(c, poisoned)
            XCTAssertTrue(out[(5 * block * 2)..<(6 * block * 2)].allSatisfy { $0 == 0 }, "\(bad): 그 버퍼는 0")
            XCTAssertTrue(out.allSatisfy(\.isFinite), "\(bad)")
            XCTAssertGreaterThan(rms(out.suffix(block * 2)), 0.05, "\(bad): 다음 버퍼부터 다시 소리가 난다")
            XCTAssertEqual(c.stats.takeInputPeak(), 0.3, accuracy: 1e-3)
        }
    }

    func testNonFiniteBufferThenCleanSineIsDelayedCopy() {
        let c = chain()
        var bad = [Float](repeating: 0.2, count: block * 2)
        bad[3] = .nan
        _ = run(c, bad)
        let signal = stereo(sine(frequency: 440, amplitude: 0.5, frames: block * 4))
        let out = run(c, signal)
        for n in 0..<(delay * 2) { XCTAssertEqual(out[n], 0) }
        for n in (delay * 2)..<out.count { XCTAssertEqual(out[n], signal[n - delay * 2], accuracy: 1e-6) }
    }

    // MARK: - Odd buffers

    func testShorterInputZeroFillsRest() {
        let c = chain()
        let input = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: 256)
        let output = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: block)
        let src = input.floats(0)
        for i in 0..<src.count { src[i] = 0.5 }
        let dst = output.floats(0)
        for i in 0..<dst.count { dst[i] = 0.25 }
        c.render(input: UnsafePointer(input.pointer), output: output.pointer)
        for i in 0..<(delay * 2) { XCTAssertEqual(dst[i], 0) }
        for i in (delay * 2)..<(256 * 2) { XCTAssertEqual(dst[i], 0.5) }
        for i in (256 * 2)..<dst.count { XCTAssertEqual(dst[i], 0, "sample \(i)") }
    }

    func testNilInputBufferZeroFillsOutput() {
        let c = chain()
        let output = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: block)
        let dst = output.floats(0)
        for i in 0..<dst.count { dst[i] = 0.25 }
        c.render(input: nil, output: output.pointer)
        XCTAssertTrue(dst.allSatisfy { $0 == 0 })
        XCTAssertEqual(c.stats.callCount, 1)
    }

    private var int16Stereo: AudioBufferFormat {
        AudioBufferFormat(formatID: kAudioFormatLinearPCM, formatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                          bitsPerChannel: 16, channelsPerFrame: 2, sampleRate: fs)
    }

    func testVolumeOnlyShorterAndNilInputZeroFill() {
        let c = RenderChain(input: float32(4), output: float32(4))
        XCTAssertEqual(c.path, .volumeOnly)
        let input = TestBufferList(buffers: 1, channelsPerBuffer: 4, frames: 256)
        let output = TestBufferList(buffers: 1, channelsPerBuffer: 4, frames: block)
        let src = input.floats(0)
        for i in 0..<src.count { src[i] = 0.5 }
        let dst = output.floats(0)
        for i in 0..<dst.count { dst[i] = 0.25 }
        c.render(input: UnsafePointer(input.pointer), output: output.pointer)
        for i in 0..<(256 * 4) { XCTAssertEqual(dst[i], 0.5, "sample \(i)") }
        for i in (256 * 4)..<dst.count { XCTAssertEqual(dst[i], 0, "sample \(i)") }

        for i in 0..<dst.count { dst[i] = 0.25 }
        c.render(input: nil, output: output.pointer)
        XCTAssertTrue(dst.allSatisfy { $0 == 0 })
        XCTAssertEqual(c.stats.callCount, 2)
    }

    func testPassthroughShorterAndNilInputZeroFill() {
        let c = RenderChain(input: int16Stereo, output: int16Stereo)
        XCTAssertEqual(c.path, .passthrough)
        let input = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: 256, bytesPerSample: 2)
        let output = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: block, bytesPerSample: 2)
        let src = input.bytes(0)
        for i in 0..<src.count { src[i] = UInt8(truncatingIfNeeded: i &* 37 &+ 11) }
        let dst = output.bytes(0)
        for i in 0..<dst.count { dst[i] = 0xAA }
        c.render(input: UnsafePointer(input.pointer), output: output.pointer)
        XCTAssertEqual(Array(dst[0..<src.count]), Array(src))
        XCTAssertTrue(dst[src.count...].allSatisfy { $0 == 0 })

        for i in 0..<dst.count { dst[i] = 0xAA }
        c.render(input: nil, output: output.pointer)
        XCTAssertTrue(dst.allSatisfy { $0 == 0 })
        XCTAssertEqual(c.stats.callCount, 2)
    }

    func testZeroFramesIsNoOp() {
        let c = chain()
        let input = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: 0)
        let output = TestBufferList(buffers: 1, channelsPerBuffer: 2, frames: 0)
        c.render(input: UnsafePointer(input.pointer), output: output.pointer)
        XCTAssertEqual(c.stats.callCount, 1)
        // 빈 호출 뒤에도 새 사슬과 똑같이 낸다.
        let signal = stereo(sine(frequency: 440, amplitude: 0.5, frames: block * 2))
        XCTAssertEqual(run(c, signal), run(chain(), signal))
    }

    func testLargeBufferIsProcessedInChunks() {
        let frames = 10_000
        let input = stereo(sine(frequency: 440, amplitude: 0.5, frames: frames))
        let out = run(chain(), input, bufferFrames: frames)
        XCTAssertEqual(out.count, frames * 2)
        for n in (delay * 2)..<out.count {
            XCTAssertEqual(out[n], input[n - delay * 2], accuracy: 1e-6)
        }
    }

    // MARK: - Stats

    func testStatsCountCallsAndPeak() {
        let c = chain()
        var buffer = stereo(sine(frequency: 440, amplitude: 0.3, frames: block))
        buffer[101] = -0.8
        for _ in 0..<3 { _ = run(c, buffer) }
        XCTAssertEqual(c.stats.callCount, 3)
        XCTAssertEqual(c.stats.takeInputPeak(), 0.8, accuracy: 1e-6)
        XCTAssertEqual(c.stats.takeInputPeak(), 0)
        XCTAssertGreaterThan(c.stats.maxRenderMicros, 0)
        XCTAssertGreaterThan(c.stats.takeMaxRenderMicros(), 0)
        XCTAssertEqual(c.stats.maxRenderMicros, 0)
    }
}
