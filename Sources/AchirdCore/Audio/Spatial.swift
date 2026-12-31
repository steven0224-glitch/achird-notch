// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Audio/MultiAudioManager.swift (AGPL-3.0) — applyEightD·applySurround·fractionalRead 와 그 지연선·방 탭 상수만. 처리 식은 그대로, ivar 는 각 처리기의 저장 속성으로
// 실시간 규칙: `process` 는 오디오 IOProc 스레드에서 돈다. 할당·잠금·await·로그 없음.
// 상태는 그 한 스레드만 만지므로 `@unchecked Sendable`. `setSampleRate`·`reset` 은 렌더가 멈춘 동안만 부른다.
import Foundation

@_optimize(speed)
@inline(__always)
private func fractionalRead(_ buffer: UnsafeMutablePointer<Float>, writeIndex: Int, delaySamples: Float, count: Int) -> Float {
    let clamped = min(max(delaySamples, 0), Float(count - 2))
    let whole = Int(clamped)
    let frac = clamped - Float(whole)
    var i0 = writeIndex - whole
    if i0 < 0 { i0 += count }
    var i1 = i0 - 1
    if i1 < 0 { i1 += count }
    return buffer[i0] * (1 - frac) + buffer[i1] * frac
}

// MARK: - 8D

/// 소리를 머리 둘레로 돌리는 8D 처리기. 인터리브 스테레오만.
final class EightDProcessor: @unchecked Sendable {
    static let maxITDSeconds = 0.00072
    private static let delaySamples = 4096
    private static let roomBufferSamples = 32768
    private static let roomTapTimes: [Double] = [0.0111, 0.0193, 0.0331, 0.0518, 0.0773, 0.1129, 0.1663, 0.2411]
    private static let roomTapGains: [Float] = [0.32, 0.26, 0.21, 0.16, 0.12, 0.088, 0.06, 0.038]

    /// 회전 위상, [0, 2π).
    private(set) var phase = 0.0

    private var currentSampleRate: Double
    private var roomTapOffsets: [Int]
    private let delayL, delayR: UnsafeMutablePointer<Float>
    private var writeIndex = 0
    private let reverbL, reverbR: UnsafeMutablePointer<Float>
    private var reverbIndex = 0
    private var lowpassL: Float = 0
    private var lowpassR: Float = 0
    private var shadowL: Float = 0
    private var shadowR: Float = 0
    private var bassL: Float = 0
    private var bassR: Float = 0
    private var roomDampL: Float = 0
    private var roomDampR: Float = 0
    private var panLSm: Float = 0.707
    private var panRSm: Float = 0.707
    private var delayLSm: Float = 0
    private var delayRSm: Float = 0
    private var shadowAmtLSm: Float = 0
    private var shadowAmtRSm: Float = 0
    private var directGainSm: Float = 1
    private var airGainSm: Float = 1
    private var crossfeedSm: Float = 0
    private var wetSm: Float = 0

    init(sampleRate: Double) {
        currentSampleRate = sampleRate
        roomTapOffsets = Self.tapOffsets(sampleRate)
        delayL = .allocate(capacity: Self.delaySamples); delayR = .allocate(capacity: Self.delaySamples)
        delayL.initialize(repeating: 0, count: Self.delaySamples); delayR.initialize(repeating: 0, count: Self.delaySamples)
        reverbL = .allocate(capacity: Self.roomBufferSamples); reverbR = .allocate(capacity: Self.roomBufferSamples)
        reverbL.initialize(repeating: 0, count: Self.roomBufferSamples); reverbR.initialize(repeating: 0, count: Self.roomBufferSamples)
    }

    deinit {
        delayL.deallocate(); delayR.deallocate()
        reverbL.deallocate(); reverbR.deallocate()
    }

    private static func tapOffsets(_ sampleRate: Double) -> [Int] {
        roomTapTimes.map { min(Int($0 * sampleRate), roomBufferSamples - 1) }
    }

    /// 비실시간. 방 탭 오프셋을 다시 잡고 상태도 비운다.
    func setSampleRate(_ fs: Double) {
        currentSampleRate = fs
        roomTapOffsets = Self.tapOffsets(fs)
        reset()
    }

