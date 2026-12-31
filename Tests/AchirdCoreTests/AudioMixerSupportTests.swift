// Ported from cshariq/Sapphire @45341a6 SapphireTests/MixerSupportTests.swift (AGPL-3.0) — 리미터·램프·우편함·감시 시험만, 마지막 시험은 SapphireTests/GraphicEQTests.swift 에서
import XCTest
@testable import AchirdCore

final class AudioMixerSupportTests: XCTestCase {

    // MARK: Limiter

    func testLimiterKeepsBoostedPeaksUnderCeilingWithoutHardClipping() {
        let limiter = LookaheadLimiter(sampleRate: 48000, lookaheadSeconds: 0.002)
        let frames = 4800
        var buffer = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let value = 2.0 * sinf(2 * .pi * 1000 * Float(frame) / 48000)
            buffer[frame * 2] = value
            buffer[frame * 2 + 1] = value
        }
        buffer.withUnsafeMutableBufferPointer { limiter.process($0.baseAddress!, frames: frames, channels: 2) }
        let peak = buffer.map(abs).max() ?? 0
        XCTAssertLessThanOrEqual(peak, 1.0)
        XCTAssertGreaterThan(peak, 0.9, "the limiter should not crush the signal")
        let atCeiling = buffer.filter { abs($0) >= limiter.ceiling - 1e-6 }.count
        XCTAssertLessThan(atCeiling, buffer.count / 10)
    }

    func testLimiterPassesQuietAudioThroughDelayedOnly() {
        let limiter = LookaheadLimiter(sampleRate: 48000, lookaheadSeconds: 0.002)
        let delay = limiter.latencyFrames
        let frames = 1024
        var buffer = (0..<frames).map { Float($0 % 50) / 100 }
        let input = buffer
        buffer.withUnsafeMutableBufferPointer { limiter.process($0.baseAddress!, frames: frames, channels: 1) }
        for index in 0..<delay { XCTAssertEqual(buffer[index], 0) }
        for index in delay..<frames { XCTAssertEqual(buffer[index], input[index - delay], accuracy: 1e-6) }
        XCTAssertEqual(limiter.envelope, 1)
    }

    func testLimiterGainComesDownBeforeTheTransientLeavesTheDelay() {
        let limiter = LookaheadLimiter(sampleRate: 48000, lookaheadSeconds: 0.002)
        let frames = 2048
        var buffer = [Float](repeating: 0.1, count: frames)
        buffer[1000] = 3.0
        buffer.withUnsafeMutableBufferPointer { limiter.process($0.baseAddress!, frames: frames, channels: 1) }
        let delayedSpike = buffer[1000 + limiter.latencyFrames]
        XCTAssertLessThanOrEqual(abs(delayedSpike), 1.0)
        XCTAssertGreaterThan(abs(delayedSpike), 0.9)
    }

    func testSoftKneeIsContinuousAndBounded() {
        XCTAssertEqual(LookaheadLimiter.softKnee(0.5, ceiling: 0.97), 0.5)
        XCTAssertEqual(LookaheadLimiter.softKnee(0.97, ceiling: 0.97), 0.97, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(LookaheadLimiter.softKnee(10, ceiling: 0.97), 1.0)
        XCTAssertEqual(LookaheadLimiter.softKnee(-10, ceiling: 0.97), -LookaheadLimiter.softKnee(10, ceiling: 0.97))
    }

    // MARK: Ramp

    func testGainRampIsLinearAcrossTheBuffer() {
        let frames = 4
        let input = [Float](repeating: 1, count: frames * 2)
        var output = [Float](repeating: 0, count: frames * 2)
        input.withUnsafeBufferPointer { inPtr in
            output.withUnsafeMutableBufferPointer { outPtr in
                GainRamp.apply(input: inPtr.baseAddress!, output: outPtr.baseAddress!, frames: frames, channels: 2, from: 0, to: 1)
            }
        }
        XCTAssertEqual(output, [0, 0, 0.25, 0.25, 0.5, 0.5, 0.75, 0.75])
        XCTAssertEqual(GainRamp.step(from: 1, to: 0.5, frames: 10), -0.05, accuracy: 1e-6)
        XCTAssertEqual(GainRamp.step(from: 1, to: 0.5, frames: 0), 0)
    }

    func testUnchangedGainIsAPlainScale() {
        let input: [Float] = [0.5, -0.5, 1, -1]
        var output = [Float](repeating: 0, count: 4)
        input.withUnsafeBufferPointer { inPtr in
            output.withUnsafeMutableBufferPointer { outPtr in
                GainRamp.apply(input: inPtr.baseAddress!, output: outPtr.baseAddress!, frames: 2, channels: 2, from: 2, to: 2)
            }
        }
        XCTAssertEqual(output, [1, -1, 2, -2])
    }

    /// 게인이 그대로 0 이면 지우고, 그대로 1 이면 복사한다(같은 버퍼면 건드리지 않는다).
    func testUnchangedZeroClearsAndUnchangedOneCopies() {
        let input: [Float] = [0.5, -0.5, 1, -1, 0.25, -0.75]
        var output = [Float](repeating: 9, count: 6)
        input.withUnsafeBufferPointer { inPtr in
            output.withUnsafeMutableBufferPointer { outPtr in
                GainRamp.apply(input: inPtr.baseAddress!, output: outPtr.baseAddress!, frames: 3, channels: 2, from: 0, to: 0)
            }
        }
        XCTAssertEqual(output, [0, 0, 0, 0, 0, 0])

        output = [Float](repeating: 9, count: 6)
        input.withUnsafeBufferPointer { inPtr in
            output.withUnsafeMutableBufferPointer { outPtr in
                GainRamp.apply(input: inPtr.baseAddress!, output: outPtr.baseAddress!, frames: 3, channels: 2, from: 1, to: 1)
            }
        }
        XCTAssertEqual(output, input)

        var inPlace = input
        inPlace.withUnsafeMutableBufferPointer { p in
            GainRamp.apply(input: UnsafePointer(p.baseAddress!), output: p.baseAddress!, frames: 3, channels: 2, from: 1, to: 1)
        }
        XCTAssertEqual(inPlace, input)
    }

    // MARK: Routing
    // MARK: Mailbox

    func testMailboxCoalescesToTheLatestPlanAndDropsDuplicates() {
        var mailbox = LatestOnlyMailbox<Int>()
        XCTAssertTrue(mailbox.post(1))
        XCTAssertFalse(mailbox.post(2), "a drain is already scheduled")
        XCTAssertEqual(mailbox.take(), 2)
        mailbox.markApplied(2)
        XCTAssertNil(mailbox.take())
        XCTAssertFalse(mailbox.isDraining)
        XCTAssertTrue(mailbox.post(2))
        XCTAssertNil(mailbox.take(), "same as the applied plan")
        XCTAssertTrue(mailbox.post(2, force: true))
        XCTAssertEqual(mailbox.take(), 2)
    }

    func testForcedRebuildKeepsANewerPendingPlan() {
        var mailbox = LatestOnlyMailbox<Int>()
        XCTAssertTrue(mailbox.post(1))
        XCTAssertEqual(mailbox.take(), 1)
        mailbox.markApplied(1)
        XCTAssertNil(mailbox.take())
        XCTAssertTrue(mailbox.post(2))
        XCTAssertFalse(mailbox.forceRebuild(fallback: 1), "a drain is already scheduled")
        XCTAssertEqual(mailbox.take(), 2)
        mailbox.markApplied(2)
        XCTAssertNil(mailbox.take())
        XCTAssertTrue(mailbox.forceRebuild(fallback: 2))
        XCTAssertEqual(mailbox.take(), 2)
        var empty = LatestOnlyMailbox<Int>()
        XCTAssertFalse(empty.forceRebuild(fallback: nil))
    }

    // MARK: Watchdog

    func testWatchdogRebuildsOnceThenFailsOpen() {
        var state = TapWatchdogState()
        XCTAssertEqual(state.observe(renderCount: 10), .healthy)
        XCTAssertEqual(state.observe(renderCount: 10), .waiting)
        XCTAssertEqual(state.observe(renderCount: 10), .rebuild)
        state.lastRenderCount = 0
        XCTAssertEqual(state.observe(renderCount: 0), .waiting)
        XCTAssertEqual(state.observe(renderCount: 0), .failOpen)
    }

    func testWatchdogForgivesAfterALongHealthyRun() {
        var state = TapWatchdogState(rebuilds: 1)
        for count in 1...UInt64(TapWatchdogState.healthyChecksToForgive) {
            XCTAssertEqual(state.observe(renderCount: count), .healthy)
        }
        XCTAssertEqual(state.rebuilds, 0)
    }

    // MARK: Limiter (from GraphicEQTests)

    private let rate = 48000.0

    func testLimiterNeverPassesAPeakAboveTheCeiling() {
        let limiter = LookaheadLimiter(sampleRate: rate, lookaheadSeconds: 0.002)
        var generator = SystemRandomNumberGenerator()
        let frames = 48000
        var buffer = (0..<frames * 2).map { index -> Float in
            let burst: Float = (index / 3000) % 3 == 0 ? 4 : 0.5
            return burst * Float.random(in: -1...1, using: &generator)
        }
        buffer.withUnsafeMutableBufferPointer { limiter.process($0.baseAddress!, frames: frames, channels: 2) }
        XCTAssertLessThanOrEqual(buffer.map(abs).max() ?? 0, limiter.ceiling + 1e-5)
    }
}