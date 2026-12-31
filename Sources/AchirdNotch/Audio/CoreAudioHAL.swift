// CoreAudio HAL 가장자리(설계 §5.3·§5.8·§5.9). 모든 HAL 호출과 리스너는 `CoreAudioHAL.queue` 한 직렬 큐에서 돈다.
// 리스너 목록·처리기 같은 상태도 그 큐에서만 만지므로 `@unchecked Sendable`.
import AchirdCore
import CoreAudio
import Darwin
import Foundation

final class CoreAudioHAL: AudioHAL, @unchecked Sendable {
    static let queue = DispatchQueue(label: "local.achird.notch.audio.hal")

    private struct Listener {
        let object: AudioObjectID
        let address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    // 아래는 `queue` 전용.
    private var handler: (@Sendable (AudioHALChange) -> Void)?
    private var systemListeners: [Listener] = []
    private var processListeners: [Listener] = []
    private var deviceListeners: [Listener] = []

    /// 일을 HAL 큐에 넘기고 끝날 때까지 기다린다(시간 상한은 부르는 쪽 `AudioDeadline`).
    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    // MARK: - AudioHAL

    func snapshot() async throws -> AudioSnapshot {
        try await Self.run { try Self.readSnapshot() }
    }

    func setDefaultOutput(uid: String) async throws {
        try await Self.run {
            let system = AudioObjectID(kAudioObjectSystemObject)
            // 다시 꽂으면 ID 가 바뀌므로 쓸 때마다 UID 로 찾는다(설계 §5.8).
            let deviceID = try HALProp.device(uid: uid, stage: "device.switch")
            let status = HALProp.set(system, kAudioHardwarePropertyDefaultOutputDevice, deviceID)
            guard status == noErr else { throw AudioHALError(stage: "device.switch", status: status) }
            // 알림음 출력은 따라 바꾸는 덤이다. 실패해도 소리 출력은 이미 바뀌었다.
            _ = HALProp.set(system, kAudioHardwarePropertyDefaultSystemOutputDevice, deviceID)
        }
    }

    func removeLeftoverAggregates() async -> Int {
        (try? await Self.run {
            let ids: [AudioObjectID] = (try? HALProp.array(AudioObjectID(kAudioObjectSystemObject),
                                                           kAudioHardwarePropertyDevices)) ?? []
            return ids.filter { id in
                guard let uid = try? HALProp.string(id, kAudioDevicePropertyDeviceUID),
                      uid.hasPrefix(OutputDevices.ownAggregatePrefix) else { return false }
                return AudioHardwareDestroyAggregateDevice(id) == noErr
            }.count
        }) ?? 0
    }

    func setChangeHandler(_ h: (@Sendable (AudioHALChange) -> Void)?) {
        Self.queue.async { [self] in
            handler = h
            if h == nil {
                removeAll(&systemListeners)
                removeAll(&processListeners)
                removeAll(&deviceListeners)
            } else if systemListeners.isEmpty {
                installSystemListeners()
                rewatchProcesses()
                rewatchDevices()
            }
        }
    }

    // MARK: - Snapshot

    private static func readSnapshot() throws -> AudioSnapshot {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let objects: [AudioObjectID] = try HALProp.array(system, kAudioHardwarePropertyProcessObjectList, stage: "snapshot")
        let devices = try readDevices()
        let uidByID = Dictionary(devices.map { ($0.id, $0.uid) }, uniquingKeysWith: { first, _ in first })
        func uid(_ id: AudioObjectID) -> String? {
            uidByID[id] ?? (try? HALProp.string(id, kAudioDevicePropertyDeviceUID))
        }

        let processes: [AudioProcessRecord] = objects.compactMap { object in
            guard let pid = try? HALProp.get(object, kAudioProcessPropertyPID, pid_t(0)) else { return nil }
            let running = (try? HALProp.get(object, kAudioProcessPropertyIsRunningOutput, UInt32(0))) ?? 0
            let used: [AudioObjectID] = (try? HALProp.array(object, kAudioProcessPropertyDevices,
                                                           scope: kAudioObjectPropertyScopeOutput)) ?? []
            return AudioProcessRecord(objectID: object, pid: pid,
                                      bundleID: (try? HALProp.string(object, kAudioProcessPropertyBundleID)) ?? "",
                                      isRunningOutput: running != 0, deviceUIDs: used.compactMap(uid))
        }

        let defaultID = (try? HALProp.get(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))) ?? 0
        var parents: [Int32: Int32] = [:]
        for p in processes {
            var pid = p.pid
            for _ in 0..<AudioApps.maxParentHops {
                if let known = parents[pid] { pid = known; continue }
                guard pid > 1, let parent = parentPID(pid) else { break }
                parents[pid] = parent
                pid = parent
            }
        }
        return AudioSnapshot(processes: processes, devices: devices,
                             defaultOutputUID: defaultID == 0 ? nil : uid(defaultID),
                             parents: parents, ownPID: getpid())
    }

