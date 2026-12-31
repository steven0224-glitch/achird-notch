import XCTest
@testable import AchirdCore

@MainActor
private final class FakeLoginItems: LoginItemService {
    var status: LoginItemStatus
    var registerError: (any Error)?
    var unregisterError: (any Error)?
    var statusAfterRegister: LoginItemStatus = .enabled
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0

    init(_ status: LoginItemStatus) { self.status = status }

    func register() throws {
        registerCalls += 1
        if let registerError { throw registerError }
        status = statusAfterRegister
    }

    func unregister() throws {
        unregisterCalls += 1
        if let unregisterError { throw unregisterError }
        status = .notRegistered
    }
}

private struct Denied: LocalizedError { var errorDescription: String? { "Operation not permitted" } }

@MainActor
final class LaunchAtLoginTests: XCTestCase {
    func testTurningOnRegistersOnce() {
        let fake = FakeLoginItems(.notRegistered)
        let controller = LaunchAtLoginController(service: fake)
        XCTAssertFalse(controller.isOn)
        controller.setEnabled(true)
        XCTAssertTrue(controller.isOn)
        XCTAssertNil(controller.message)
        controller.setEnabled(true)
        XCTAssertEqual(fake.registerCalls, 1, "이미 켜져 있으면 다시 등록하지 않는다")
    }

    func testTurningOffUnregisters() {
        let fake = FakeLoginItems(.enabled)
        let controller = LaunchAtLoginController(service: fake)
        controller.setEnabled(false)
        XCTAssertFalse(controller.isOn)
        XCTAssertEqual(fake.unregisterCalls, 1)
        controller.setEnabled(false)
        XCTAssertEqual(fake.unregisterCalls, 1)
    }

    func testRegisterFailureKeepsStateAndExplainsInKorean() {
        let fake = FakeLoginItems(.notRegistered)
        fake.registerError = Denied()
        let controller = LaunchAtLoginController(service: fake)
        controller.setEnabled(true)
        XCTAssertFalse(controller.isOn)
        XCTAssertEqual(controller.message?.isError, true)
        XCTAssertTrue(controller.message?.text.contains("로그인 시 실행을 켜지 못했습니다") == true)
        XCTAssertTrue(controller.message?.text.contains("Operation not permitted") == true)
    }

    func testUnregisterFailureKeepsStateOn() {
        let fake = FakeLoginItems(.enabled)
        fake.unregisterError = Denied()
        let controller = LaunchAtLoginController(service: fake)
        controller.setEnabled(false)
        XCTAssertTrue(controller.isOn)
        XCTAssertEqual(controller.message?.isError, true)
        XCTAssertTrue(controller.message?.text.contains("끄지 못했습니다") == true)
    }

    func testRequiresApprovalIsOnButTellsUserWhereToApprove() {
        let fake = FakeLoginItems(.notRegistered)
        fake.statusAfterRegister = .requiresApproval
        let controller = LaunchAtLoginController(service: fake)
        controller.setEnabled(true)
        XCTAssertTrue(controller.isOn)
        XCTAssertEqual(controller.message?.isError, false)
        XCTAssertTrue(controller.message?.text.contains("로그인 항목") == true)
    }

    func testNotFoundAfterRegisterIsAnError() {
        let fake = FakeLoginItems(.notRegistered)
        fake.statusAfterRegister = .notFound
        let controller = LaunchAtLoginController(service: fake)
        controller.setEnabled(true)
        XCTAssertFalse(controller.isOn)
        XCTAssertEqual(controller.message?.isError, true)
        XCTAssertTrue(controller.message?.text.contains("~/Applications") == true)
    }

    func testRefreshFollowsSystemChangesAndClearsMessage() {
        let fake = FakeLoginItems(.enabled)
        let controller = LaunchAtLoginController(service: fake)
        fake.status = .notRegistered // 사용자가 시스템 설정에서 껐다
        controller.refresh()
        XCTAssertFalse(controller.isOn)
        XCTAssertNil(controller.message)
    }

    func testStatusOnPropertyMatrix() {
        XCTAssertTrue(LoginItemStatus.enabled.isOn)
        XCTAssertTrue(LoginItemStatus.requiresApproval.isOn)
        XCTAssertFalse(LoginItemStatus.notRegistered.isOn)
        XCTAssertFalse(LoginItemStatus.notFound.isOn)
    }
}
