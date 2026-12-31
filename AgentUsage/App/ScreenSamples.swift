#if DEBUG
import Foundation

/// 화면을 그릴 때 실제 로그인 대신 쓰는 견본 계정
@MainActor
enum ScreenSamples {
    private static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("AgentUsage-captures", isDirectory: true)

    private static func say(_ korean: String, _ english: String) -> String {
        UsageCore.language == "en" ? english : korean
    }

    private static let isForReadme = ScreenCaptures.purpose?.isForReadme == true

    /// 다시 로그인해야 하는 계정(`work`)은 화면을 확인할 때만 넣는다.
    private static let logins: [(UsageService, email: String, organization: String?)] =
        [
            (.claude, "me@example.com", nil), (.claude, "team@example.com", "Acme"),
            (.claude, "work@example.com", "Acme"),
            (.codex, "me@example.com", nil), (.antigravity, "", nil),
        ].filter { login in
            switch ScreenCaptures.purpose {
            case .readme: login.1 != "work@example.com"
            case .readmeClaude: login.0 == .claude && login.1 == "me@example.com"
            default: true
            }
        }

    static func services() -> AppServices {
        try? FileManager.default.removeItem(at: folder)
        var services = AppServices()
        services.core = UsageCore(directory: folder.appendingPathComponent("usage"), host: NoLogins())
        services.defaults = defaults("AgentUsage-captures")
        services.defaults.set(true, forKey: "AgentUsage.welcomed")
        services.providers = { _ in UsageService.allCases.map(Provider.init) }
        services.notifications = NoNotifications()
        services.claudeUsage = { nil }
        services.serviceIssues = {
            isForReadme
                ? [:]
                : [
                    .claude: ServiceIssue(
                        summary: say("Claude Code 응답이 느림", "Slow responses in Claude Code"),
                        stage: say("조사 중", "Investigating"), page: URL(string: "https://status.claude.com")!)
                ]
        }
        return services
    }

