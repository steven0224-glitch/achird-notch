// 오디오 조립(설계 §5): CoreAudio 가장자리를 `AudioCenter` 에 끼우고 앱 수명(시작·잠자기·종료)과 설정·권한 시험을 잇는다.
import AchirdCore
import AppKit

@MainActor
final class AudioEngine {
    let center: AudioCenter
    private let settings: SettingsStore
    private let permissions: PermissionCenter
    private let taps: CoreAudioTapFactory
    private var startTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var runningApps: RunningAppsObserver?

    init(settings: SettingsStore, eventLog: EventLog, permissions: PermissionCenter) {
        self.settings = settings
        self.permissions = permissions
        let log: @Sendable (String, [String: String]) -> Void = { eventLog.log("audio", $0, $1) }
        taps = CoreAudioTapFactory(log: log)
        center = AudioCenter(hal: CoreAudioHAL(), taps: taps, probe: SystemAudioProbe(), settings: settings,
                             permission: SystemAudioPermissionStore(),
                             runningApps: {
                                 NSWorkspace.shared.runningApplications.map {
                                     RunningAppRecord(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier ?? "",
                                                      name: $0.localizedName ?? "", isRegular: $0.activationPolicy == .regular)
                                 }
                             },
                             now: { Date() }, log: log)
    }

    func start() {
        guard startTask == nil else { return }
        let center = self.center
        let permissions = self.permissions
        // 틱은 시작(남은 집합 장치 정리·첫 스냅숏)이 끝난 뒤 필요한 경우에만 돈다.
        startTask = Task { [weak self] in
            await center.start()
            self?.syncTick()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { [weak self] in
            Task {
                await center.willSleep()
                self?.syncTick()
            }
        }
        observe(workspace, NSWorkspace.didWakeNotification) { [weak self] in
            Task {
                await center.didWake()
                self?.syncTick()
            }
        }
        observe(.default, .achirdSystemAudioProbeRequested) {
            Task {
                await center.runProbe()
                permissions.refresh()
            }
        }
        var lastAudio = AudioSettingsSnapshot(settings.settings)
        observeContinuously({ [settings] in _ = settings.settings }) { [weak self, settings] in
            let next = AudioSettingsSnapshot(settings.settings)
            guard next != lastAudio else { return }
            lastAudio = next
            Task {
                await center.settingsChanged()
                self?.syncTick()
            }
        }
        center.onPermissionDenied = {
            PermissionGuidance.show(
                title: String(localized: "시스템 오디오 녹음 권한이 필요합니다"),
                text: String(localized: "시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹음 > 시스템 오디오 녹음만에서 achird notch를 켜 주세요."),
                open: [.systemAudio], center: permissions)
        }
        runningApps = RunningAppsObserver { [weak self] in self?.updateSapphireRunning() }
        updateSapphireRunning()
    }

    /// 종료용, 동기. 틱을 멈추고 미뤄 둔 볼륨을 저장한 뒤 살아 있는 tap 을 HAL 큐에서 부순다(최대 2초).
    /// 비공개 tap 은 프로세스와 함께 사라지므로 상한을 넘겨도 종료를 막지 않는다.
    func tearDownForQuit() {
        startTask?.cancel()
        startTask = nil
        tickTask?.cancel()
        tickTask = nil
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
        runningApps = nil
        center.flushPendingSettings()
        taps.tearDownAllNow(timeout: 2)
    }

    private func syncTick() {
        if center.needsTick {
            guard tickTask == nil else { return }
            let center = self.center
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard center.needsTick else { break }
                    await center.tick()
                    try? await Task.sleep(for: .seconds(1))
                }
                // 취소된 루프는 그새 시작한 새 루프의 자리를 지우지 않는다.
                if !Task.isCancelled { self?.tickTask = nil }
            }
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
    }

    private func updateSapphireRunning() {
        let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.cshariq.sapphire" }
        if center.sapphireRunning != running { center.sapphireRunning = running }
    }

    private func observe(_ nc: NotificationCenter, _ name: Notification.Name, _ handle: @escaping @Sendable @MainActor () -> Void) {
        let token = nc.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handle() }
        }
        observers.append((nc, token))
    }
}

private struct AudioSettingsSnapshot: Equatable {
    let audioEnabled: Bool
    let appVolumes: [String: Double]
    let mutedApps: Set<String>
    let eqByDevice: [String: DeviceEQ]
    let spatialMode: SpatialMode
    let eightD: EightDSettings
    let surround: SurroundSettings

    init(_ s: AppSettings) {
        audioEnabled = s.audioEnabled
        appVolumes = s.appVolumes
        mutedApps = s.mutedApps
        eqByDevice = s.eqByDevice
        spatialMode = s.spatialMode
        eightD = s.eightD
        surround = s.surround
    }
}