    /// 장치 목록. HAL 큐에서 부른다(`run`).
    static func readDevices() throws -> [AudioDeviceRecord] {
        let ids: [AudioObjectID] = try HALProp.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices, stage: "snapshot")
        return ids.compactMap { id in
            guard let uid = try? HALProp.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let transport = (try? HALProp.get(id, kAudioDevicePropertyTransportType, UInt32(0))) ?? 0
            let hidden = (try? HALProp.get(id, kAudioDevicePropertyIsHidden, UInt32(0))) ?? 0
            let rate = (try? HALProp.get(id, kAudioDevicePropertyNominalSampleRate, Float64(0))) ?? 0
            return AudioDeviceRecord(id: id, uid: uid, name: (try? HALProp.string(id, kAudioObjectPropertyName)) ?? uid,
                                     transport: AudioTransport(transportType: transport),
                                     outputChannels: outputChannels(id), isHidden: hidden != 0, nominalSampleRate: rate)
        }
    }

    /// 출력 스트림 설정(`AudioBufferList`)의 채널 합.
    static func outputChannels(_ id: AudioObjectID) -> Int {
        var address = HALProp.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func parentPID(_ pid: Int32) -> Int32? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    // MARK: - Listeners (queue)

    private func installSystemListeners() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        listen(system, kAudioHardwarePropertyDevices, into: &systemListeners) { [weak self] in
            self?.rewatchDevices()
            self?.handler?(.devices)
        }
        listen(system, kAudioHardwarePropertyDefaultOutputDevice, into: &systemListeners) { [weak self] in
            self?.handler?(.defaultOutput)
        }
        listen(system, kAudioHardwarePropertyProcessObjectList, into: &systemListeners) { [weak self] in
            self?.rewatchProcesses()
            self?.handler?(.processes)
        }
    }

    private func rewatchProcesses() {
        removeAll(&processListeners)
        let objects: [AudioObjectID] = (try? HALProp.array(AudioObjectID(kAudioObjectSystemObject),
                                                           kAudioHardwarePropertyProcessObjectList)) ?? []
        for object in objects {
            listen(object, kAudioProcessPropertyIsRunningOutput, into: &processListeners) { [weak self] in
                self?.handler?(.processes)
            }
        }
    }

    private func rewatchDevices() {
        removeAll(&deviceListeners)
        let ids: [AudioObjectID] = (try? HALProp.array(AudioObjectID(kAudioObjectSystemObject),
                                                       kAudioHardwarePropertyDevices)) ?? []
        for id in ids where Self.outputChannels(id) > 0 {
            // 우리 집합 장치의 샘플레이트는 그 `TapSession` 이 듣는다.
            guard let uid = try? HALProp.string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(OutputDevices.ownAggregatePrefix) else { continue }
            listen(id, kAudioDevicePropertyNominalSampleRate, into: &deviceListeners) { [weak self] in
                self?.handler?(.sampleRate(deviceUID: uid))
            }
        }
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        into list: inout [Listener], _ action: @escaping () -> Void) {
        var address = HALProp.address(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in action() }
        guard AudioObjectAddPropertyListenerBlock(object, &address, Self.queue, block) == noErr else { return }
        list.append(Listener(object: object, address: address, block: block))
    }

    private func removeAll(_ list: inout [Listener]) {
        for l in list {
            var address = l.address
            AudioObjectRemovePropertyListenerBlock(l.object, &address, Self.queue, l.block)
        }
        list.removeAll()
    }
}

// MARK: - Property access

/// `AudioObjectGetPropertyData` 류를 감싼 읽기·쓰기. 실패는 `AudioHALError(stage:status:)`.
enum HALProp {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                        stage: String = "read") throws(AudioHALError) -> T {
        var address = address(selector, scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        guard status == noErr else { throw AudioHALError(stage: stage, status: status) }
        return value
    }

