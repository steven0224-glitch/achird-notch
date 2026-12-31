import Foundation
import Observation

/// 개발자 탭의 세션 표 한 줄(설계 §5.12).
public struct AudioSessionRow: Sendable, Equatable, Identifiable {
    public var id: TapKey
    public var sampleRate: Double
    public var format: String
    public var callsPerSecond: Int
    public var maxRenderMicros: Double
    public var latencyFrames: Int
    public var watchdog: String

    public init(id: TapKey, sampleRate: Double, format: String, callsPerSecond: Int, maxRenderMicros: Double,
                latencyFrames: Int, watchdog: String) {
        self.id = id
        self.sampleRate = sampleRate
        self.format = format
        self.callsPerSecond = callsPerSecond
        self.maxRenderMicros = maxRenderMicros
        self.latencyFrames = latencyFrames
        self.watchdog = watchdog
    }
}

/// 오디오 조정자: 스냅숏 → 앱·장치 → 계획 → 적용, 멈춤·무음 감시, 권한 시험, 볼륨 묶어 저장(설계 §5, 계획 결정 1).
/// HAL·tap 은 프로토콜 뒤에 있어 시험은 가짜로 돌린다.
@MainActor @Observable
public final class AudioCenter {
    public private(set) var apps: [AudioApp] = []
    public private(set) var devices: [OutputDevice] = []
    public private(set) var plan = AudioPlan()
    public private(set) var holds = AudioHolds()
    public private(set) var sessions: [AudioSessionRow] = []
    /// 권한 시험이 도는 중(켜기가 부른 것 포함). 화면은 이 동안 "다시 확인" 을 막는다.
    public private(set) var probing = false
    public var sapphireRunning = false
    /// 무음 감시가 권한 거부로 판정한 순간 한 번.
    @ObservationIgnored public var onPermissionDenied: (() -> Void)?

    public var permissionState: PermissionState { PermissionState(.answer(permission.answer), asked: false) }
    /// 오디오 기능이 켜져 있거나 정리할 활성 tap 이 남아 있을 때만 1초 틱을 돌린다.
    public var needsTick: Bool { !stopped && !asleep && (settings.settings.audioEnabled || !live.isEmpty) }

    private struct Live {
        var spec: TapSpec
        let handle: any TapSessionHandle
        /// 0 이 아닌 입력을 한 번이라도 받았다.
        var heardInput = false
    }

    private struct Meter {
        var calls: UInt64 = 0
        var at: Date
        var perSecond = 0
        var maxMicros = 0.0
        var verdict = "new"
    }

    @ObservationIgnored private let hal: any AudioHAL
    @ObservationIgnored private let taps: any TapFactory
    @ObservationIgnored private let probe: any SystemAudioProbing
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let permission: SystemAudioPermissionStore
    @ObservationIgnored private let runningApps: @MainActor () -> [RunningAppRecord]
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let log: (String, [String: String]) -> Void
    @ObservationIgnored private let halTimeout: Double
    @ObservationIgnored private let saveDelay: Duration

    @ObservationIgnored private var live: [TapKey: Live] = [:]
    /// 다시 만들어도 이어지도록 세션이 아니라 키별로 둔다.
    @ObservationIgnored private var watchdogs: [TapKey: TapWatchdogState] = [:]
    @ObservationIgnored private var meters: [TapKey: Meter] = [:]
    @ObservationIgnored private var silence = SilenceGuard()
    @ObservationIgnored private var mailbox = LatestOnlyMailbox<AudioPlan>()
    /// 계획기 입력은 `AudioApps.group` 전체다. `visible` 로 거르면 소리를 멈춘 EQ·공간 효과 앱의 유예가 사라진다.
    @ObservationIgnored private var grouped: [AudioApp] = []
    @ObservationIgnored private var lastOutputAt: [String: Date] = [:]
    @ObservationIgnored private var wasRunning: [UInt32: Bool] = [:]
    @ObservationIgnored private var lastDefaultUID: String?
    @ObservationIgnored private var pendingVolumes: [String: Double] = [:]
    @ObservationIgnored private var pendingMutes: [String: Bool] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var ownPID: Int32?
    @ObservationIgnored private var ticks = 0
    /// 모두 부술 때마다 오른다. 그 전에 시작한 적용은 멈추고, 그사이 만들어진 세션은 바로 부순다.
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var snapshotGeneration = 0
    @ObservationIgnored private var appliedSnapshotGeneration = 0
    @ObservationIgnored private var stopGeneration = 0
    @ObservationIgnored private var asleep = false
    /// `stop` 뒤 `start` 전까지 참. 그사이 틱·HAL 변화가 와도 tap 을 다시 만들지 않는다.
    @ObservationIgnored private var stopped = false
    /// 도는 중인 권한 시험. 겹쳐 부르면 새 시험 장치를 만들지 않고 이것을 기다린다.
    @ObservationIgnored private var probeTask: Task<SystemAudioProbeResult, Never>?

