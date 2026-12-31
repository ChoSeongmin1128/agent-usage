import Foundation
import Security

/// ClaudeUsage 2.12.3의 설정과 계정 목록. 읽기만 하고 ClaudeUsage의 설정, 파일, Keychain 항목은 고치거나 지우지 않는다.
nonisolated struct ClaudeUsageImport: Equatable, Sendable {
    struct WebLogin: Equatable, Sendable {
        let id: String
        let origin: ClaudeWebLogin.Origin
        /// ClaudeUsage가 확인한 주인. 서버가 계정을 알려 주지 않을 때 쓴다.
        var owner: CoreOwner?
        /// 이 로그인으로 보던 조직. 비어 있으면 서버가 알려 준 조직 하나를 고른다.
        let organizations: Set<String>
    }

    static let bundleIdentifier = "com.seongmin.ClaudeUsage"
    private static let directoryName = "ClaudeUsage"

    /// ClaudeUsage가 만들고 관리하는 폴더인지
    static func ownsFolder(_ path: String, home: URL = FileManager.default.realHomeDirectory) -> Bool {
        let root = AppStoragePaths.applicationSupportDirectory(home: home, directoryName: directoryName)
        return URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/")
    }

    var preferences = AppPreferences()
    var aliases: [String: String] = [:]
    var hidden: Set<String> = []
    var displayOrder: [UsageService: [String]] = [:]
    var directories: [UsageService: [String]] = [:]
    var webLogins: [WebLogin] = []
    /// 서비스마다 메뉴바에 보이던 계정
    var menuBar: [UsageService: String] = [:]
    /// ClaudeUsage가 만든 로그인 폴더가 있는지. 옮기면 로그인이 끊겨 그 자리에서 쓴다.
    var usesClaudeUsageFolders = false

    // MARK: - 읽기

    /// ClaudeUsage를 쓴 적이 없으면 nil이다.
    static func read(
        defaults: UserDefaults? = UserDefaults(suiteName: bundleIdentifier),
        home: URL = FileManager.default.realHomeDirectory
    ) -> Self? {
        // 계정 목록은 ClaudeUsage를 한 번이라도 켜면 생긴다.
        guard let defaults, defaults.object(forKey: "ClaudeUsage.claudeAccountsMigrationVersion") != nil else { return nil }
        var result = Self()
        result.preferences = appPreferences(defaults)
        let accounts = json("ClaudeUsage.usageAccounts", in: defaults)
        result.aliases = accounts["aliases"] as? [String: String] ?? [:]
        result.hidden = Set(accounts["hidden"] as? [String] ?? []).union(accounts["archived"] as? [String] ?? [])
        let services = accounts["services"] as? [String: [String: Any]] ?? [:]
        for service in UsageService.allCases {
            let settings = services[service.rawValue] ?? [:]
            result.displayOrder[service] = settings["displayOrder"] as? [String] ?? []
            result.directories[service] = settings["directories"] as? [String] ?? []
            result.menuBar[service] = settings["menuBarAccountID"] as? String
        }
        let made = [
            UsageService.claude: (accounts["managedClaudeLogins"] as? [String: Any] ?? [:]).keys.sorted(),
            .codex: codexFolders(home: home),
        ]
        for (service, folders) in made {
            result.directories[service, default: []] += folders.filter { FileManager.default.fileExists(atPath: $0) }
        }
        result.usesClaudeUsageFolders = made.values.contains { !$0.isEmpty }
        result.webLogins = webLogins(defaults, accounts)
        return result
    }

    private static func codexFolders(home: URL) -> [String] {
        let root = AppStoragePaths.applicationSupportDirectory(home: home, directoryName: directoryName)
            .appendingPathComponent("codex-accounts", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("auth.json").path) }
            .map(\.path).sorted()
    }

    private static func webLogins(_ defaults: UserDefaults, _ accounts: [String: Any]) -> [WebLogin] {
        let organizations = accounts["trackedClaudeOrganizations"] as? [String: [String: Any]] ?? [:]
        let owners = accounts["knownIdentities"] as? [String: [String: String]] ?? [:]
        return list("ClaudeUsage.claudeAccounts.v1", in: defaults).compactMap { account in
            guard account["kind"] as? String == "web_session", let id = account["id"] as? String else { return nil }
            let family = (account["browserSource"] as? [String: Any])?["family"] as? String
            let origin: ClaudeWebLogin.Origin =
                switch account["source"] as? String {
                case "chrome_profile": family.flatMap(ClaudeBrowserFamily.init).map { .browser($0) } ?? .sessionKey
                case "embedded_web_login": .inApp
                default: .sessionKey
                }
            let owner = owners[id].map {
                CoreOwner(
                    accountId: $0["accountID"], organizationId: $0["organizationID"], email: $0["email"],
                    organizationName: $0["organizationName"])
            }
            // 대표 조직은 주인에만 적혀 있고, 더해서 보던 조직만 따로 적혀 있다.
            let shown = Set(organizations[id, default: [:]].keys).union([owner?.organizationId].compactMap { $0 })
            return WebLogin(id: id, origin: origin, owner: owner, organizations: shown)
        }
    }

    // MARK: - 화면 설정

    /// 서비스마다 정하던 값은 Claude의 것을 쓴다. 새 앱은 모든 서비스에 똑같이 적용한다.
    private static func appPreferences(_ defaults: UserDefaults) -> AppPreferences {
        var result = AppPreferences()
        if defaults.string(forKey: "usageDisplayMode") == "used" { result.value = .used }
        switch defaults.string(forKey: "timeFormat") {
        case "12h": result.resetTime = .hour12
        case let format? where format.hasPrefix("remaining"): result.resetTime = .remaining
        default: break
        }
        readMenuBar(defaults, into: &result)
        let isCompact = defaults.object(forKey: "popoverCompact") as? Bool ?? false
        result.popoverPreset = isCompact ? .compact : .regular
        result.popoverItems = popoverItems(defaults, isCompact: isCompact) ?? result.popoverItems
        result.alertsAtRemaining = alerts(defaults) ?? result.alertsAtRemaining
        result.alertServices = alertServices(defaults)
        result.alertItems = alertItems(defaults) ?? result.alertItems
        return result
    }

    private static func alertServices(_ defaults: UserDefaults) -> Set<UsageService> {
        let antigravity = json("antigravity.displaySettings", in: defaults)["notifications"] as? [String: Any]
        let isOn: [UsageService: Bool] = [
            .claude: defaults.object(forKey: "claudeAlertEnabled") as? Bool ?? true,
            .codex: defaults.bool(forKey: "codexAlertEnabled"),
            .antigravity: antigravity?["isEnabled"] as? Bool ?? false,
        ]
        return Set(isOn.filter(\.value).keys)
    }

    /// 서비스마다 고르던 한도는 다른 표시 방식처럼 Claude의 것을 쓴다.
    private static func alertItems(_ defaults: UserDefaults) -> Set<AppPreferences.ScreenItem>? {
        let providers = json("notificationTargetsV1", in: defaults)["providers"] as? [String: [String: Any]]
        guard let limits = providers?["claude"]?["selectedIDs"] as? [String] else { return nil }
        return Set(
            limits.map { limit in
                if limit.hasSuffix("/18000") { return .fiveHour }
                return limit.contains("/seven%5Fday/") ? .weekly : .models
            })
    }

    private static func readMenuBar(_ defaults: UserDefaults, into result: inout AppPreferences) {
        result.showsServiceIconsInMenuBar = defaults.object(forKey: "showClaudeIcon") as? Bool ?? true
        let credits = defaults.dictionary(forKey: "ClaudeUsage.resetCreditMenuBar") as? [String: String] ?? [:]
        result.showsResetCreditsInMenuBar = credits.values.contains { $0 != "off" }
        let style = defaults.string(forKey: "menuBarStyle") ?? ""
        switch style {
        case "none": result.menuBarShape = .number
        case "circular", "concentric_rings": result.menuBarShape = .ring
        default: result.menuBarShape = .battery
        }
        let providers = json("ClaudeUsage.menuBarQuotaSelection.v1", in: defaults)["providers"] as? [String: [String: Any]]
        guard let selection = providers?["claude"] else {
            let showsBoth = ["concentric_rings", "dual_battery", "side_by_side_battery"].contains(style)
            let isWeekly = defaults.string(forKey: "iconMetric") == "weekly"
            result.menuBarLimits = showsBoth ? .both : isWeekly ? .weekly : .fiveHour
            result.showsResetInMenuBar = defaults.string(forKey: "resetTimeDisplay") ?? "none" != "none"
            return
        }
        // 한도 이름은 "quota-v1/claude/<한도>/<기간 초>" 모양이다.
        let shown = ["gaugeIDs", "percentageIDs"].flatMap { selection[$0] as? [String] ?? [] }
        let showsFiveHour = shown.contains { $0.hasSuffix("/18000") }
        let showsWeekly = shown.contains { $0.hasSuffix("/604800") }
        result.menuBarLimits = showsFiveHour && showsWeekly ? .both : showsWeekly ? .weekly : .fiveHour
        result.showsResetInMenuBar = !(selection["resetIDs"] as? [String] ?? []).isEmpty
    }

    private static func popoverItems(_ defaults: UserDefaults, isCompact: Bool) -> Set<AppPreferences.ScreenItem>? {
        let isSeparate = isCompact && defaults.bool(forKey: "separateCompactConfig")
        let stored = json(isSeparate ? "compactPopoverItemsV2" : "popoverItemsV2", in: defaults)["claude"]
        guard let items = stored as? [[String: Any]] else { return nil }
        let names: [String: AppPreferences.ScreenItem] = [
            "currentSession": .fiveHour, "weeklyLimit": .weekly, "modelUsage": .models, "claudeResetCredits": .resetCredits,
        ]
        let shown = items.filter { $0["visible"] as? Bool == true }.compactMap { ($0["id"] as? String).flatMap { names[$0] } }
        return shown.isEmpty ? nil : Set(shown)
    }

    /// ClaudeUsage는 사용한 양을 자유롭게 적었다. 새 앱에서 고를 수 있는 값 가운데 가장 가까운 것으로 옮긴다.
    private static func alerts(_ defaults: UserDefaults) -> Set<Int>? {
        // 알림을 한 번도 켜지 않았으면 값이 없다. ClaudeUsage에서는 꺼져 있던 것이다.
        guard defaults.bool(forKey: "notificationsEnabled") else { return [] }
        guard let rules = json("notificationRulesV2", in: defaults)["presets"] as? [[String: Any]] else { return nil }
        let remaining = rules.filter { $0["isEnabled"] as? Bool == true }.compactMap { $0["threshold"] as? Int }.map { 100 - $0 }
        return Set(remaining.compactMap { left in AppPreferences.alertChoices.min { abs($0 - left) < abs($1 - left) } })
    }

    private static func json(_ key: String, in defaults: UserDefaults) -> [String: Any] {
        decoded(key, in: defaults) as? [String: Any] ?? [:]
    }

    private static func list(_ key: String, in defaults: UserDefaults) -> [[String: Any]] {
        decoded(key, in: defaults) as? [[String: Any]] ?? []
    }

    private static func decoded(_ key: String, in defaults: UserDefaults) -> Any? {
        defaults.data(forKey: key).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    // MARK: - 웹 로그인

    enum WebLoginProblem: Error { case denied, unreadable }

    /// ClaudeUsage의 Keychain 항목이라 macOS가 사용자에게 허용할지 묻는다.
    @concurrent
    static func sessionKey(of login: WebLogin) async throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: bundleIdentifier,
            kSecAttrAccount as String: "claude-session-key.\(login.id)",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess:
            guard let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else {
                throw WebLoginProblem.unreadable
            }
            return key
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed: throw WebLoginProblem.denied
        default: throw WebLoginProblem.unreadable
        }
    }

    /// 가져온 키의 주인을 서버에 확인하고 저장한다. 같은 계정에서 이미 보이던 조직도 남긴다.
    static func connect(_ login: WebLogin, key: String, to logins: ClaudeWebLogins) async throws {
        let found = try await UsageCore.shared.webOrganizations(session: key, known: login.owner)
        let shown = found.filter { login.organizations.contains($0.organizationId ?? "") }
        for owner in shown.isEmpty ? Array(found.prefix(1)) : shown { try logins.save(key, owner: owner, origin: login.origin) }
    }
}
