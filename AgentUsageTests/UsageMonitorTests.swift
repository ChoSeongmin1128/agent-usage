import XCTest
@testable import AgentUsage

@MainActor
final class UsageMonitorTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("UsageMonitor-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func account(_ name: String) -> CoreAccount {
        CoreAccount(
            id: "claude:\(name)", service: .claude, name: name,
            owner: CoreOwner(accountId: "user", organizationId: "org"),
            logins: [CoreLogin(kind: .default, reference: "/\(name)")])
    }

    private func core(_ host: FakeHost = FakeHost()) -> UsageCore { UsageCore(directory: directory, host: host) }

    private func wait(_ what: String, _ isDone: () -> Bool) async throws {
        for _ in 0..<300 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone(), what)
    }

    func testShownAccountsAreReadWithoutBeingAsked() async throws {
        let monitor = UsageMonitor(core: core())
        var read: [String] = []
        monitor.onReading = { account, _ in read.append(account.name) }
        monitor.show([account("a")])
        try await wait("처음 보는 계정은 바로 조회") { read == ["a"] }
        try await wait("다음 조회 시각이 정해짐") { (monitor.nextChecks["claude:a"]?.at ?? .distantPast) > Date() + 60 }
        let row = monitor.rows(AppPreferences())[0]
        XCTAssertEqual(row.fiveHour?.percent, "76%")
        XCTAssertNil(row.note)
        monitor.stop()
    }

    func testAReadingFromTheCommandLineAppears() async throws {
        let monitor = UsageMonitor(core: core())
        let account = account("a")
        monitor.show([account])
        try await wait("첫 조회") { monitor.rows(AppPreferences())[0].fiveHour?.percent == "76%" }
        monitor.start()
        let other = CoreAccount(id: "claude:b", service: .claude, name: "b", owner: account.owner, logins: account.logins)
        _ = await core(FakeHost(usedPercent: 60)).ask(other, .refresh)
        try await wait("다른 프로세스가 쓴 기록") { monitor.contents.records["claude:b"]?.reading != nil }
        monitor.stop()
    }

    /// 앱보다 자주 부르는 스크립트가 있으면 앱은 직접 읽을 일이 없다.
    func testAReadingFromTheCommandLineIsAnnouncedOnce() async throws {
        let monitor = UsageMonitor(core: core())
        var read: [Double?] = []
        monitor.onReading = { _, reading in read.append(reading.limits.first?.usedPercent) }
        monitor.start()
        monitor.show([account("a")])
        try await wait("첫 조회") { read == [24] }
        try await Task.sleep(for: .seconds(1))
        let ledger = directory.appendingPathComponent("ledger.json")
        let text = try String(contentsOf: ledger, encoding: .utf8)
            .replacing(#/"(attempted_at|fetched_at)":(\d+)/#) { "\"\($0.1)\":\(Int($0.2)! - 60)" }
        try Data(text.utf8).write(to: ledger, options: .atomic)
        _ = await core(FakeHost(usedPercent: 60)).ask(account("a"), .refresh)
        try await wait("명령줄이 읽은 값") { read == [24, 60] }
        await monitor.reload()
        XCTAssertEqual(read, [24, 60])
        monitor.stop()
    }

    func testAStrongerRequestIsNotLostBehindALighterOne() async throws {
        let monitor = UsageMonitor(core: core(FakeHost(delay: 0.2, asksPermission: true)))
        let account = account("a")
        async let first: Void = monitor.refresh([account], access: .open)
        try await wait("가벼운 조회 시작") { !monitor.checking.isEmpty }
        await monitor.refresh([account], access: .permit)
        await first
        XCTAssertEqual(monitor.contents.records["claude:a"]?.reading?.limits.first?.usedPercent, 24)
        monitor.stop()
    }

    func testTheMenuBarAccountIsTheChosenOneOrTheFirst() async throws {
        let monitor = UsageMonitor(core: core())
        monitor.show([account("a"), account("b")])
        let shown = { monitor.rows(AppPreferences()).map(\.isInMenuBar) }
        XCTAssertEqual(shown(), [true, false])
        monitor.selectForMenuBar(account("b"))
        XCTAssertEqual(shown(), [false, true])
        try await wait("명령줄과 함께 쓰는 기록에 남음") {
            let data = try? Data(contentsOf: directory.appendingPathComponent("ledger.json"))
            return data.map { String(decoding: $0, as: UTF8.self).contains("claude:b") } ?? false
        }
        monitor.show([account("a")])
        XCTAssertEqual(shown(), [true])
        monitor.stop()
    }
}

/// 무엇을 알릴지는 `core/src/alerts.rs`의 시험이 본다. 여기서는 기억을 맡아 두는 것과 글을 본다.
@MainActor
final class UsageAlertsTests: XCTestCase {
    private let account = CoreAccount(id: "claude:folder:a_B", service: .claude, name: "a", logins: [])

    private func reading(_ used: Double, resetsAt: Date) -> CoreReading {
        let limit = CoreLimit(
            id: "seven_day_Opus", title: "주간", shortTitle: "주간", isBase: true, periodSeconds: nil, usedPercent: used,
            resetsAt: resetsAt, isIdentifiable: true)
        return CoreReading(
            limits: [limit], plan: nil, resetCredits: nil, extraUsage: nil, credits: nil, restriction: nil,
            fetchedAt: Date())
    }

    func testTheMemoryOutlivesTheApp() throws {
        let suite = "UsageAlertsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let deliverer = FakeNotifications()
        var preferences = AppPreferences()
        preferences.alertsOnReset = true
        func read(_ used: Double, resetsIn: TimeInterval) {
            // 읽을 때마다 새로 만들어 앱을 다시 켠 것과 같게 한다.
            UsageAlerts(deliverer: deliverer, defaults: defaults)
                .read(reading(used, resetsAt: Date() + resetsIn), of: account, preferences: preferences)
        }
        read(50, resetsIn: 1_000)
        read(85, resetsIn: 1_000)
        read(85, resetsIn: 1_000)
        XCTAssertEqual(deliverer.delivered.count, 1)
        XCTAssertTrue(deliverer.delivered[0].hasPrefix("Claude a: 주간 15% 남음"), deliverer.delivered[0])
        read(3, resetsIn: 600_000)
        XCTAssertEqual(deliverer.delivered.dropFirst(), ["Claude a: 주간 초기화됨"])
    }

    /// 규칙을 Rust로 옮기기 전의 앱이 적은 기억
    func testTheMemoryKeepsItsStoredShape() throws {
        let stored = #"{"limits":{"claude:a":{"five":{"usedPercent":85,"resetsAt":811692800,"alertedAt":20,"title":"5시간"}}}}"#
        let memory = try JSONDecoder().decode(UsageAlertMemory.self, from: Data(stored.utf8))
        XCTAssertEqual(
            memory.limits["claude:a"]?["five"],
            .init(usedPercent: 85, resetsAt: Date(timeIntervalSince1970: 1_790_000_000), alertedAt: 20, title: "5시간"))
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(memory)) as? NSDictionary
        XCTAssertEqual(written, try JSONSerialization.jsonObject(with: Data(stored.utf8)) as? NSDictionary)
    }
}