    public init(hal: any AudioHAL, taps: any TapFactory, probe: any SystemAudioProbing, settings: SettingsStore,
                permission: SystemAudioPermissionStore, runningApps: @escaping @MainActor () -> [RunningAppRecord],
                now: @escaping @Sendable () -> Date, log: @escaping (String, [String: String]) -> Void,
                halTimeout: Double = AudioDeadline.halSeconds, saveDelay: Duration = .milliseconds(250)) {
        self.hal = hal
        self.taps = taps
        self.probe = probe
        self.settings = settings
        self.permission = permission
        self.runningApps = runningApps
        self.now = now
        self.log = log
        self.halTimeout = halTimeout
        self.saveDelay = saveDelay
    }

    // MARK: - Lifecycle

    public func start() async {
        let stopGen = stopGeneration
        let hal = self.hal
        _ = try? await AudioDeadline.run(seconds: halTimeout, stage: "leftovers") { await hal.removeLeftoverAggregates() }
        // 남은 집합 장치 정리 중 stop 이 불렸으면 리스너를 다시 걸거나 tap 을 만들지 않는다.
        guard stopGen == stopGeneration else { return }
        // 남은 집합 장치를 지우는 동안 만든 tap 이 그 정리에 같이 지워지지 않게 정리 뒤에 푼다.
        stopped = false
        hal.setChangeHandler { [weak self] change in
            Task { @MainActor in await self?.handle(change) }
        }
        await refresh()
    }

    public func stop() async {
        stopGeneration += 1
        flushPendingSettings()
        stopped = true
        await destroyAll(reason: "stop")
        hal.setChangeHandler(nil)
    }

    public func willSleep() async {
        asleep = true
        await destroyAll(reason: "sleep")
    }

    public func didWake() async {
        asleep = false
        await refresh()
    }

    public func enableAudio() async {
        settings.settings.enableAudio()
        if permissionState == .notDetermined { await runProbe() }
        await refresh()
    }

    public func disableAudio() async {
        settings.settings.audioEnabled = false
        await destroyAll(reason: "disable")
    }

    // MARK: - Planning

    /// 스냅숏 → 앱·장치 → 계획 → 적용.
    public func refresh() async {
        snapshotGeneration += 1
        let generation = snapshotGeneration
        let hal = self.hal
        let snap: AudioSnapshot
        do {
            snap = try await AudioDeadline.run(seconds: halTimeout, stage: "snapshot") { try await hal.snapshot() }
        } catch {
            logError(error)
            return
        }
        // 늦게 돌아온 이전 스냅숏이 최신 상태를 덮어쓰지 않게 버린다.
        guard generation > appliedSnapshotGeneration else { return }
        appliedSnapshotGeneration = generation
        ingest(snap)
        await replan()
    }

    /// 지난 스냅숏으로 다시 계획한다.
    public func settingsChanged() async {
        await replan()
    }

    /// 어떤 변화든 스냅숏을 다시 읽는다. 샘플레이트는 세션이 스스로 맞추고 여기서는 장치 값만 새로 읽는다.
    /// 오디오 기능이 꺼져 있으면 프로세스 변화는 건너뛴다(장치 줄은 꺼져 있어도 보이므로 장치 변화는 읽는다).
    public func handle(_ change: AudioHALChange) async {
        if change == .processes, !settings.settings.audioEnabled, live.isEmpty { return }
        await refresh()
    }

