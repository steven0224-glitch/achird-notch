import Foundation

/// 권한 시험 tap 한 번의 결과(설계 §5.2). 시험은 앱 쪽 `SystemAudioProbe` 가 돌린다.
public enum SystemAudioProbeResult: Sendable, Equatable, Codable {
    /// IOProc 가 정해진 횟수 불렸다.
    case granted
    /// HAL 호출 `stage` 가 `status` 로 실패했다.
    case failed(stage: String, status: Int32)
    /// 상한 시간 안에 IOProc 가 충분히 불리지 않았다(권한 창에 답하지 않음 포함).
    case timedOut

    public var logName: String {
        switch self {
        case .granted: "granted"
        case .failed: "failed"
        case .timedOut: "timedOut"
        }
    }
}

/// "시스템 오디오 녹음" 권한 상태. 공개 API 가 없어(설계 F5) 마지막 시험 결과나 무음 감시 거부를 UserDefaults 에 하나만 남긴다.
/// 값을 따로 들고 있지 않으므로 같은 defaults 를 보는 인스턴스는 늘 같은 값을 읽는다.
@MainActor
public final class SystemAudioPermissionStore {
    public static let key = "SystemAudioProbe.v1"

    /// `detail` 이 nil 이면 시험 결과가 아니라 무음 감시가 남긴 거부다.
    private struct Record: Codable {
        var granted: Bool
        var at: Date
        var detail: SystemAudioProbeResult?
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// nil = 기록 없음(아직 묻지 않음).
    public var answer: Bool? { load()?.granted }
    /// 마지막 시험 결과. 무음 감시 거부가 덮어썼으면 nil.
    public var lastResult: SystemAudioProbeResult? { load()?.detail }
    public var lastAt: Date? { load()?.at }

    public func record(_ r: SystemAudioProbeResult, at: Date) {
        save(Record(granted: r == .granted, at: at, detail: r))
    }

    /// 무음 감시가 권한 거부로 본 경우(설계 §5.9).
    public func recordSilenceDenial(at: Date) {
        save(Record(granted: false, at: at, detail: nil))
    }

    private func load() -> Record? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }

    private func save(_ record: Record) {
        // 세 칸짜리 값이라 인코딩은 실패하지 않는다.
        defaults.set(try? JSONEncoder().encode(record), forKey: Self.key)
    }
}
