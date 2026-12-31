import CoreLocation
import Foundation
import Observation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/App/PermissionsManager.swift (AGPL-3.0):
//   요청한 적 있는지를 UserDefaults 에 남겨 허용 여부(Bool)만 주는 화면 기록 권한의 "아직 묻지 않음"과 "거부"를 가르는 방식
//   (`ScreenRecordingStatusPolicy`), 위치 권한 상태 대응. 요청 직후 120초 유예는 가져오지 않았고, 요청 시점 판단은 새로 썼다.
// 기능이 쓰는 시스템 권한의 상태 판정과 "이번에 시스템 요청 창을 띄울지" 결정. 시스템 API 는 `PermissionSystem` 뒤에 있고
// 실제 구현(TCC 요청·SMAppService)은 앱 쪽에만 있다. 시험은 가짜로 대신한다.

public enum PermissionKind: String, CaseIterable, Sendable {
    case location, screenRecording, accessibility, inputMonitoring, loginItem
    // Stage 3: 오디오 tap 이 쓰는 "시스템 오디오 녹음만" 칸. 화면 기록과 다른 권한이다.
    case systemAudio

    public var title: String {
        switch self {
        case .location: String(localized: "위치")
        case .screenRecording: String(localized: "화면 및 시스템 오디오 녹음")
        case .accessibility:
            // macOS 27.3 부터 이 권한은 이름이 바뀐 화면에 있고, "손쉬운 사용" 화면에는 화면 읽기 같은 도우미 앱만 나온다.
            if #available(macOS 27.3, *) { String(localized: "시스템 및 앱 보호 기능 오버라이드") } else { String(localized: "손쉬운 사용") }
        case .inputMonitoring: String(localized: "입력 모니터링")
        case .loginItem: String(localized: "로그인 항목")
        case .systemAudio: String(localized: "시스템 오디오 녹음")
        }
    }

    /// 이 권한을 쓰는 기능.
    public var usedBy: String {
        switch self {
        case .location: String(localized: "날씨의 \"현재 위치\"")
        case .screenRecording: String(localized: "화면 영역 글자 추출(⌃⌥O)")
        case .accessibility: String(localized: "클립보드 \"고른 뒤 바로 붙여넣기\", 텍스트 스니펫, 앞 앱 메뉴 겹침 방지, Pear 가사 탭 읽기")
        case .inputMonitoring: String(localized: "텍스트 스니펫")
        case .loginItem: String(localized: "로그인 시 자동 실행")
        case .systemAudio: String(localized: "오디오(앱별 볼륨·EQ·서라운드·8D)")
        }
    }

    /// 시스템 설정 화면에서 켜야 하는 스위치의 이름이 앱 이름이 아닐 때의 안내.
    public var switchHint: String? {
        guard self == .accessibility, #available(macOS 27.3, *) else { return nil }
        return String(localized: "시스템 설정에서 achird notch의 \"전체 Mac 및 모든 앱 제어\"를 켜세요")
    }

    /// 시스템 설정의 개인정보 보호 화면. 로그인 항목은 `SMAppService.openSystemSettingsLoginItems()` 로 연다.
    public var settingsURL: URL? {
        let anchor: String
        switch self {
        case .location: anchor = "Privacy_LocationServices"
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .accessibility: anchor = "Privacy_Accessibility"
        case .inputMonitoring: anchor = "Privacy_ListenEvent"
        case .loginItem: return nil
        case .systemAudio: anchor = "Privacy_AudioCapture"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }

    /// 로그인 항목은 요청 창이 없다(등록은 일반 화면의 스위치, 허용은 시스템 설정).
    var hasSystemPrompt: Bool { self != .loginItem }

    /// 한 번 답하면 시스템이 기억해 다시 요청해도 창이 뜨지 않는다. 손쉬운 사용 요청 창은 앱이 부르면 다시 뜬다.
    var systemRemembersAnswer: Bool { self != .accessibility }

    /// "설정 열기"가 화면을 열기 전에 요청 API 를 한 번 불러, 목록에 앱이 없으면(`tccutil reset` 뒤) 다시 올린다.
    /// 이미 답한 화면 기록·입력 모니터링은 창 없이 끝나고, 손쉬운 사용은 요청 창이 함께 뜰 수 있다.
    public var relistsBeforeOpeningSettings: Bool { self == .screenRecording || self == .accessibility || self == .inputMonitoring }
}

public enum PermissionState: Equatable, Sendable {
    case granted, denied, notDetermined, needsApproval

