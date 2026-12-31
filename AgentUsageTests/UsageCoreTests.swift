import XCTest
@testable import AgentUsage

/// Rust 조회 코드와 앱이 값을 주고받는지 본다. 조회 규칙은 `core/tests`가 확인한다.
final class UsageCoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("UsageCore-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let owner = CoreOwner(accountId: "user", organizationId: "org", email: "a@example.com")
    private var account: CoreAccount {
        CoreAccount(
            id: "claude:user|org", service: .claude, name: "회사 팀", owner: owner,
            logins: [CoreLogin(kind: .default, reference: "/claude")])
    }

    func testReadingCrossesTheBorderAndStaysInTheSharedRecord() async throws {
        let core = UsageCore(directory: directory, host: FakeHost())
        let reply = await core.ask(account, .refresh)
        let answer = try XCTUnwrap(reply)
        XCTAssertEqual(answer.outcome, CoreOutcome(kind: .fetched))
        XCTAssertEqual(answer.account.owner.email, "a@example.com")
        let reading = try XCTUnwrap(answer.record.reading)
        XCTAssertEqual(reading.limits.map(\.title), ["5시간", "주간"])
        XCTAssertEqual(reading.limits[0].usedPercent, 24)
        XCTAssertEqual(reading.limits[0].resetsAt, Date(timeIntervalSince1970: 4_000_000_000))
        XCTAssertEqual(reading.plan, "claude_max")
        XCTAssertEqual(reading.fetchedAt.timeIntervalSinceNow, 0, accuracy: 30)

        let contents = await UsageCore(directory: directory, host: FakeHost()).contents()
        XCTAssertEqual(contents.records[account.id], answer.record)
    }

    func testProblemsKeepTheirKind() async throws {
        let core = UsageCore(directory: directory, host: FakeHost(tokenProblem: .needsPermission))
        let answer = await core.ask(account, .refresh)
        XCTAssertEqual(answer?.outcome, CoreOutcome(kind: .failed, problem: .needsPermission))
        XCTAssertEqual(answer?.record.failures, 1)
    }

    func testMenuBarAccountIsShared() async {
        let core = UsageCore(directory: directory, host: FakeHost())
        let isSaved = await core.selectMenuBarAccount(account.id, account.service)
        XCTAssertTrue(isSaved)
        let contents = await core.contents()
        XCTAssertEqual(contents.menuBar, ["claude": account.id])
    }

    func testNextCheckFollowsHowTheAppIsUsed() async throws {
        let core = UsageCore(directory: directory, host: FakeHost())
        func wait(_ attention: CoreAttention) async throws -> TimeInterval {
            let checks = await core.nextChecks([account], attention).checks
            return try XCTUnwrap(checks[account.id]).at.timeIntervalSinceNow
        }
        let first = try await wait(CoreAttention())
        XCTAssertEqual(first, 0, accuracy: 5)
        _ = await core.ask(account, .refresh)
        let waits = [
            try await wait(CoreAttention()), try await wait(CoreAttention(popoverOpenedAt: Date() - 10_800)),
            try await wait(CoreAttention(activeAt: ["claude": Date()])),
        ]
        // Claude Code 로그인은 자동으로 5분보다 자주 묻지 않는다.
        for (wait, expected) in zip(waits, [1_800.0, 900, 300]) { XCTAssertEqual(wait, expected, accuracy: 30) }
    }

    /// 기록에 적지 못한 조회도 쉬었다 다시 묻는다. 식별자의 대문자가 바뀌면 다른 계정이 된다.
    func testTheTimeThisAppAskedCrossesTheBorder() async throws {
        let core = UsageCore(directory: directory, host: FakeHost())
        let account = CoreAccount(id: "antigravity:defaultLogin:a_b", service: .antigravity, name: "AGY", logins: [])
        let checks = await core.nextChecks([account], CoreAttention(askedAt: [account.id: Date()]))
        XCTAssertEqual(checks.wakeAt, checks.checks[account.id]?.at)
        let busy = await core.nextChecks([account], CoreAttention(busy: [account.id]))
        XCTAssertNil(busy.wakeAt, "묻고 있는 계정 때문에 깨어나지 않음")
        XCTAssertEqual(try XCTUnwrap(checks.checks[account.id]).at.timeIntervalSinceNow, 120, accuracy: 30)
    }

    /// 바꾸는 순서와 되돌리기는 `core/tests/switching.rs`가 확인한다.
    func testSwitchingTheDefaultLoginCrossesTheBorder() async throws {
        let core = UsageCore(directory: directory, host: FakeHost())
        let plan = await core.planSwitch(.codex, to: "새 계정")
        XCTAssertEqual(plan?.programs, ["app"])
        XCTAssertEqual(plan?.message.hasSuffix("실행 중인 프로그램(ChatGPT 앱)은 종료합니다."), true)
        let found = CoreFound(login: CoreLogin(kind: .default, reference: directory.path), owner: owner)
        let exchange = CoreExchange(service: .codex, current: found, chosen: found)
        let problem = await core.switchDefault(exchange, ending: [])
        XCTAssertEqual(problem, "터미널 로그인을 바꾸지 못했습니다. 로그인은 그대로입니다.")
        let left = await core.recoverSwitch()
        XCTAssertEqual(left, CoreRecovery(kind: .settled))
        let isDiscarded = await core.discardSwitch()
        XCTAssertTrue(isDiscarded)
    }

    func testTerminalCodexExcludesProcessesInsideTheChatGPTApp() {
        let processes: [RunningCodex.Process] = [
            .init(
                pid: 10, parent: 1,
                path: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"),
            .init(pid: 11, parent: 1, path: "/opt/homebrew/bin/codex"),
            .init(pid: 12, parent: 1, path: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            .init(pid: 13, parent: 1, path: "/usr/bin/codexbar"),
            .init(pid: 14, parent: 500, path: "/opt/homebrew/bin/codex"),
        ]
        XCTAssertEqual(
            RunningCodex.terminalProcesses(
                processes, appPIDs: [12], appBundlePaths: ["/Applications/ChatGPT.app"], ownPID: 500
            ).map(\.pid),
            [11], "이 앱이 조회용으로 띄운 app-server는 세지 않습니다")
    }

    func testOnlyTheApprovedCodexIsEnded() {
        let approved = RunningCodex.Process(pid: 11, parent: 1, startedAt: 5, path: "/opt/homebrew/bin/codex")
        let reused = RunningCodex.Process(pid: 11, parent: 1, startedAt: 9, path: "/opt/homebrew/bin/codex")
        let running = RunningCodex(applications: [12], processes: [reused])
        XCTAssertTrue(running.only([approved.id]).isEmpty, "번호가 같아도 나중에 켠 것은 다른 프로그램이다")
        XCTAssertEqual(running.only(running.ids), running)
        XCTAssertEqual(running.only([CodexCLI.chatGPTBundleIdentifier]).processes, [])
    }

    func testOnlyTheFlagStartsTheCommandLine() {
        XCTAssertNil(CommandLineMode.arguments(from: ["/app"]))
        XCTAssertNil(CommandLineMode.arguments(from: ["/app", "-NSDocumentRevisionsDebugMode", "YES"]))
        XCTAssertEqual(CommandLineMode.arguments(from: ["/app", "--command-line"]), [])
        XCTAssertEqual(CommandLineMode.arguments(from: ["/app", "--command-line", "refresh", "--json"]), ["refresh", "--json"])
    }
}

/// 시험은 이 Mac의 로그인을 바꾸지 않는다.
extension UsageCoreHosting {
    nonisolated func switchRecord() async throws(CoreProblem) -> String? { nil }
    nonisolated func saveSwitchRecord(_ text: String?) async throws(CoreProblem) {}
    nonisolated func claudePlace(_ login: CoreLogin) async throws(CoreProblem) -> CoreClaudePlace { throw .unavailable }
    nonisolated func readSecret(service: String, account: String) async throws(CoreProblem) -> String? { throw .unavailable }
    nonisolated func writeSecret(_ value: String, service: String, account: String) async throws(CoreProblem) { throw .unavailable }
    nonisolated func codexPrograms() async -> CoreRunningPrograms { .init() }
    nonisolated func endCodexPrograms(_ ids: [String]) async -> Bool { false }
}

nonisolated struct FakeHost: UsageCoreHosting {
    var tokenProblem: CoreProblem?
    var usedPercent = 24
    var delay: TimeInterval = 0
    /// 확인 창을 띄워야만 토큰을 읽을 수 있음
    var asksPermission = false

    func accounts() async -> [CoreAccount] { [] }

    func http(_ request: CoreHTTPRequest) async -> CoreHTTPResponse? {
        guard request.headers.contains(["Authorization", "Bearer token"]) else { return nil }
        let body =
            request.url.path.hasSuffix("profile")
            ? """
            {"account":{"uuid":"user","email":"a@example.com"},
             "organization":{"uuid":"org","organization_type":"claude_max"}}
            """
            : """
            {"five_hour":{"utilization":\(usedPercent),"resets_at":4000000000},"seven_day":{"utilization":50},
             "cedar_ember":{"eligible":true,"grants":[{"id":"a","resets_left":1}]}}
            """
        return CoreHTTPResponse(status: 200, body: body)
    }

    func claudeToken(_ login: CoreLogin, mayPrompt: Bool) async throws(CoreProblem) -> CoreAccessToken {
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        if let tokenProblem { throw tokenProblem }
        if asksPermission, !mayPrompt { throw .needsPermission }
        return CoreAccessToken(value: "token", isExpired: false, revision: "1")
    }

    func refreshClaudeLogin(_ login: CoreLogin) async throws(CoreProblem) { throw .unavailable }
    func claudeSession(_ login: CoreLogin) async throws(CoreProblem) -> String { throw .unavailable }
    func claudeVersion() async -> String? { nil }
    func codexCommand() async throws(CoreProblem) -> CoreProgram { throw .unavailable }
    func signInProgram(_ service: UsageService) async throws(CoreProblem) -> CoreProgram { throw .unavailable }
    func openApp() async {}
    func antigravityInstallation() async throws(CoreProblem) -> String { throw .executableNotFound }
    func codexPrograms() async -> CoreRunningPrograms { .init(names: ["ChatGPT 앱"], ids: ["app"]) }
    func stopCommands() async {}
    func runAntigravity(_ arguments: [String], timeout: TimeInterval, stopsAt: String?) async throws(CoreProblem) -> String {
        throw .unavailable
    }
}