    /// `'id2p'` 처럼 한정자를 받는 읽기.
    static func get<T: BitwiseCopyable, Q: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                                            _ initial: T, qualifier: Q,
                                                            stage: String = "read") throws(AudioHALError) -> T {
        var address = address(selector)
        var value = initial
        var q = qualifier
        var size = UInt32(MemoryLayout<T>.size)
        let status = AudioObjectGetPropertyData(id, &address, UInt32(MemoryLayout<Q>.size), &q, &size, &value)
        guard status == noErr else { throw AudioHALError(stage: stage, status: status) }
        return value
    }

    static func array<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                          stage: String = "read") throws(AudioHALError) -> [T] {
        var address = address(selector, scope)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size)
        guard status == noErr else { throw AudioHALError(stage: stage, status: status) }
        let capacity = Int(size) / MemoryLayout<T>.stride
        guard capacity > 0 else { return [] }
        let values = [T](unsafeUninitializedCapacity: capacity) { buffer, count in
            status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, buffer.baseAddress!)
            count = status == noErr ? min(capacity, Int(size) / MemoryLayout<T>.stride) : 0
        }
        guard status == noErr else { throw AudioHALError(stage: stage, status: status) }
        return values
    }

    /// UID → 장치 ID(`kAudioHardwarePropertyTranslateUIDToDevice`). 없는 UID 면 `kAudioObjectUnknown` 이라 던진다.
    static func device(uid: String, stage: String = "read") throws(AudioHALError) -> AudioObjectID {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { q in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), q, &size, &id)
        }
        guard status == noErr else { throw AudioHALError(stage: stage, status: status) }
        guard id != kAudioObjectUnknown else { throw AudioHALError(stage: stage, status: 0) }
        return id
    }

    /// CFString 속성. 받은 참조는 우리가 놓는다(Get 규칙).
    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       stage: String = "read") throws(AudioHALError) -> String {
        var address = address(selector)
        var ref: UnsafeRawPointer?
        var size = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ref)
        guard status == noErr else { throw AudioHALError(stage: stage, status: status) }
        guard let ref else { return "" }
        return Unmanaged<CFString>.fromOpaque(ref).takeRetainedValue() as String
    }

    static func set<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T,
                                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> OSStatus {
        var address = address(selector, scope)
        var v = value
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }
}

// MARK: - Tap + aggregate

/// `TapSession` 과 `SystemAudioProbe` 가 같이 쓰는 tap·집합 장치 만들기와 해체(HAL 큐에서만).
enum HALTap {
    struct Made {
        let description: CATapDescription
        let tapID: AudioObjectID
        let aggregateID: AudioObjectID
    }

    static func description(_ recipe: TapRecipe) -> CATapDescription {
        let d: CATapDescription
        switch recipe.source {
        case .processes(let ids): d = CATapDescription(stereoMixdownOfProcesses: ids)
        case .allExcept(let ids): d = CATapDescription(stereoGlobalTapButExcludeProcesses: ids)
        }
        d.uuid = UUID()
        d.muteBehavior = recipe.mutesWhileTapped ? .mutedWhenTapped : .unmuted
        d.isPrivate = recipe.isPrivate
        d.name = recipe.name
        return d
    }

    /// tap → 집합 장치. 집합 장치에서 실패하면 tap 을 지우고 던진다.
    static func create(_ recipe: TapRecipe, outputUID: String,
                       autoStart: Bool = true) throws(AudioHALError) -> Made {
        let desc = description(recipe)
        var tapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(desc, &tapID)
        guard status == noErr else { throw AudioHALError(stage: "tap.create", status: status) }
        let aggregate = AggregateDescription.make(name: recipe.name, uid: AggregateDescription.newUID(),
                                                  outputUID: outputUID, tapUID: desc.uuid.uuidString,
                                                  autoStart: autoStart)
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard status == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            throw AudioHALError(stage: "aggregate.create", status: status)
        }
        return Made(description: desc, tapID: tapID, aggregateID: aggregateID)
    }

    /// 정지 → IOProc 제거 → IO 큐 비우기 → 집합 장치 제거 → tap 제거(F9). 만든 것만 지운다.
    static func tearDown(tap: AudioObjectID, aggregate: AudioObjectID, proc: AudioDeviceIOProcID?, ioQueue: DispatchQueue) {
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
            ioQueue.sync {}
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    /// 장치의 입력 스트림 형식, 스트림 순서대로.
    static func inputFormats(_ device: AudioObjectID) throws(AudioHALError) -> [AudioBufferFormat] {
        let streams: [AudioStreamID] = try HALProp.array(device, kAudioDevicePropertyStreams,
                                                         scope: kAudioObjectPropertyScopeInput, stage: "format")
        var formats: [AudioBufferFormat] = []
        for stream in streams {
            formats.append(streamFormat(try HALProp.get(stream, kAudioStreamPropertyVirtualFormat,
                                                        AudioStreamBasicDescription(), stage: "format")))
        }
        return formats
    }

    static func streamFormat(_ asbd: AudioStreamBasicDescription, sampleRate: Double? = nil) -> AudioBufferFormat {
        AudioBufferFormat(formatID: asbd.mFormatID, formatFlags: asbd.mFormatFlags, bitsPerChannel: asbd.mBitsPerChannel,
                          channelsPerFrame: asbd.mChannelsPerFrame, sampleRate: sampleRate ?? asbd.mSampleRate)
    }
}
