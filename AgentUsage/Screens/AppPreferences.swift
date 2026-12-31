import Foundation
import Observation

/// 사용자가 고른 표시 방식. 서비스와 계정을 가리지 않고 똑같이 적용한다.
nonisolated struct AppPreferences: Codable, Equatable, Sendable {
    enum MenuBarShape: String, Codable, CaseIterable, Sendable {
        case number, battery, ring

        var title: String {
            switch self {
            case .number: String(localized: "숫자")
            case .battery: String(localized: "배터리")
            case .ring: String(localized: "링")
            }
        }
    }

    enum MenuBarLimits: String, Codable, CaseIterable, Sendable {
        case fiveHour, weekly, both

        var title: String {
            switch self {
            case .fiveHour: String(localized: "5시간")
            case .weekly: String(localized: "주간")
            case .both: String(localized: "둘 다")
            }
        }
    }

    enum PopoverPreset: String, Codable, CaseIterable, Sendable {
        case compact, regular, continuous, table

        var title: String {
            switch self {
            case .compact: String(localized: "간소화")
            case .regular: String(localized: "일반")
            case .continuous: String(localized: "이어 보기")
            case .table: String(localized: "한 표")
            }
        }
    }

    enum ScreenItem: String, Codable, CaseIterable, Sendable {
        case fiveHour, weekly, models, resetCredits

        var title: String {
            switch self {
            case .fiveHour: String(localized: "5시간")
            case .weekly: String(localized: "주간")
            case .models: String(localized: "모델별")
            case .resetCredits: String(localized: "초기화권")
            }
        }
    }

    enum Measure: String, Codable, CaseIterable, Sendable {
        case remaining, used

        var title: String { self == .remaining ? String(localized: "남은 양") : String(localized: "사용한 양") }
        var suffix: String { self == .remaining ? String(localized: "남음") : String(localized: "사용") }
    }

    enum ResetTime: String, Codable, CaseIterable, Sendable {
        case hour24, hour12, remaining

        var example: String {
            switch self {
            case .hour24: "21:21"
            case .hour12: String(localized: "오후 9:21")
            case .remaining: "2h 40m"
            }
        }
    }

    var menuBarShape = MenuBarShape.battery
    var menuBarLimits = MenuBarLimits.fiveHour
    var showsServiceIconsInMenuBar = true
    var showsResetInMenuBar = true
    var showsResetCreditsInMenuBar = true
    /// 고르지 않은 계정을 작은 막대로 보인다.
    var showsOtherAccountsInMenuBar = false

    var popoverPreset = PopoverPreset.compact
    var popoverItems = Set(ScreenItem.allCases)

    var value = Measure.remaining
    var resetTime = ResetTime.hour24

    /// 고를 수 있는 값
    static let alertChoices = [50, 20, 10, 5]
    /// 남은 양이 이만큼 줄면 알린다.
    var alertsAtRemaining: Set<Int> = [20, 10]
    var alertsOnReset = false
    var alertServices = Set(UsageService.allCases)
    /// 알릴 수 있는 한도
    static let alertItemChoices: [ScreenItem] = [.fiveHour, .weekly, .models]
    var alertItems: Set<ScreenItem> = [.fiveHour, .weekly]

    var wantsAlerts: Bool {
        (alertsOnReset || !alertsAtRemaining.isEmpty) && !alertServices.isEmpty && !alertItems.isEmpty
    }

    init() {}

    /// 모르는 값이나 빠진 항목은 기본값으로 읽어, 항목 하나 때문에 설정 전체가 초기화되지 않게 한다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) {
            if let stored = try? container.decode(Value.self, forKey: key) { value = stored }
        }
        read(.menuBarShape, into: &menuBarShape)
        read(.menuBarLimits, into: &menuBarLimits)
        read(.showsServiceIconsInMenuBar, into: &showsServiceIconsInMenuBar)
        read(.showsResetInMenuBar, into: &showsResetInMenuBar)
        read(.showsResetCreditsInMenuBar, into: &showsResetCreditsInMenuBar)
        read(.showsOtherAccountsInMenuBar, into: &showsOtherAccountsInMenuBar)
        read(.popoverPreset, into: &popoverPreset)
        read(.popoverItems, into: &popoverItems)
        read(.value, into: &value)
        read(.resetTime, into: &resetTime)
        read(.alertsAtRemaining, into: &alertsAtRemaining)
        read(.alertsOnReset, into: &alertsOnReset)
        read(.alertServices, into: &alertServices)
        read(.alertItems, into: &alertItems)
    }
}

@MainActor
@Observable
final class AppPreferenceStore {
    private static let key = "AgentUsage.preferences"

    var current: AppPreferences {
        didSet {
            guard current != oldValue, let data = try? JSONEncoder().encode(current) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        current =
            defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AppPreferences.self, from: $0) }
            ?? AppPreferences()
    }
}
