import SwiftUI
import XCTest
@testable import AgentUsage

/// 계정 표의 모든 경우를 실제 화면으로 그린다. `AGENTUSAGE_PICTURES`에 폴더를 주면 그림으로도 남긴다.
@MainActor
final class AccountsTableTests: XCTestCase {
    private func account(
        _ service: UsageService, _ name: String, detail: String, left: Double? = nil,
        _ level: AgentUsage.Gauge.Level = .plenty,
        problem: (String, AccountRow.Fix?)? = nil, change: (inout AccountSetting) -> Void = { _ in }
    ) -> AccountSetting {
        var row = AccountRow(
            account: CoreAccount(
                id: "\(service.rawValue):\(name)\(detail)", service: service, name: name, owner: .init(email: name),
                logins: []))
        row.detail = detail
        row.fiveHour = left.map {
            AgentUsage.Gauge(
                id: "five", title: "5시간", shortTitle: "5시간", number: "\(Int($0 * 100))", percent: "\(Int($0 * 100))%",
                level: level, fill: $0)
        }
        if let problem { (row.status, row.hasProblem, row.fix) = (problem.0, true, problem.1) }
        var setting = AccountSetting(row: row)
        change(&setting)
        return setting
    }

    private func line(_ service: UsageService, _ stage: AccountLogins.Line.Stage, _ account: AccountSetting? = nil)
        -> AccountLogins.Line
    {
        let ways: [LoginWay] =
            switch service {
            case .claude:
                [.cli, .web(.browser(nil)), .web(.inApp), .web(.sessionKey), .folder(variable: "CLAUDE_CONFIG_DIR")]
            case .codex: [.cli, .folder(variable: "CODEX_HOME")]
            case .antigravity: [.cli]
            }
        return .init(
            id: "1", service: service, account: account?.row.account,
            ways: account == nil ? ways : [.cli], stage: stage)
    }

    private let link = URL(string: "https://claude.ai/oauth")!
    private let signIn = AccountRow.Fix(remedy: .signIn, title: "다시 로그인")

    /// 이름, 계정, 로그인, 화면에 있어야 할 글
    private var cases: [(String, [AccountSetting], [AccountLogins.Line], [String])] {
        let mine = account(.claude, "개인", detail: "me@example.com", left: 0.68) {
            ($0.row.isInMenuBar, $0.terminal, $0.alias) = (true, .current, "개인")
        }
        let team = account(.claude, "team@example.com", detail: "Acme", left: 0.2, .warning) {
            ($0.terminal, $0.canRemove) = (.available, true)
        }
        let expired = account(.claude, "work@example.com", detail: "Acme", left: 0.4, problem: ("로그인 만료", signIn)) {
            $0.canRemove = true
        }
        let codex = account(.codex, "me@example.com", detail: "Plus", left: 0.43, .caution) {
            ($0.row.isInMenuBar, $0.terminal) = (true, .current)
        }
        let agy = account(.antigravity, "Antigravity", detail: "터미널 로그인", left: 0.9) {
            ($0.row.isInMenuBar, $0.terminal) = (true, .current)
        }
        let long = "a-very-long-address-that-does-not-fit-in-the-table@subdomain.example.com"
        return [
            (
                "accounts",
                [
                    mine, team, expired,
                    account(.claude, "team@example.com (Side)", detail: "웹 로그인", left: 0.95) { $0.isShown = false },
                    codex,
                ],
                [], ["로그인 만료", "로그인 안 됨", "개인 터미널에서 쓰기"]
            ),
            ("none", [], [], ["Claude 로그인", "Codex 로그인", "Antigravity 로그인"]),
            (
                "problems",
                [
                    account(
                        .claude, "keychain@example.com", detail: "",
                        problem: ("허용 필요", .init(remedy: .permit, title: "허용"))),
                    account(.claude, "offline@example.com", detail: "", left: 0.5, problem: ("조회 실패", nil)),
                    account(.claude, "first@example.com", detail: "Pro"),
                    account(.claude, "empty@example.com", detail: "Acme", left: 0, .exhausted),
                    account(.codex, "none@example.com", detail: "", problem: ("Codex가 설치되지 않음", .init(remedy: .signIn, title: "설치하고 로그인"))),
                    account(
                        .antigravity, "Antigravity", detail: "",
                        problem: ("로그인 안 됨", .init(remedy: .signIn, title: "로그인"))),
                ], [], ["허용 필요", "조회 실패", "설치하고 로그인"]
            ),
            (
                "long",
                [
                    account(
                        .claude, long, detail: "A very long organization name that keeps going, Enterprise", left: 0.5
                    ) {
                        ($0.row.isInMenuBar, $0.terminal, $0.canRemove) = (true, .switching, true)
                    },
                    account(.claude, long, detail: long, problem: ("로그인 만료", signIn)),
                ]
                    + (1...6).map { index in
                        account(.codex, "user\(index)@example.com", detail: "Business", left: Double(index) / 7) {
                            $0.terminal = .available
                        }
                    }, [], [long]
            ),
            (
                "signed-in",
                [mine, account(.claude, "new@example.com", detail: "Pro", left: 1) { $0.isNew = true }, codex, agy], [],
                ["방금 로그인함"]
            ),
            (
                "starting", [mine],
                [line(.claude, .starting), line(.codex, .installing), line(.antigravity, .starting)],
                ["로그인 준비 중", "Codex 설치 중"]
            ),
            (
                "ready", [mine, codex],
                [
                    line(.claude, .waiting(link, isOpen: false, needsCode: false)),
                    line(.codex, .waiting(link, isOpen: false, needsCode: false)),
                ],
                ["브라우저 열기", "다른 방법", "폴더에서 추가"]
            ),
            (
                "browser", [mine, codex],
                [
                    line(.claude, .waiting(link, isOpen: true, needsCode: true)),
                    line(.codex, .waiting(link, isOpen: true, needsCode: false)),
                    line(.antigravity, .checking),
                ], ["페이지에 나온 코드를 붙여 넣으세요.", "다시 열기", "확인 중"]
            ),
            ("ways", [mine], [line(.claude, .choosing)], ["브라우저에서 가져오기", "앱에서 로그인", "세션 키 입력", "폴더에서 추가"]),
            (
                "failed", [mine, codex],
                [
                    line(.claude, .failed("이미 있는 계정입니다: me@example.com. 브라우저에서 다른 계정으로 바꾼 뒤 다시 시도하세요.")),
                    line(.codex, .failed("Codex를 설치하지 못했습니다. 인터넷 연결을 확인하세요.")),
                    line(.antigravity, .failed("10분 동안 로그인하지 않아 취소했습니다.")),
                ], ["다시 시도", "10분 동안 로그인하지 않아 취소했습니다."]
            ),
            (
                "again", [mine, expired, codex],
                [line(.claude, .waiting(link, isOpen: false, needsCode: false), expired)],
                ["work@example.com", "이 계정으로 로그인하세요."]
            ),
            (
                "again-failed", [mine, expired, codex],
                [line(.claude, .failed("다른 계정으로 로그인했습니다: me@example.com"), expired)],
                ["다른 계정으로 로그인했습니다: me@example.com"]
            ),
        ]
    }

