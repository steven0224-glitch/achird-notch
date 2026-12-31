import Foundation

/// 엔진이 지금 tap 과 원하는 tap 을 맞대는 키(설계 §5.4).
public struct TapKey: Hashable, Sendable {
    public var ownerID: String
    public var deviceUID: String

    public init(ownerID: String, deviceUID: String) {
        self.ownerID = ownerID
        self.deviceUID = deviceUID
    }
}

/// 앱 하나에 걸 tap 하나.
public struct TapSpec: Sendable, Equatable {
    public var ownerID: String
    /// 오름차순.
    public var processObjects: [UInt32]
    public var deviceUID: String
    public var render: RenderParams
    /// 출력 장치 EQ 가 소리를 바꾸지 않으면 nil.
    public var eqGains: [Double]?

    public init(ownerID: String, processObjects: [UInt32], deviceUID: String, render: RenderParams,
                eqGains: [Double]?) {
        self.ownerID = ownerID
        self.processObjects = processObjects
        self.deviceUID = deviceUID
        self.render = render
        self.eqGains = eqGains
    }

    public var key: TapKey { TapKey(ownerID: ownerID, deviceUID: deviceUID) }
}

/// tap 을 하나도 만들지 않는 이유.
public enum AudioBlock: Sendable, Equatable {
    case disabled, permission(PermissionState), noOutput, unsupportedDevice(AudioTransport)
}

public struct AudioPlan: Sendable, Equatable {
    public var taps: [TapSpec]
    /// 상한에 걸려 빠진 앱(주인 ID).
    public var truncated: [String]
    public var block: AudioBlock?

    public init(taps: [TapSpec] = [], truncated: [String] = [], block: AudioBlock? = nil) {
        self.taps = taps
        self.truncated = truncated
        self.block = block
    }
}

public struct AudioPlanDiff: Sendable, Equatable {
    public var destroy: [TapKey]
    public var create: [TapSpec]
    /// 같은 키, 프로세스 집합이 다름.
    public var retarget: [TapSpec]
    /// 같은 키·같은 프로세스, 매개변수만 다름.
    public var retune: [TapSpec]

    public init(destroy: [TapKey] = [], create: [TapSpec] = [], retarget: [TapSpec] = [], retune: [TapSpec] = []) {
        self.destroy = destroy
        self.create = create
        self.retarget = retarget
        self.retune = retune
    }
}

/// 어느 앱에 tap 을 걸지 정하는 순수 함수(설계 §5.4).
public enum AudioPlanner {
    public static let graceSeconds: TimeInterval = 30
    public static let maxTaps = 16

    public static func plan(apps: [AudioApp], settings: AppSettings, defaultOutput: OutputDevice?,
                            permission: PermissionState, lastOutputAt: [String: Date], held: Set<String>,
                            now: Date) -> AudioPlan {
        guard settings.audioEnabled else { return AudioPlan(block: .disabled) }
        guard permission == .granted else { return AudioPlan(block: .permission(permission)) }
        guard let output = defaultOutput else { return AudioPlan(block: .noOutput) }
        guard output.supportsEffects else { return AudioPlan(block: .unsupportedDevice(output.transport)) }

        let eq = settings.eq(forDevice: output.id)
        let eqGains = eq.isEffective ? eq.gains : nil
        var base = RenderParams()
        base.spatial = settings.spatialMode
        base.eightD = settings.eightD.clamped()
        base.surround = settings.surround.clamped()

        func lastSound(_ app: AudioApp) -> Date { lastOutputAt[app.id] ?? .distantPast }

        // 상한 정렬: 지금 소리 내는 앱 → 최근에 소리 낸 앱 → ownerID.
        let candidates = apps
            .filter { app in
                !held.contains(app.id)
                    && (app.isRunningOutput || now.timeIntervalSince(lastSound(app)) < graceSeconds)
            }
            .sorted { a, b in
                if a.isRunningOutput != b.isRunningOutput { return a.isRunningOutput }
                if lastSound(a) != lastSound(b) { return lastSound(a) > lastSound(b) }
                return a.id < b.id
            }

        var taps: [TapSpec] = []
        var truncated: [String] = []
        var claimed = Set<UInt32>()
        for app in candidates {
            var render = base
            render.gain = settings.mutedApps.contains(app.id) ? 0 : Float(settings.appVolume(app.id))
            guard render.gain != 1 || eqGains != nil || render.spatial != .off else { continue }
            // 다른 장치를 직접 고른 프로세스는 건드리지 않는다. 한 프로세스 객체는 tap 하나에만.
            let objects = app.processes
                .filter { $0.deviceUIDs.isEmpty || $0.deviceUIDs.contains(output.id) }
                .map(\.objectID)
                .filter { !claimed.contains($0) }
            guard !objects.isEmpty else { continue }
            guard taps.count < maxTaps else {
                truncated.append(app.id)
                continue
            }
            claimed.formUnion(objects)
            taps.append(TapSpec(ownerID: app.id, processObjects: objects.sorted(), deviceUID: output.id,
                                render: render, eqGains: eqGains))
        }
        return AudioPlan(taps: taps, truncated: truncated)
    }

    public static func diff(current: [TapSpec], desired: [TapSpec]) -> AudioPlanDiff {
        let now = Dictionary(current.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let wanted = Set(desired.map(\.key))
        var d = AudioPlanDiff(destroy: current.map(\.key).filter { !wanted.contains($0) })
        for spec in desired {
            guard let old = now[spec.key] else {
                d.create.append(spec)
                continue
            }
            if old.processObjects != spec.processObjects {
                d.retarget.append(spec)
            } else if old != spec {
                d.retune.append(spec)
            }
        }
        return d
    }
}

/// 노치 오디오 페이지가 무엇을 보일지(설계 §5.10). 꺼짐 → 권한 → 막힌 장치 → 준비 순서로 처음 맞는 것.
public enum AudioPageState: Sendable, Equatable {
    case off, needsPermission(PermissionState), unsupportedDevice, ready

    public static func make(settings: AppSettings, permission: PermissionState, block: AudioBlock?) -> AudioPageState {
        guard settings.audioEnabled else { return .off }
        guard permission == .granted else { return .needsPermission(permission) }
        if case .unsupportedDevice = block { return .unsupportedDevice }
        return .ready
    }
}
