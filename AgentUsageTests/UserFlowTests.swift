import AppKit
import XCTest
@testable import AgentUsage

/// 사용자가 하는 일을 처음부터 끝까지 따라간다. 앱 전체를 실제 화면으로 돌리고 단추를 눌러 결과를 본다.
@MainActor
final class UserFlowTests: XCTestCase {
    private var user: AppUnderTest!

    override func setUp() async throws { user = AppUnderTest() }
    override func tearDown() async throws {
        await user.cleanUp()
        user = nil
    }

    private func launchWithTwoAccounts() async {
        user.addClaude("a", used: 20)
        user.addClaude("b", used: 60)
        await user.launch()
    }

    // MARK: - 처음 켜기

    func testTheFirstLaunchShowsThePopoverOnce() async {
        user.isNew = true
        await launchWithTwoAccounts()
        await user.settle("저절로 열림") { user.popover.isOpen && user.shows("모양과 알림 고르기") }
        // 첫 조회가 끝나는 것과 화면에 그려지는 것은 때가 다르다.
        await user.settle("첫 값") { user.shows("80%") }
        XCTAssertEqual(user.notifications.permissionRequests, 0, "앱을 보기 전에는 묻지 않음")
        await user.press("Mac에 로그인하면 자동 시작")
        XCTAssertEqual(user.loginItem.status, .enabled)
        await user.clickOutside()
        await user.settle("닫은 뒤에 알림을 물음") { user.notifications.permissionRequests == 1 }

        await user.relaunch()
        await user.turn()
        XCTAssertFalse(user.popover.isOpen, "다시 켜면 열지 않음")
        await user.clickItem()
        XCTAssertFalse(user.shows("모양과 알림 고르기"))
    }

    func testTheFirstLaunchLeadsToTheShapeAndAlerts() async {
        user.isNew = true
        await launchWithTwoAccounts()
        await user.settle("저절로 열림") { user.shows("모양과 알림 고르기") }
        await user.press("모양과 알림 고르기")
        XCTAssertTrue(user.isSettingsOpen)
        XCTAssertTrue(user.shows("초기화되면 알림"))
        XCTAssertFalse(user.popover.isOpen)
    }

    /// 물음을 닫는 클릭으로 팝오버가 닫히면 처음 화면을 보지 못한다.
    func testThePopoverWaitsUntilTheImportIsAnswered() async {
        user.isNew = true
        user.addClaude("a", used: 20)
        user.claudeUsage = ClaudeUsageImport()
        var wasOpen = false
        user.windows.onAsk = { [user] in wasOpen = wasOpen || user!.popover.isOpen }
        user.windows.answers = [true]
        await user.launch()
        await user.settle("마친 뒤에 열림") { user.windows.asked.count == 2 && user.popover.isOpen }
        XCTAssertFalse(wasOpen)
    }

    func testAServiceWithoutALoginIsConnectedOrHidden() async throws {
        try user.installCLI()
        await user.launch()
        await user.settle("계정이 없으면 열림") { user.popover.isOpen && user.shows("쓰는 서비스에 로그인") }
        await user.press("Claude 로그인")
        await user.settle("계정 화면에서 로그인") { user.isSettingsOpen && user.shows("브라우저 열기") }
        XCTAssertFalse(user.popover.isOpen, "로그인 화면을 가리지 않음")
        await user.press("Claude 계정 취소")
        XCTAssertTrue(user.shows("로그인 안 됨"))

        await user.clickItem()
        await user.press("Claude 숨기기")
        await user.press("Antigravity 숨기기")
        await user.settle("숨김") { user.shows("보이는 계정 없음") && !user.shows("Claude 숨기기") }
        await user.press("계정 화면 열기")
        XCTAssertFalse(user.popover.isOpen)
        await user.press("Claude 로그인")
        await user.settle("숨긴 서비스도 설정에서 다시 연결함") { user.shows("브라우저 열기") }
    }

    // MARK: - 로그인

    func testALoginRunsInsideTheTableAndBecomesAnAccount() async throws {
        try user.installCLI()
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.settle("설정이 열림") { user.shows("b@example.com") }
        user.claude.onSignedIn = { [user] in
            user!.addClaude("c", used: 10)
            return nil
        }
        await user.press("Claude 계정 추가")
        await user.settle("링크를 받음") { user.shows("브라우저 열기") }
        XCTAssertTrue(user.app.actions.isLoggingIn)
        XCTAssertEqual(user.links, [], "사용자가 누르기 전에는 브라우저를 열지 않음")
        await user.press("로그인 링크 복사")
        XCTAssertEqual(user.copied, ["https://claude.com/cai/oauth/authorize?a=b"])
        await user.press("다시 열기")
        XCTAssertEqual(user.links.map(\.host), ["claude.com"])

        try user.finishLogin()
        await user.settle("그 자리가 계정이 됨") { user.shows("c@example.com") && user.shows("방금 로그인함") }
        XCTAssertFalse(user.shows("다시 열기"))
        XCTAssertFalse(user.app.actions.isLoggingIn)
        await user.settle("값을 읽음") { user.bar.content.rows.last?.fiveHour?.percent == "90%" }
        XCTAssertEqual(user.windows.asked, [], "확인을 따로 묻지 않음")
    }

