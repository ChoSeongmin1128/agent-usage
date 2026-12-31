import Foundation

/// Codex 계정: 기본 로그인(`~/.codex`, CLI와 ChatGPT 앱이 함께 씀), 다른 CODEX_HOME 폴더, 앱이 만든 계정 폴더.
@MainActor
final class CodexAccountProvider: AccountProvider {
    let service = UsageService.codex
    private weak var host: (any AccountProviderHost)?
    private let folders: AddedFolders
    private let managedRoot: URL
    /// 로그인하고 있는 폴더. 다 확인하기 전에는 계정으로 보지 않는다.
    private var unfinished: Set<String> = []

    init(
        preferences: AccountPreferenceStore = AccountPreferenceStore(),
        managedRoot: URL = AppStoragePaths.codexAccountsDirectory()
    ) {
        folders = AddedFolders(service: .codex, preferences: preferences)
        self.managedRoot = managedRoot
    }

    func find(_ preferences: AccountPreferences) async -> [CoreFound] {
        let (added, managedRoot, unfinished) = (preferences[.codex].directories, managedRoot, unfinished)
        return await Task.detached(priority: .utility) {
            let defaultHome = CodexAuthFile.defaultHome
            let homes = CodexHomeAccount.discoverHomes(managedRoot: managedRoot).map(\.path) + added
            var result: [CoreFound] = []
            if let owner = CodexHomeAccount.owner(home: defaultHome) {
                result.append(.init(login: .init(kind: .default, reference: defaultHome.path), owner: owner))
            }
            var seen: Set<String> = [defaultHome.path]
            for path in homes where !unfinished.contains(path) && seen.insert(path).inserted {
                guard let owner = CodexHomeAccount.owner(home: URL(fileURLWithPath: path)) else { continue }
                let isManaged = Self.isManaged(path, in: managedRoot)
                result.append(.init(login: .init(kind: isManaged ? .managed : .folder, reference: path), owner: owner))
            }
            return result
        }.value
    }

    func attach(_ host: any AccountProviderHost) { self.host = host }

    func ways(toSignIn account: CoreAccount?) -> [LoginWay] {
        account == nil ? [.cli, .folder(variable: "CODEX_HOME")] : [.cli]
    }

    func signIn(_ account: CoreAccount?, run: LoginRun) async -> LoginResult {
        // 사용자가 만든 로그인은 그 자리에 다시 로그인해 터미널에서도 풀리게 한다.
        if let account, managedFolders(of: account).isEmpty {
            if account.isDefaultLogin { return await run(nil).result }
            if let folder = account.login(.folder)?.reference, !ClaudeUsageImport.ownsFolder(folder) {
                return await run(folder).result
            }
        }
        let folder = managedRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            return .failed(String(localized: "계정 폴더를 만들지 못했습니다."))
        }
        unfinished.insert(folder.path)
        defer { unfinished.remove(folder.path) }
        var result = await run(folder.path).result
        if case .finished = result { result = await connect(folder, replacing: account) }
        if case .finished = result { return result }
        try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        return result
    }

    /// 새로 로그인한 폴더의 주인을 보고, 다시 로그인한 계정이나 같은 계정의 예전 앱 폴더를 휴지통으로 옮긴다.
    func connect(_ home: URL, replacing account: CoreAccount?) async -> LoginResult {
        guard let owner = CodexHomeAccount.owner(home: home) else {
            return .failed(String(localized: "로그인한 계정을 확인하지 못했습니다."))
        }
        if let refusal = host?.refusal(of: owner, expected: account, service: .codex) { return .failed(refusal) }
        guard !Task.isCancelled else { return .cancelled }
        for folder in CodexHomeAccount.discoverHomes(managedRoot: managedRoot)
        where Self.isManaged(folder.path, in: managedRoot) && folder.path != home.path {
            guard let revision = CodexHomeAccount.managedLoginRevision(home: folder, root: managedRoot),
                account?.logins.contains(where: { $0.reference == folder.path }) == true
                    || owner.key != nil && revision.owner.key == owner.key
            else { continue }
            _ = CodexHomeAccount.trashManagedLogin(home: folder, root: managedRoot, expected: revision)
        }
        unfinished.remove(home.path)
        await host?.connected(owner, service: .codex)
        return .finished(owner)
    }

    func cleanUp() async {
        for location in CodexHomeAccount.recoverManagedLoginMoves(root: managedRoot) {
            Logger.warning(String(localized: "Codex: 옮기다 만 로그인 폴더가 남아 있음: \(location.lastPathComponent)"))
        }
    }

    func removal(of account: CoreAccount) -> LoginRemoval? {
        let managed = managedFolders(of: account)
        return managed.isEmpty ? folders.removal(of: account) : .managedCodex(managed)
    }

    func remove(_ removal: LoginRemoval, of account: CoreAccount) async -> String? {
        if case .addedFolder(let paths) = removal { folders.remove(paths) }
        guard case .managedCodex(let managed) = removal else { return nil }
        for folder in managed {
            guard let revision = CodexHomeAccount.managedLoginRevision(home: folder, root: managedRoot),
                revision.owner.key == account.owner.key
            else { return String(localized: "그사이 로그인이 바뀌었습니다. 목록에서 다시 확인하세요.") }
            switch CodexHomeAccount.trashManagedLogin(home: folder, root: managedRoot, expected: revision) {
            case .moved: continue
            case .changed: return String(localized: "그사이 로그인이 바뀌었습니다. 목록에서 다시 확인하세요.")
            case .failed: return String(localized: "로그인 폴더를 휴지통으로 옮기지 못했습니다. 다시 시도하세요.")
            case .retained(let location): return String(localized: "원래 자리로 돌려놓지 못한 폴더가 여기에 남아 있습니다.\n\(location.path)")
            }
        }
        return nil
    }

    private func managedFolders(of account: CoreAccount) -> [URL] {
        account.logins.filter { $0.kind == .managed }.map { URL(fileURLWithPath: $0.reference, isDirectory: true) }
    }

    private nonisolated static func isManaged(_ path: String, in root: URL) -> Bool {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        return ![".", ".."].contains(folder.lastPathComponent) && folder.deletingLastPathComponent().path == root.path
    }
}
