// "시스템 오디오 녹음" 권한 시험(설계 §5.2). 소리를 끄지 않는 전역 tap(우리만 뺌)과 시험 집합 장치를 만들고
// IOProc 를 시작한다. 이 순간 시스템이 권한 창을 띄운다(F4). IOProc 는 출력 버퍼를 0 으로 채우고 원자 카운터만 올린다.
// HAL 호출은 `CoreAudioHAL.queue` 에서만. 끝나면 결과와 관계없이 정지 → 제거.
import AchirdCore
import CoreAudio
import Foundation
import Synchronization

struct SystemAudioProbe: SystemAudioProbing {
    var timeout: Double = AudioDeadline.probeSeconds

    func run(ownPID: Int32) async -> SystemAudioProbeResult {
        let deadline = ContinuousClock.now + .seconds(timeout)
        let rig: ProbeRig
        do {
            // 권한 창에 답할 때까지 시작이 멈출 수 있어 만들기에도 같은 상한을 둔다. 늦게 만들어진 것은 바로 지운다.
            rig = try await AudioDeadline.run(seconds: timeout, stage: "probe",
                                              onLateResult: { late in await late.tearDown() }) {
                try await CoreAudioHAL.run { try ProbeRig.start(ownPID: ownPID) }
            }
        } catch let error as AudioHALError {
            return error.stage == "timeout" ? .timedOut : .failed(stage: error.stage, status: error.status)
        } catch {
            return .failed(stage: "probe", status: 0)
        }
        let result = await rig.wait(until: deadline)
        await rig.tearDown()
        return result
    }
}

/// IOProc 블록이 잡는 호출 수.
private final class ProbeCounter: Sendable {
    let calls = Atomic<UInt64>(0)
}

/// 시험 tap 하나. HAL 상태는 HAL 큐에서만 만진다.
private final class ProbeRig: @unchecked Sendable {
    private let made: HALTap.Made
    private let procID: AudioDeviceIOProcID
    private let ioQueue: DispatchQueue
    private let counter: ProbeCounter
    private let required: UInt64
    private var tornDown = false

    private init(made: HALTap.Made, procID: AudioDeviceIOProcID, ioQueue: DispatchQueue, counter: ProbeCounter,
                 required: UInt64) {
        self.made = made
        self.procID = procID
        self.ioQueue = ioQueue
        self.counter = counter
        self.required = required
    }

    /// HAL 큐에서. 기본 출력이 없거나 집합·가상 장치면 HAL 을 건드리지 않고 `noOutput`.
    static func start(ownPID: Int32) throws -> ProbeRig {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let own = try HALProp.get(system, kAudioHardwarePropertyTranslatePIDToProcessObject, AudioObjectID(0),
                                  qualifier: pid_t(ownPID), stage: "id2p")
        let noOutput = AudioHALError(stage: "noOutput", status: 0)
        let output = (try? HALProp.get(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))) ?? 0
        guard output != kAudioObjectUnknown,
              let uid = try? HALProp.string(output, kAudioDevicePropertyDeviceUID) else { throw noOutput }
        let transport = AudioTransport(transportType:
            (try? HALProp.get(output, kAudioDevicePropertyTransportType, UInt32(0))) ?? 0)
        guard transport != .aggregate, transport != .virtual else { throw noOutput }

        // 우리 프로세스가 아직 오디오 객체가 없으면 뺄 것도 없다.
        let made = try HALTap.create(.probe(excluding: own == kAudioObjectUnknown ? [] : [own]), outputUID: uid,
                                     autoStart: false)
        let ioQueue = DispatchQueue(label: "local.achird.notch.audio.probe", qos: .userInteractive)
        let rate = (try? HALProp.get(made.aggregateID, kAudioDevicePropertyNominalSampleRate, Float64(0))) ?? 0
        let frames = (try? HALProp.get(made.aggregateID, kAudioDevicePropertyBufferFrameSize, UInt32(0))) ?? 0
        // 대략 1초 분량.
        let required = UInt64(max(10, frames > 0 ? Int(rate / Double(frames)) : 0))

        let counter = ProbeCounter()
        var procID: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(&procID, made.aggregateID, ioQueue) { [counter] _, _, _, output, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            counter.calls.add(1, ordering: .relaxed)
        }
        guard status == noErr, let procID else {
            HALTap.tearDown(tap: made.tapID, aggregate: made.aggregateID, proc: nil, ioQueue: ioQueue)
            throw AudioHALError(stage: "ioproc", status: status)
        }
        status = AudioDeviceStart(made.aggregateID, procID)
        guard status == noErr else {
            HALTap.tearDown(tap: made.tapID, aggregate: made.aggregateID, proc: procID, ioQueue: ioQueue)
            throw AudioHALError(stage: "start", status: status)
        }
        return ProbeRig(made: made, procID: procID, ioQueue: ioQueue, counter: counter, required: required)
    }

    /// IOProc 가 `required` 번 불리면 허용, `deadline` 을 넘기면 시간 초과.
    func wait(until deadline: ContinuousClock.Instant) async -> SystemAudioProbeResult {
        while counter.calls.load(ordering: .relaxed) < required {
            guard ContinuousClock.now < deadline else { return .timedOut }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return .timedOut }
        }
        return .granted
    }

    func tearDown() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            CoreAudioHAL.queue.async { [self] in
                if !tornDown {
                    tornDown = true
                    HALTap.tearDown(tap: made.tapID, aggregate: made.aggregateID, proc: procID, ioQueue: ioQueue)
                }
                c.resume()
            }
        }
    }
}
