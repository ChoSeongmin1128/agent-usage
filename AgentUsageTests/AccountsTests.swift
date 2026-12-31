import XCTest
@testable import AgentUsage

@MainActor
final class AccountsTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var preferences: AccountPreferenceStore { AccountPreferenceStore(defaults: defaults) }

    override func setUp() async throws {
        suite = "AccountsTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func owner(_ user: String, _ organization: String, name: String? = nil) -> CoreOwner {
        CoreOwner(
            accountId: user, organizationId: organization, email: "\(user)@example.com", organizationName: name)
    }

    // MARK: - 목록

    func testTheListFollowsTheUsersOrderAndKeepsHiddenAccounts() async {
        let provider = FakeProvider(.codex)
        provider.logins = ["a", "b", "c"].map {
            .init(login: .init(kind: .folder, reference: "/\($0)"), owner: owner($0, "team"))
        }
        preferences.change {
            $0[.codex].displayOrder = ["codex:c|team", "codex:a|team"]
            $0.hidden = ["codex:b|team"]
            $0.aliases = ["codex:c|team": "백엔드"]
        }
        let antigravity = AntigravityAccountProvider(executable: { URL(fileURLWithPath: "/agy") })
        let directory = UsageAccountDirectory(providers: [provider, antigravity], preferences: preferences)
        let entries = await directory.list(preferences.current).entries
        XCTAssertEqual(entries.map(\.account.id), ["codex:c|team", "codex:a|team", "codex:b|team", "antigravity:defaultLogin:agy"])
        XCTAssertEqual(entries.map(\.isShown), [true, true, false, true])
        let shown = await directory.accounts()
        XCTAssertEqual(shown.map(\.name), ["백엔드", "a@example.com", "Antigravity"])
        XCTAssertEqual(shown[0].logins, [CoreLogin(kind: .folder, reference: "/c")])
    }

    func testOneBrokenSettingDoesNotResetTheOthers() throws {
        preferences.change {
            $0.aliases = ["a": "이름"]
            $0.managedClaudeLogins = ["/folder": owner("a", "team")]
        }
        let key = try XCTUnwrap(defaults.dictionaryRepresentation().keys.first { $0.hasSuffix(".accounts") })
        var stored = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(defaults.data(forKey: key))) as? [String: Any])
        stored["aliases"] = 3
        defaults.set(try JSONSerialization.data(withJSONObject: stored), forKey: key)
        XCTAssertEqual(preferences.current.aliases, [:])
        XCTAssertEqual(preferences.current.managedClaudeLogins, ["/folder": owner("a", "team")])
    }

    /// 앞 판이 저장한 이름을 읽고 같은 이름으로 적는다. `core`와 주고받는 이름은 다르다.
    func testAnOwnerKeepsItsStoredNames() throws {
        let stored = #"{"accountID":"a","email":"a@example.com","organizationID":"team"}"#
        let read = try JSONDecoder().decode(CoreOwner.self, from: Data(stored.utf8))
        XCTAssertEqual(read, CoreOwner(accountId: "a", organizationId: "team", email: "a@example.com"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(decoding: try encoder.encode(read), as: UTF8.self), stored)
    }

    /// 다음 판에서 항목이 늘거나 모르는 값이 있어도 나머지를 지킨다.
    func testAnUnknownValueInsideASettingCostsOnlyItself() throws {
        let stored = #"{"services":{"claude":{"displayOrder":["a"],"directories":3}},"hidden":["b"]}"#
        let read = try JSONDecoder().decode(AccountPreferences.self, from: Data(stored.utf8))
        XCTAssertEqual(read[.claude].displayOrder, ["a"])
        XCTAssertEqual(read.hidden, ["b"])
    }

    /// 주인을 모를 때는 폴더로 계정을 가린다.
    func testSettingsFollowAnAccountWhoseOwnerBecomesKnown() async {
        let provider = FakeProvider(.codex)
        let source = CoreLogin(kind: .folder, reference: "/a")
        provider.logins = [.init(login: source, owner: .init())]
        let (manager, monitor) = await manager(provider)
        manager.rename(manager.entries[0], to: "회사")
        await manager.find()
        monitor.selectForMenuBar(manager.entries[0].account)

        provider.logins = [.init(login: source, owner: owner("a", "team"))]
        await manager.find()
        XCTAssertEqual(manager.entries.map(\.account.name), ["회사"])
        XCTAssertEqual(monitor.contents.menuBar["codex"], "codex:a|team")
        XCTAssertEqual(preferences.current.order, ["codex:a|team"])
        monitor.stop()
    }

    // MARK: - 관리

    private func manager(_ provider: FakeProvider) async -> (AccountManager, UsageMonitor) {
        let monitor = UsageMonitor(core: UsageCore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(suite), host: FakeHost()))
        let manager = AccountManager(monitor: monitor, preferences: preferences, providers: [provider])
        await manager.find()
        return (manager, monitor)
    }

    func testOnlyAnAccountThatCanTradePlacesReplacesTheTerminalLogin() async {
        let provider = FakeProvider(.codex)
        provider.logins = [
            .init(login: .init(kind: .default, reference: "/a"), owner: owner("a", "team")),
            .init(login: .init(kind: .folder, reference: "/b"), owner: owner("b", "team")),
            .init(login: .init(kind: .folder, reference: "/c"), owner: .init()),
        ]
        let (manager, monitor) = await manager(provider)
        XCTAssertEqual(manager.entries.map(manager.canSwitch), [false, true, false])
        monitor.stop()
    }

    func testAnAccountMovesInsideItsService() async {
        let provider = FakeProvider(.codex)
        provider.logins = ["a", "b", "c"].map {
            .init(login: .init(kind: .folder, reference: "/\($0)"), owner: owner($0, "team"))
        }
        let (manager, monitor) = await manager(provider)
        for (id, index, order) in [
            ("a", 2, "bca"), ("a", 0, "abc"), ("c", 1, "acb"), ("b", 9, "acb"), ("c", -1, "cab"),
        ] {
            manager.move("codex:\(id)|team", to: index)
            XCTAssertEqual(manager.entries.compactMap(\.account.owner.accountId).joined(), order)
            await manager.find()
            XCTAssertEqual(manager.entries.compactMap(\.account.owner.accountId).joined(), order, "다시 찾아도 그대로")
        }
        monitor.stop()
    }

    // MARK: - 로그인

    /// 같은 계정을 또 더하면 아무것도 바뀌지 않아 까닭을 알려야 한다. 고장 난 계정이면 고치는 것으로 본다.
    func testALoginThatCannotBeUsedSaysWhy() async {
        let provider = FakeProvider(.codex)
        provider.logins = [.init(login: .init(kind: .folder, reference: "/a"), owner: owner("a", "team"))]
        let (manager, monitor) = await manager(provider)
        let account = manager.entries[0].account
        func refusal(_ owner: CoreOwner, _ expected: CoreAccount? = nil) -> String? {
            manager.refusal(of: owner, expected: expected, service: .codex)
        }
        let (mine, other) = (owner("a", "team"), owner("a", "home", name: "Home"))
        XCTAssertEqual(refusal(mine)?.hasPrefix("이미 있는 계정입니다: a@example.com"), true)
        XCTAssertNil(refusal(other))
        XCTAssertNil(refusal(mine, account))
        XCTAssertEqual(refusal(other, account)?.hasPrefix("다른 조직으로 로그인했습니다: Home"), true)
        manager.show(manager.entries[0], false)
        await manager.find()
        XCTAssertNil(refusal(mine), "숨긴 계정은 다시 보임")
        monitor.stop()
    }

    func testTheWaysToSignInFollowWhatIsInstalled() throws {
        let logins = ClaudeWebLogins(suite: suite, vault: FakeVault())
        try logins.save("key", owner: owner("a", "team"), origin: .browser(.chrome))
        func ways(_ hasClaudeCode: Bool, _ kinds: [CoreLogin.Kind]?) -> [LoginWay] {
            let provider = ClaudeAccountProvider(
                preferences: preferences, webLogins: logins, hasClaudeCode: { hasClaudeCode })
            return provider.ways(
                toSignIn: kinds.map { kinds in
                    CoreAccount(
                        id: "a", service: .claude, name: "a", owner: owner("a", "team"),
                        logins: kinds.map { .init(kind: $0, reference: logins.all[0].id) })
                })
        }
        XCTAssertEqual(ways(true, nil).first, .cli)
        XCTAssertEqual(ways(false, nil).first, .web(.browser(nil)), "Claude Code가 없으면 웹으로만 연결함")
        XCTAssertEqual(ways(true, [.web]), [.web(.browser(.chrome))], "지난번에 쓴 방법으로 바로 들어감")
        XCTAssertEqual(ways(true, [.default, .web]), [.cli])
        XCTAssertEqual(ways(false, [.default]), [.web(.choose)])
        XCTAssertEqual(CodexAccountProvider(preferences: preferences).ways(toSignIn: nil).count, 2)
    }

    func testOrganizationsFoundLaterStayHiddenUntilTheUserShowsThem() async {
        let provider = FakeProvider(.claude)
        provider.logins = [.init(login: .init(kind: .web, reference: "web"), owner: owner("a", "team"))]
        let (manager, monitor) = await manager(provider)
        manager.addHidden([owner("a", "team"), owner("a", "home")], service: .claude)
        provider.logins.append(.init(login: .init(kind: .web, reference: "web"), owner: owner("a", "home")))
        await manager.find()
        XCTAssertEqual(manager.entries.map(\.isShown), [true, false])
        monitor.stop()
    }

    // MARK: - 지우기와 전환

    func testARemovalThatNoLongerFitsIsRefused() async {
        let provider = FakeProvider(.codex)
        provider.logins = [.init(login: .init(kind: .folder, reference: "/b"), owner: owner("b", "team"))]
        let (manager, monitor) = await manager(provider)
        let problem = await manager.remove(manager.entries[0], .addedFolder(["/b"]))
        XCTAssertNotNil(problem)
        XCTAssertEqual(provider.removed, [])
        monitor.stop()
    }

    func testADefaultLoginChangedBySomeoneElseIsReportedOnce() async {
        let provider = FakeProvider(.codex)
        provider.logins = [.init(login: .init(kind: .default, reference: "/a"), owner: owner("a", "team"))]
        preferences.change { $0[.codex].expectedDefault = owner("b", "team") }
        let monitor = UsageMonitor(core: UsageCore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(suite), host: FakeHost()))
        let manager = AccountManager(monitor: monitor, preferences: preferences, providers: [provider])
        var messages: [String] = []
        manager.onRevertedSwitch = { messages.append($0) }
        await manager.find()
        await manager.find()
        XCTAssertEqual(messages.count, 1)
        XCTAssertTrue(messages[0].contains("b@example.com"))
        monitor.stop()
    }

    // MARK: - 다시 로그인할 자리

    /// 다시 로그인할 때 공식 CLI에 준 폴더. 앱이 새로 만든 폴더면 nil이 아닌 다른 값이다.
    private func folder(signingInto path: String, as role: CoreLogin.Kind = .folder, _ provider: any AccountProvider) async -> String? {
        let account = CoreAccount(
            id: "a", service: provider.service, name: "a", owner: owner("a", "team"), logins: [.init(kind: role, reference: path)])
        var given: String?
        _ = await provider.signIn(account) { folder in
            given = folder
            return CoreSignInOutcome(kind: .cancelled)
        }
        return given
    }

    func testSigningInAgainGoesToTheFolderAsClaudeCodeKnowsIt() async {
        let provider = ClaudeAccountProvider(
            preferences: preferences, hasClaudeCode: { true },
            slot: { .folderSlot(URL(fileURLWithPath: $0), configDirectoryValue: $0 + "/") })
        let given = await folder(signingInto: "/Users/test/.claude-work", provider)
        XCTAssertEqual(given, "/Users/test/.claude-work/", "다른 표기로 로그인하면 터미널이 보는 항목과 갈라짐")
        let byDefault = await folder(signingInto: "/Users/test/.claude", as: .default, provider)
        XCTAssertNil(byDefault)
    }

    /// ClaudeUsage에서 가져온 폴더에 다시 로그인하면 ClaudeUsage의 로그인이 바뀐다.
    func testSigningInAgainNeverWritesToClaudeUsage() async throws {
        let theirs = AppStoragePaths.applicationSupportDirectory(directoryName: "ClaudeUsage").path + "/codex-accounts/1"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let given = await folder(signingInto: theirs, CodexAccountProvider(preferences: preferences, managedRoot: root))
        XCTAssertEqual(given?.hasPrefix(root.path), true, given ?? "")
        let own = await folder(signingInto: "/Users/test/.codex-work", CodexAccountProvider(preferences: preferences, managedRoot: root))
        XCTAssertEqual(own, "/Users/test/.codex-work")
    }

    // MARK: - 웹 로그인

    func testAWebLoginReplacesTheOldOneOfTheSameAccount() throws {
        let vault = FakeVault()
        let logins = ClaudeWebLogins(suite: suite, vault: vault)
        try logins.save("key-1", owner: owner("a", "personal"), origin: .inApp)
        logins.show([owner("a", "personal"), owner("a", "team")], for: logins.all[0].id)
        try logins.save("key-2", owner: owner("b", "other"), origin: .sessionKey)
        try logins.save("key-3", owner: owner("a", "team", name: "새 이름"), origin: .browser(.chrome))

        XCTAssertEqual(logins.all.count, 2)
        let renewed = try XCTUnwrap(logins.all.last)
        XCTAssertEqual(renewed.organizations.map(\.organizationId), ["personal", "team"])
        XCTAssertEqual(renewed.organizations.last?.organizationName, "새 이름")
        XCTAssertEqual(try logins.sessionKey(for: renewed.id), "key-3")
        XCTAssertEqual(Set(vault.values.values), ["key-2", "key-3"])

        logins.remove(renewed.id)
        XCTAssertEqual(vault.values.values.sorted(), ["key-2"])
    }

    func testAKeyThatCannotBeSavedIsNotListed() {
        let vault = FakeVault()
        vault.isBroken = true
        let logins = ClaudeWebLogins(suite: suite, vault: vault)
        XCTAssertThrowsError(try logins.save("key", owner: owner("a", "team"), origin: .inApp))
        XCTAssertEqual(logins.all, [])
    }

    func testEveryShownOrganizationIsAnAccount() async throws {
        let logins = ClaudeWebLogins(suite: suite, vault: FakeVault())
        try logins.save("key", owner: owner("a", "personal"), origin: .inApp)
        logins.show([owner("a", "personal"), owner("a", "team")], for: logins.all[0].id)
        let provider = ClaudeAccountProvider(preferences: preferences, webLogins: logins)
        let found = await provider.find(AccountPreferences()).filter { $0.login.kind == .web }
        XCTAssertEqual(found.map(\.owner.organizationId), ["personal", "team"])
        XCTAssertEqual(Set(found.map(\.login.reference)), [logins.all[0].id])
    }

    func testAPastedCookieKeepsOnlyTheKey() {
        for text in ["sk-ant-1", " sessionKey=sk-ant-1; other=2", "\"sk-ant-1\"\n"] {
            XCTAssertEqual(ClaudeSessionKey.normalize(text), "sk-ant-1")
        }
    }

    func testALoginWhoseKeyCannotBeDeletedStaysInTheList() throws {
        let vault = FakeVault()
        let logins = ClaudeWebLogins(suite: suite, vault: vault)
        try logins.save("sk-ant-1", owner: owner("a", "team"), origin: .inApp)
        vault.isBroken = true
        XCTAssertFalse(logins.remove(ClaudeWebLogins.id(of: "sk-ant-1")))
        XCTAssertEqual(logins.all.count, 1)
        vault.isBroken = false
        XCTAssertTrue(logins.remove(ClaudeWebLogins.id(of: "sk-ant-1")))
        XCTAssertEqual(logins.all, [])
        XCTAssertEqual(vault.values, [:])
    }

    func testALoginThisVersionDoesNotKnowIsKept() throws {
        let logins = ClaudeWebLogins(suite: suite, vault: FakeVault())
        try logins.save("sk-ant-1", owner: owner("a", "team"), origin: .inApp)
        let key = try XCTUnwrap(defaults.dictionaryRepresentation().keys.first { $0.hasSuffix(".claudeWebLogins") })
        var stored = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key))) as? [[String: Any]])
        stored.append(["id": "web-new", "origin": ["quantum": [String: String]()], "organizations": [Any]()])
        defaults.set(try JSONSerialization.data(withJSONObject: stored), forKey: key)

        XCTAssertEqual(logins.all.count, 1)
        try logins.save("sk-ant-2", owner: owner("b", "team"), origin: .inApp)
        XCTAssertEqual(logins.all.count, 2)
        let after = try JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key))) as? [[String: Any]]
        XCTAssertEqual(after?.count, 3)
    }

    func testChoosingNoVisibleOrganizationChangesNothing() throws {
        let logins = ClaudeWebLogins(suite: suite, vault: FakeVault())
        try logins.save("sk-ant-1", owner: owner("a", "team"), origin: .inApp)
        logins.show([], for: ClaudeWebLogins.id(of: "sk-ant-1"))
        XCTAssertEqual(logins.all.first?.organizations.count, 1)
    }

    // MARK: - 명령어 설치

    func testTheCommandFolderIsMadeWhenNoneCanBeWritten() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let command = root.appendingPathComponent("agentusage")
        try Data("#!/bin/sh\n".utf8).write(to: command)
        let personal = root.appendingPathComponent(".local/bin")
        let installer = CommandInstaller(command: command, directories: [root.appendingPathComponent("none"), personal])
        XCTAssertEqual(installer.install(), .installed(personal.appendingPathComponent("agentusage")))
        XCTAssertNotNil(installer.installed.flatMap(CommandInstaller.pathNote))
    }

    func testTheReleasedAppTakesOverTheLinkOfTheStagingApp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let bin = root.appendingPathComponent("bin")
        let commands = ["AgentUsage-stg.app", "AgentUsage.app"].map { root.appendingPathComponent("\($0)/agentusage") }
        for directory in commands.map({ $0.deletingLastPathComponent() }) + [bin] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        for command in commands { try Data("#!/bin/sh\n".utf8).write(to: command) }
        let link = bin.appendingPathComponent("agentusage")
        let staging = CommandInstaller(command: commands[0], replacesStaging: false, directories: [bin])
        let released = CommandInstaller(command: commands[1], replacesStaging: true, directories: [bin])
        XCTAssertEqual(staging.install(), .installed(link))
        XCTAssertEqual(released.install(), .installed(link))
        XCTAssertEqual(released.installed, link)
        XCTAssertEqual(staging.install(), .occupied(link))

        // 지운 앱의 링크는 바꾸고, 끊긴 것이라도 다른 제품의 링크는 그대로 둔다.
        try FileManager.default.removeItem(at: commands[1])
        XCTAssertEqual(staging.install(), .installed(link))
        for target in ["/opt/other/agentusage", "../other/agentusage"] {
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
            XCTAssertEqual(staging.install(), .occupied(link))
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target)
        }
    }

    func testTheCommandIsLinkedWithoutTouchingAnotherOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let (first, second) = (root.appendingPathComponent("first"), root.appendingPathComponent("second"))
        for directory in [first, second] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let command = root.appendingPathComponent("agentusage")
        try Data("#!/bin/sh\n".utf8).write(to: command)
        let installer = CommandInstaller(command: command, directories: [root.appendingPathComponent("none"), first, second])
        XCTAssertNil(installer.installed)
        XCTAssertEqual(installer.install(), .installed(first.appendingPathComponent("agentusage")))
        XCTAssertEqual(installer.installed, first.appendingPathComponent("agentusage"))

        let foreign = second.appendingPathComponent("agentusage")
        try Data("다른 명령".utf8).write(to: foreign)
        XCTAssertEqual(CommandInstaller(command: command, directories: [second]).install(), .occupied(foreign))
        CommandInstaller(command: command, directories: [first, second]).uninstall()
        XCTAssertNil(installer.installed)
        XCTAssertEqual(try String(contentsOf: foreign, encoding: .utf8), "다른 명령")
    }
}

