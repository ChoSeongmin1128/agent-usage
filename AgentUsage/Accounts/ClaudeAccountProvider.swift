import Foundation

/// Claude 계정: 기본 Claude Code 로그인, 다른 폴더(CLAUDE_CONFIG_DIR)와 앱 전용 폴더의 Claude Code 로그인, 앱에 저장한 웹 로그인.
@MainActor
final class ClaudeAccountProvider: AccountProvider {
    let service = UsageService.claude
    private let managedLogin: ManagedClaudeLogin
    private let webLogins: ClaudeWebLogins
    private let folders: AddedFolders
    private weak var host: (any AccountProviderHost)?
    /// 지난번에 찾은 기본 로그인. 키체인을 잠깐 확인하지 못해도 로그아웃한 것으로 보지 않는다.
    private var defaultLogin: CoreFound?
    /// 로그인마다 조직을 마지막으로 확인한 때
    private var organizationsFoundAt: [String: Date] = [:]
    private let hasClaudeCode: () -> Bool
    private let slot: (String) async -> ClaudeCodeLoginSlot

    init(
        preferences: AccountPreferenceStore = AccountPreferenceStore(), webLogins: ClaudeWebLogins = .shared,
        hasClaudeCode: @escaping () -> Bool = { ClaudeCodeCLI.executable() != nil },
        slot: @escaping (String) async -> ClaudeCodeLoginSlot = { await ClaudeLoginFolder.slot($0) }
    ) {
        self.hasClaudeCode = hasClaudeCode
        self.slot = slot
        self.webLogins = webLogins
        folders = AddedFolders(service: .claude, preferences: preferences)
        managedLogin = ManagedClaudeLogin(preferences: preferences)
    }

    func attach(_ host: any AccountProviderHost) {
        self.host = host
        managedLogin.host = host
    }

    func cleanUp() async { await managedLogin.clean() }
    func stop() async { managedLogin.stop() }
    func logOutEverything() async -> [String] { await managedLogin.disconnectAll() }

    // MARK: - 찾기

    func find(_ preferences: AccountPreferences) async -> [CoreFound] {
        let web = webLogins.all.flatMap { login in
            login.organizations.map {
                CoreFound(login: .init(kind: .web, reference: login.id), owner: $0)
            }
        }
        let known = defaultLogin
        let found = await Task.detached(priority: .utility) {
            var result: [CoreFound] = []
            switch await ClaudeCodeLoginDetector.defaultLogin() {
            case .found(let login): result.append(login)
            case .unreadable: result += known.map { [$0] } ?? []
            case .none: break
            }
            result += web
            for (path, owner) in preferences.managedClaudeLogins.sorted(by: { $0.key < $1.key })
            where ClaudeLoginFolder.isManaged(path) && owner.key != nil {
                result.append(.init(login: .init(kind: .managed, reference: path), owner: owner))
            }
            var seen: Set<String> = []
            for path in ClaudeLoginFolder.siblings().map(\.path) + preferences[.claude].directories
            where seen.insert(path).inserted && !ClaudeLoginFolder.isManaged(path) {
                guard let owner = ClaudeCodeLoginSlot.folderSlot(URL(fileURLWithPath: path)).owner() else { continue }
                result.append(.init(login: .init(kind: .folder, reference: path), owner: owner))
            }
            return result
        }.value
        defaultLogin = found.first { $0.login.kind == .default }
        return found
    }

    // MARK: - 로그인

    /// Claude Code를 쓰지 않는 사람은 웹 로그인으로만 연결할 수 있다.
    func ways(toSignIn account: CoreAccount?) -> [LoginWay] {
        guard let account else {
            let others: [LoginWay] = [
                .web(.browser(nil)), .web(.inApp), .web(.sessionKey), .folder(variable: "CLAUDE_CONFIG_DIR"),
            ]
            return (hasClaudeCode() ? [.cli] : []) + others
        }
        let web = account.login(.web).flatMap { login in webLogins.all.first { $0.id == login.reference } }
        // 같은 계정에 로그인이 여럿이면 CLI가 먼저 읽힌다.
        if hasClaudeCode(), account.logins.contains(where: { $0.kind != .web }) { return [.cli] }
        return [.web(web.map(\.origin.start) ?? .choose)]
    }

    func signIn(_ account: CoreAccount?, run: LoginRun) async -> LoginResult {
        // 사용자가 만든 로그인은 그 자리에 다시 로그인해 터미널에서도 풀리게 한다.
        if let account, managedLogin.login(of: account) == nil {
            if account.isDefaultLogin { return await run(nil).result }
            if let folder = await usersFolder(of: account) { return await run(folder).result }
        }
        return await managedLogin.signIn(account, run: run)
    }

