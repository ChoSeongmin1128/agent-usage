import AgentUsageCore
import Foundation

/// 맥과 Windows가 함께 쓰는 Rust 계산. 파일도 서버도 쓰지 않아 화면 스레드에서 바로 부른다.
nonisolated enum UsageRules {
    /// 찾은 로그인으로 계정 목록을 만든다. 같은 계정을 합치고, 이름을 정하고, 사용자가 정한 순서로 놓는다.
    static func accounts(_ found: [UsageService: [CoreFound]], _ settings: CoreAccountSettings) -> CoreListing {
        struct Question: Encodable {
            let kind = "accounts"
            let found: [String: [CoreFound]]
            let settings: CoreAccountSettings
        }
        let logins = Dictionary(uniqueKeysWithValues: found.map { ($0.key.rawValue, $0.value) })
        return ask(Question(found: logins, settings: settings))
            ?? CoreListing(entries: [], missing: [], settings: settings, renamed: [:], reverted: [])
    }

    /// 보이는 계정의 순서를 바꾼 설정
    static func arrange(_ ids: [String], of service: UsageService, in settings: CoreAccountSettings)
        -> CoreAccountSettings
    {
        struct Question: Encodable {
            let kind = "arrange"
            let settings: CoreAccountSettings
            let service: UsageService
            let ids: [String]
        }
        return ask(Question(settings: settings, service: service, ids: ids)) ?? settings
    }

    /// 방금 한 로그인을 받아들일지. 받아들이면 쓸 주인, 아니면 보여 줄 글이 담긴다.
    static func accept(_ login: CoreNewLogin) -> CoreAcceptance {
        struct Question: Encodable {
            let kind = "accept_login"
            let login: CoreNewLogin
        }
        return ask(Question(login: login))
            ?? CoreAcceptance(owner: nil, refusal: String(localized: "로그인한 계정을 확인하지 못했습니다."))
    }

    /// 계정 표의 로그인 줄에 보일 글
    /// - Parameter name: 다시 로그인하는 계정의 이름. 새 계정이면 nil이다.
    static func signInText(_ line: AccountLogins.Line, name: String?) -> CoreSignInText {
        struct Question: Encodable {
            struct Line: Encodable {
                let service: UsageService
                let name: String?
                let step: String
                let problem: String?
            }

            let kind = "sign_in_text"
            let line: Line
        }
        let (step, problem) = line.stage.step
        return ask(Question(line: .init(service: line.service, name: name, step: step, problem: problem)))
            ?? CoreSignInText(title: name ?? line.service.displayName, detail: problem ?? "")
    }

    /// 로그인을 지우기 전에 물을 글
    /// - Parameter sharing: 같은 웹 로그인으로 보던 다른 계정의 이름
    static func removalPrompt(_ account: CoreAccount, _ login: CoreLogin.Kind, sharing: [String]) -> CorePrompt? {
        struct Question: Encodable {
            struct Removal: Encodable {
                let service: UsageService
                let name: String
                let logins: [CoreLogin.Kind]
                let sharing: [String]
            }

            let kind = "removal_prompt"
            let removal: Removal
        }
        return ask(
            Question(removal: .init(service: account.service, name: account.name, logins: [login], sharing: sharing)))
    }

    /// 모두 지우기 전에 물을 글
    /// - Parameter codex: 이 앱의 폴더에 로그인이 있는 Codex 계정의 이름
    static func resetPrompt(codex: [String]) -> CorePrompt? {
        struct Question: Encodable {
            let kind = "reset_prompt"
            let codex: [String]
        }
        return ask(Question(codex: codex))
    }

    /// 로그아웃하지 못한 계정이 있어도 지울지 물을 글
    static func resetAnywayPrompt(signedIn: [String]) -> CorePrompt? {
        struct Question: Encodable {
            let kind = "reset_anyway_prompt"
            let signedIn: [String]
        }
        return ask(Question(signedIn: signedIn))
    }

    /// 화면에 그대로 옮길 값
    static func rows(_ screen: CoreScreen) -> [AccountRow] { ask(screen) ?? [] }

    /// 새로 읽은 값에서 알릴 글과 다음에 다시 넘길 기억
    static func alerts(
        for reading: CoreReading, of service: UsageService, memory: [String: UsageAlertMemory.Limit],
        preferences: AppPreferences
    ) -> CoreAlerts? {
        struct Question: Encodable {
            struct Choice: Encodable {
                let atRemaining: Set<Int>
                let onReset: Bool
                let resetTime: AppPreferences.ResetTime
                let measure: AppPreferences.Measure
                let services: Set<UsageService>
                let items: Set<String>
            }

            let kind = "alerts"
            let service: UsageService
            let limits: [CoreLimit]
            let fetchedAt: Date
            let memory: [String: UsageAlertMemory.Limit]
            let choice: Choice
        }
        return ask(
            Question(
                service: service, limits: reading.limits, fetchedAt: reading.fetchedAt, memory: memory,
                choice: .init(
                    atRemaining: preferences.alertsAtRemaining, onReset: preferences.alertsOnReset,
                    resetTime: preferences.resetTime, measure: preferences.value, services: preferences.alertServices,
                    items: Set(preferences.alertItems.map(\.coreName)))))
    }

    /// 명령이 보여 줄 설정과 고를 수 있는 값. `system`은 macOS와 업데이트 도구가 맡은 설정이다.
    static func settings(_ preferences: AppPreferences, system: [String: Bool]) -> JSONValue {
        struct Question: Encodable {
            let kind = "settings"
            let preferences: JSONValue
            let system: [String: Bool]
        }
        return ask(Question(preferences: JSONValue(preferences), system: system)) ?? .array([])
    }

    /// 설정 하나를 바꾼 결과. 앱에는 아직 옮기지 않았다.
    static func setting(_ key: String, to value: String, in preferences: AppPreferences, system: [String: Bool])
        -> CoreSettingChange?
    {
        struct Question: Encodable {
            let kind = "set_setting"
            let preferences: JSONValue
            let system: [String: Bool]
            let key: String
            let value: String
        }
        return ask(Question(preferences: JSONValue(preferences), system: system, key: key, value: value))
    }

    private static func ask<Value: Decodable>(_ question: some Encodable) -> Value? {
        _ = UsageCore.language
        return CoreJSON.take(agentusage_compute(CoreJSON.string(question)))
    }
}

