// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/managers/MicrophoneMonitor.swift, CameraMonitor.swift (GPL-3.0) —
//   CoreAudio 프로세스마다 `kAudioProcessPropertyIsRunningInput` 을 읽는 방식, CoreMediaIO 장치마다
//   `kCMIODevicePropertyDeviceIsRunningSomewhere` 를 듣는 방식. 코드는 새로 썼다(블록 리스너).
import CoreAudio
import CoreMediaIO
import Foundation
import Observation

/// 카메라·마이크 장치가 어딘가에서 쓰이는지 읽고, 바뀌면 알린다. 권한(TCC)이 필요 없는 장치 속성만 본다.
@MainActor
public protocol PrivacyDeviceSource: AnyObject {
    func cameraInUse() -> Bool
    func microphoneInUse() -> Bool
    /// 마이크를 쓰는 앱 이름. 모르면 빈 목록.
    func microphoneApps() -> [String]
    /// 사용 여부나 장치·프로세스 목록이 바뀌면 `onChange` 를 메인 스레드에서 부른다.
    func startObserving(_ onChange: @escaping @MainActor () -> Void)
}

extension PrivacyDeviceSource {
    public func microphoneApps() -> [String] { [] }
}

/// 어느 앱이든 카메라·마이크를 쓰는 동안 켜지는 두 값. `start()` 뒤로는 장치 알림마다 다시 읽는다. 카메라는 어느 앱인지 모른다.
@MainActor @Observable
public final class PrivacyMonitor {
    public private(set) var camera = false
    public private(set) var microphone = false
    public private(set) var microphoneApps: [String] = []

    @ObservationIgnored private let source: any PrivacyDeviceSource
    @ObservationIgnored private var started = false

    public init(source: any PrivacyDeviceSource = HostPrivacySource()) {
        self.source = source
    }

    /// 두 번 불러도 한 번만 구독한다.
    public func start() {
        guard !started else { return }
        started = true
        source.startObserving { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        let c = source.cameraInUse()
        let m = source.microphoneInUse()
        if c != camera { camera = c }
        if m != microphone { microphone = m }
        let apps = m ? source.microphoneApps() : []
        if apps != microphoneApps { microphoneApps = apps }
    }

    /// 위성 거품에 띄울 활동: 카메라, 마이크 순. 쓰는 동안 이어지므로 만료가 없다.
    public var activities: [LiveActivity] {
        (camera ? [LiveActivity(kind: .camera, id: "camera")] : [])
            + (microphone ? [LiveActivity(kind: .microphone, id: "microphone",
                                          detail: microphoneApps.isEmpty ? nil : microphoneApps.joined(separator: ", "))] : [])
    }
}

/// 실제 장치. 마이크는 소리를 쓰는 프로세스 전부, 카메라는 CoreMediaIO 장치 전부를 듣는다(목록이 바뀌면 다시 건다).
/// 마이크를 장치만으로 보지 않는 까닭: 입출력을 함께 가진 장치(USB 헤드셋 등)는 소리 출력만으로도 켜진 것으로 보인다.
/// 프로세스만으로도 보지 않는 까닭: 다른 앱의 소리를 받는 앱(음량 조절·화면 녹화)도 입력을 받는 것으로 나온다.
@MainActor
public final class HostPrivacySource: PrivacyDeviceSource {
    private var onChange: (@MainActor () -> Void)?
    private var processes: Set<AudioObjectID> = []
    private var cameras: [CMIOObjectID] = []
    // 리스너를 뗄 때는 붙일 때 준 블록 그대로가 필요하다.
    private var processBlock: AudioObjectPropertyListenerBlock?
    private var cameraBlock: CMIOObjectPropertyListenerBlock?
    private var notice: Task<Void, Never>?

    public nonisolated init() {}

    public func cameraInUse() -> Bool { cameras.contains { Self.cmioFlag($0, kCMIODevicePropertyDeviceIsRunningSomewhere) } }
    public func microphoneInUse() -> Bool { !recorders.isEmpty && Self.inputDeviceRunning() }

    public func microphoneApps() -> [String] {
        var names: [String] = []
        for pid in recorders {
            var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let length = Int(proc_pidpath(pid, &path, UInt32(path.count)))
            guard length > 0, let name = Self.appName(executablePath: String(decoding: path.prefix(length), as: UTF8.self)),
                  !names.contains(name) else { continue }
            names.append(name)
        }
        return names.sorted()
    }