    public func label(for kind: PermissionKind) -> String {
        switch self {
        case .granted: String(localized: "허용됨")
        case .denied: String(localized: "허용 안 됨")
        case .notDetermined: kind == .loginItem ? String(localized: "꺼짐") : String(localized: "아직 묻지 않음")
        case .needsApproval: String(localized: "승인 필요")
        }
    }
}

/// 시스템에서 읽은 그대로의 값. 화면 기록·손쉬운 사용은 시스템이 허용 여부(Bool)만 알려 준다.
public enum PermissionReading: Equatable, Sendable {
    case flag(Bool)
    /// 시스템이 기억하는 답(nil = 아직 묻지 않음). 입력 모니터링(`IOHIDCheckAccess`).
    case answer(Bool?)
    case location(CLAuthorizationStatus)
    case loginItem(LoginItemStatus)
}

extension PermissionState {
    /// `asked`: 이 앱이 전에 시스템 요청 창을 띄운 적이 있다. Bool 만 주는 권한에서 "아직 묻지 않음"과 "허용 안 됨"을 가른다.
    public init(_ reading: PermissionReading, asked: Bool) {
        switch reading {
        case .flag(let granted): self = granted ? .granted : asked ? .denied : .notDetermined
        // 요청 기록보다 시스템 값을 믿는다: 기록만 남은 경우(권한 화면 "요청", `tccutil reset`)에도 안내 대신 요청 창을 띄우게.
        case .answer(let answer): self = answer.map { $0 ? .granted : .denied } ?? .notDetermined
        case .location(let status):
            switch status {
            case .notDetermined: self = .notDetermined
            case .denied, .restricted: self = .denied
            default: self = .granted
            }
        case .loginItem(let status):
            switch status {
            case .enabled: self = .granted
            case .requiresApproval: self = .needsApproval
            case .notRegistered, .notFound: self = .notDetermined
            }
        }
    }
}

/// 설정 창 권한 목록의 단추.
public enum PermissionAction: Equatable, Sendable { case none, request, openSettings }

/// 사용자가 직접 켜거나 누른 것(`userAction`)인지, 기능을 쓰다가 권한이 필요해진 것(`featureUse`)인지.
public enum PermissionTrigger: Sendable { case userAction, featureUse }

/// 기능이 권한을 필요로 하는 순간 할 일. `prompt` 는 시스템 요청 창, `guide` 는 앱 안내 + 설정 열기, `quiet` 는 아무것도 띄우지 않음.
public enum PermissionResponse: String, Equatable, Sendable { case proceed, prompt, guide, quiet }

public enum PermissionPolicy {
    public static func action(for kind: PermissionKind, state: PermissionState) -> PermissionAction {
        switch state {
        case .granted: .none
        case .denied, .needsApproval: .openSettings
        case .notDetermined: kind.hasSystemPrompt ? .request : .none
        }
    }

