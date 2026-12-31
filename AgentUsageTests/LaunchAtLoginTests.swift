import XCTest
@testable import AgentUsage

@MainActor
final class LaunchAtLoginTests: XCTestCase {
    /// 새로 설치한 앱은 macOS가 모르는 항목이다. 켠 적이 없는데 문제로 보이면 안 된다.
    func testAnItemThatWasNeverRegisteredIsNotAProblem() {
        let controller = LaunchAtLoginController(service: FakeLoginItemService(status: .notFound))
        controller.refresh()
        XCTAssertNil(controller.state.notice)
        XCTAssertFalse(controller.isOn)
        XCTAssertNil(controller.request(false).notice)
    }

    func testARequestIsDoneEvenWhenTheSystemDoesNotKnowTheItemYet() {
        for status in [LoginItemStatus.notFound, .notRegistered] {
            let service = FakeLoginItemService(status: status)
            let state = LaunchAtLoginController(service: service).request(true)
            XCTAssertEqual(service.registerCalls, 1)
            XCTAssertTrue(state.isSelected)
            XCTAssertNil(state.notice)
        }
    }

    func testAnItemWaitingForApprovalStaysOnWithANotice() {
        let service = FakeLoginItemService(status: .notRegistered)
        service.afterRegister = .requiresApproval
        let controller = LaunchAtLoginController(service: service)
        let state = controller.request(true)
        XCTAssertTrue(state.isSelected)
        XCTAssertNotEqual(state.status, .enabled)
        XCTAssertNotNil(state.notice)
        XCTAssertFalse(controller.request(false).isSelected)
        XCTAssertEqual(service.unregisterCalls, 1)
    }

    func testAFailureNeverLooksLikeSuccess() {
        let failing = FakeLoginItemService(status: .notRegistered)
        failing.registerError = NSError(domain: "fixture", code: 7)
        let state = LaunchAtLoginController(service: failing).request(true)
        XCTAssertFalse(state.isSelected)
        XCTAssertEqual(state.failure, .init(action: .enable, code: 7))
        XCTAssertEqual(failing.unregisterCalls, 0)

        let unconfirmed = FakeLoginItemService(status: .notFound)
        unconfirmed.afterRegister = .notFound
        XCTAssertNotNil(LaunchAtLoginController(service: unconfirmed).request(true).failure)

        let stuck = FakeLoginItemService(status: .enabled)
        stuck.unregisterError = NSError(domain: "fixture", code: 8)
        let kept = LaunchAtLoginController(service: stuck).request(false)
        XCTAssertTrue(kept.isSelected)
        XCTAssertEqual(kept.failure?.action, .disable)
    }

    func testAnAlreadyRegisteredItemIsNotRegisteredAgain() {
        let service = FakeLoginItemService(status: .enabled)
        _ = LaunchAtLoginController(service: service).request(true)
        XCTAssertEqual(service.registerCalls, 0)
    }
}

@MainActor
private final class FakeLoginItemService: LoginItemManaging {
    var status: LoginItemStatus
    var afterRegister: LoginItemStatus = .enabled
    var afterUnregister: LoginItemStatus = .notRegistered
    var registerError: Error?
    var unregisterError: Error?
    var registerCalls = 0
    var unregisterCalls = 0
    init(status: LoginItemStatus) { self.status = status }
    func register() throws {
        registerCalls += 1
        if let registerError {
            throw registerError
        }
        status = afterRegister
    }
    func unregister() throws {
        unregisterCalls += 1
        if let unregisterError { throw unregisterError }
        status = afterUnregister
    }
    func openSystemSettings() {}
}