@MainActor
final class FakeProvider: AccountProvider {
    let service: UsageService
    var logins: [CoreFound] = []
    var removals: [String: LoginRemoval] = [:]
    var removed: [LoginRemoval] = []
    var ways: [LoginWay] = [.cli]
    /// 로그인한 뒤 앱이 확인하는 일. 쓸 수 없으면 글을 준다.
    var onSignedIn: () async -> String? = { nil }
    /// 찾는 데 걸리는 시간
    var searchTime = Duration.zero
    private(set) var signedIn: [CoreAccount?] = []

    init(_ service: UsageService) { self.service = service }

    func find(_ preferences: AccountPreferences) async -> [CoreFound] {
        if searchTime > .zero { try? await Task.sleep(for: searchTime) }
        return logins
    }
    func ways(toSignIn account: CoreAccount?) -> [LoginWay] { ways }
    func signIn(_ account: CoreAccount?, run: LoginRun) async -> LoginResult {
        signedIn.append(account)
        let result = await run(nil).result
        guard case .finished = result else { return result }
        if let problem = await onSignedIn() { return .failed(problem) }
        return Task.isCancelled ? .cancelled : .finished()
    }
    func removal(of account: CoreAccount) -> LoginRemoval? { removals[account.id] }
    func remove(_ removal: LoginRemoval, of account: CoreAccount) async -> String? {
        removed.append(removal)
        return nil
    }
}

final class FakeVault: ClaudeSessionKeyVault, @unchecked Sendable {
    var values: [String: String] = [:]
    var isBroken = false

    func saveString(_ value: String, account: String) throws {
        if isBroken { throw ClaudeKeychainStoreError.unexpectedStatus(errSecItemNotFound) }
        values[account] = value
    }
    func loadString(account: String) throws -> String? { values[account] }
    func delete(account: String) throws {
        if isBroken { throw ClaudeKeychainStoreError.unexpectedStatus(errSecItemNotFound) }
        values[account] = nil
    }
}
