import Foundation

/// 한도마다 어디까지 알렸는지. 무엇을 알릴지는 Rust가 정하고 앱은 이 기억을 맡아 둔다.
nonisolated struct UsageAlertMemory: Codable, Equatable, Sendable {
    struct Limit: Codable, Equatable, Sendable {
        var usedPercent: Double
        var resetsAt: Date?
        /// 마지막으로 알린 남은 양. 초기화되면 nil이다.
        var alertedAt: Int?
        var title: String?
        /// 5시간, 주간, 모델별 가운데 무엇인지
        var item: String?
    }

    /// 계정 식별자, 한도 식별자 순
    var limits: [String: [String: Limit]] = [:]
}

/// 남은 양이 줄거나 초기화되면 알린다.
@MainActor
final class UsageAlerts {
    private static let key = "AgentUsage.alerts"

    private let deliverer: any NotificationDelivering
    private let defaults: UserDefaults
    private var memory: UsageAlertMemory

    init(deliverer: any NotificationDelivering, defaults: UserDefaults) {
        self.deliverer = deliverer
        self.defaults = defaults
        memory = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(UsageAlertMemory.self, from: $0) }
            ?? UsageAlertMemory()
    }

    func requestPermission() async { await deliverer.requestPermission() }

    func read(_ reading: CoreReading, of account: CoreAccount, preferences: AppPreferences) {
        let known = memory.limits[account.id] ?? [:]
        guard
            let found = UsageRules.alerts(for: reading, of: account.service, memory: known, preferences: preferences)
        else { return }
        if found.memory != known {
            memory.limits[account.id] = found.memory
            defaults.set(try? JSONEncoder().encode(memory), forKey: Self.key)
        }
        guard !found.lines.isEmpty else { return }
        deliverer.deliver(
            title: "\(account.service.displayName) \(account.name)", body: found.lines.joined(separator: "\n"))
    }

    func notify(title: String, body: String) { deliverer.deliver(title: title, body: body) }
}