nonisolated struct CoreSettingChange: Decodable, Sendable {
    /// 바뀐 앱 설정
    var preferences: JSONValue?
    /// 바뀐 시스템 설정의 이름과 값
    var system: [JSONValue]?
    /// 바뀐 내용이나 바꾸지 못한 까닭
    let text: String
    var isRefused: Bool?
}

/// 사용자가 계정에 정한 것
nonisolated struct CoreAccountSettings: Codable, Equatable, Sendable {
    var aliases: [String: String]
    /// 숨긴 계정의 식별자. 로그인이 없는 서비스를 숨기면 서비스 이름이 들어간다.
    var hidden: Set<String>
    /// 서비스마다 사용자가 정한 순서
    var displayOrder: [String: [String]]
    /// 처음 본 순서
    var seenOrder: [String]
    /// 앱이 기본 로그인으로 바꾼 계정. 나중에 다른 프로그램이 되돌리면 알린다.
    var switchedTo: [String: CoreOwner] = [:]
}

nonisolated struct CoreListing: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let account: CoreAccount
        let isShown: Bool
        /// 기본 로그인으로 바꿀 수 있는 계정에만 있다.
        let exchange: CoreExchange?
    }

    /// 찾은 로그인이 하나도 없는 서비스
    struct Missing: Decodable, Equatable, Sendable {
        let service: UsageService
        let isShown: Bool
    }

    let entries: [Entry]
    let missing: [Missing]
    let settings: CoreAccountSettings
    /// 주인을 모를 때의 식별자에서 지금 식별자로
    let renamed: [String: String]
    /// 앱이 바꾼 기본 로그인을 다른 프로그램이 바꿨을 때 알릴 글
    let reverted: [String]
}

nonisolated struct CoreAlerts: Decodable, Sendable {
    let lines: [String]
    let memory: [String: UsageAlertMemory.Limit]
}

/// 화면을 그리는 데 쓰는 것 전부. 같으면 다시 계산하지 않는다.
nonisolated struct CoreScreen: Encodable, Equatable, Sendable {
    struct Situation: Encodable, Equatable, Sendable {
        var accounts: [CoreAccount]
        var records: [String: CoreRecord] = [:]
        var menuBar: [String: String] = [:]
        var nextChecks: [String: CoreNextCheck] = [:]
        var checking: Set<String> = []
    }

    struct Style: Encodable, Equatable, Sendable {
        let measure: AppPreferences.Measure
        let resetTime: AppPreferences.ResetTime
        let barLimits: String
        let barCredits: Bool
        let items: Set<String>

        init(_ preferences: AppPreferences) {
            measure = preferences.value
            resetTime = preferences.resetTime
            barLimits = preferences.menuBarLimits.coreName
            barCredits = preferences.showsResetCreditsInMenuBar
            items = Set(preferences.popoverItems.map(\.coreName))
        }
    }

    let kind = "screen"
    var situation: Situation
    var style: Style
    var now: Date
}