    /// 1초마다. 멈춤 감시는 홀수 틱(2초마다), 무음 감시는 매 틱, 끝에 지난 스냅숏으로 다시 계획(유예 만료).
    public func tick() async {
        ticks += 1
        let at = now()
        // 목록은 바뀔 때만 오므로, 소리 내는 동안은 여기서 갱신해야 멈춘 순간부터 유예를 잰다.
        for app in grouped where app.isRunningOutput { lastOutputAt[app.id] = at }
        var destroyed = false
        // 무음 감시보다 먼저 본다. 멈춘 세션의 0 입력이 무음 보류나 권한 거부로 읽히지 않게 한다.
        for key in live.keys.sorted(by: Self.order) where live[key]?.handle.needsRebuild == true {
            await destroy(key, reason: "format")
            destroyed = true
        }
        if ticks % 2 == 1 {
            for key in live.keys.sorted(by: Self.order) {
                guard let s = live[key] else { continue }
                var w = watchdogs[key] ?? TapWatchdogState()
                let verdict = w.observe(renderCount: s.handle.stats.callCount)
                watchdogs[key] = w
                meters[key]?.verdict = "\(verdict)"
                switch verdict {
                case .healthy, .waiting:
                    continue
                case .rebuild:
                    log("watchdog", ["owner": key.ownerID, "state": "rebuild"])
                case .failOpen:
                    log("watchdog", ["owner": key.ownerID, "state": "failOpen"])
                    holds.hold(key.ownerID, .stalled)
                }
                await destroy(key, reason: "watchdog")
                destroyed = true
            }
        }
        let running = Set(grouped.filter(\.isRunningOutput).map(\.id))
        // 권한 판정은 이번 틱의 모든 세션을 본 뒤에 한다. 순서상 뒤에 온 앱의 0 이 아닌 입력도 권한이 살아 있다는 증거다.
        var sawInput = false
        var trippedNow = false
        for key in live.keys.sorted(by: Self.order) {
            guard let s = live[key] else { continue }
            let peak = s.handle.stats.takeInputPeak()
            if peak != 0 {
                sawInput = true
                live[key]?.heardInput = true
            }
            // 소리가 한 번 들어온 세션은 tap 이 동작한다. 뒤의 0 은 일시정지 같은 정상 무음이다.
            guard live[key]?.heardInput != true else { continue }
            let tripped = silence.observe(ownerID: key.ownerID, isRunningOutput: running.contains(key.ownerID),
                                          inputPeak: peak, now: at)
            guard tripped else { continue }
            log("silence", ["owner": key.ownerID])
            holds.hold(key.ownerID, .silence)
            await destroy(key, reason: "silence")
            destroyed = true
            if holds.suggestsDenial(key.ownerID) { trippedNow = true } else { silence.discount(key.ownerID) }
        }
        if sawInput {
            silence.clearTrips()
        } else if trippedNow, silence.permissionLooksDenied {
            permission.recordSilenceDenial(at: at)
            onPermissionDenied?()
            await destroyAll(reason: "silence")
        }
        updateMeters(at: at)
        if destroyed { mailbox.invalidateApplied() }
        await replan()
    }

    // MARK: - Permission probe

    @discardableResult
    public func runProbe() async -> SystemAudioProbeResult {
        if let probeTask { return await probeTask.value }
        let task = Task { await probeOnce() }
        probeTask = task
        probing = true
        let result = await task.value
        probeTask = nil
        probing = false
        return result
    }

    private func probeOnce() async -> SystemAudioProbeResult {
        let started = now()
        let pid = ownPID ?? ProcessInfo.processInfo.processIdentifier
        let probe = self.probe
        let result = (try? await AudioDeadline.run(seconds: AudioDeadline.probeSeconds, stage: "probe") {
            await probe.run(ownPID: pid)
        }) ?? .timedOut
        // 기본 출력이 없어 시험을 못 돌린 것은 권한과 무관하다.
        if case .failed(stage: "noOutput", _) = result {} else { permission.record(result, at: now()) }
        if result == .granted {
            silence.clearTrips()
            holds.permissionGranted()
        }
        log("probe", ["result": result.logName, "ms": String(Int(now().timeIntervalSince(started) * 1000))])
        return result
    }

