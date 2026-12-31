import Observation
import SwiftUI

@MainActor
@Observable
final class PopoverState {
    private static let serviceKey = "AgentUsage.popoverService"
    private static let pinKey = "AgentUsage.popoverPinned"
    private static let welcomedKey = "AgentUsage.welcomed"

    var isPinned: Bool {
        didSet { defaults.set(isPinned, forKey: Self.pinKey) }
    }
    /// 마지막으로 본 서비스
    var service: UsageService {
        didSet { defaults.set(service.rawValue, forKey: Self.serviceKey) }
    }
    /// 처음 켠 뒤 팝오버를 한 번 닫을 때까지
    private(set) var isWelcoming: Bool

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isPinned = defaults.bool(forKey: Self.pinKey)
        service = defaults.string(forKey: Self.serviceKey).flatMap(UsageService.init) ?? .claude
        isWelcoming = !defaults.bool(forKey: Self.welcomedKey)
    }

    func finishWelcome() {
        guard isWelcoming else { return }
        isWelcoming = false
        defaults.set(true, forKey: Self.welcomedKey)
    }
}

struct PopoverRoot: View {
    let app: AppController
    @Bindable var state: PopoverState

    var body: some View {
        @Bindable var loginItem = app.loginItem
        PopoverScreen(
            rows: app.rows, missing: app.accounts.missing.filter(\.isShown).map(\.service),
            preferences: app.preferences.current, service: $state.service, isPinned: state.isPinned,
            issues: app.status.issues, opensAtLogin: state.isWelcoming ? $loginItem.isOn : nil,
            maximumListHeight: (NSScreen.main?.visibleFrame.height ?? 800) - 120,
            actions: .init(
                refresh: { Task { await app.monitor.refresh() } }, select: app.monitor.selectForMenuBar,
                openSettings: { app.showSettings() }, openPreferences: { app.showSettings(.preferences) },
                setPinned: app.setPinned, signIn: { app.actions.signIn(to: $0) }, hideService: app.accounts.hide,
                fix: app.actions.fix,
                hideAccount: { row in
                    app.accounts.entries.first { $0.id == row.id }.map { app.accounts.show($0, false) }
                }))
    }
}
