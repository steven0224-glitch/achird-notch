import Foundation

public enum FaceMovementStep: Equatable, Sendable { case center, turn, returnToCenter, checking }

/// Volatile samples for the camera test. No frames, identifiers or embeddings are persisted.
public struct FaceMatchSession: Sendable {
    public static let enrollmentSamples = 3
    public var enrollmentCount: Int { samples.count }
    public var isEnrolled: Bool { enrollmentCount == Self.enrollmentSamples }
    private var samples: [[Float]] = []
    private var consecutiveMatches = 0
    public private(set) var movementStep: FaceMovementStep = .center
    private var centerYaw = 0.0
    private var previousTurn: Double?
    private var previousMode: Bool?

    public init() {}

    public mutating func enroll(_ embedding: [Float]) -> Bool {
        guard !isEnrolled else { return true }
        guard let sample = Self.unitVector(embedding) else {
            resetAttempt()
            return false
        }
        // An interruption or a different person starts a new enrollment series.
        if !samples.allSatisfy({ Self.similarity($0, sample) >= 0.55 }) { samples.removeAll() }
        samples.append(sample)
        return isEnrolled
    }

    public mutating func matches(_ embedding: [Float], yaw: Double?, requireMovement: Bool) -> Bool {
        if previousMode != requireMovement {
            resetAttempt()
            previousMode = requireMovement
        }
        guard isEnrolled, let probe = Self.unitVector(embedding),
              samples.allSatisfy({ Self.similarity($0, probe) >= 0.50 }) else {
            resetAttempt()
            return false
        }
        if requireMovement {
            guard let yaw, yaw.isFinite else {
                resetAttempt()
                return false
            }
            guard followedMovement(yaw) else { return false }
        }
        consecutiveMatches = min(consecutiveMatches + 1, 3)
        return consecutiveMatches == 3
    }

    /// Movement feedback for a 2D camera exercise, measured relative to the user's initial neutral pose.
    private mutating func followedMovement(_ yaw: Double) -> Bool {
        switch movementStep {
        case .center:
            if abs(yaw) <= 0.15 {
                centerYaw = yaw
                movementStep = .turn
            }
        case .turn:
            let turn = yaw - centerYaw
            if abs(turn) >= 0.22 {
                if let previousTurn, turn * previousTurn > 0 { movementStep = .returnToCenter }
                previousTurn = turn
            } else {
                previousTurn = nil
            }
        case .returnToCenter, .checking:
            guard abs(yaw - centerYaw) <= 0.13 else {
                consecutiveMatches = 0
                movementStep = .returnToCenter
                return false
            }
            movementStep = .checking
            return true
        }
        return false
    }

    public mutating func resetAttempt() {
        if !isEnrolled { samples.removeAll() }
        consecutiveMatches = 0
        movementStep = .center
        previousTurn = nil
        previousMode = nil
    }

    public mutating func clear() { self = Self() }

    private static func unitVector(_ vector: [Float]) -> [Float]? {
        guard vector.count == 128 else { return nil }
        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm.isFinite, norm > 0.000001 else { return nil }
        return vector.map { $0 / norm }
    }

    private static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}