    // MARK: - Volume

    /// 감시가 보류했거나 동시 개수 상한에 걸려 설정한 음량이 지금 적용되지 않는 앱.
    public func isBypassed(_ ownerID: String) -> Bool { holds.held[ownerID] != nil || plan.truncated.contains(ownerID) }

    public func volume(_ ownerID: String) -> Double { effectiveSettings.appVolume(ownerID) }

    /// 초안에 두고 바로 다시 계획(retune), 저장은 `saveDelay` 뒤 한 번.
    public func setVolume(_ v: Double, for ownerID: String) {
        pendingVolumes[ownerID] = v
        draftChanged()
    }

    public func setMuted(_ m: Bool, for ownerID: String) {
        pendingMutes[ownerID] = m
        draftChanged()
    }

    /// 100%·음소거 풀림으로 바로 저장한다.
    public func reset(_ ownerID: String) {
        pendingVolumes[ownerID] = nil
        pendingMutes[ownerID] = nil
        var s = settings.settings
        s.appVolumes[ownerID] = nil
        s.mutedApps.remove(ownerID)
        settings.settings = s
        Task { [weak self] in await self?.settingsChanged() }
    }

    public func flushPendingSettings() {
        saveTask?.cancel()
        saveTask = nil
        guard !pendingVolumes.isEmpty || !pendingMutes.isEmpty else { return }
        let s = effectiveSettings
        pendingVolumes = [:]
        pendingMutes = [:]
        settings.settings = s
    }

    // MARK: - Output device

    /// 출력 장치를 못 바꿨다(장치 이름).
    @ObservationIgnored public var onSelectOutputFailed: ((String) -> Void)?

    public func selectOutput(_ device: OutputDevice) async {
        let hal = self.hal
        let uid = device.id
        let ok = (try? await AudioDeadline.run(seconds: halTimeout, stage: "device.switch") {
            try await hal.setDefaultOutput(uid: uid)
        }) != nil
        log("device.switch", ["transport": device.transport.rawValue, "ok": ok ? "true" : "false"])
        if !ok { onSelectOutputFailed?(device.name) }
    }

    // MARK: - Private

    private static func order(_ a: TapKey, _ b: TapKey) -> Bool {
        (a.ownerID, a.deviceUID) < (b.ownerID, b.deviceUID)
    }

    /// 저장값에 초안(볼륨·음소거)을 덮어쓴 설정. 계획은 이것으로 세운다.
    private var effectiveSettings: AppSettings {
        var s = settings.settings
        for (owner, v) in pendingVolumes { s.setAppVolume(v, for: owner) }
        for (owner, m) in pendingMutes {
            if m { s.mutedApps.insert(owner) } else { s.mutedApps.remove(owner) }
        }
        return s
    }