    /// 실행 파일이 든 가장 바깥 앱의 이름. 도우미 프로세스(Chrome Helper 등)도 본 앱 이름이 된다. 앱 안이 아니면 nil.
    nonisolated static func appName(executablePath: String) -> String? {
        let parts = executablePath.components(separatedBy: "/")
        guard let i = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        let name = FileManager.default.displayName(atPath: parts[...i].joined(separator: "/"))
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// 마이크 입력을 받고 있는 다른 프로세스. 앱 자신은 소리 조절용 탭이 입력으로 잡혀 뺀다.
    private var recorders: [pid_t] {
        processes.filter { Self.audioValue($0, kAudioProcessPropertyIsRunningInput) == 1 }
            .compactMap { Self.audioValue($0, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) } }
            .filter { $0 != getpid() }
    }

    /// 소리 하나가 켜질 때 알림이 여러 번 몰려오고, 프로세스 값이 장치 값보다 먼저 바뀐다. 잠깐 모아 한 번만 읽는다.
    private func noteChange() {
        guard notice == nil else { return }
        notice = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            self?.notice = nil
            self?.onChange?()
        }
    }

    /// 한 번만 건다(앱이 끝날 때까지 둔다).
    public func startObserving(_ onChange: @escaping @MainActor () -> Void) {
        guard self.onChange == nil else { return }
        self.onChange = onChange
        // 모든 블록은 메인 큐에서 불린다.
        processBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.noteChange() } }
        cameraBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.onChange?() } }
        var processList = Self.audioAddress(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &processList, .main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.attachProcesses()
                self?.noteChange()
            }
        }
        var devices = Self.cmioAddress(kCMIOHardwarePropertyDevices)
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &devices, .main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.attachCameras()
                self?.onChange?()
            }
        }
        attachProcesses()
        attachCameras()
    }

    /// 소리를 쓰는 앱이 뜨고 질 때마다 불리므로 달라진 프로세스에만 걸고 뗀다.
    private func attachProcesses() {
        guard let block = processBlock else { return }
        // `IsRunningInput` 은 값만 바뀌고 알림이 오지 않는다(macOS 27.3 실측). 프로세스의 모든 변화를 듣고 다시 읽는다.
        var running = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertySelectorWildcard,
                                                 mScope: kAudioObjectPropertyScopeWildcard,
                                                 mElement: kAudioObjectPropertyElementWildcard)
        let now = Set(Self.audioObjects(kAudioHardwarePropertyProcessObjectList))
        for id in processes.subtracting(now) { AudioObjectRemovePropertyListenerBlock(id, &running, .main, block) }
        for id in now.subtracting(processes) { AudioObjectAddPropertyListenerBlock(id, &running, .main, block) }
        processes = now
    }

    private func attachCameras() {
        guard let block = cameraBlock else { return }
        var running = Self.cmioAddress(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for id in cameras { CMIOObjectRemovePropertyListenerBlock(id, &running, .main, block) }
        cameras = Self.cmioDevices()
        for id in cameras { CMIOObjectAddPropertyListenerBlock(id, &running, .main, block) }
    }

    // MARK: CoreAudio

    private static func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func audioObjects(_ list: AudioObjectPropertySelector) -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = audioAddress(list)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// 입력이 있는 실제 장치가 하나라도 돌고 있다. 묶음 장치는 앱들이 소리를 받으려고 만든 것일 수 있어 뺀다.
    private static func inputDeviceRunning() -> Bool {
        audioObjects(kAudioHardwarePropertyDevices).contains { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            return audioValue(id, kAudioDevicePropertyTransportType) != kAudioDeviceTransportTypeAggregate
                && AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr && size > 0
                && audioValue(id, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
        }
    }

    private static func audioValue(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = audioAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    // MARK: CoreMediaIO

    private static func cmioAddress(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func cmioDevices() -> [CMIOObjectID] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var address = cmioAddress(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == kCMIOHardwareNoError, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == kCMIOHardwareNoError else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func cmioFlag(_ id: CMIOObjectID, _ selector: Int) -> Bool {
        var address = cmioAddress(selector)
        var value: UInt32 = 0
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value)
            == kCMIOHardwareNoError && value != 0
    }
}