    /// 그림을 남길 때만 밝은 화면도 그린다.
    private func draw(_ name: String, _ view: some View, expecting expected: [String]) async throws {
        let folder = ProcessInfo.processInfo.environment["AGENTUSAGE_PICTURES"].map { URL(fileURLWithPath: $0) }
        for appearance in folder == nil ? [NSAppearance.Name.darkAqua] : [.aqua, .darkAqua] {
            let window = NSWindow(
                contentRect: NSRect(x: -6_000, y: -6_000, width: 520, height: 620), styleMask: .titled,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = NSHostingView(
                rootView: view.frame(width: 520, height: 620).tint(AppDesign.accent).environment(
                    \.controlActiveState, .key
                )
                .background(Color(nsColor: .windowBackgroundColor)))
            window.alphaValue = 0
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(150))
            let texts = ScreenElement.all().flatMap(\.texts)
            for text in expected {
                XCTAssertTrue(texts.contains { $0.contains(text) }, "\(name): \(text) 없음, \(texts)")
            }
            if let folder, let view = window.contentView,
                let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            {
                view.cacheDisplay(in: view.bounds, to: image)
                let file = "\(name)-\(appearance == .aqua ? "light" : "dark").png"
                try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(file))
            }
            window.close()
        }
    }

    func testEveryCaseIsDrawn() async throws {
        for (name, accounts, logins, expected) in cases {
            let form = AccountsForm(
                accounts: accounts, logins: Dictionary(uniqueKeysWithValues: logins.map { ($0.service, $0) }),
                canImport: name == "none",
                actions: AccountsActions())
            try await draw("accounts-\(name)", form, expecting: expected)
        }
    }

    func testTheSettingsSayWhatTheUserCannotSee() async throws {
        var app = AppSettingsState()
        (app.isMenuBarFull, app.isAlertDenied, app.version, app.detailedLog) = (true, true, "1.0.0", "1h 40m")
        let screen = SettingsScreen(
            tab: .constant(.preferences), preferences: .constant(AppPreferences()), rows: [], app: app
        ) { EmptyView() }
        try await draw("preferences", screen, expecting: ["메뉴바에 자리가 없어", "1h 40m 뒤 자동으로 꺼짐", "바뀐 점", "알릴 한도"])
    }
}