    private func draftChanged() {
        saveTask?.cancel()
        saveTask = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled else { return }
            self?.flushPendingSettings()
        }
        Task { [weak self] in await self?.settingsChanged() }
    }

    private func ingest(_ snap: AudioSnapshot) {
        let at = now()
        ownPID = snap.ownPID
        // 만들기 실패·멈춤은 장치 탓일 수 있어 출력 장치가 바뀌면 다시 시도한다. 장치가 잠깐 없는 것은 바뀐 것으로 치지 않는다.
        if let uid = snap.defaultOutputUID {
            if let last = lastDefaultUID, last != uid {
                holds.outputDeviceChanged()
                watchdogs = [:]
            }
            lastDefaultUID = uid
        }
        grouped = AudioApps.group(snap.processes, running: runningApps(), parents: snap.parents, ownPID: snap.ownPID)
        for app in grouped {
            if app.isRunningOutput { lastOutputAt[app.id] = at }
            if app.processes.contains(where: { $0.isRunningOutput && wasRunning[$0.objectID] == false }) {
                holds.outputRestarted(app.id)
            }
        }
        wasRunning = Dictionary(snap.processes.map { ($0.objectID, $0.isRunningOutput) }, uniquingKeysWith: { a, _ in a })
        let list = OutputDevices.list(snap.devices, defaultUID: snap.defaultOutputUID)
        if devices != list { devices = list }
    }

    private func replan() async {
        let s = effectiveSettings
        let visible = AudioApps.visible(grouped, adjusted: Set(s.adjustedApps))
        if apps != visible { apps = visible }
        guard !asleep, !stopped else { return }
        let next = makePlan(s)
        if plan != next { plan = next }
        // 적용 중이면 우편함에 두고 돌아간다. 적용하던 쪽이 끝난 뒤 마지막 것을 한 번 더 한다.
        guard mailbox.post(next) else { return }
        while mailbox.take() != nil {
            // 우편함 계획은 기다리는 사이 잠자기·끄기·멈춤·권한 거부로 낡았을 수 있다. 지금 상태로 다시 세운다.
            guard !asleep, !stopped else { continue }
            let p = makePlan(effectiveSettings)
            if plan != p { plan = p }
            await applyNow(p)
        }
    }

    private func makePlan(_ s: AppSettings) -> AudioPlan {
        AudioPlanner.plan(apps: grouped, settings: s, defaultOutput: OutputDevices.defaultDevice(in: devices),
                          permission: permissionState, lastOutputAt: lastOutputAt, held: holds.ids, now: now())
    }

    /// 순서: 부수기 → 바꾸기(retarget·retune) → 만들기. 차이는 지금 살아 있는 세션과 잰다.
    private func applyNow(_ p: AudioPlan) async {
        let started = epoch
        let defaultUID = OutputDevices.defaultDevice(in: devices)?.id
        let d = AudioPlanner.diff(current: live.values.map(\.spec), desired: p.taps)
        for key in d.destroy.sorted(by: Self.order) {
            await destroy(key, reason: key.deviceUID == defaultUID ? "plan" : "device")
        }
        for spec in d.retarget where epoch == started {
            guard let handle = live[spec.key]?.handle else { continue }
            let objects = spec.processObjects
            do {
                try await AudioDeadline.run(seconds: halTimeout, stage: "retarget") {
                    try await handle.retarget(processObjects: objects)
                }
                guard live[spec.key]?.handle === handle else { continue }
                handle.retune(render: spec.render, eqGains: spec.eqGains)
                live[spec.key]?.spec = spec
            } catch {
                logError(error)
                await destroy(spec.key, reason: "plan")
            }
        }
        for spec in d.retune {
            guard let handle = live[spec.key]?.handle else { continue }
            handle.retune(render: spec.render, eqGains: spec.eqGains)
            live[spec.key]?.spec = spec
        }
        for spec in d.create {
            guard epoch == started else { break }
            await create(spec, epoch: started)
        }
        // 다 맞았을 때만 적용됨으로 둔다. 실패한 만들기는 같은 계획이 다시 와도 한 번 더 시도한다.
        if epoch == started, Set(live.keys) == Set(p.taps.map(\.key)) {
            mailbox.markApplied(p)
        } else {
            mailbox.invalidateApplied()
        }
        updateRows()
    }

    private func create(_ spec: TapSpec, epoch started: Int) async {
        guard let device = devices.first(where: { $0.id == spec.deviceUID }) else { return }
        let factory = taps
        let handle: any TapSessionHandle
        do {
            // 시간 초과 뒤에 만들어진 세션은 아무도 모르게 남아 그 앱 소리를 계속 끄므로 바로 부순다.
            handle = try await AudioDeadline.run(seconds: halTimeout, stage: "tap.create",
                                                 onLateResult: { late in await late.destroy() }) {
                try await factory.makeSession(spec, device: device)
            }
        } catch {
            logError(error)
            _ = holds.createFailed(spec.ownerID)
            return
        }
        guard epoch == started, live[spec.key] == nil else {
            _ = try? await AudioDeadline.run(seconds: halTimeout, stage: "destroy") { await handle.destroy() }
            return
        }
        let at = now()
        live[spec.key] = Live(spec: spec, handle: handle)
        // 새 세션의 호출 수는 0 부터다. 안 되돌리면 첫 관찰이 "늘었음"으로 읽혀 멈춤 판정이 한 번 늦다.
        watchdogs[spec.key]?.lastRenderCount = 0
        meters[spec.key] = Meter(at: at)
        holds.createSucceeded(spec.ownerID)
        // 첫 틱의 입력 최댓값은 만든 때부터 모은 값이므로 무음 창도 만든 때부터 잰다.
        silence.forget(spec.ownerID)
        _ = silence.observe(ownerID: spec.ownerID,
                            isRunningOutput: grouped.contains { $0.id == spec.ownerID && $0.isRunningOutput },
                            inputPeak: 0, now: at)
        log("tap.create", ["owner": spec.ownerID, "device": spec.deviceUID])
    }

    private func destroy(_ key: TapKey, reason: String) async {
        guard let s = live.removeValue(forKey: key) else { return }
        meters[key] = nil
        silence.forget(key.ownerID)
        let handle = s.handle
        do {
            try await AudioDeadline.run(seconds: halTimeout, stage: "destroy") { await handle.destroy() }
        } catch {
            // 시간 초과면 HAL 큐가 풀릴 때까지 그 앱 소리가 꺼져 있다. 해체가 늦었다는 것을 로그에 남긴다.
            log("tap.error", ["stage": "destroy", "status": "0"])
        }
        log("tap.destroy", ["owner": key.ownerID, "device": key.deviceUID, "reason": reason])
    }

    private func destroyAll(reason: String) async {
        epoch += 1
        // 잠자기·끄기 직후 다시 켜져도 옛 세션이 live 에 남아 새 계획에 섞이지 않게 먼저 비운다.
        let doomed: [(TapKey, any TapSessionHandle)] = live.keys.sorted(by: Self.order).compactMap { key in
            guard let s = live.removeValue(forKey: key) else { return nil }
            meters[key] = nil
            silence.forget(key.ownerID)
            return (key, s.handle)
        }
        mailbox.invalidateApplied()
        updateRows()
        let timeout = halTimeout
        // 모든 해체를 먼저 올려 후속 생성보다 앞서 큐에 들어가게 한 뒤, 순서대로 끝남과 로그를 남긴다.
        let tasks: [(TapKey, Task<Bool, Never>)] = doomed.map { key, handle in
            (key, Task.detached {
                do {
                    try await AudioDeadline.run(seconds: timeout, stage: "destroy") { await handle.destroy() }
                    return true
                } catch {
                    return false
                }
            })
        }
        for (key, task) in tasks {
            if !(await task.value) { log("tap.error", ["stage": "destroy", "status": "0"]) }
            log("tap.destroy", ["owner": key.ownerID, "device": key.deviceUID, "reason": reason])
        }
    }

    private func logError(_ error: any Error) {
        let e = error as? AudioHALError ?? AudioHALError(stage: "unknown", status: -1)
        log("tap.error", ["stage": e.stage, "status": String(e.status)])
    }

    private func updateMeters(at: Date) {
        for (key, s) in live {
            guard var m = meters[key] else { continue }
            let calls = s.handle.stats.callCount
            let elapsed = at.timeIntervalSince(m.at)
            if elapsed > 0, calls >= m.calls { m.perSecond = Int(Double(calls - m.calls) / elapsed) }
            m.maxMicros = s.handle.stats.takeMaxRenderMicros()
            m.calls = calls
            m.at = at
            meters[key] = m
        }
        updateRows()
    }

    private func updateRows() {
        let rows = live.keys.sorted(by: Self.order).compactMap { key -> AudioSessionRow? in
            guard let s = live[key] else { return nil }
            let m = meters[key]
            return AudioSessionRow(id: key, sampleRate: s.handle.sampleRate, format: s.handle.formatSummary,
                                   callsPerSecond: m?.perSecond ?? 0, maxRenderMicros: m?.maxMicros ?? 0,
                                   latencyFrames: s.handle.deviceLatencyFrames, watchdog: m?.verdict ?? "new")
        }
        if sessions != rows { sessions = rows }
    }
}
