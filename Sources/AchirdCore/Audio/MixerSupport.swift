// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Audio/MixerSupport.swift (AGPL-3.0) — GainRamp·LookaheadLimiter·LatestOnlyMailbox·TapWatchdogState 만, 본문 그대로
// 실시간 규칙: `GainRamp.apply` 와 `LookaheadLimiter.process` 는 오디오 IOProc 스레드에서 돈다. 할당·잠금·await·로그 없음.
// 리미터 상태는 그 한 스레드만 만지므로 `@unchecked Sendable`.
import Foundation
import Accelerate

// MARK: - Gain ramp

enum GainRamp {
    static func step(from: Float, to: Float, frames: Int) -> Float {
        guard frames > 0 else { return 0 }
        return (to - from) / Float(frames)
    }

    static func apply(
        input: UnsafePointer<Float>,
        output: UnsafeMutablePointer<Float>,
        frames: Int,
        channels: Int,
        from: Float,
        to: Float
    ) {
        guard frames > 0, channels > 0 else { return }
        let total = vDSP_Length(frames * channels)
        if from == to {
            if to == 0 {
                vDSP_vclr(output, 1, total)
            } else if to == 1 {
                if UnsafeRawPointer(input) != UnsafeRawPointer(output) {
                    memmove(output, input, frames * channels * MemoryLayout<Float>.size)
                }
            } else {
                var gain = to
                vDSP_vsmul(input, 1, &gain, output, 1, total)
            }
            return
        }
        var increment = step(from: from, to: to, frames: frames)
        for channel in 0..<channels {
            var start = from
            vDSP_vrampmul(
                input.advanced(by: channel), vDSP_Stride(channels),
                &start, &increment,
                output.advanced(by: channel), vDSP_Stride(channels),
                vDSP_Length(frames)
            )
        }
    }
}

// MARK: - Lookahead peak limiter

final class LookaheadLimiter: @unchecked Sendable {
    static let maxChannels = 8

    let lookaheadFrames: Int
    let ceiling: Float
    private let releaseCoefficient: Float

    private let delayLine: UnsafeMutablePointer<Float>
    private var delayChannels = 0
    private var delayIndex = 0

    private let windowCapacity: Int
    private let windowValues: UnsafeMutablePointer<Float>
    private let windowSerials: UnsafeMutablePointer<Int>
    private var windowHead = 0
    private var windowCount = 0
    private var serial = 0

    private let boxcar: UnsafeMutablePointer<Float>
    private var boxcarIndex = 0
    private var boxcarSum: Double

    private let swapScratch: UnsafeMutablePointer<Float>

    private(set) var envelope: Float = 1
    private var framesSinceReduction = Int.max / 2

    init(sampleRate: Double, lookaheadSeconds: Double = 0.003, releaseSeconds: Double = 0.12, ceiling: Float = 0.97) {
        let rate = max(sampleRate, 8000)
        lookaheadFrames = max(16, Int(rate * lookaheadSeconds))
        self.ceiling = ceiling
        releaseCoefficient = 1 - expf(-1 / Float(rate * releaseSeconds))
        delayLine = .allocate(capacity: lookaheadFrames * Self.maxChannels)
        delayLine.initialize(repeating: 0, count: lookaheadFrames * Self.maxChannels)
        windowCapacity = lookaheadFrames + 2
        windowValues = .allocate(capacity: windowCapacity)
        windowValues.initialize(repeating: 1, count: windowCapacity)
        windowSerials = .allocate(capacity: windowCapacity)
        windowSerials.initialize(repeating: 0, count: windowCapacity)
        boxcar = .allocate(capacity: lookaheadFrames)
        boxcar.initialize(repeating: 1, count: lookaheadFrames)
        boxcarSum = Double(lookaheadFrames)
        swapScratch = .allocate(capacity: lookaheadFrames * Self.maxChannels)
        swapScratch.initialize(repeating: 0, count: lookaheadFrames * Self.maxChannels)
    }

    deinit {
        delayLine.deallocate()
        windowValues.deallocate()
        windowSerials.deallocate()
        boxcar.deallocate()
        swapScratch.deallocate()
    }

    var latencyFrames: Int { lookaheadFrames }

    /// 렌더 스레드, 할당 없음. 지연선·창·포락선을 새로 만든 때로 돌린다.
    func reset() {
        delayLine.update(repeating: 0, count: lookaheadFrames * Self.maxChannels)
        delayIndex = 0
        windowHead = 0
        windowCount = 0
        boxcar.update(repeating: 1, count: lookaheadFrames)
        boxcarIndex = 0
        boxcarSum = Double(lookaheadFrames)
        envelope = 1
        framesSinceReduction = Int.max / 2
    }

    @_optimize(speed)
    func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        guard frames > 0, channels > 0, channels <= Self.maxChannels else { return }
        if channels != delayChannels {
            delayLine.update(repeating: 0, count: lookaheadFrames * Self.maxChannels)
            delayChannels = channels
            delayIndex = 0
        }

        if envelope == 1, framesSinceReduction > 2 * lookaheadFrames {
            var peak: Float = 0
            vDSP_maxmgv(samples, 1, &peak, vDSP_Length(frames * channels))
            if peak <= ceiling {
                delayOnly(samples, frames: frames, channels: channels)
                framesSinceReduction = min(framesSinceReduction + frames, Int.max / 2)
                return
            }
        }

