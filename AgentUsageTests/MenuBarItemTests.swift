import AppKit
import SwiftUI
import XCTest
@testable import AgentUsage

@MainActor
final class MenuBarItemTests: XCTestCase {
    /// 창 크기를 앱이 정하므로 내용이 바뀌면 직접 따라가야 한다.
    func testTheHoverPanelFollowsItsContent() async throws {
        let model = HoverModel()
        let windows = OffscreenWindows()
        let hover = HoverPanel(rootView: HoverContent(model: model), windows: windows)
        for turn in 0..<60 {
            model.rows = HoverModel.rows(turn)
            if turn % 6 == 3 { hover.close() } else if turn % 3 == 0 { hover.show(below: NSRect(x: 600, y: 860, width: 60, height: 24)) }
            try await Task.sleep(for: .milliseconds(20))
        }
        hover.show(below: NSRect(x: 600, y: 860, width: 60, height: 24))
        model.rows = HoverModel.rows(1)
        try await Task.sleep(for: .milliseconds(100))
        let small = try XCTUnwrap(windows.panel).frame.size
        model.rows = HoverModel.rows(2)
        try await Task.sleep(for: .milliseconds(100))
        let large = try XCTUnwrap(windows.panel).frame.size
        XCTAssertGreaterThan(small.height, 10)
        XCTAssertGreaterThan(large.height, small.height, "떠 있는 동안 늘어난 줄도 보임")
        XCTAssertGreaterThan(large.width, small.width)
        hover.close()
    }

    /// 두 줄로 접힌 장애 문구가 창 아래에서 잘리지 않아야 한다. 처음부터 길 때와 떠 있는 동안 길어질 때 모두.
    func testTheHoverPanelMakesRoomForAWrappedIssue() async throws {
        let model = HoverModel()
        let windows = OffscreenWindows()
        let hover = HoverPanel(rootView: HoverContent(model: model), windows: windows)
        model.rows = HoverModel.rows(1)
        func height(_ summary: String) async throws -> CGFloat {
            let page = try XCTUnwrap(URL(string: "https://example.com"))
            model.issues = [.claude: ServiceIssue(summary: summary, page: page)]
            if !hover.isOpen { hover.show(below: NSRect(x: 600, y: 860, width: 60, height: 24)) }
            try await Task.sleep(for: .milliseconds(100))
            return try XCTUnwrap(windows.panel).frame.height
        }
        let long = "Some purchases in the iOS app failed or were delayed for a while"
        let openedLong = try await height(long)
        let oneLine = try await height("Delayed")
        let grownLong = try await height(long)
        XCTAssertGreaterThan(openedLong, oneLine + 10)
        XCTAssertEqual(grownLong, openedLong)
        hover.close()
    }

    func testTheHoverPanelStaysOnTheScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1_000, height: 775)
        func origin(_ x: CGFloat) -> NSPoint {
            HoverPanel.origin(
                of: NSSize(width: 300, height: 60), below: NSRect(x: x, y: 776, width: 80, height: 24), on: screen)
        }
        XCTAssertEqual(origin(400), NSPoint(x: 400, y: 712))
        XCTAssertEqual(origin(900), NSPoint(x: 696, y: 712))
    }

    /// 그림을 바꾸면 버튼이 밝기 변경 알림을 보낸다. 그 알림에 다시 그리면 끝없이 그린다.
    func testDrawingDoesNotTriggerAnotherDrawing() async throws {
        let item = MenuBarItem(.init(onClick: {}, menu: { NSMenu() }))
        try await Task.sleep(for: .milliseconds(100))
        let drawn = try XCTUnwrap(item.button?.image)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(item.button?.image === drawn)
    }

    /// 메뉴바 관리 앱은 제목으로 같은 항목인지 가린다. 내용이 바뀌어도 제목은 그대로여야 한다.
    func testTheItemKeepsItsNameWhenTheContentChanges() {
        let item = MenuBarItem(.init(onClick: {}, menu: { NSMenu() }))
        item.show(.init(rows: [AccountRow(account: CoreAccount(id: "a", service: .claude, name: "a", logins: []))]))
        XCTAssertEqual(item.button?.accessibilityTitle(), "AgentUsage")
        XCTAssertEqual(item.button?.accessibilityLabel(), "AgentUsage")
    }

    /// 보일 값도 아이콘도 없을 때도 팝오버를 열 곳은 있어야 한다.
    func testTheItemCanAlwaysBeClicked() throws {
        let item = MenuBarItem(.init(onClick: {}, menu: { NSMenu() }))
        var row = AccountRow(account: CoreAccount(id: "a", service: .claude, name: "a", logins: []))
        func width(_ preferences: AppPreferences = .init()) throws -> CGFloat {
            item.show(.init(rows: [row], preferences: preferences))
            return try XCTUnwrap(item.button?.image).size.width
        }
        XCTAssertGreaterThan(try width(), 10, "모두 로그인이 풀림")
        row.isInMenuBar = true
        let withIcon = try width()
        var preferences = AppPreferences()
        preferences.showsServiceIconsInMenuBar = false
        let withoutIcon = try width(preferences)
        XCTAssertLessThan(withoutIcon, withIcon)
        XCTAssertGreaterThan(withoutIcon, 4, "아직 읽지 못한 계정")
    }

    func testOnlyFramesInTheMenuBarAreUsed() {
        let screen = NSRect(x: 0, y: 0, width: 1_000, height: 800)
        XCTAssertTrue(MenuBarItem.isInMenuBar(NSRect(x: 900, y: 776, width: 60, height: 24), of: screen, height: 24))
        XCTAssertFalse(MenuBarItem.isInMenuBar(NSRect(x: 0, y: 0, width: 60, height: 24), of: screen, height: 24))
        XCTAssertFalse(MenuBarItem.isInMenuBar(NSRect(x: 900, y: 800, width: 60, height: 0), of: screen, height: 24))
    }
}

@MainActor
@Observable
private final class HoverModel {
    var rows: [AccountRow] = []
    var issues: [UsageService: ServiceIssue] = [:]

    /// 계정 수, 이름 길이, 읽지 못한 까닭이 달라져 크기가 매번 바뀐다.
    static func rows(_ turn: Int) -> [AccountRow] {
        var situation = CoreScreen.Situation(accounts: [])
        for service in UsageService.allCases.prefix(turn % 4) {
            let name = turn.isMultiple(of: 2) ? "a.long.address@example.com" : "회사"
            let account = CoreAccount(id: service.rawValue, service: service, name: name, logins: [])
            let limits = [("5시간", 18_000), ("주간", 604_800), ("Fable", 604_800)].prefix(turn % 2 + 2).map { title, period in
                CoreLimit(
                    id: title, title: title, shortTitle: title, isBase: title != "Fable", periodSeconds: period,
                    usedPercent: Double(turn * 37 % 101), resetsAt: turn % 4 == 0 ? nil : Date() + Double(turn * 7_919), isIdentifiable: true)
            }
            let reading = CoreReading(
                limits: limits, plan: nil, resetCredits: turn % 3 == 1 ? .init(count: 2, expiresAt: nil, observedAt: Date()) : nil, extraUsage: nil, credits: nil, restriction: nil, fetchedAt: Date())
            situation.accounts.append(account)
            situation.records[account.id] = CoreRecord(
                reading: turn % 5 == 4 ? nil : reading, attemptedAt: Date(), problem: turn % 4 == 3 ? .loginExpired : nil)
        }
        return UsageRules.rows(CoreScreen(situation: situation, style: .init(AppPreferences()), now: Date()))
    }
}

private struct HoverContent: View {
    let model: HoverModel
    var body: some View { HoverSummary(rows: model.rows, preferences: AppPreferences(), issues: model.issues) }
}
