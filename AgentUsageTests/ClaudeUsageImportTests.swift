import XCTest
@testable import AgentUsage

final class ClaudeUsageImportTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var home: URL!

    override func setUpWithError() throws {
        suite = "ClaudeUsageImportTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        home = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: home)
    }

    private func store(_ values: [String: Any], json: [String: Any] = [:]) throws {
        defaults.set(4, forKey: "ClaudeUsage.claudeAccountsMigrationVersion")
        for (key, value) in values { defaults.set(value, forKey: key) }
        for (key, value) in json { defaults.set(try JSONSerialization.data(withJSONObject: value), forKey: key) }
    }

    private func read() throws -> ClaudeUsageImport {
        try XCTUnwrap(ClaudeUsageImport.read(defaults: defaults, home: home))
    }

    func testNothingToImportWithoutClaudeUsage() {
        XCTAssertNil(ClaudeUsageImport.read(defaults: defaults, home: home))
    }

    func testDisplaySettingsMoveToTheNewChoices() throws {
        let fiveHour = "quota%2Dv1/claude/five%5Fhour/18000"
        let weekly = "quota%2Dv1/claude/seven%5Fday/604800"
        try store(
            [
                "usageDisplayMode": "used", "timeFormat": "remaining_clock", "menuBarStyle": "concentric_rings",
                "popoverCompact": true, "separateCompactConfig": true, "notificationsEnabled": true,
                "ClaudeUsage.resetCreditMenuBar": ["claude": "always", "codex": "off"], "codexAlertEnabled": true
            ],
            json: [
                "ClaudeUsage.menuBarQuotaSelection.v1": [
                    "providers": ["claude": ["gaugeIDs": [fiveHour, weekly], "percentageIDs": [String](), "resetIDs": [String]()]]
                ],
                "popoverItemsV2": ["claude": [["id": "currentSession", "visible": true]]],
                "compactPopoverItemsV2": [
                    "claude": [
                        ["id": "currentSession", "visible": true], ["id": "weeklyLimit", "visible": true],
                        ["id": "modelUsage", "visible": false], ["id": "overageUsage", "visible": true],
                    ]
                ],
                "notificationTargetsV1": [
                    "providers": ["claude": ["selectedIDs": [weekly, "quota%2Dv1/claude/m1/604800"]]]
                ],
                "antigravity.displaySettings": ["notifications": ["isEnabled": false]],
                "notificationRulesV2": [
                    "presets": [
                        ["threshold": 75, "isEnabled": true], ["threshold": 90, "isEnabled": true],
                        ["threshold": 95, "isEnabled": false],
                    ]
                ],
            ])

        let preferences = try read().preferences
        XCTAssertEqual(preferences.value, .used)
        XCTAssertEqual(preferences.resetTime, .remaining)
        XCTAssertEqual(preferences.menuBarShape, .ring)
        XCTAssertTrue(preferences.showsServiceIconsInMenuBar)
        XCTAssertEqual(preferences.menuBarLimits, .both)
        XCTAssertFalse(preferences.showsResetInMenuBar)
        XCTAssertTrue(preferences.showsResetCreditsInMenuBar)
        XCTAssertEqual(preferences.popoverPreset, .compact)
        XCTAssertEqual(preferences.popoverItems, [.fiveHour, .weekly])
        XCTAssertEqual(preferences.alertsAtRemaining, [20, 10], "사용 75%는 고를 수 있는 값 가운데 남음 20%가 가장 가깝다")
        XCTAssertFalse(preferences.showsOtherAccountsInMenuBar)
        XCTAssertEqual(preferences.alertServices, [.claude, .codex])
        XCTAssertEqual(preferences.alertItems, [.weekly, .models])
    }

    func testClassicMenuBarSettingsAndDisabledAlerts() throws {
        try store([
            "menuBarStyle": "none", "showClaudeIcon": false, "iconMetric": "weekly", "resetTimeDisplay": "weekly",
            "timeFormat": "12h",
            "notificationsEnabled": false,
        ])
        let preferences = try read().preferences
        XCTAssertEqual(preferences.menuBarShape, .number)
        XCTAssertFalse(preferences.showsServiceIconsInMenuBar)
        XCTAssertEqual(preferences.menuBarLimits, .weekly)
        XCTAssertTrue(preferences.showsResetInMenuBar)
        XCTAssertFalse(preferences.showsResetCreditsInMenuBar, "고르지 않았으면 꺼져 있던 것이다")
        XCTAssertEqual(preferences.resetTime, .hour12)
        XCTAssertEqual(preferences.popoverPreset, .regular)
        XCTAssertTrue(preferences.alertsAtRemaining.isEmpty)
    }

    func testAlertsNeverTurnedOnStayOff() throws {
        try store([:], json: ["notificationRulesV2": ["presets": [["threshold": 75, "isEnabled": true]]]])
        XCTAssertTrue(try read().preferences.alertsAtRemaining.isEmpty, "ClaudeUsage는 알림을 한 번도 켜지 않으면 값을 적지 않는다")
    }

    func testAccountsKeepNamesOrderFoldersAndWebLogins() throws {
        let made = home.appendingPathComponent("made", isDirectory: true)
        let codex = home.appendingPathComponent("Library/Application Support/ClaudeUsage/codex-accounts/one", isDirectory: true)
        let unfinished = codex.deletingLastPathComponent().appendingPathComponent("two", isDirectory: true)
        for folder in [made, codex, unfinished] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: codex.appendingPathComponent("auth.json"))
        try store(
            [:],
            json: [
                "ClaudeUsage.usageAccounts": [
                    "aliases": ["claude:a|team": "회사"], "hidden": ["codex:b|w"], "archived": ["claude:c|o"],
                    "services": ["claude": ["displayOrder": ["claude:a|team"], "directories": ["/work/.claude"]]],
                    "managedClaudeLogins": [made.path: ["accountID": "d"], "/gone": ["accountID": "e"]],
                    "knownIdentities": ["web-1": ["accountID": "a", "organizationID": "team", "email": "a@example.com"]],
                    "trackedClaudeOrganizations": ["web-1": ["team": [String: String](), "home": [String: String]()]],
                ],
                "ClaudeUsage.claudeAccounts.v1": [
                    ["id": "claude-code-external", "kind": "claude_code_external"],
                    [
                        "id": "web-1", "kind": "web_session", "source": "chrome_profile",
                        "browserSource": ["family": "brave", "profileName": "Default"],
                    ],
                    ["id": "web-2", "kind": "web_session", "source": "embedded_web_login"],
                ],
            ])

        let imported = try read()
        XCTAssertEqual(imported.aliases, ["claude:a|team": "회사"])
        XCTAssertEqual(imported.hidden, ["codex:b|w", "claude:c|o"])
        XCTAssertEqual(imported.displayOrder[.claude], ["claude:a|team"])
        XCTAssertEqual(imported.directories[.claude], ["/work/.claude", made.path], "사라진 폴더는 가져오지 않는다")
        XCTAssertEqual(imported.directories[.codex]?.map { URL(fileURLWithPath: $0).lastPathComponent }, ["one"])
        XCTAssertTrue(imported.usesClaudeUsageFolders)
        XCTAssertEqual(
            imported.webLogins,
            [
                .init(
                    id: "web-1", origin: .browser(.brave),
                    owner: .init(accountId: "a", organizationId: "team", email: "a@example.com"),
                    organizations: ["team", "home"]),
                .init(id: "web-2", origin: .inApp, organizations: []),
            ])
    }

    @MainActor
    func testAdoptingKeepsFoldersAndNamesThatWereAlreadyHere() async throws {
        let store = AccountPreferenceStore(defaults: defaults)
        store.change {
            $0.aliases = ["claude:x|o": "그대로", "claude:a|team": "전"]
            $0[.claude].directories = ["/mine"]
            $0[.codex].displayOrder = ["codex:1"]
        }
        let manager = AccountManager(monitor: UsageMonitor(), preferences: store, providers: [])
        var imported = ClaudeUsageImport()
        imported.aliases = ["claude:a|team": "회사"]
        imported.hidden = ["codex:b|w"]
        imported.directories = [.claude: ["/mine", "/work"]]
        await manager.adopt(imported)

        let current = store.current
        XCTAssertEqual(current.aliases, ["claude:x|o": "그대로", "claude:a|team": "회사"])
        XCTAssertEqual(current.hidden, ["codex:b|w"])
        XCTAssertEqual(current[.claude].directories, ["/mine", "/work"])
        XCTAssertEqual(current[.codex].displayOrder, ["codex:1"])
    }
}