    func reset() {
        delayL.update(repeating: 0, count: Self.delaySamples); delayR.update(repeating: 0, count: Self.delaySamples)
        reverbL.update(repeating: 0, count: Self.roomBufferSamples); reverbR.update(repeating: 0, count: Self.roomBufferSamples)
        writeIndex = 0; reverbIndex = 0; phase = 0
        lowpassL = 0; lowpassR = 0; shadowL = 0; shadowR = 0; bassL = 0; bassR = 0; roomDampL = 0; roomDampR = 0
        panLSm = 0.707; panRSm = 0.707; delayLSm = 0; delayRSm = 0; shadowAmtLSm = 0; shadowAmtRSm = 0
        directGainSm = 1; airGainSm = 1; crossfeedSm = 0; wetSm = 0
    }

    /// 등전력 팬: `p = (orbit·depth + 1)/2`, `(√(1-p), √p)`.
    @inline(__always)
    static func panGains(orbit: Float, depth: Float) -> (left: Float, right: Float) {
        let panPosition = (orbit * depth + 1) * 0.5
        return (sqrtf(max(0, 1 - panPosition)), sqrtf(max(0, panPosition)))
    }

    /// 먼 귀 지연(샘플). 최대 `maxITDSeconds`.
    @inline(__always)
    static func itdSamples(orbit: Float, depth: Float, sampleRate: Float) -> Float {
        abs(orbit) * depth * Float(maxITDSeconds) * sampleRate
    }

