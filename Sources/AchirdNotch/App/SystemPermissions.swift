import AchirdCore
import AppKit
import ApplicationServices
import CoreGraphics
import CoreLocation
import IOKit.hidsystem
import ServiceManagement

// Adapted from cshariq/Sapphire @45341a6 Sapphire/App/PermissionsManager.swift (AGPL-3.0):
//   권한별 확인·요청 API 짝(`CGPreflight…`/`CGRequest…`, `AXIsProcessTrustedWithOptions`)과 개인정보 보호 화면을
//   `x-apple.systempreferences:…?Privacy_…` 로 여는 방식. 요청 시점 판단은 AchirdCore `PermissionPolicy` 가 한다.

/// `PermissionSystem` 의 실제 구현. `read` 는 창을 띄우지 않고 `request` 만 시스템 요청 창을 띄운다.
@MainActor
final class SystemPermissions: NSObject, PermissionSystem, CLLocationManagerDelegate {
    /// 위치 권한 답이 바뀌면 부른다(위치 요청 창에 답해도 이 앱이 다시 활성화되지 않을 수 있다).
    var onLocationChange: (() -> Void)?
    private let loginItems: any LoginItemService
    // 상태를 처음 읽을 때 만든다. 상태 읽기는 위치를 묻거나 쓰지 않는다.
    private lazy var locationManager: CLLocationManager = {
        let m = CLLocationManager()
        m.delegate = self
        return m
    }()

    init(loginItems: any LoginItemService) {
        self.loginItems = loginItems
    }

    func read(_ kind: PermissionKind) -> PermissionReading {
        switch kind {
        case .location: .location(locationManager.authorizationStatus)
        case .screenRecording: .flag(CGPreflightScreenCaptureAccess())
        case .accessibility: .flag(AXIsProcessTrusted())
        // `CGPreflightListenEventAccess` 는 Bool 만 준다. 이쪽은 "아직 묻지 않음"까지 알려 줘 요청 기록에 기대지 않는다.
        case .inputMonitoring: .answer(Self.inputMonitoringAnswer)
        case .loginItem: .loginItem(loginItems.status)
        // 읽는 API 가 없어 시험 tap 결과를 남긴 값을 읽는다(nil = 아직 시험하지 않음).
        case .systemAudio: .answer(SystemAudioPermissionStore().answer)
        }
    }

    func request(_ kind: PermissionKind) {
        switch kind {
        case .location: locationManager.requestWhenInUseAuthorization()
        case .screenRecording: CGRequestScreenCaptureAccess()
        // kAXTrustedCheckOptionPrompt 상수는 Swift 6 에서 전역 변수라 쓸 수 없어 값 그대로 쓴다.
        case .accessibility: AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .inputMonitoring: CGRequestListenEventAccess()
        case .loginItem: break
        // 시험 tap 이 권한 창을 띄운다. tap 은 `AudioEngine` 이 돌리고 끝나면 권한 상태를 다시 읽는다.
        case .systemAudio: NotificationCenter.default.post(name: .achirdSystemAudioProbeRequested, object: nil)
        }
    }

    func openSettings(_ kind: PermissionKind) {
        if kind == .loginItem { SMAppService.openSystemSettingsLoginItems() }
        // 목록에 앱이 없으면(권한 기록 초기화 뒤) 나타나게 한다. 이미 답한 화면 기록·입력 모니터링은 창 없이 끝난다.
        if kind.relistsBeforeOpeningSettings { request(kind) }
        if let url = kind.settingsURL { NSWorkspace.shared.open(url) }
    }

    /// 입력 모니터링의 시스템 값(nil = 아직 묻지 않음). 권한 화면과 스니펫 탭(`SnippetExpander.hasPermissions`)이 같은 값을 본다.
    static var inputMonitoringAnswer: Bool? {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: true
        case kIOHIDAccessTypeDenied: false
        default: nil
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.onLocationChange?() }
    }
}

extension Notification.Name {
    /// `SystemPermissions.request(.systemAudio)` 가 올린다. 받는 쪽이 시험 tap 을 돌린다.
    static let achirdSystemAudioProbeRequested = Notification.Name("local.achird.notch.systemAudioProbeRequested")
}

/// 시스템이 요청 창을 더 띄우지 않을 때의 앱 안내 창. "설정 열기"는 첫 권한의 시스템 설정 화면을 연다. 한 번에 하나만 띄운다.
/// 권한이 여럿이면(스니펫: 입력 모니터링 + 손쉬운 사용) 앱으로 돌아올 때(`resume`) 아직 허용되지 않은 다음 화면을 열지 묻는다.
@MainActor
enum PermissionGuidance {
    private static var isShowing = false
    private static var pending: (title: String, kinds: [PermissionKind])?

    static func show(title: String, text: String, open kinds: [PermissionKind], center: PermissionCenter) {
        guard !isShowing, let first = kinds.first else { return }
        // 새 안내를 띄울 때 이전 다중 권한 대기열을 비워 닫기 뒤 엉뚱한 안내가 이어지지 않게 한다.
        pending = nil
        isShowing = true
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: String(localized: "설정 열기"))
        alert.addButton(withTitle: String(localized: "닫기"))
        Task {
            defer { isShowing = false }
            guard await alert.runModalAfterActivating() == .alertFirstButtonReturn else { return }
            pending = kinds.count > 1 ? (title, Array(kinds.dropFirst())) : nil
            center.perform(.openSettings, for: first)
        }
    }

    /// 앱이 다시 활성화될 때(권한 상태를 다시 읽은 뒤) 부른다.
    static func resume(center: PermissionCenter) {
        guard !isShowing, let next = pending else { return }
        pending = nil
        let left = next.kinds.filter { center.state($0) != .granted }
        guard let kind = left.first else { return }
        show(title: next.title, text: String(localized: "이어서 시스템 설정 > 개인정보 보호 및 보안 > \(kind.title)에서 achird notch를 켜 주세요.") + (kind.switchHint.map { " \($0)." } ?? ""),
             open: left, center: center)
    }
}