    static func defaults(_ name: String) -> UserDefaults {
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// 찾은 계정마다 방금 읽은 것처럼 값을 적는다.
    static func fill(_ app: AppController) async {
        let now = Date.now.timeIntervalSince1970
        func limit(_ title: String, _ used: Double, hoursLeft: Double, isShort: Bool, isBase: Bool = true) -> [String:
            Any]
        {
            [
                "id": title, "title": title, "short_title": title, "is_base": isBase,
                "period_seconds": isShort ? 18_000 : 604_800, "used_percent": used,
                "resets_at": now + hoursLeft * 3_600, "is_identifiable": true,
            ]
        }
        func read(_ limits: [[String: Any]], _ more: [String: Any] = [:]) -> [String: Any] {
            ["reading": ["limits": limits, "fetched_at": now].merging(more) { $1 }, "attempted_at": now]
        }
        let credits: [String: Any] = [
            "count": 3, "expires_at": now + 9 * 86_400, "observed_at": now,
            "kinds": [
                ["scope": "all", "count": 2, "expires_at": now + 9 * 86_400],
                ["scope": "five_hour", "count": 1, "expires_at": now + 20 * 86_400],
            ],
        ]
        let records: [UsageService: [[String: Any]]] = [
            .claude: [
                read(
                    [
                        limit(say("5시간", "5-hour"), 32, hoursLeft: 2.3, isShort: true),
                        limit(say("주간", "Weekly"), 58, hoursLeft: 105, isShort: false),
                        limit("Fable", 12, hoursLeft: 105, isShort: false, isBase: false),
                    ], ["reset_credits": credits]),
                read([
                    limit(say("5시간", "5-hour"), isForReadme ? 65 : 81, hoursLeft: 0.7, isShort: true),
                    limit(say("주간", "Weekly"), isForReadme ? 27 : 94, hoursLeft: 60, isShort: false),
                ]),
                ["attempted_at": now, "failures": 2, "problem": "login_expired"],
            ],
            .codex: [
                read(
                    [
                        limit(say("5시간", "5-hour"), 16, hoursLeft: 3.9, isShort: true),
                        limit(say("주간", "Weekly"), isForReadme ? 45 : 100, hoursLeft: 30, isShort: false),
                    ],
                    ["credits": ["has_credits": true, "is_unlimited": false, "balance": 1_234.5]])
            ],
            .antigravity: [
                read([
                    limit(say("Gemini 5시간", "Gemini 5-hour"), 2, hoursLeft: 1.2, isShort: true),
                    limit(say("Gemini 주간", "Gemini weekly"), 26, hoursLeft: 80, isShort: false),
                ])
            ],
        ]
        if isForReadme {
            for (entry, name) in zip(
                app.accounts.entries.filter({ $0.account.service == .claude }),
                [say("개인", "Personal"), say("회사", "Work")])
            {
                app.accounts.rename(entry, to: name)
            }
            if ScreenCaptures.purpose == .readmeClaude { [.codex, .antigravity].forEach(app.accounts.hide) }
        }
        var written: [String: Any] = [:]
        for service in UsageService.allCases {
            let found = app.accounts.entries.filter { $0.account.service == service }
            for (entry, record) in zip(found, records[service] ?? []) { written[entry.id] = record }
        }
        try? JSONSerialization.data(withJSONObject: ["records": written])
            .write(to: app.services.core.directoryURL.appendingPathComponent("ledger.json"), options: .atomic)
        await app.monitor.reload()
    }

    private final class Provider: AccountProvider {
        let service: UsageService
        init(_ service: UsageService) { self.service = service }

        func find(_ preferences: AccountPreferences) async -> [CoreFound] {
            logins.enumerated().filter { $0.element.0 == service }.map { index, login in
                CoreFound(
                    login: .init(kind: isFirst(index) ? .default : .folder, reference: "/sample/\(index)"),
                    owner: service == .antigravity
                        ? .init()
                        : .init(
                            accountId: "\(index)", organizationId: "\(index)", email: login.email,
                            organizationName: login.organization))
            }
        }

        private func isFirst(_ index: Int) -> Bool { logins.firstIndex { $0.0 == service } == index }
    }

    private struct NoNotifications: NotificationDelivering {
        func requestPermission() async {}
        func isPermissionDenied() async -> Bool { false }
        func deliver(title: String, body: String) {}
        func openSystemSettings() {}
    }

    /// 이 Mac의 로그인을 읽지 않고 서버에도 묻지 않는다.
    private nonisolated struct NoLogins: UsageCoreHosting {
        func accounts() async -> [CoreAccount] { [] }
        func http(_ request: CoreHTTPRequest) async -> CoreHTTPResponse? { nil }
        func claudeToken(_ login: CoreLogin, mayPrompt: Bool) async throws(CoreProblem) -> CoreAccessToken {
            throw .unavailable
        }
        func refreshClaudeLogin(_ login: CoreLogin) async throws(CoreProblem) { throw .unavailable }
        func claudeSession(_ login: CoreLogin) async throws(CoreProblem) -> String { throw .unavailable }
        func claudeVersion() async -> String? { nil }
        func codexCommand() async throws(CoreProblem) -> CoreProgram { throw .unavailable }
        func signInProgram(_ service: UsageService) async throws(CoreProblem) -> CoreProgram { throw .unavailable }
        func openApp() async {}
        func antigravityInstallation() async throws(CoreProblem) -> String { throw .unavailable }
        func runAntigravity(_ arguments: [String], timeout: TimeInterval, stopsAt: String?) async throws(CoreProblem)
            -> String
        {
            throw .unavailable
        }
        func switchRecord() async throws(CoreProblem) -> String? { nil }
        func saveSwitchRecord(_ text: String?) async throws(CoreProblem) {}
        func claudePlace(_ login: CoreLogin) async throws(CoreProblem) -> CoreClaudePlace { throw .unavailable }
        func readSecret(service: String, account: String) async throws(CoreProblem) -> String? { nil }
        func writeSecret(_ value: String, service: String, account: String) async throws(CoreProblem) {
            throw .unavailable
        }
        func codexPrograms() async -> CoreRunningPrograms { .init() }
        func endCodexPrograms(_ ids: [String]) async -> Bool { false }
        func stopCommands() async {}
    }
}
#endif