    @_optimize(speed)
    func process(_ samples: UnsafeMutablePointer<Float>, frames frameCount: Int, settings: EightDSettings) {
        let speed = settings.rotationSpeed
        let depthF = Float(settings.depth)
        let distance = Float(settings.distance)
        let elevationMotion = Float(settings.elevationMotion)
        let frontBackMotion = Float(settings.frontBackMotion)
        let room = Float(settings.roomSize)
        let spread = Float(settings.roomSpread)
        let bassBoost = settings.bassBoost
        let bassGain = Float(pow(10.0, bassBoost / 20.0) - 1.0)
        let intensity = Float(min(max(settings.intensity, 0.0), 1.0))
        let centerFocus = Float(settings.centerFocus)
        let sampleRate = max(currentSampleRate, 8000.0)
        let sampleRateF = Float(sampleRate)
        let phaseStep = 2.0 * .pi * speed / sampleRate
        let stepSin = sin(phaseStep)
        let stepCos = cos(phaseStep)
        var sinPhase = sin(phase)
        var cosPhase = cos(phase)

        let shadowAlpha = 1 - expf(-2 * .pi * 2600 / sampleRateF)
        let airAlpha = 1 - expf(-2 * .pi * 1800 / sampleRateF)
        let bassAlpha = 1 - expf(-2 * .pi * 260 / sampleRateF)
        let slew: Float = 1 - expf(-1 / (0.008 * sampleRateF))

        var panLTarget: Float = 0.707
        var panRTarget: Float = 0.707
        var delayLTarget: Float = 0
        var delayRTarget: Float = 0
        var shadowLTarget: Float = 0
        var shadowRTarget: Float = 0
        var directGainTarget: Float = 1
        var airGainTarget: Float = 1
        var crossfeedTarget: Float = 0
        var wetTarget: Float = 0

        func refreshTargets() {
            let orbit = Float(sinPhase)
            let frontBack = Float(cosPhase) * frontBackMotion
            let elevation = Float(cosPhase * cosPhase - sinPhase * sinPhase) * elevationMotion
            (panLTarget, panRTarget) = Self.panGains(orbit: orbit, depth: depthF)
            let rear = 1 - ((frontBack + 1) * 0.5)
            directGainTarget = (1 - distance * 0.3) * (1 - rear * 0.25)
            let itd = Self.itdSamples(orbit: orbit, depth: depthF, sampleRate: sampleRateF)
            delayLTarget = orbit > 0 ? itd : 0
            delayRTarget = orbit < 0 ? itd : 0
            let shadow = (0.5 + distance * 0.3)
            shadowLTarget = max(0, orbit) * shadow
            shadowRTarget = max(0, -orbit) * shadow
            airGainTarget = max(0.25, 0.82 + elevation * 0.32 - rear * 0.22)
            crossfeedTarget = 0.05 + rear * 0.28
            wetTarget = min(room * (0.55 + rear * 0.4 + abs(elevation) * 0.18), 1)
        }
        refreshTargets()

        for frame in 0..<frameCount {
            if frame & 31 == 0 { refreshTargets() }

            panLSm += slew * (panLTarget - panLSm)
            panRSm += slew * (panRTarget - panRSm)
            delayLSm += slew * (delayLTarget - delayLSm)
            delayRSm += slew * (delayRTarget - delayRSm)
            shadowAmtLSm += slew * (shadowLTarget - shadowAmtLSm)
            shadowAmtRSm += slew * (shadowRTarget - shadowAmtRSm)
            directGainSm += slew * (directGainTarget - directGainSm)
            airGainSm += slew * (airGainTarget - airGainSm)
            crossfeedSm += slew * (crossfeedTarget - crossfeedSm)
            wetSm += slew * (wetTarget - wetSm)

            let index = frame * 2
            let inputL = samples[index]
            let inputR = samples[index + 1]
            let mid = (inputL + inputR) * 0.5
            let sideRaw = (inputL - inputR) * 0.5
            let retainedSide = sideRaw * (1 - depthF * 0.55)

            let pannedL = mid * panLSm + retainedSide
            let pannedR = mid * panRSm - retainedSide
            delayL[writeIndex] = pannedL
            delayR[writeIndex] = pannedR

            var left = fractionalRead(delayL, writeIndex: writeIndex, delaySamples: delayLSm, count: Self.delaySamples) * directGainSm
            var right = fractionalRead(delayR, writeIndex: writeIndex, delaySamples: delayRSm, count: Self.delaySamples) * directGainSm

            shadowL += shadowAlpha * (left - shadowL)
            shadowR += shadowAlpha * (right - shadowR)
            left = left * (1 - shadowAmtLSm) + shadowL * shadowAmtLSm * 0.88
            right = right * (1 - shadowAmtRSm) + shadowR * shadowAmtRSm * 0.88

            if bassBoost > 0 {
                bassL += bassAlpha * (left - bassL)
                bassR += bassAlpha * (right - bassR)
                left += bassL * bassGain
                right += bassR * bassGain
            }

            lowpassL += airAlpha * (left - lowpassL)
            lowpassR += airAlpha * (right - lowpassR)
            left = lowpassL + (left - lowpassL) * airGainSm
            right = lowpassR + (right - lowpassR) * airGainSm

            let cf = crossfeedSm
            let crossedL = left * (1 - cf) + right * cf
            let crossedR = right * (1 - cf) + left * cf
            left = crossedL
            right = crossedR

            if room > 0 {
                let roomIndex = reverbIndex
                var wetL: Float = 0
                var wetR: Float = 0
                for tap in 0..<roomTapOffsets.count {
                    var tapIndex = roomIndex - roomTapOffsets[tap]
                    if tapIndex < 0 { tapIndex += Self.roomBufferSamples }
                    wetL += reverbL[tapIndex] * Self.roomTapGains[tap]
                    wetR += reverbR[tapIndex] * Self.roomTapGains[tap]
                }
                let crossL = wetL * (1 - spread) + wetR * spread
                let crossR = wetR * (1 - spread) + wetL * spread
                roomDampL += 0.3 * (crossL - roomDampL)
                roomDampR += 0.3 * (crossR - roomDampR)
                let roomMix = wetSm * 0.38
                let feedbackMix = wetSm * 0.3
                reverbL[roomIndex] = left + roomDampR * feedbackMix
                reverbR[roomIndex] = right + roomDampL * feedbackMix
                left += crossL * roomMix
                right += crossR * roomMix
                reverbIndex += 1
                if reverbIndex == Self.roomBufferSamples { reverbIndex = 0 }
            }

            left = inputL * (1 - intensity) + left * intensity
            right = inputR * (1 - intensity) + right * intensity
            let focus = centerFocus * 0.45
            left = left * (1 - focus) + mid * focus
            right = right * (1 - focus) + mid * focus

            // ×1.08 은 Sapphire 그대로. 넘치는 봉우리는 뒤의 리미터가 막는다.
            samples[index] = left * 1.08
            samples[index + 1] = right * 1.08
            writeIndex += 1
            if writeIndex == Self.delaySamples { writeIndex = 0 }

            let nextSin = sinPhase * stepCos + cosPhase * stepSin
            cosPhase = cosPhase * stepCos - sinPhase * stepSin
            sinPhase = nextSin
        }
        phase += phaseStep * Double(frameCount)
        phase.formTruncatingRemainder(dividingBy: 2.0 * .pi)
        if phase < 0 { phase += 2.0 * .pi }
    }
}