    /// 사용자가 만든 폴더를 Claude Code에 준 표기. ClaudeUsage의 폴더거나 표기를 모르면 쓰지 않는다.
    private func usersFolder(of account: CoreAccount) async -> String? {
        guard let path = account.login(.folder)?.reference, !ClaudeUsageImport.ownsFolder(path) else { return nil }
        return await slot(path).cliConfigDirectoryValue
    }

    /// 웹 로그인 하나로 여러 조직을 본다. 새로 찾은 조직은 숨긴 채로 두고 사용자가 켜게 한다.
    func findOrganizations() async {
        for login in webLogins.all
        where Date.now.timeIntervalSince(organizationsFoundAt[login.id] ?? .distantPast) > 3_600 {
            organizationsFoundAt[login.id] = .now
            guard let key = try? webLogins.sessionKey(for: login.id),
                let found = try? await UsageCore.shared.webOrganizations(session: key, known: login.organizations.first)
            else { continue }
            let known = Set(login.organizations.map(\.key))
            let new = found.filter { $0.key != nil && !known.contains($0.key) }
            guard !new.isEmpty else { continue }
            host?.addHidden(new, service: .claude)
            webLogins.show(login.organizations + new, for: login.id)
            await host?.find()
        }
    }

    // MARK: - 지우기

    func removal(of account: CoreAccount) -> LoginRemoval? {
        if managedLogin.login(of: account) != nil { return .managedClaude }
        if let web = account.login(.web) { return .webLogin(reference: web.reference) }
        return folders.removal(of: account)
    }

    func remove(_ removal: LoginRemoval, of account: CoreAccount) async -> String? {
        switch removal {
        case .managedClaude:
            return await managedLogin.disconnect(account) ? nil : String(localized: "로그인을 지우지 못했습니다. 다시 시도하세요.")
        case .webLogin(let reference):
            return webLogins.remove(reference) ? nil : String(localized: "키체인에서 로그인을 지우지 못했습니다. 다시 시도하세요.")
        case .addedFolder(let paths): folders.remove(paths)
        case .managedCodex: break
        }
        return nil
    }
}

/// Claude Code 로그인이 든 폴더
nonisolated enum ClaudeLoginFolder {
    /// 폴더 로그인의 실제 Keychain 항목을 찾는다. 다른 폴더의 항목은 후보에서 뺀다.
    static func slot(
        _ path: String, keychain: ClaudeCodeKeychain = .system,
        tokenOwner: @escaping ClaudeCodeFolderKeychain.TokenOwner = ClaudeLoginOwner.cached()
    ) async -> ClaudeCodeLoginSlot {
        let directory = URL(fileURLWithPath: path)
        if isManaged(path) { return .folderSlot(directory, configDirectoryValue: path) }
        let others = siblings().filter { $0.standardizedFileURL.path != directory.standardizedFileURL.path }
        return await ClaudeCodeFolderKeychain.resolve(
            directory, excluding: others, keychain: keychain, tokenOwner: tokenOwner)
    }

    /// `~/.claude-이름`처럼 기본 폴더 옆에 둔 CLAUDE_CONFIG_DIR 폴더
    static func siblings(home: URL = FileManager.default.realHomeDirectory) -> [URL] {
        let entries =
            (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: [.isDirectoryKey]))
            ?? []
        return entries.filter { url in
            let name = url.lastPathComponent
            return (name.hasPrefix(".claude-") || name.hasPrefix(".claude_"))
                && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        .sorted { $0.path < $1.path }
    }

    /// 앱이 만든 폴더의 자리인지. 이름만 본다.
    static func isManaged(_ path: String, root: URL = AppStoragePaths.claudeAccountsDirectory()) -> Bool {
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        return directory.path == path && directory.deletingLastPathComponent().path == root.standardizedFileURL.path
            && UUID(uuidString: directory.lastPathComponent) != nil
    }

    /// 링크로 다른 곳을 가리키지 않는 앱 폴더인지. 로그인을 쓰거나 지우기 전에 본다.
    static func ownsManaged(_ directory: URL) -> Bool {
        guard isManaged(directory.path) else { return false }
        let root = directory.deletingLastPathComponent()
        return root.resolvingSymlinksInPath().path == root.path
            && directory.resolvingSymlinksInPath().path == directory.path
    }

    static func makeManaged() throws -> URL {
        let root = AppStoragePaths.claudeAccountsDirectory().standardizedFileURL
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw UsageAccountFetchError.unavailable
        }
        return root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
}
