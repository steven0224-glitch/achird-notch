import Foundation
import Synchronization

/// HAL 프로세스 객체 하나(`kAudioHardwarePropertyProcessObjectList` 의 원소).
public struct AudioProcessRecord: Sendable, Equatable {
    public var objectID: UInt32
    public var pid: Int32
    public var bundleID: String
    public var isRunningOutput: Bool
    public var deviceUIDs: [String]

    public init(objectID: UInt32, pid: Int32, bundleID: String, isRunningOutput: Bool, deviceUIDs: [String]) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningOutput = isRunningOutput
        self.deviceUIDs = deviceUIDs
    }
}

/// 실행 중인 앱 하나(`NSRunningApplication` 에서 옮긴 값).
public struct RunningAppRecord: Sendable, Equatable {
    public var pid: Int32
    public var bundleID: String
    public var name: String
    /// `activationPolicy == .regular`.
    public var isRegular: Bool

    public init(pid: Int32, bundleID: String, name: String, isRegular: Bool) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.isRegular = isRegular
    }
}

/// HAL 에서 한 번에 읽은 값(설계 §5.3·§5.8).
public struct AudioSnapshot: Sendable, Equatable {
    public var processes: [AudioProcessRecord]
    public var devices: [AudioDeviceRecord]
    public var defaultOutputUID: String?
    /// pid → 부모 pid(`sysctl(KERN_PROC_PID)`).
    public var parents: [Int32: Int32]
    public var ownPID: Int32

    public init(processes: [AudioProcessRecord], devices: [AudioDeviceRecord], defaultOutputUID: String?,
                parents: [Int32: Int32], ownPID: Int32) {
        self.processes = processes
        self.devices = devices
        self.defaultOutputUID = defaultOutputUID
        self.parents = parents
        self.ownPID = ownPID
    }
}

/// HAL 리스너가 알려 주는 변화.
public enum AudioHALChange: Sendable, Equatable {
    case processes, devices, defaultOutput, sampleRate(deviceUID: String)
}

/// HAL 호출 실패. `stage`: `tap.create`·`aggregate.create`·`format`·`ioproc`·`alive`·`start`·`retarget`·`timeout`.
public struct AudioHALError: Error, Sendable, Equatable {
    public var stage: String
    public var status: Int32

    public init(stage: String, status: Int32) {
        self.stage = stage
        self.status = status
    }
}

/// 시스템 오디오 객체 읽기·쓰기(앱 쪽 `CoreAudioHAL`). 모든 호출은 HAL 직렬 큐에서.
public protocol AudioHAL: Sendable {
    func snapshot() async throws -> AudioSnapshot
    /// 장치 UID 로. 앱 쪽은 쓸 때마다 UID → ID 로 바꾼다(다시 꽂으면 ID 가 바뀜, 설계 §5.8).
    func setDefaultOutput(uid: String) async throws
    /// UID 가 `OutputDevices.ownAggregatePrefix` 로 시작하는 집합 장치를 지우고 그 수를 돌려준다.
    func removeLeftoverAggregates() async -> Int
    func setChangeHandler(_ h: (@Sendable (AudioHALChange) -> Void)?)
}

/// 앱 하나에 건 tap·집합 장치·IOProc(앱 쪽 `TapSession`).
public protocol TapSessionHandle: AnyObject, Sendable {
    var stats: AudioRenderStats { get }
    var formatSummary: String { get }
    var sampleRate: Double { get }
    /// 버퍼 + 지연 + 안전 여유.
    var deviceLatencyFrames: Int { get }
    /// 지금 사슬로는 더 돌 수 없어 부수고 다시 계획해야 한다(출력 채널 배치가 바뀜).
    var needsRebuild: Bool { get }
    func retarget(processObjects: [UInt32]) async throws
    func retune(render: RenderParams, eqGains: [Double]?)
    func destroy() async
}

public protocol TapFactory: Sendable {
    func makeSession(_ spec: TapSpec, device: OutputDevice) async throws -> any TapSessionHandle
}

/// 소리를 끄지 않는 권한 시험 tap(앱 쪽 `SystemAudioProbe`).
public protocol SystemAudioProbing: Sendable {
    func run(ownPID: Int32) async -> SystemAudioProbeResult
}

/// HAL 호출 시간 상한(설계 §5.2, F5). 넘기면 `AudioHALError(stage: "timeout", status: 0)` 이고 작업은 기다리지 않는다.
public enum AudioDeadline {
    public static let halSeconds: Double = 5
    public static let probeSeconds: Double = 60

    /// `stage` 는 부르는 쪽 이름표다. 시간 초과 오류의 단계는 언제나 `timeout`.
    /// 버린 작업이 나중에 값을 내면 `onLateResult` 에 넘기고, 없으면 버린다.
    /// 작업 그룹을 쓰지 않는다: 그룹은 취소를 보지 않는 자식(끝나지 않는 continuation)이 끝날 때까지 돌아오지 않는다.
    public static func run<T: Sendable>(seconds: Double, stage: String,
                                        onLateResult: (@Sendable (T) async -> Void)? = nil,
                                        _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
            let gate = DeadlineGate(continuation)
            let timer = Task {
                try? await Task.sleep(for: .seconds(seconds))
                gate.finish(.failure(AudioHALError(stage: "timeout", status: 0)))
            }
            Task {
                let result: Result<T, any Error>
                do { result = .success(try await op()) } catch { result = .failure(error) }
                if gate.finish(result) {
                    timer.cancel()
                } else if case .success(let late) = result {
                    await onLateResult?(late)
                }
            }
        }
    }
}

/// 먼저 끝난 쪽만 continuation 을 한 번 재개한다.
private final class DeadlineGate<T: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<T, any Error>?>

    init(_ c: CheckedContinuation<T, any Error>) { continuation = Mutex(c) }

    @discardableResult
    func finish(_ result: Result<T, any Error>) -> Bool {
        let c = continuation.withLock { c in
            defer { c = nil }
            return c
        }
        c?.resume(with: result)
        return c != nil
    }
}