    /// 같은 요청 창을 반복해 띄우지 않는다. 시스템이 거부를 기억하면 앱 안내로 대신하고,
    /// 손쉬운 사용처럼 다시 뜨는 창은 이번 실행에 한 번만 띄운다(그다음 기능 사용은 조용히, 사용자가 직접 켠 경우는 안내).
    public static func response(for kind: PermissionKind, state: PermissionState, trigger: PermissionTrigger,
                                askedThisSession: Bool) -> PermissionResponse {
        guard state != .granted else { return .proceed }
        guard kind.hasSystemPrompt, !(state == .denied && kind.systemRemembersAnswer) else { return .guide }
        if askedThisSession { return trigger == .userAction ? .guide : .quiet }
        return .prompt
    }
}

/// 시스템 권한 API 경계. 실제 구현은 앱 쪽(`SystemPermissions`)에만 있다.
@MainActor
public protocol PermissionSystem: AnyObject {
    func read(_ kind: PermissionKind) -> PermissionReading
    /// 시스템 요청 창을 띄운다(이미 답한 권한이면 시스템이 창 없이 끝낸다).
    func request(_ kind: PermissionKind)
    /// 시스템 설정의 그 권한 화면을 연다. `relistsBeforeOpeningSettings` 권한은 목록에 다시 올리려고 먼저 요청 API 를 부를 수 있다.
    /// `PermissionCenter` 는 이 요청을 요청 기록(`PermissionsAsked.v1`·이번 실행 기록)에 남기지 않는다.
    func openSettings(_ kind: PermissionKind)
}

/// 권한 상태(설정 창 목록용)와 요청 기록. 요청한 적 있는 권한은 UserDefaults 에 남겨 다음 실행에도 "허용 안 됨"으로 본다.
@MainActor @Observable
public final class PermissionCenter {
    public private(set) var states: [PermissionKind: PermissionState] = [:]
    @ObservationIgnored private let system: any PermissionSystem
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let log: ((_ event: String, _ fields: [String: String]) -> Void)?
    @ObservationIgnored private var askedThisSession: Set<PermissionKind> = []
    private static let askedKey = "PermissionsAsked.v1"

    public init(system: any PermissionSystem, defaults: UserDefaults = .standard,
                log: ((_ event: String, _ fields: [String: String]) -> Void)? = nil) {
        self.system = system
        self.defaults = defaults
        self.log = log
    }

    public func state(_ kind: PermissionKind) -> PermissionState { states[kind] ?? .notDetermined }

    /// 시스템 설정에서 바뀌었을 수 있으니 모두 다시 읽는다(요청하지 않는다).
    public func refresh() {
        for kind in PermissionKind.allCases { reread(kind) }
    }

    /// 기능이 권한을 필요로 할 때 부른다. `prompt` 면 여기서 시스템 요청 창을 띄우고 기록한다.
    public func need(_ kind: PermissionKind, trigger: PermissionTrigger) -> PermissionResponse {
        let response = PermissionPolicy.response(for: kind, state: reread(kind), trigger: trigger,
                                                 askedThisSession: askedThisSession.contains(kind))
        if response == .prompt { request(kind) }
        if response != .proceed { log?("need", ["kind": kind.rawValue, "response": response.rawValue]) }
        return response
    }

    /// 설정 창 권한 목록의 단추.
    public func perform(_ action: PermissionAction, for kind: PermissionKind) {
        switch action {
        case .none: return
        case .request:
            // 설정 창 "요청"도 기능의 요청과 같은 `need` 줄을 남긴다(없으면 요청 기록만 생기고 로그엔 흔적이 없다).
            log?("need", ["kind": kind.rawValue, "response": PermissionResponse.prompt.rawValue])
            request(kind)
        case .openSettings:
            // 목록에 다시 올리려는 요청 API 호출(손쉬운 사용은 실제 요청 창)도 로그에 흔적을 남긴다. 요청 기록에는 넣지 않는다.
            log?("openSettings", ["kind": kind.rawValue])
            system.openSettings(kind)
        }
    }

    private func request(_ kind: PermissionKind) {
        system.request(kind)
        askedThisSession.insert(kind)
        var asked = Set(defaults.stringArray(forKey: Self.askedKey) ?? [])
        if asked.insert(kind.rawValue).inserted { defaults.set(asked.sorted(), forKey: Self.askedKey) }
        reread(kind)
    }

    @discardableResult
    private func reread(_ kind: PermissionKind) -> PermissionState {
        let asked = defaults.stringArray(forKey: Self.askedKey)?.contains(kind.rawValue) ?? false
        let state = PermissionState(system.read(kind), asked: asked)
        if states[kind] != state { states[kind] = state }
        return state
    }
}
