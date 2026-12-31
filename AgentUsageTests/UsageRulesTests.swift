import XCTest
@testable import AgentUsage

/// 규칙은 `core/src`의 시험이 본다. 여기서는 Rust와 주고받는 값이 그대로 오가는지 본다.
final class UsageRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testResetCreditKindsCrossTheBorder() throws {
        let account = CoreAccount(id: "a", service: .claude, name: "a", logins: [])
        let soon = now + 100_000
        let credits = CoreReading.ResetCredits(
            count: 3, expiresAt: soon, observedAt: now,
            kinds: [
                .init(scope: "all", count: 2, expiresAt: soon), .init(scope: "five_hour", count: 1, expiresAt: nil),
            ])
        let reading = CoreReading(
            limits: [], plan: nil, resetCredits: credits, extraUsage: nil, credits: nil, restriction: nil,
            fetchedAt: now)
        var preferences = AppPreferences()
        preferences.resetTime = .remaining
        func row() throws -> AccountRow {
            let situation = CoreScreen.Situation(accounts: [account], records: ["a": CoreRecord(reading: reading)])
            return try XCTUnwrap(
                UsageRules.rows(.init(situation: situation, style: .init(preferences), now: now)).first)
        }
        XCTAssertEqual(try row().extras.map(\.detail), ["전체 한도, 1d 3h 뒤 만료", "5시간만"])
        XCTAssertEqual(Set(try row().extras.map(\.id)).count, 2, "제목이 같아도 두 줄로 그린다")
        XCTAssertEqual(try row().bar.credits, .init(text: "↺3", expiresSoon: true))
        preferences.showsResetCreditsInMenuBar = false
        XCTAssertNil(try row().bar.credits)
    }

    func testAlertChoicesCrossTheBorder() throws {
        let limit = CoreLimit(
            id: "week", title: "주간", shortTitle: "주간", isBase: true, periodSeconds: 604_800, usedPercent: 85,
            resetsAt: nil,
            isIdentifiable: true)
        let reading = CoreReading(
            limits: [limit], plan: nil, resetCredits: nil, extraUsage: nil, credits: nil, restriction: nil,
            fetchedAt: Date())
        var preferences = AppPreferences()
        func told() throws -> CoreAlerts {
            let memory = ["week": UsageAlertMemory.Limit(usedPercent: 50)]
            return try XCTUnwrap(UsageRules.alerts(for: reading, of: .claude, memory: memory, preferences: preferences))
        }
        XCTAssertEqual(try told().lines, ["주간 15% 남음"])
        XCTAssertEqual(try told().memory["week"]?.item, "weekly")
        preferences.value = .used
        XCTAssertEqual(try told().lines, ["주간 85% 사용"])
        preferences.alertItems = [.fiveHour, .models]
        XCTAssertEqual(try told().lines, [])
        preferences.alertItems = [.weekly]
        preferences.alertServices = [.codex]
        XCTAssertEqual(try told().lines, [])
    }

    func testAScreenCrossesTheBorder() throws {
        let account = CoreAccount(id: "claude:a_B|team", service: .claude, name: "a", logins: [])
        let limits = [("five_hour", "5시간", true, 18_000, 32.0), ("model_Fable", "Fable", false, 604_800, 10)].map {
            CoreLimit(
                id: $0.0, title: $0.1, shortTitle: $0.1, isBase: $0.2, periodSeconds: $0.3, usedPercent: $0.4,
                resetsAt: now + 3_600, isIdentifiable: true)
        }
        let reading = CoreReading(
            limits: limits, plan: nil, resetCredits: .init(count: 1, expiresAt: nil, observedAt: now),
            extraUsage: .init(isEnabled: true, used: 1_240, limit: 5_000, isDepleted: false, currency: "USD", decimalPlaces: 2),
            credits: .init(hasCredits: true, isUnlimited: false, balance: 100), restriction: nil, fetchedAt: now)
        var preferences = AppPreferences()
        preferences.resetTime = .remaining
        var screen = CoreScreen(
            situation: .init(accounts: [account], records: [account.id: CoreRecord(reading: reading)]),
            style: .init(preferences), now: now)
        let row = try XCTUnwrap(UsageRules.rows(screen).first)
        XCTAssertEqual(row.account, account)
        XCTAssertTrue(row.isInMenuBar)
        XCTAssertEqual(row.gauges.map(\.percent), ["68%", "90%"])
        XCTAssertEqual(row.fiveHour?.level, .plenty)
        XCTAssertEqual(row.fiveHour?.fill ?? 0, 0.68, accuracy: 0.001)
        XCTAssertEqual(row.fiveHour?.remaining, "1h 00m")
        XCTAssertEqual(row.extras.map(\.title), ["초기화권", "추가 사용", "크레딧"])
        XCTAssertEqual(row.extras.map(\.value), ["1개", "$12.40 / $50.00", "100 남음"])
        XCTAssertEqual(row.bar.spoken, "Claude a 5시간 68% 남음")

        preferences.popoverItems = [.fiveHour]
        preferences.menuBarLimits = .weekly
        screen.style = .init(preferences)
        screen.situation.nextChecks = [account.id: CoreNextCheck(at: now + 300, blockedUntil: now + 300)]
        let blocked = try XCTUnwrap(UsageRules.rows(screen).first)
        XCTAssertEqual(blocked.gauges.map(\.title), ["5시간"])
        XCTAssertEqual(blocked.extras.map(\.title), ["추가 사용", "크레딧"])
        XCTAssertEqual(blocked.note, "5m 뒤 다시 조회")
        screen.situation.checking = [account.id]
        XCTAssertEqual(UsageRules.rows(screen).first?.note, "조회 중")
    }

    func testAnOrderIsSavedForTheServiceItBelongsTo() {
        var preferences = AccountPreferences()
        preferences[.codex].directories = ["/a"]
        preferences[.codex].displayOrder = ["codex:gone", "codex:a"]
        preferences.accountSettings = UsageRules.arrange(
            ["codex:b", "codex:a"], of: .codex, in: preferences.accountSettings)
        XCTAssertEqual(preferences[.codex].displayOrder, ["codex:gone", "codex:b", "codex:a"])
        XCTAssertEqual(preferences[.codex].directories, ["/a"], "순서와 함께 저장하는 다른 값은 그대로")
    }

    func testUnknownPreferencesKeepTheOthers() throws {
        let stored = Data(#"{"menuBarShape":"hexagon","menuBarLimits":"both","value":"used"}"#.utf8)
        let preferences = try JSONDecoder().decode(AppPreferences.self, from: stored)
        XCTAssertEqual(preferences.menuBarShape, .battery)
        XCTAssertEqual(preferences.menuBarLimits, .both)
        XCTAssertEqual(preferences.value, .used)
        XCTAssertFalse(preferences.showsOtherAccountsInMenuBar)
        XCTAssertTrue(preferences.showsServiceIconsInMenuBar, "앞 판에 없던 항목")
    }
}
