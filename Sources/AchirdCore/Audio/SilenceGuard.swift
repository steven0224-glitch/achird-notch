import Foundation

/// 앱을 tap 계획에서 뺀 이유(설계 §5.5 오류 처리, §5.9 감시).
public enum HoldReason: String, Sendable {
    case silence, stalled, createFailed
}

/// 보류한 앱 목록. 키는 `AudioApp.id`.
public struct AudioHolds: Sendable, Equatable {
    public private(set) var held: [String: HoldReason] = [:]
    private var createFailures: [String: Int] = [:]
    /// 무음 보류를 재시작으로 이미 한 번 풀어 준 앱.
    private var silenceRetried: Set<String> = []
    /// 권한이 확인돼 풀어 준 앱. 다시 무음이면 그 앱이 소리를 안 내는 것이지 권한 문제가 아니다.
    private var provenPermitted: Set<String> = []

    public init() {}

    public var ids: Set<String> { Set(held.keys) }

    public mutating func hold(_ id: String, _ reason: HoldReason) {
        held[id] = reason
    }

    /// 만들기 실패를 센다. 두 번째 실패면 `createFailed` 로 보류하고 true.
    public mutating func createFailed(_ id: String) -> Bool {
        let count = createFailures[id, default: 0] + 1
        createFailures[id] = count
        guard count >= 2 else { return false }
        held[id] = .createFailed
        return true
    }

    public mutating func createSucceeded(_ id: String) {
        createFailures[id] = nil
    }

    /// 기본 출력 장치가 바뀌었다. 만들기 실패·멈춤 보류와 실패 횟수를 지운다(무음 보류는 그대로).
    public mutating func outputDeviceChanged() {
        held = held.filter { $0.value == .silence }
        createFailures = [:]
    }

    /// 시험으로 녹음 권한이 확인됐다. 권한이 없어서 생겼을 수 있는 무음 보류를 풀고 다시 시도하게 한다.
    public mutating func permissionGranted() {
        provenPermitted.formUnion(held.filter { $0.value == .silence }.keys)
        held = held.filter { $0.value != .silence }
        silenceRetried = []
    }

    /// 무음 보류를 권한 거부의 근거로 셀 수 있는 앱인지.
    public func suggestsDenial(_ id: String) -> Bool { !provenPermitted.contains(id) }

    /// 그 앱의 `IsRunningOutput` 이 0 → 1 로 바뀌었다. 무음 보류는 한 번만 풀어 다시 시도하게 한다.
    public mutating func outputRestarted(_ id: String) {
        guard held[id] == .silence, !silenceRetried.contains(id) else { return }
        held[id] = nil
        silenceRetried.insert(id)
    }
}

/// 소리를 내는 중인데 tap 입력이 정확히 0 인 상태가 `window` 동안 이어지면 발동한다(설계 §5.9, F5).
public struct SilenceGuard: Sendable, Equatable {
    public static let window: TimeInterval = 2

    private var zeroSince: [String: Date] = [:]
    public private(set) var trippedOwners: Set<String> = []

    public init() {}

    /// 서로 다른 앱 둘 이상이 발동했고 그 뒤로 0 이 아닌 입력을 한 번도 못 봤다.
    public var permissionLooksDenied: Bool { trippedOwners.count >= 2 }

    /// 발동이면 true. 같은 앱은 다시 `window` 를 채워야 또 발동한다.
    public mutating func observe(ownerID: String, isRunningOutput: Bool, inputPeak: Float, now: Date) -> Bool {
        guard isRunningOutput else {
            zeroSince[ownerID] = nil
            return false
        }
        guard inputPeak == 0 else {
            zeroSince[ownerID] = nil
            // 어느 앱이든 0 이 아닌 값이 왔으면 권한은 살아 있다.
            trippedOwners.removeAll()
            return false
        }
        guard let start = zeroSince[ownerID] else {
            zeroSince[ownerID] = now
            return false
        }
        guard now.timeIntervalSince(start) >= Self.window else { return false }
        zeroSince[ownerID] = nil
        trippedOwners.insert(ownerID)
        return true
    }

    public mutating func forget(_ ownerID: String) {
        zeroSince[ownerID] = nil
    }

    /// 이 앱의 발동은 권한 판정에서 뺀다.
    public mutating func discount(_ ownerID: String) {
        trippedOwners.remove(ownerID)
    }

    public mutating func clearTrips() {
        trippedOwners.removeAll()
    }
}