    func testAFailedLoginSaysWhyAndCanBeTriedAgain() async throws {
        try user.installCLI()
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.press("Claude 계정 추가")
        await user.settle("링크를 받음") { user.shows("브라우저 열기") }
        try user.finishLogin(false)
        await user.settle("거절함") { user.shows("로그인을 마치지 못했습니다.") }
        XCTAssertFalse(user.app.actions.isLoggingIn)

        user.claude.onSignedIn = { "이미 있는 계정입니다: a@example.com" }
        await user.press("다시 시도")
        await user.settle("링크를 다시 받음") { user.shows("브라우저 열기") }
        try user.finishLogin()
        await user.settle("쓸 수 없는 까닭") { user.shows("이미 있는 계정입니다: a@example.com") }
        await user.press("Claude 계정 취소")
        XCTAssertFalse(user.shows("이미 있는 계정입니다"))
        XCTAssertEqual(user.app.accounts.entries.count, 2)
    }

    func testAnotherWayIsChosenInsideTheTable() async throws {
        try user.installCLI()
        user.claude.ways = [.cli, .web(.inApp), .folder(variable: "CLAUDE_CONFIG_DIR")]
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.press("Claude 계정 추가")
        await user.settle("링크를 받음") { user.shows("다른 방법") }
        await user.press("다른 방법")
        await user.settle("방법을 고름") { user.shows("폴더에서 추가") && !user.shows("브라우저 열기") }
        XCTAssertFalse(user.app.actions.isLoggingIn, "하던 로그인은 그만둠")
        await user.press("브라우저로 로그인")
        await user.settle("처음 방법으로 돌아옴") { user.shows("브라우저 열기") }

        // CLI가 없으면 방법부터 고른다.
        await user.press("Claude 계정 취소")
        user.claude.ways = [.web(.inApp), .web(.sessionKey)]
        await user.press("Claude 계정 추가")
        XCTAssertTrue(user.shows("로그인할 방법을 고르세요."))
        XCTAssertTrue(user.shows("세션 키 입력"))
    }

