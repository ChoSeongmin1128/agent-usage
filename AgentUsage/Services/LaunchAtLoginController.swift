import Foundation
import Observation
import ServiceManagement

nonisolated enum LoginItemStatus: Equatable, Sendable {
    case notRegistered, enabled, requiresApproval, notFound, unknown

    var isRegistered: Bool { self == .enabled || self == .requiresApproval }
    /// 한 번도 등록하지 않은 앱은 `notRegistered`가 아니라 `notFound`로 나온다.
    func fulfills(_ enabled: Bool) -> Bool { enabled ? isRegistered : self == .notRegistered || self == .notFound }
}

nonisolated struct LaunchAtLoginState: Equatable, Sendable {
    enum Action: Equatable, Sendable { case enable, disable }
    struct Failure: Equatable, Sendable {
        let action: Action
        let code: Int?
    }

    let status: LoginItemStatus
    var failure: Failure? = nil

    /// Approval is a registered request, not permission to run yet.
    var isSelected: Bool { status.isRegistered }

    var notice: String? {
        if let failure {
            return failure.action == .enable
                ? String(localized: "자동 시작을 등록하지 못했습니다. 시스템 설정에서 확인하세요.")
                : String(localized: "자동 시작을 해제하지 못했습니다. 시스템 설정에서 확인하세요.")
        }
        switch status {
        case .requiresApproval: return String(localized: "승인이 필요합니다. 시스템 설정에서 허용하면 Mac에 로그인할 때 시작합니다.")
        case .unknown: return String(localized: "로그인 항목 상태를 확인하지 못했습니다.")
        case .enabled, .notRegistered, .notFound: return nil
        }
    }
}

@MainActor
protocol LoginItemManaging {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

@MainActor
struct SystemLoginItemService: LoginItemManaging {
    private var service: SMAppService { SMAppService.mainApp }
    var status: LoginItemStatus {
        switch service.status {
        case .notRegistered: return .notRegistered
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .notFound
        @unknown default: return .unknown
        }
    }
    func register() throws { try service.register() }
    func unregister() throws { try service.unregister() }
    func openSystemSettings() { SystemSettings.openLoginItems() }
}

/// 로그인하면 자동 시작. 값의 주인은 macOS라 화면을 열 때마다 `refresh`로 다시 읽는다.
@MainActor
@Observable
final class LaunchAtLoginController {
    private(set) var state = LaunchAtLoginState(status: .notRegistered)
    @ObservationIgnored private let service: any LoginItemManaging

    init(service: any LoginItemManaging = SystemLoginItemService()) { self.service = service }

    /// 화면의 스위치. 켜거나 끄지 못했으면 시스템 설정을 연다.
    var isOn: Bool {
        get { state.isSelected }
        set {
            request(newValue)
            if state.notice != nil { openSystemSettings() }
        }
    }

    @discardableResult
    func request(_ enabled: Bool) -> LaunchAtLoginState {
        let action: LaunchAtLoginState.Action = enabled ? .enable : .disable
        var errorCode: Int?
        let before = service.status
        do {
            if enabled, !before.isRegistered {
                try service.register()
            } else if !enabled, before.isRegistered {
                try service.unregister()
            }
        } catch { errorCode = (error as NSError).code }
        let status = service.status
        let accepted = status.fulfills(enabled)
        let failure: LaunchAtLoginState.Failure? = accepted ? nil : .init(action: action, code: errorCode)
        state = LaunchAtLoginState(status: status, failure: failure)
        if let failure { Logger.warning(String(localized: "자동 시작을 바꾸지 못함: \(String(failure.code ?? 0))")) }
        return state
    }

    func refresh() {
        let status = service.status
        let failure = state.failure.flatMap { failure in
            status.fulfills(failure.action == .enable) ? nil : failure
        }
        state = .init(status: status, failure: failure)
    }

    func openSystemSettings() { service.openSystemSettings() }
}
