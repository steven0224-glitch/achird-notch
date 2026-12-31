import XCTest
@testable import AchirdCore

final class AudioLatencyTests: XCTestCase {
    func testLatencyEstimate() {
        // 버퍼 512 + 장치 지연 60 + 안전 여유 48 프레임 at 48 kHz = 12.9166 ms, 리미터 2 ms 를 더한다.
        XCTAssertEqual(AudioLatency.estimateMs(deviceFrames: 512 + 60 + 48, sampleRate: 48_000), 14.9166, accuracy: 0.01)
    }

    func testZeroRateIsZero() {
        XCTAssertEqual(AudioLatency.estimateMs(deviceFrames: 620, sampleRate: 0), 0)
    }
}
