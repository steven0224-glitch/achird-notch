import XCTest
@testable import AchirdCore

final class AudioSpatialTests: XCTestCase {

    private let fs = 48000.0

    private func run8D(_ p: EightDProcessor, _ buffer: inout [Float], settings: EightDSettings = EightDSettings(), chunk: Int = 512) {
        let frames = buffer.count / 2
        buffer.withUnsafeMutableBufferPointer { b in
            var start = 0
            while start < frames {
                let n = min(chunk, frames - start)
                p.process(b.baseAddress! + start * 2, frames: n, settings: settings)
                start += n
            }
        }
    }

    private func runSurround(_ p: SurroundProcessor, _ buffer: inout [Float], settings: SurroundSettings = SurroundSettings(), chunk: Int = 512) {
        let frames = buffer.count / 2
        buffer.withUnsafeMutableBufferPointer { b in
            var start = 0
            while start < frames {
                let n = min(chunk, frames - start)
                p.process(b.baseAddress! + start * 2, frames: n, settings: settings)
                start += n
            }
        }
    }

    /// 원 위에서 두 각의 거리.
    private func angularDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 2 * .pi)
        return min(d, 2 * .pi - d)
    }

    func testSilenceInSilenceOut() {
        var a = [Float](repeating: 0, count: 48000 * 2)
        run8D(EightDProcessor(sampleRate: fs), &a)
        XCTAssertTrue(a.allSatisfy { $0 == 0 })

        var b = [Float](repeating: 0, count: 48000 * 2)
        runSurround(SurroundProcessor(sampleRate: fs), &b)
        XCTAssertTrue(b.allSatisfy { $0 == 0 })
    }

    func testEightDPanIsEqualPower() {
        for i in 0...1000 {
            let orbit = Float(i) / 500 - 1
            let g = EightDProcessor.panGains(orbit: orbit, depth: 0.88)
            XCTAssertEqual(g.left * g.left + g.right * g.right, 1, accuracy: 1e-5, "orbit \(orbit)")
        }
    }

    func testITDNeverExceeds072ms() {
        let limit = Float(0.00072 * 48000) + 1e-4
        for i in 0...200 {
            let orbit = Float(i) / 100 - 1
            for j in 0...20 {
                let depth = Float(j) / 20
                XCTAssertLessThanOrEqual(EightDProcessor.itdSamples(orbit: orbit, depth: depth, sampleRate: 48000), limit)
            }
        }
        XCTAssertEqual(EightDProcessor.maxITDSeconds, 0.00072)
    }

    func testRotationPeriodIsOneOverSpeed() {
        let p = EightDProcessor(sampleRate: fs)
        let start = p.phase
        var s = EightDSettings()
        s.rotationSpeed = 0.25
        var buffer = [Float](repeating: 0, count: 48000 * 4 * 2)
        run8D(p, &buffer, settings: s)
        XCTAssertLessThan(angularDistance(p.phase, start), 1e-3)
    }

    func testPhaseWraps() {
        let p = EightDProcessor(sampleRate: fs)
        var s = EightDSettings()
        s.rotationSpeed = 0.5
        var chunk = [Float](repeating: 0, count: 512 * 2)
        var done = 0
        while done < 240_000 {
            let n = min(512, 240_000 - done)
            chunk.withUnsafeMutableBufferPointer { p.process($0.baseAddress!, frames: n, settings: s) }
            XCTAssertGreaterThanOrEqual(p.phase, 0)
            XCTAssertLessThan(p.phase, 2 * .pi)
            done += n
        }
        XCTAssertLessThan(angularDistance(p.phase, .pi), 1e-3)
    }

    func testMonoInputKeepsChannelsInPhase() {
        func mono() -> [Float] {
            var b = [Float](repeating: 0, count: 48000 * 2)
            for f in 0..<48000 {
                let v = 0.3 * sinf(2 * .pi * 440 * Float(f) / 48000)
                b[f * 2] = v
                b[f * 2 + 1] = v
            }
            return b
        }
        func correlation(_ b: [Float]) -> Float {
            var sum: Float = 0
            for f in 0..<(b.count / 2) { sum += b[f * 2] * b[f * 2 + 1] }
            return sum
        }
        var a = mono()
        run8D(EightDProcessor(sampleRate: fs), &a)
        XCTAssertGreaterThan(correlation(a), 0)

        var b = mono()
        runSurround(SurroundProcessor(sampleRate: fs), &b)
        XCTAssertGreaterThan(correlation(b), 0)
    }

    func testSurroundWidensSideSignal() {
        func sideRMS(width: Double) -> Float {
            let frames = 24000
            var b = [Float](repeating: 0, count: frames * 2)
            for f in 0..<frames {
                let v = 0.2 * sinf(2 * .pi * 2000 * Float(f) / 48000)
                b[f * 2] = v
                b[f * 2 + 1] = -v
            }
            var s = SurroundSettings()
            s.width = width
            runSurround(SurroundProcessor(sampleRate: fs), &b, settings: s)
            var sum: Float = 0
            for f in 4000..<frames {
                let d = b[f * 2] - b[f * 2 + 1]
                sum += d * d
            }
            return sqrtf(sum / Float(frames - 4000))
        }
        let narrow = sideRMS(width: 1.0)
        let wide = sideRMS(width: 1.7)
        XCTAssertGreaterThan(wide, narrow)
    }

    func testResetClearsTails() {
        var rng = SystemRandomNumberGenerator()
        func noise() -> [Float] { (0..<(24000 * 2)).map { _ in Float.random(in: -0.5...0.5, using: &rng) } }

        let e = EightDProcessor(sampleRate: fs)
        var a = noise()
        run8D(e, &a)
        e.reset()
        XCTAssertEqual(e.phase, 0)
        var silentA = [Float](repeating: 0, count: 24000 * 2)
        run8D(e, &silentA)
        XCTAssertTrue(silentA.allSatisfy { $0 == 0 })

        let s = SurroundProcessor(sampleRate: fs)
        var b = noise()
        runSurround(s, &b)
        s.reset()
        var silentB = [Float](repeating: 0, count: 24000 * 2)
        runSurround(s, &silentB)
        XCTAssertTrue(silentB.allSatisfy { $0 == 0 })
    }
}