// MARK: - 가상 서라운드

/// 측면 신호를 넓히고 뒤쪽 지연을 섞는 가상 서라운드 처리기. 인터리브 스테레오만.
final class SurroundProcessor: @unchecked Sendable {
    private static let delaySamples = 8192

    private var currentSampleRate: Double
    private let delayL, delayR: UnsafeMutablePointer<Float>
    private var writeIndex = 0
    private var sideLowL: Float = 0
    private var rearDampL: Float = 0
    private var rearDampR: Float = 0

    init(sampleRate: Double) {
        currentSampleRate = sampleRate
        delayL = .allocate(capacity: Self.delaySamples); delayR = .allocate(capacity: Self.delaySamples)
        delayL.initialize(repeating: 0, count: Self.delaySamples); delayR.initialize(repeating: 0, count: Self.delaySamples)
    }

    deinit {
        delayL.deallocate(); delayR.deallocate()
    }

    /// 비실시간. 상태도 비운다.
    func setSampleRate(_ fs: Double) {
        currentSampleRate = fs
        reset()
    }

    func reset() {
        delayL.update(repeating: 0, count: Self.delaySamples); delayR.update(repeating: 0, count: Self.delaySamples)
        writeIndex = 0
        sideLowL = 0; rearDampL = 0; rearDampR = 0
    }

    @_optimize(speed)
    func process(_ samples: UnsafeMutablePointer<Float>, frames frameCount: Int, settings: SurroundSettings) {
        let sampleRate = Float(max(currentSampleRate, 8000.0))
        let width = Float(settings.width)
        let crossfeed = Float(settings.crossfeed)
        let ambience = Float(settings.ambience)
        let depth = Float(settings.depth)
        let centerFocus = Float(settings.centerFocus)

        let lowAlpha = 1 - expf(-2 * .pi * 220 / sampleRate)

        let rearBase = 0.0085 + 0.017 * depth
        let leftRearDelay = min(sampleRate * rearBase, Float(Self.delaySamples - 2))
        let rightRearDelay = min(sampleRate * (rearBase * 1.63 + 0.0037), Float(Self.delaySamples - 2))
        let feedback = 0.22 + 0.3 * depth
        let dampAlpha: Float = 0.32
        let rearMix = ambience * 0.5
        let focus = centerFocus * 0.5
        let norm = 1 / (1 + (width - 1) * 0.32 + rearMix * 0.6)

        for frame in 0..<frameCount {
            let index = frame * 2
            let inputL = samples[index]
            let inputR = samples[index + 1]
            let mid = (inputL + inputR) * 0.5
            let sideRaw = (inputL - inputR) * 0.5

            sideLowL += lowAlpha * (sideRaw - sideLowL)
            let sideLow = sideLowL
            let sideHigh = sideRaw - sideLow
            let side = sideLow + sideHigh * width

            var left = mid + side
            var right = mid - side

            let fedL = left * (1 - crossfeed) + right * crossfeed
            let fedR = right * (1 - crossfeed) + left * crossfeed
            left = fedL
            right = fedR

            delayL[writeIndex] = inputL + rearDampL * feedback
            delayR[writeIndex] = inputR + rearDampR * feedback
            let delayedL = fractionalRead(delayL, writeIndex: writeIndex, delaySamples: leftRearDelay, count: Self.delaySamples)
            let delayedR = fractionalRead(delayR, writeIndex: writeIndex, delaySamples: rightRearDelay, count: Self.delaySamples)
            rearDampL += dampAlpha * (delayedL - rearDampL)
            rearDampR += dampAlpha * (delayedR - rearDampR)

            left += delayedR * rearMix
            right += delayedL * rearMix

            left = left * (1 - focus) + mid * focus
            right = right * (1 - focus) + mid * focus

            samples[index] = left * norm
            samples[index + 1] = right * norm
            writeIndex += 1
            if writeIndex == Self.delaySamples { writeIndex = 0 }
        }
    }
}
