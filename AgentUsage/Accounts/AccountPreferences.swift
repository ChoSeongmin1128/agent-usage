import Foundation

/// 사용자가 정한 계정 표시 방식과 앱이 만든 로그인의 목록. 로그인 자체는 각 제품이나 Keychain에 있다.
nonisolated struct AccountPreferences: Codable, Equatable, Sendable {
    /// 서비스마다 따로 정하는 값
    struct ServiceSettings: Codable, Equatable, Sendable {
        var displayOrder: [String] = []
        /// 사용자가 추가한 CLI 폴더
        var directories: [String] = []
        /// 앱이 전환한 기본 로그인. 나중에 다른 프로그램이 되돌리면 알린다.
        var expectedDefault: CoreOwner?

        init() {}

        /// 다음 판에서 항목이 늘어도 나머지를 읽는다.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            displayOrder = (try? container.decode([String].self, forKey: .displayOrder)) ?? []
            directories = (try? container.decode([String].self, forKey: .directories)) ?? []
            expectedDefault = try? container.decode(CoreOwner.self, forKey: .expectedDefault)
        }
    }

    private var services: [String: ServiceSettings] = [:]
    /// 사용자가 붙인 이름
    var aliases: [String: String] = [:]
    var hidden: Set<String> = []
    /// 처음 본 순서
    var order: [String] = []
    /// 앱 전용 폴더에 만든 Claude Code 로그인. 폴더 경로가 키다.
    var managedClaudeLogins: [String: CoreOwner] = [:]
    /// 연결을 끊어 로그아웃하고 지울 폴더. 로그인하다 만 폴더는 주인이 비어 있다.
    var retiringManagedClaudeLogins: [String: CoreOwner] = [:]

    init() {}

    /// 항목 하나를 읽지 못해도 나머지는 읽는다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) {
            if let stored = try? container.decode(Value.self, forKey: key) { value = stored }
        }
        read(.services, into: &services)
        read(.aliases, into: &aliases)
        read(.hidden, into: &hidden)
        read(.order, into: &order)
        read(.managedClaudeLogins, into: &managedClaudeLogins)
        read(.retiringManagedClaudeLogins, into: &retiringManagedClaudeLogins)
    }

    subscript(service: UsageService) -> ServiceSettings {
        get { services[service.rawValue] ?? ServiceSettings() }
        set { services[service.rawValue] = newValue }
    }

    /// 계정 목록을 만들 때 쓰는 것
    var accountSettings: CoreAccountSettings {
        get {
            CoreAccountSettings(
                aliases: aliases, hidden: hidden, displayOrder: services.mapValues(\.displayOrder), seenOrder: order,
                switchedTo: services.compactMapValues(\.expectedDefault))
        }
        set {
            (aliases, hidden, order) = (newValue.aliases, newValue.hidden, newValue.seenOrder)
            for (service, displayOrder) in newValue.displayOrder {
                services[service, default: ServiceSettings()].displayOrder = displayOrder
            }
            for service in services.keys { services[service]?.expectedDefault = newValue.switchedTo[service] }
        }
    }
}

/// 계정 설정을 읽고 바꾼다. 명령줄도 같은 값을 읽으므로 늘 새로 읽는다.
@MainActor
struct AccountPreferenceStore {
    private static let key = "AgentUsage.accounts"

    var defaults: UserDefaults = .standard

    var current: AccountPreferences {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AccountPreferences.self, from: $0) }
            ?? AccountPreferences()
    }

    func change(_ change: (inout AccountPreferences) -> Void) {
        let previous = current
        var next = previous
        change(&next)
        if next != previous { defaults.set(try? JSONEncoder().encode(next), forKey: Self.key) }
    }
}