extension AppPreferences.MenuBarLimits {
    fileprivate nonisolated var coreName: String { self == .fiveHour ? "five_hour" : rawValue }
}

extension AppPreferences.ScreenItem {
    fileprivate nonisolated var coreName: String {
        switch self {
        case .fiveHour: "five_hour"
        case .resetCredits: "reset_credits"
        case .weekly, .models: rawValue
        }
    }
}

/// 한도 하나를 그리는 데 쓰는 글과 비율
nonisolated struct Gauge: Decodable, Identifiable, Equatable, Sendable {
    enum Level: String, Decodable, Sendable {
        case unknown, plenty, caution, warning, critical, exhausted
    }

    let id: String
    let title: String
    let shortTitle: String
    let number: String
    let percent: String
    let level: Level
    /// 막대를 채울 비율. 모르면 nil이다.
    var fill: Double?
    /// 한도 기간이 지난 만큼의 자리
    var pace: Double?
    var reset: String?
    /// `reset`이 없는 까닭
    var reason: String?
    /// 2h 16m
    var remaining: String?

    var resetOrReason: String { reset ?? reason ?? "" }
}

/// 화면에 그릴 계정 하나
nonisolated struct AccountRow: Decodable, Identifiable, Equatable, Sendable {
    struct Extra: Decodable, Identifiable, Equatable, Sendable {
        let title: String
        var detail: String?
        let value: String

        /// 초기화권은 종류마다 한 줄이라 제목이 같다.
        var id: String { "\(title) \(detail ?? "") \(value)" }
    }

    struct Bar: Decodable, Equatable, Sendable {
        struct Credits: Decodable, Equatable, Sendable {
            /// ↺3
            let text: String
            let expiresSoon: Bool
        }

        var gauges: [Gauge] = []
        var reset: String?
        /// 보이는 한도가 남아 있어도 다른 기본 한도를 다 썼거나 서버가 계정 전체를 막아서 쓸 수 없음
        var isBlocked = false
        /// 가장 먼저 막힐 한도. 다른 계정을 막대 하나로 보일 때 쓴다.
        var tightest: Gauge?
        /// 보이기로 했고 하나라도 있을 때만 있다.
        var credits: Credits?
        var spoken = ""
    }

    /// 요약에서 이름 아래에 쓰는 한 줄
    struct SummaryNote: Decodable, Equatable, Sendable {
        let text: String
        /// 읽지 못했거나 쓸 수 없는 까닭
        let isWarning: Bool
    }

    /// 사용자가 단추를 눌러 풀 수 있는 문제
    struct Fix: Decodable, Equatable, Sendable {
        enum Remedy: String, Decodable, Sendable {
            case signIn = "sign_in"
            case permit
        }

        let remedy: Remedy
        /// 단추에 쓰는 글
        let title: String
    }

    let account: CoreAccount
    var isInMenuBar = false
    /// 계정 목록에서 이름 아래에 쓰는 메일, 조직, 요금제나 어디서 찾은 로그인인지
    var detail = ""
    /// 이름 옆에 붙이는 상태. 지금 값이면 nil이다.
    var note: String?
    /// 계정 목록에 쓰는 상태
    var status = ""
    var hasProblem = false
    var fix: Fix?
    /// 풀기 전에는 보일 값이 없어 연결할 것으로 보인다.
    var needsConnecting = false
    /// 메뉴바의 값이 지금 값이 아닌 까닭
    var staleReason: String?
    /// 사용자가 보이기로 한 한도
    var gauges: [Gauge] = []
    var extras: [Extra] = []
    var fiveHour: Gauge?
    var weekly: Gauge?
    var summaryNote: SummaryNote?
    var tableNote: String?
    var tableSpoken = ""
    var bar = Bar()

    var id: String { account.id }
}

/// 서비스 회사가 알린 장애
nonisolated struct ServiceIssue: Decodable, Equatable, Sendable {
    let summary: String
    /// 회사가 어디까지 했는지
    var stage: String?
    let page: URL

    func line(for service: UsageService) -> String {
        guard let stage else { return String(localized: "\(service.displayName) 장애: \(summary)") }
        return String(localized: "\(service.displayName) 장애, \(stage): \(summary)")
    }
}
