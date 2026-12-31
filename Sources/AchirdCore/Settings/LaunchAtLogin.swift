import Foundation
import Observation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/App/LaunchAtLoginPolicy.swift (AGPL-3.0):
//   `SMAppService.Status` 네 값을 앱 쪽 상태로 옮기고 enabled·requiresApproval 을 "켜짐"으로 보는 규칙. 마지막 적용값·시작 시 재조정은 가져오지 않았다.

public enum LoginItemStatus: Equatable, Sendable {
    case enabled, requiresApproval, notRegistered, notFound

    /// 켜진 것으로 보인다(`requiresApproval` 은 등록은 됐고 사용자 허용만 남음).
    public var isOn: Bool { self == .enabled || self == .requiresApproval }
}

/// `SMAppService.mainApp` 을 감싼 얇은 경계. 시험은 가짜로 대신하고, 실제 등록은 앱 쪽 구현만 한다.
@MainActor
public protocol LoginItemService: AnyObject {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

/// 설정 창의 "로그인 시 실행" 스위치 뒤에 있는 상태와 안내 문구.
@MainActor @Observable
public final class LaunchAtLoginController {
    public struct Message: Equatable, Sendable {
        public var text: String
        public var isError: Bool
    }

    public private(set) var status: LoginItemStatus
    public private(set) var message: Message?
    @ObservationIgnored private let service: any LoginItemService

    public init(service: any LoginItemService) {
        self.service = service
        status = service.status
    }

    public var isOn: Bool { status.isOn }

    /// 시스템 설정에서 사용자가 바꿨을 수 있으니 상태만 다시 읽는다(등록·해제는 하지 않는다).
    public func refresh() {
        status = service.status
        message = nil
    }

    /// 이미 그 상태면 아무것도 하지 않는다. 실패하면 상태는 그대로 두고 이유를 `message` 에 담는다.
    public func setEnabled(_ on: Bool) {
        guard on != status.isOn else { return }
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            status = service.status
            message = Message(text: on ? String(localized: "로그인 시 실행을 켜지 못했습니다: \(error.localizedDescription)")
                              : String(localized: "로그인 시 실행을 끄지 못했습니다: \(error.localizedDescription)"), isError: true)
            return
        }
        status = service.status
        switch status {
        case _ where !on: message = nil
        case .requiresApproval:
            message = Message(text: String(localized: "시스템 설정 > 일반 > 로그인 항목에서 achird notch를 허용해야 켜집니다."), isError: false)
        case .notFound:
            message = Message(text: String(localized: "로그인 항목을 찾지 못했습니다. 앱을 응용 프로그램 폴더(/Applications 또는 ~/Applications)에 넣고 실행한 상태에서 다시 켜 보세요."),
                              isError: true)
        default: message = nil
        }
    }
}