    func testALoginOutlivesTheSettingsWindowAndEndsWithTheApp() async throws {
        try user.installCLI()
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.press("Claude 계정 추가")
        await user.settle("링크를 받음") { user.shows("브라우저 열기") }
        user.app.settings.window.close()
        await user.turn()
        XCTAssertTrue(user.app.actions.isLoggingIn, "창을 닫아도 이어짐")
        let started = ContinuousClock.now
        await user.quit()
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5), "로그인 명령을 끝내고 앱을 끝냄")
    }

    func testASignedOutAccountIsConnectedFromThePopover() async throws {
        try user.installCLI()
        user.addAntigravity()
        user.server.isSignedOutOfAntigravity = true
        await launchWithTwoAccounts()
        XCTAssertEqual(user.bar.accounts, ["a@example.com"], "보일 값이 없는 계정은 메뉴바에 넣지 않음")
        await user.clickItem()
        XCTAssertTrue(user.shows("로그인 안 됨"))
        user.server.isSignedOutOfAntigravity = false
        await user.press("Antigravity 로그인")
        await user.settle("그 계정의 줄에서 로그인") { user.shows("이 계정으로 로그인하세요.") || user.shows("로그인 준비 중") }
        XCTAssertEqual(user.antigravity.signedIn.first??.id, "antigravity:defaultLogin:agy")
        user.app.actions.logins.cancel(.antigravity)
        await user.app.accounts.signedIn()
        await user.settle("팝오버를 열지 않아도 연결됨") { user.bar.accounts == ["a@example.com", "Antigravity"] }
        XCTAssertFalse(user.popover.isOpen)
    }

    /// 터미널에서 로그인하는 동안 앱을 다시 켰으면 끝난 것을 알지 못한다.
    func testALoginFinishedUnnoticedAppearsWhenThePopoverOpens() async throws {
        user.addAntigravity()
        user.server.isSignedOutOfAntigravity = true
        await launchWithTwoAccounts()
        user.server.isSignedOutOfAntigravity = false
        try await user.age(by: 60)
        await user.clickItem()
        await user.settle("연결됨") { user.bar.accounts == ["a@example.com", "Antigravity"] && !user.shows("로그인 안 됨") }
    }

    /// 설정의 안내대로 터미널에서 로그인하고 돌아오면 바로 나온다.
    func testALoginMadeInTheTerminalAppearsWhenTheUserComesBack() async {
        await user.launch()
        user.app.showSettings()
        await user.settle("설정이 열림") { user.isSettingsOpen }
        user.addClaude("a", used: 20)
        await user.returnToSettings()
        await user.settle("찾은 계정") { user.shows("a@example.com") && user.bar.accounts == ["a@example.com"] }
        await user.settle("첫 값") { user.bar.content.rows.first?.fiveHour?.percent == "80%" }
    }

    func testAccountsAppearWithoutAnyAction() async {
        await launchWithTwoAccounts()
        XCTAssertFalse(user.isSettingsOpen || user.popover.isOpen, "계정이 있으면 창을 띄우지 않음")
        await user.settle("메뉴바에 첫 계정") { user.bar.accounts == ["a@example.com"] }
        XCTAssertEqual(user.bar.content.rows.first?.fiveHour?.percent, "80%")
    }

    func testImportIsOfferedOnceAndStaysInSettings() async {
        user.addClaude("a", used: 20)
        var imported = ClaudeUsageImport()
        imported.preferences.popoverPreset = .table
        imported.aliases = ["claude:a|org": "회사"]
        user.claudeUsage = imported
        await user.launch()
        await user.settle("처음 한 번 물음") { user.windows.asked.count == 1 }
        XCTAssertEqual(user.app.preferences.current.popoverPreset, .compact, "거절하면 바뀌지 않음")

        await user.relaunch()
        await user.turn()
        XCTAssertEqual(user.windows.asked.count, 1, "다시 켜도 또 묻지 않음")

        user.windows.answers = [true]
        user.app.showSettings()
        await user.turn()
        await user.press("ClaudeUsage에서 가져오기")
        await user.settle("이름과 화면을 가져옴") {
            user.app.preferences.current.popoverPreset == .table && user.bar.accounts == ["회사"]
        }
        await user.settle("끝나면 단추가 사라짐") { !user.shows("ClaudeUsage에서 가져오기") }
    }

    func testAnImportWithoutInternetCanBeTriedAgain() async {
        user.addClaude("a", used: 20)
        var imported = ClaudeUsageImport()
        imported.webLogins = [.init(id: "web", origin: .inApp, organizations: [])]
        user.claudeUsage = imported
        user.importProblem = WebLoginRefusal(reason: "offline", message: "")
        user.windows.answers = [true]
        await user.launch()
        await user.settle("가져오지 못했다고 알림") { user.windows.asked.last?.message.contains("인터넷") == true }
        XCTAssertTrue(user.app.actions.canImport)

        user.importProblem = nil
        user.windows.answers = [true]
        user.app.showSettings()
        await user.turn()
        await user.press("ClaudeUsage에서 가져오기")
        await user.settle("다시 해서 끝냄") { !user.app.actions.canImport }
    }

    private func handOver() {
        var imported = ClaudeUsageImport()
        imported.preferences.popoverPreset = .table
        imported.webLogins = [.init(id: "web", origin: .inApp, organizations: [])]
        user.claudeUsage = imported
        user.handoff = ClaudeUsageHandoff(sessionKeys: ["web": "key"], opensAtLogin: true)
    }

    func testMovingFromClaudeUsageAsksNothing() async {
        user.isNew = true
        user.addClaude("a", used: 20)
        handOver()
        await user.launch()
        await user.settle("가져온 뒤 열림") { user.handoff == nil && user.popover.isOpen }
        XCTAssertEqual(user.windows.asked, [])
        XCTAssertEqual(user.app.preferences.current.popoverPreset, .table)
        XCTAssertEqual(user.importedKeys, ["web": "key"])
        XCTAssertEqual(user.loginItem.status, .enabled)
        XCTAssertFalse(user.app.actions.canImport)
    }

    func testMovingFromClaudeUsageWhileTheAppIsOpen() async {
        user.addClaude("a", used: 20)
        await user.launch()
        handOver()
        DistributedNotificationCenter.default().postNotificationName(
            ClaudeUsageHandoff.requested, object: nil, userInfo: nil, deliverImmediately: true)
        await user.settle("부르면 가져와 열림") { user.handoff == nil && user.popover.isOpen }
        XCTAssertEqual(user.windows.asked, [])
    }

    func testAFailedMoveSaysWhichLoginsAreMissing() async {
        user.addClaude("a", used: 20)
        handOver()
        user.importProblem = WebLoginRefusal(reason: "expired", message: "")
        await user.launch()
        await user.settle("못 가져온 로그인을 알림") { user.windows.asked.last?.message.contains("웹 로그인 1개") == true }
        XCTAssertNil(user.handoff, "나머지는 옮겼으므로 ClaudeUsage는 끝남")
    }

    func testAKeyClaudeUsageCouldNotReadIsNotAskedFor() async {
        user.addClaude("a", used: 20)
        handOver()
        user.handoff?.sessionKeys = [:]
        await user.launch()
        await user.settle("못 가져온 로그인을 알림") { user.windows.asked.last?.message.contains("웹 로그인 1개") == true }
        XCTAssertEqual(user.importedKeys, [:])
    }

    // MARK: - 팝오버 여닫기

    func testClickingTheItemOpensAndClosesEveryTime() async {
        await launchWithTwoAccounts()
        for round in 1...5 {
            await user.clickItem()
            XCTAssertTrue(user.popover.isOpen, "\(round)번째 열기")
            await user.clickItem()
            XCTAssertFalse(user.popover.isOpen, "\(round)번째 닫기")
        }
    }

    func testThePopoverClosesWhenTheUserLeaves() async {
        await launchWithTwoAccounts()
        await user.clickItem()
        await user.clickOutside()
        XCTAssertFalse(user.popover.isOpen, "바깥 클릭")
        await user.clickItem()
        await user.pressEscape()
        XCTAssertFalse(user.popover.isOpen, "Esc")
        await user.clickItem()
        user.popover.appResignedActive()
        XCTAssertFalse(user.popover.isOpen, "다른 앱으로 넘어감")
    }

    func testAPinnedPopoverStaysUntilTheItemIsClicked() async {
        await launchWithTwoAccounts()
        await user.clickItem()
        await user.press("열어 두기")
        await user.clickOutside()
        await user.pressEscape()
        user.popover.appResignedActive()
        XCTAssertTrue(user.popover.isOpen)
        await user.clickItem()
        XCTAssertFalse(user.popover.isOpen)

        await user.clickItem()
        await user.press("열어 두기")
        await user.clickOutside()
        XCTAssertFalse(user.popover.isOpen, "풀면 다시 바깥 클릭으로 닫힘")
    }

    func testHoveringShowsTheMenuBarAccountsUntilTheUserLeavesOrClicks() async {
        user.addAntigravity()
        await launchWithTwoAccounts()
        await user.hoverItem()
        XCTAssertTrue(user.app.hover.isOpen)
        XCTAssertTrue(user.shows("a@example.com"))
        XCTAssertFalse(user.shows("b@example.com"), "메뉴바에 있는 계정만")
        await user.hoverItem(false)
        XCTAssertFalse(user.app.hover.isOpen)

        await user.hoverItem()
        await user.clickItem()
        XCTAssertFalse(user.app.hover.isOpen, "누르면 팝오버만")
        await user.hoverItem()
        XCTAssertFalse(user.app.hover.isOpen, "팝오버가 열려 있으면 띄우지 않음")
    }

    func testKeepingThePopoverOpenIsRemembered() async {
        await launchWithTwoAccounts()
        await user.clickItem()
        await user.press("열어 두기")
        await user.relaunch()
        await user.clickItem()
        await user.clickOutside()
        XCTAssertTrue(user.popover.isOpen)
    }

    /// 새 버전을 받아 둔 때 팝오버에서 설정을 열면, 두 창 사이의 틈에 앱이 다시 시작되던 적이 있다.
    func testAPreparedUpdateWaitsUntilNothingIsOpen() async {
        await launchWithTwoAccounts()
        await user.clickItem()
        var restarts = 0
        user.app.updater.prepared("9.9.9") { restarts += 1 }
        await user.turn()
        XCTAssertEqual(restarts, 0, "팝오버가 열려 있음")
        await user.press("설정")
        await user.turn()
        XCTAssertEqual(restarts, 0, "설정으로 넘어감")
        user.app.settings.window.close()
        await user.settle("모두 닫으면 다시 시작") { restarts == 1 }
    }

    func testTheRightClickMenu() async throws {
        await launchWithTwoAccounts()
        await user.clickItem()
        let menu = await user.rightClickItem()
        XCTAssertFalse(user.popover.isOpen, "메뉴와 겹치지 않음")
        XCTAssertEqual(menu.items.first { $0.title == "a@example.com" }?.state, .on)

        let other = try XCTUnwrap(menu.items.firstIndex { $0.title == "b@example.com" })
        menu.performActionForItem(at: other)
        await user.settle("고른 계정이 메뉴바로") { user.bar.accounts == ["b@example.com"] }
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "설정…" }))
        XCTAssertTrue(user.isSettingsOpen)
        menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == "AgentUsage 종료" }))
        XCTAssertEqual(user.quits, 1)
    }

    // MARK: - 팝오버 안

    func testChoosingAnAccountIsRememberedAndSharedWithTheCommand() async {
        await launchWithTwoAccounts()
        await user.clickItem()
        await user.press("b@example.com")
        await user.settle("메뉴바가 바뀜") { user.bar.accounts == ["b@example.com"] }
        XCTAssertTrue(user.popover.isOpen, "고른 뒤에도 열려 있음")
        await user.settle("명령줄이 읽는 기록") { user.app.monitor.contents.menuBar["claude"] == "claude:b|org" }
        await user.relaunch()
        await user.settle("다시 켜도 그대로") { user.bar.accounts == ["b@example.com"] }
    }

    func testTheLastServiceTabIsRemembered() async {
        user.addAntigravity()
        await launchWithTwoAccounts()
        await user.clickItem()
        XCTAssertTrue(user.shows("a@example.com"))
        await user.press("Antigravity")
        await user.settle("AGY 한도") { user.shows("Gemini 주간") }
        XCTAssertFalse(user.shows("a@example.com"))
        await user.clickItem()
        await user.relaunch()
        await user.clickItem()
        XCTAssertTrue(user.shows("Gemini 주간"))
    }

    func testEveryPresetShowsEveryAccountItShould() async {
        user.addAntigravity()
        await launchWithTwoAccounts()
        for preset in AppPreferences.PopoverPreset.allCases {
            user.app.preferences.current.popoverPreset = preset
            await user.clickItem()
            XCTAssertTrue(user.shows("a@example.com"), preset.title)
            XCTAssertTrue(user.shows("b@example.com"), preset.title)
            XCTAssertTrue(user.shows("80%"), "\(preset.title): 남은 양")
            await user.clickItem()
        }
    }

    func testALongListStaysOnTheScreen() async {
        for number in 1...14 { user.addClaude("user\(number)", used: 30) }
        await user.launch()
        for preset in AppPreferences.PopoverPreset.allCases {
            user.app.preferences.current.popoverPreset = preset
            await user.clickItem()
            let height = user.popover.window?.frame.height ?? 0
            XCTAssertLessThanOrEqual(height, NSScreen.main?.visibleFrame.height ?? 0, preset.title)
            XCTAssertTrue(user.shows("user14@example.com"), "\(preset.title): 마지막 계정까지 있음")
            await user.clickItem()
        }
    }

    // MARK: - 조회

    func testRefreshingRightAfterAReadingAsksNothing() async {
        await launchWithTwoAccounts()
        let asked = user.server.requests.count
        await user.clickItem()
        for _ in 1...4 { await user.press("새로고침") }
        XCTAssertEqual(user.server.requests.count, asked)
    }

    func testOpeningThePopoverReadsOldValuesAgain() async throws {
        await launchWithTwoAccounts()
        user.server.used = ["a": 35, "b": 61]
        await user.clickItem()
        XCTAssertTrue(user.shows("80%"), "방금 읽었으면 그대로")
        await user.clickItem()
        try await user.age(by: 150)
        await user.clickItem()
        await user.settle("오래된 값은 다시 읽음") { user.shows("65%") }
        XCTAssertEqual(user.bar.content.rows.first?.fiveHour?.percent, "65%")
    }

    func testAFailureKeepsTheLastValueAndRecovers() async throws {
        await launchWithTwoAccounts()
        user.server.isDown = true
        for _ in 1...2 {
            try await user.age(by: 150)
            await user.app.monitor.refresh()
        }
        await user.clickItem()
        XCTAssertTrue(user.shows("80%"), "마지막 값을 지우지 않음")
        XCTAssertTrue(user.app.rows.allSatisfy { $0.note != nil }, "두 번 실패하면 알림")

        user.server.isDown = false
        user.server.used = ["a": 40, "b": 60]
        try await user.age(by: 150)
        await user.press("새로고침")
        await user.settle("돌아오면 새 값") { user.shows("60%") && user.app.rows.allSatisfy { $0.note == nil } }
    }

    /// 팝오버를 열지 않아도 메뉴바의 값이 지금 값이 아닌 것을 안다.
    func testTheMenuBarTellsThatItsValueIsOld() async throws {
        await launchWithTwoAccounts()
        user.server.isDown = true
        for _ in 1...2 {
            try await user.age(by: 150)
            await user.app.monitor.refresh()
        }
        let content = { self.user.bar.content }
        await user.settle("오래된 값 표시") {
            MenuBarContent.spoken(content().rows).contains("조회 실패, 5분 전 값")
        }
    }

    func testReopeningAfterAFailureDoesNotRunAntigravityEachTime() async throws {
        user.addAntigravity()
        user.server.isDown = true
        await user.launch()
        try await user.age(by: 30)
        let runs = user.server.antigravityRuns
        for _ in 1...3 {
            await user.clickItem()
            await user.clickItem()
        }
        XCTAssertEqual(user.server.antigravityRuns, runs)
    }

    func testAReadingFromTheCommandAppearsInTheMenuBar() async throws {
        await launchWithTwoAccounts()
        try await user.age(by: 60)
        user.server.used = ["a": 90, "b": 60]
        let account = try XCTUnwrap(user.app.monitor.accounts.first)
        _ = await user.core.ask(account, .refresh)
        await user.settle("명령줄이 읽은 값") { user.bar.content.rows.first?.fiveHour?.percent == "10%" }
    }

    func testQuittingWaitsForTheReadingInProgress() async throws {
        await launchWithTwoAccounts()
        try await user.age(by: 150)
        user.server.used = ["a": 77, "b": 60]
        user.server.delay = 0.4
        let app = user.app!
        Task { await app.monitor.refresh() }
        await user.settle("조회 시작") { !app.monitor.checking.isEmpty }
        await user.quit()
        user.server.delay = 0
        let contents = await user.core.contents()
        XCTAssertEqual(contents.records["claude:a|org"]?.reading?.limits.first?.usedPercent, 77)
    }

    /// 자동 조회를 명령줄이 대신해도 알림이 온다.
    func testAReadingFromTheCommandAlertsToo() async throws {
        await launchWithTwoAccounts()
        try await user.age(by: 60)
        user.server.used = ["a": 85, "b": 60]
        _ = await user.core.ask(try XCTUnwrap(user.app.monitor.accounts.first), .refresh)
        await user.settle("명령줄이 읽은 값의 알림") { user.notifications.delivered.count == 1 }
    }

    // MARK: - 계정 관리

    func testHidingAnAccountRemovesItEverywhereAndShowingBringsItBack() async {
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.turn()
        await user.press("a@example.com 보이기")
        await user.settle("메뉴바는 다음 계정") { user.bar.accounts == ["b@example.com"] && user.bar.content.rows.count == 1 }
        await user.clickItem()
        XCTAssertEqual(user.app.monitor.accounts.map(\.name), ["b@example.com"], "명령줄에도 없음")
        await user.clickItem()
        await user.press("a@example.com 보이기")
        await user.settle("다시 보임") { user.bar.content.rows.count == 2 }
    }

    func testRenamingAndReorderingAreRemembered() async throws {
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.press("a@example.com 이름 바꾸기")
        await user.type(" 회사 ")
        await user.settle("이름") { user.bar.accounts == ["회사"] }
        user.app.accounts.move("claude:a|org", to: 1)
        await user.settle("순서") { user.bar.content.rows.map(\.account.name) == ["b@example.com", "회사"] }
        await user.relaunch()
        await user.settle("다시 켜도 그대로") { user.bar.content.rows.map(\.account.name) == ["b@example.com", "회사"] }

        user.app.showSettings()
        await user.press("회사 이름 바꾸기")
        await user.type("")
        await user.settle("비우면 이메일") { user.bar.content.rows.last?.account.name == "a@example.com" }
    }

    func testTheMenuBarAccountIsChosenInTheTable() async throws {
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.press("b@example.com 메뉴바에 보이기")
        await user.settle("메뉴바") { user.bar.accounts == ["b@example.com"] }
        await user.press("a@example.com 보이기")
        await user.settle("숨김") { user.bar.content.rows.count == 1 }
        await user.press("a@example.com 메뉴바에 보이기")
        await user.settle("숨긴 계정을 고르면 다시 보임") {
            user.bar.accounts == ["a@example.com"] && user.bar.content.rows.count == 2
        }
    }

    func testAnAccountHiddenBeforeIsShownWhenItIsConnectedAgain() async throws {
        await launchWithTwoAccounts()
        let entry = try XCTUnwrap(user.app.accounts.entries.first)
        user.app.accounts.show(entry, false)
        await user.settle("숨김") { user.bar.content.rows.count == 1 }
        try await user.age(by: 60)
        user.server.used = ["a": 5, "b": 60]
        await user.app.accounts.connected(entry.account.owner, service: .claude)
        await user.settle("다시 보이고 새 값을 읽음") { user.bar.content.rows.first?.fiveHour?.percent == "95%" }
    }

    /// 웹 로그인 하나로 여러 조직을 보고 있으면 하나를 지울 때 모두 사라진다.
    func testRemovingALoginNamesEveryAccountThatDisappears() async throws {
        let source = CoreLogin(kind: .web, reference: "web-1")
        for organization in ["team", "home"] {
            user.claude.logins.append(
                .init(
                    login: source,
                    owner: .init(
                        accountId: "a", organizationId: organization, email: "a@example.com", organizationName: organization)))
            user.claude.removals["claude:a|\(organization)"] = .webLogin(reference: "web-1")
        }
        await user.launch()
        user.app.showSettings()
        await user.settle("설정이 열림") { user.shows("a@example.com (home)") }
        await user.press("a@example.com (team) 로그인 지우기")
        XCTAssertEqual(user.windows.asked.last?.message.contains("a@example.com (home)"), true)
        XCTAssertEqual(user.claude.removed, [], "취소하면 그대로")
        user.windows.answers = [true]
        await user.press("a@example.com (team) 로그인 지우기")
        await user.settle("지움") { user.claude.removed == [.webLogin(reference: "web-1")] }
    }

    // MARK: - 명령

    /// 터미널에서 `agentusage`를 실행한다. 끝난 상태를 돌려준다.
    private func command(_ line: String) async -> Int32 {
        let (core, words) = (user.core, line.components(separatedBy: " "))
        return await BlockingWork.run { core.runCommand(words, version: "1") }
    }

    func testAnAgentChangesSettingsAndAccountsInTheRunningApp() async throws {
        await launchWithTwoAccounts()
        var code = await command("set menu-bar.shape ring")
        XCTAssertEqual(code, 0)
        XCTAssertEqual(user.app.preferences.current.menuBarShape, .ring)
        XCTAssertEqual(user.bar.content.preferences.menuBarShape, .ring, "바로 나타남")
        code = await command("set alerts.items weekly,models")
        XCTAssertEqual(user.app.preferences.current.alertItems, [.weekly, .models])
        XCTAssertEqual(code, 0)
        code = await command("set app.open-at-login on")
        XCTAssertEqual(user.loginItem.status, .enabled)
        XCTAssertEqual(code, 0)
        user.loginItem.refusesToTurnOff = true
        code = await command("set app.open-at-login off")
        XCTAssertEqual(code, 1, "끄지 못함")
        code = await command("set menu-bar.shape star")
        XCTAssertEqual(code, 2)
        XCTAssertEqual(user.app.preferences.current.menuBarShape, .ring)

        code = await command("account rename a@example.com 회사")
        XCTAssertEqual(code, 0)
        XCTAssertEqual(user.bar.accounts, ["회사"])
        _ = await command("account move 회사 2")
        XCTAssertEqual(user.bar.content.rows.map(\.account.name), ["b@example.com", "회사"])
        _ = await command("account hide 회사")
        XCTAssertEqual(user.bar.content.rows.map(\.account.name), ["b@example.com"])
        code = await command("account show 회사")
        XCTAssertEqual(code, 0, "숨긴 계정도 이름으로 찾음")
        XCTAssertEqual(user.bar.content.rows.count, 2)
        code = await command("account hide nobody")
        XCTAssertEqual(code, 2)
        code = await command("account terminal 회사")
        XCTAssertEqual(code, 1, "터미널에서 쓸 수 없는 로그인")
    }

    func testAnAgentCannotRemoveALoginWithoutTheUser() async throws {
        await launchWithTwoAccounts()
        user.claude.removals["claude:a|org"] = .managedClaude
        var code = await command("account remove a@example.com")
        XCTAssertEqual(code, 1)
        XCTAssertEqual(user.windows.asked.last?.message.hasPrefix("터미널의 agentusage 명령이 요청했습니다."), true)
        XCTAssertEqual(user.claude.removed, [])
        user.windows.answers = [true]
        code = await command("account remove a@example.com")
        XCTAssertEqual(code, 0)
        XCTAssertEqual(user.claude.removed, [.managedClaude])
        code = await command("account remove b@example.com")
        XCTAssertEqual(code, 1, "이 앱이 만들지 않은 로그인")

        code = await command("reset")
        XCTAssertEqual(code, 1)
        XCTAssertEqual(user.quits, 0)
        user.windows.answers = [true, true]
        // 지우는 일은 앱이 끝나면서 한다. 지우지 못하면 까닭을 답하고, 지우면 답할 폴더까지 사라진다.
        let refused = Task { await command("reset") }
        await user.settle("지우려고 앱을 끝냄") { user.quits == 1 }
        let request = try XCTUnwrap(AppDataResetRequest.pending?.command)
        await user.core.answer(request, .failed("지우지 못함"))
        code = await refused.value
        XCTAssertEqual(code, 1)
        let erased = Task { await command("reset") }
        await user.settle("다시 지우려고 앱을 끝냄") { user.quits == 2 }
        try FileManager.default.removeItem(at: user.folder.appendingPathComponent("usage"))
        code = await erased.value
        XCTAssertEqual(code, 0)
        AppDataResetRequest.pending = nil
    }

    func testAnAgentStartsALoginAndTheUserFinishesIt() async throws {
        try user.installCLI()
        await launchWithTwoAccounts()
        user.claude.onSignedIn = { [user] in
            user!.addClaude("c", used: 10)
            return nil
        }
        let signingIn = Task { await command("login claude") }
        await user.settle("브라우저를 엶") { user.links.count == 1 }
        XCTAssertFalse(user.isSettingsOpen, "사용자의 화면에 설정을 띄우지 않음")
        try user.finishLogin()
        var code = await signingIn.value
        XCTAssertEqual(code, 0)
        XCTAssertEqual(user.bar.content.rows.count, 3)

        let refused = Task { await command("login c@example.com") }
        await user.settle("다시 로그인") { user.links.count == 2 }
        XCTAssertEqual(user.claude.signedIn.last??.id, "claude:c|org")
        try user.finishLogin(false)
        code = await refused.value
        XCTAssertEqual(code, 1)
        XCTAssertFalse(user.app.actions.isLoggingIn)
    }

    /// AGY는 로그인하기 전에도 계정이 하나 보여 새 계정이 생기지 않는다.
    func testAnAgentIsToldThatAnAccountAlreadyListedSignedIn() async throws {
        try user.installCLI(opening: "https://accounts.google.com/o/oauth2/auth?a=b")
        user.addAntigravity()
        await launchWithTwoAccounts()
        let signingIn = Task { await command("login agy") }
        await user.settle("브라우저를 엶") { user.links.count == 1 }
        try user.finishLogin()
        let code = await signingIn.value
        XCTAssertEqual(code, 0)
    }

    /// CLI가 끝난 뒤 앱이 계정을 확인하는 동안 취소해도 저장하지 않는다.
    func testCancellingWhileTheAccountIsCheckedKeepsNothing() async throws {
        try user.installCLI()
        await launchWithTwoAccounts()
        var isChecking = false
        user.claude.onSignedIn = {
            isChecking = true
            try? await Task.sleep(for: .seconds(5))
            return nil
        }
        let signingIn = Task { await command("login claude") }
        await user.settle("브라우저를 엶") { user.links.count == 1 }
        try user.finishLogin()
        await user.settle("계정 확인") { isChecking }
        user.app.actions.logins.cancel(.claude)
        let code = await signingIn.value
        XCTAssertEqual(code, 1)
        XCTAssertEqual(user.app.actions.logins.added, [])
    }

    func testANameChangedDuringASearchStays() async throws {
        await launchWithTwoAccounts()
        user.claude.searchTime = .milliseconds(300)
        let searching = Task { await user.app.accounts.find() }
        await user.turn()
        user.app.accounts.rename(try XCTUnwrap(user.app.accounts.entries.first), to: "회사")
        await searching.value
        await user.settle("새 이름") { user.bar.accounts == ["회사"] }
        await user.app.accounts.find()
        XCTAssertEqual(user.bar.accounts, ["회사"])
    }

    func testTheLogSaysWhatHappenedAndTurnsItselfOff() async throws {
        await launchWithTwoAccounts()
        user.app.showSettings(.preferences)
        await user.settle("설정이 열림") { user.shows("모두 지우기") }
        XCTAssertFalse(user.shows("자세한 로그"), "평소에는 숨김")
        let code = await command("log on --for 30m")
        XCTAssertEqual(code, 0)
        await user.returnToSettings()
        await user.settle("켜져 있으면 보임") { user.shows("30m 뒤 자동으로 꺼짐") }
        await user.press("파일로 저장…")
        await user.settle("저장") { user.windows.saved.count == 1 }
        let log = try XCTUnwrap(user.windows.saved.first)
        XCTAssertTrue(log.contains("앱  켬"), log)
        XCTAssertTrue(log.contains("5시간 80%"), log)
        XCTAssertFalse(log.contains("@") || log.contains(user.folder.path), log)
        await user.press("자세한 로그")
        await user.settle("끔") { user.shows("켜면 2시간 뒤 자동으로 꺼짐") || !user.shows("자세한 로그") }
    }

    func testALoginThatDisappearsLeavesTheScreen() async {
        await launchWithTwoAccounts()
        user.claude.logins.removeFirst()
        await user.clickItem()
        await user.settle("사라진 계정") { user.bar.content.rows.map(\.account.name) == ["b@example.com"] }
        XCTAssertFalse(user.shows("a@example.com"))
        user.claude.logins = []
        await user.clickItem()
        await user.clickItem()
        await user.settle("모두 사라지면 연결할 서비스만") { user.shows("쓰는 서비스에 로그인") }
    }

    // MARK: - 설정

    func testEverySettingWorksAndIsRemembered() async {
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.turn()
        await user.press("설정")
        for label in [
            "링", "둘 다", "서비스 아이콘 보이기", "초기화 시각 보이기", "초기화권 수 보이기", "다른 계정을 작은 막대로 보이기", "한 표",
            "보이는 항목, 모델별", "2h 40m", "남은 양이 줄면 알림, 5%", "사용한 양", "사용한 양이 늘면 알림, 50%", "초기화되면 알림",
            "알릴 서비스, Codex", "알릴 한도, 5시간", "알릴 한도, 모델별",
        ] {
            await user.press(label)
        }
        let chosen = user.app.preferences.current
        XCTAssertEqual(chosen.menuBarShape, .ring)
        XCTAssertEqual(chosen.menuBarLimits, .both)
        XCTAssertFalse(chosen.showsServiceIconsInMenuBar)
        XCTAssertFalse(chosen.showsResetInMenuBar)
        XCTAssertTrue(chosen.showsOtherAccountsInMenuBar)
        XCTAssertEqual(chosen.popoverPreset, .table)
        XCTAssertEqual(chosen.popoverItems, [.fiveHour, .weekly, .resetCredits])
        XCTAssertEqual(chosen.value, .used)
        XCTAssertEqual(chosen.resetTime, .remaining)
        XCTAssertFalse(chosen.showsResetCreditsInMenuBar)
        XCTAssertEqual(chosen.alertsAtRemaining, [50, 20, 10, 5])
        XCTAssertTrue(chosen.alertsOnReset)
        XCTAssertEqual(chosen.alertServices, [.claude, .antigravity])
        XCTAssertEqual(chosen.alertItems, [.weekly, .models])
        await user.settle("메뉴바에 바로 적용") { user.bar.content.preferences == chosen }

        await user.press("Mac에 로그인하면 자동 시작")
        XCTAssertEqual(user.loginItem.status, .enabled)
        await user.press("모두 지우기")
        XCTAssertEqual(user.windows.asked.last?.isDestructive, true, "지우기 전에 물음")
        XCTAssertEqual(user.app.preferences.current, chosen, "취소하면 그대로")

        await user.relaunch()
        XCTAssertEqual(user.app.preferences.current, chosen)
    }

    /// 켜진 것처럼 보이지만 실제로는 되지 않는 설정은 까닭과 할 일을 함께 보인다.
    func testSettingsBlockedByTheSystemSayWhy() async {
        user.notifications.isDenied = true
        user.loginItem.needsApproval = true
        await launchWithTwoAccounts()
        user.app.showSettings()
        await user.turn()
        await user.press("설정")
        XCTAssertTrue(user.shows("macOS가 이 앱의 알림을 막고 있습니다"))
        await user.press("Mac에 로그인하면 자동 시작")
        XCTAssertTrue(user.shows("승인이 필요합니다"))

        user.notifications.isDenied = false
        user.loginItem.status = .enabled
        await user.returnToSettings()
        await user.settle("시스템 설정에서 고치고 돌아옴") {
            !user.shows("알림을 막고 있습니다") && !user.shows("승인이 필요합니다")
        }
    }

    func testEverythingIsErasedOnlyAfterTheUserAgrees() async {
        await launchWithTwoAccounts()
        await user.app.actions.resetEverything()
        await user.turn()
        XCTAssertEqual(user.quits, 0)
        XCTAssertNil(AppDataResetRequest.pending)

        user.windows.answers = [true]
        await user.app.actions.resetEverything()
        await user.settle("지우려고 앱을 끝냄") { user.quits == 1 }
        XCTAssertNotNil(AppDataResetRequest.pending)
        AppDataResetRequest.pending = nil
    }

    func testReopeningTheAppShowsSettings() async {
        await launchWithTwoAccounts()
        _ = user.app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        XCTAssertTrue(user.isSettingsOpen)
        user.app.settings.window.close()
        XCTAssertFalse(user.isSettingsOpen)
        _ = user.app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        XCTAssertTrue(user.isSettingsOpen, "닫은 뒤에도 다시 열림")
    }

    // MARK: - 알림

    func testAnAlertComesOnceWhenALineIsCrossed() async throws {
        await launchWithTwoAccounts()
        user.server.used = ["a": 85, "b": 60]
        for _ in 1...2 {
            try await user.age(by: 150)
            await user.app.monitor.refresh()
        }
        XCTAssertEqual(user.notifications.delivered.count, 1, "\(user.notifications.delivered)")
        XCTAssertTrue(user.notifications.delivered.first?.contains("a@example.com: 5시간 15% 남음") ?? false)
    }
}
