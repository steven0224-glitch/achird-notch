import CoreVideo
import XCTest
@testable import AchirdCore

final class FaceMatcherTests: XCTestCase {
    private func vector(_ index: Int) -> [Float] {
        var sample = Array(repeating: Float.zero, count: 128)
        sample[index] = 2
        return sample
    }

    func testInterruptionOrDifferentFaceCannotFinishEarlierEnrollment() {
        var session = FaceMatchSession()
        let a = vector(0), b = vector(1)
        XCTAssertFalse(session.enroll(a))
        session.resetAttempt()
        XCTAssertEqual(session.enrollmentCount, 0)
        XCTAssertFalse(session.enroll(a))
        XCTAssertFalse(session.enroll(a))
        XCTAssertFalse(session.enroll(b))
        XCTAssertEqual(session.enrollmentCount, 1)
        XCTAssertFalse(session.enroll(b))
        XCTAssertTrue(session.enroll(b))
        XCTAssertFalse(session.matches(a, yaw: nil, requireMovement: false))
        XCTAssertFalse(session.matches(b, yaw: nil, requireMovement: false))
        XCTAssertFalse(session.matches(b, yaw: nil, requireMovement: false))
        session.resetAttempt()
        XCTAssertTrue(session.isEnrolled)
        XCTAssertFalse(session.matches(b, yaw: nil, requireMovement: false))
        XCTAssertFalse(session.matches(b, yaw: nil, requireMovement: false))
        XCTAssertFalse(session.matches(a, yaw: nil, requireMovement: false))
        XCTAssertFalse(session.matches(b, yaw: nil, requireMovement: false))
        XCTAssertFalse(session.matches(b, yaw: nil, requireMovement: false))
        XCTAssertTrue(session.matches(b, yaw: nil, requireMovement: false))
        session.clear()
        XCTAssertFalse(session.isEnrolled)
        XCTAssertFalse(session.matches(b, yaw: nil, requireMovement: false))
    }

    func testRejectsMalformedEmbeddingAndBreaksStreak() {
        var session = FaceMatchSession()
        for invalid in [[], [1], Array(repeating: Float.nan, count: 128), Array(repeating: 0, count: 128)] {
            XCTAssertFalse(session.enroll(vector(0)))
            XCTAssertFalse(session.enroll(invalid))
            XCTAssertEqual(session.enrollmentCount, 0)
        }
    }

    func testMovementRequiresNeutralTurnReturnAndThreeStableFramesFromSameFace() {
        let a = vector(0), other = vector(1)
        var session = FaceMatchSession()
        for _ in 0..<3 { _ = session.enroll(a) }
        func compare(_ yaw: Double?, _ embedding: [Float]? = nil) -> Bool {
            session.matches(embedding ?? a, yaw: yaw, requireMovement: true)
        }
        // A stationary face, unknown pose and starting with a turned face cannot complete this sequence.
        for _ in 0..<12 { XCTAssertFalse(compare(0.02)) }
        XCTAssertEqual(session.movementStep, .turn)
        XCTAssertFalse(compare(nil))
        XCTAssertFalse(compare(.nan))
        XCTAssertFalse(compare(0.3))
        XCTAssertEqual(session.movementStep, .center)
        XCTAssertFalse(compare(0.01))
        XCTAssertFalse(compare(-0.32))
        XCTAssertFalse(compare(0.32))
        XCTAssertEqual(session.movementStep, .turn)
        XCTAssertFalse(compare(0.32))
        XCTAssertEqual(session.movementStep, .returnToCenter)
        XCTAssertFalse(compare(0, other))
        XCTAssertEqual(session.movementStep, .center)
        for _ in 0..<4 { XCTAssertFalse(compare(0)) }
        // Dropping the face from view resets all pose evidence while retaining the enrolled profile.
        XCTAssertFalse(compare(-0.3))
        XCTAssertFalse(compare(-0.3))
        session.resetAttempt()
        XCTAssertEqual(session.movementStep, .center)
        XCTAssertTrue(session.isEnrolled)
        XCTAssertFalse(compare(0))
        XCTAssertFalse(compare(-0.32))
        XCTAssertFalse(compare(-0.32))
        XCTAssertFalse(compare(0))
        XCTAssertFalse(compare(0))
        XCTAssertEqual(session.movementStep, .checking)
        XCTAssertTrue(compare(0))
    }

    func testFivePointFitPreservesVisionCoordinateOrientation() throws {
        let moved = CGAffineTransform(translationX: 140, y: 300).rotated(by: 0.22).scaledBy(x: 2.5, y: 2.5)
        let points = FaceMatcher.template.map { $0.applying(moved) }
        let fit = try XCTUnwrap(FaceMatcher.alignmentTransform(for: points))
        for (p, target) in zip(points, FaceMatcher.template) {
            XCTAssertEqual(p.applying(fit).x, target.x, accuracy: 0.001)
            XCTAssertEqual(p.applying(fit).y, target.y, accuracy: 0.001)
        }
        XCTAssertNil(FaceMatcher.alignmentTransform(for: Array(repeating: CGPoint.zero, count: 5)))
    }

    func testBundledModelRunsOnSyntheticPixelsAndBlankSceneFindsNoFace() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let matcher = try FaceMatcher(modelURL: repo.appendingPathComponent("Resources/Face/FaceEmbedding.mlmodelc"))
        var storage: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 112, 112, kCVPixelFormatType_32BGRA, nil, &storage), kCVReturnSuccess)
        let buffer = try XCTUnwrap(storage)
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer)!, 0, CVPixelBufferGetBytesPerRow(buffer) * 112)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let embedding = try matcher.embedding(aligned: buffer)
        XCTAssertEqual(embedding.count, 128)
        XCTAssertTrue(embedding.allSatisfy(\.isFinite))
        guard case .noFace = try matcher.analyze(buffer) else { return XCTFail("blank scene should not yield a match") }
    }
}