        for frame in 0..<frames {
            let base = frame * channels
            var peak: Float = 0
            for channel in 0..<channels { peak = max(peak, abs(samples[base + channel])) }
            let required: Float = peak > ceiling ? ceiling / peak : 1
            let windowMin = pushRequiredGain(required)
            boxcarSum += Double(windowMin - boxcar[boxcarIndex])
            boxcar[boxcarIndex] = windowMin
            boxcarIndex += 1
            if boxcarIndex == lookaheadFrames { boxcarIndex = 0 }
            let smoothed = min(Float(boxcarSum / Double(lookaheadFrames)), 1)

            if smoothed <= envelope {
                envelope = smoothed
            } else {
                envelope += releaseCoefficient * (smoothed - envelope)
                if envelope > 0.99999, smoothed >= 1 { envelope = 1 }
            }
            if windowMin < 1 { framesSinceReduction = 0 } else { framesSinceReduction += 1 }

            let slot = delayIndex * channels
            for channel in 0..<channels {
                let delayed = delayLine[slot + channel]
                delayLine[slot + channel] = samples[base + channel]
                samples[base + channel] = Self.softKnee(delayed * envelope, ceiling: ceiling)
            }
            delayIndex += 1
            if delayIndex == lookaheadFrames { delayIndex = 0 }
        }
    }

    @inline(__always)
    static func softKnee(_ sample: Float, ceiling: Float) -> Float {
        let magnitude = abs(sample)
        guard magnitude > ceiling else { return sample }
        let headroom = 1 - ceiling
        let shaped = ceiling + headroom * tanhf((magnitude - ceiling) / headroom)
        return sample < 0 ? -shaped : shaped
    }

    @inline(__always)
    private func pushRequiredGain(_ value: Float) -> Float {
        while windowCount > 0 {
            let back = (windowHead + windowCount - 1) % windowCapacity
            if windowValues[back] >= value { windowCount -= 1 } else { break }
        }
        let insert = (windowHead + windowCount) % windowCapacity
        windowValues[insert] = value
        windowSerials[insert] = serial
        windowCount += 1
        let oldestAllowed = serial - lookaheadFrames
        while windowCount > 0, windowSerials[windowHead] < oldestAllowed {
            windowHead = (windowHead + 1) % windowCapacity
            windowCount -= 1
        }
        serial += 1
        return windowValues[windowHead]
    }

    @inline(__always)
    private func delayOnly(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        let floatBytes = MemoryLayout<Float>.size
        if frames >= lookaheadFrames {
            let tail = lookaheadFrames - delayIndex
            memcpy(swapScratch, delayLine + delayIndex * channels, tail * channels * floatBytes)
            if delayIndex > 0 {
                memcpy(swapScratch + tail * channels, delayLine, delayIndex * channels * floatBytes)
            }
            memcpy(delayLine, samples + (frames - lookaheadFrames) * channels, lookaheadFrames * channels * floatBytes)
            delayIndex = 0
            memmove(samples + lookaheadFrames * channels, samples, (frames - lookaheadFrames) * channels * floatBytes)
            memcpy(samples, swapScratch, lookaheadFrames * channels * floatBytes)
        } else {
            var frame = 0
            while frame < frames {
                let run = min(frames - frame, lookaheadFrames - delayIndex)
                let count = run * channels
                let block = samples + frame * channels
                let slot = delayLine + delayIndex * channels
                memcpy(swapScratch, slot, count * floatBytes)
                memcpy(slot, block, count * floatBytes)
                memcpy(block, swapScratch, count * floatBytes)
                delayIndex += run
                if delayIndex == lookaheadFrames { delayIndex = 0 }
                frame += run
            }
        }
        serial += frames
        windowHead = 0
        windowCount = 0
        boxcarSum = Double(lookaheadFrames)
    }
}

// MARK: - Build mailbox

struct LatestOnlyMailbox<Value: Equatable> {
    private(set) var pending: Value?
    private(set) var lastApplied: Value?
    private(set) var isDraining = false
    private var forceNext = false

    mutating func post(_ value: Value, force: Bool = false) -> Bool {
        pending = value
        if force { forceNext = true }
        guard !isDraining else { return false }
        isDraining = true
        return true
    }

    mutating func take() -> Value? {
        guard let value = pending else {
            isDraining = false
            return nil
        }
        pending = nil
        if value == lastApplied && !forceNext {
            isDraining = false
            return nil
        }
        forceNext = false
        return value
    }

    mutating func forceRebuild(fallback: Value?) -> Bool {
        guard let value = pending ?? fallback else { return false }
        return post(value, force: true)
    }

    mutating func markApplied(_ value: Value) { lastApplied = value }

    mutating func invalidateApplied() { lastApplied = nil }
}

// MARK: - Tap watchdog

struct TapWatchdogState: Equatable {
    var lastRenderCount: UInt64 = 0
    var stalledChecks = 0
    var healthyChecks = 0
    var rebuilds = 0

    enum Verdict: Equatable { case healthy, waiting, rebuild, failOpen }

    static let stallChecksBeforeAction = 2
    static let healthyChecksToForgive = 30

    mutating func observe(renderCount: UInt64) -> Verdict {
        if renderCount != lastRenderCount {
            lastRenderCount = renderCount
            stalledChecks = 0
            healthyChecks += 1
            if healthyChecks >= Self.healthyChecksToForgive { rebuilds = 0 }
            return .healthy
        }
        healthyChecks = 0
        stalledChecks += 1
        guard stalledChecks >= Self.stallChecksBeforeAction else { return .waiting }
        stalledChecks = 0
        if rebuilds == 0 {
            rebuilds += 1
            return .rebuild
        }
        return .failOpen
    }
}
