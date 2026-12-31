import AchirdCore
import ServiceManagement

// Adapted from cshariq/Sapphire @45341a6 Sapphire/App/LaunchAtLoginPolicy.swift (AGPL-3.0): `SMAppService.Status` 값 대응.

/// `SMAppService.mainApp` 로 로그인 항목을 등록·해제한다. 등록은 설정 창의 스위치를 사용자가 누를 때만 일어난다
/// (앱 시작 때는 상태만 읽는다).
@MainActor
final class SMLoginItemService: LoginItemService {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered: .notRegistered
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}
