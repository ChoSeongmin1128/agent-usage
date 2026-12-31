import Foundation

/// Claude Code가 앱 전용 폴더에 로그인하게 하고, 연결을 끊은 폴더는 로그아웃한 뒤 휴지통으로 옮긴다.
@MainActor
final class ManagedClaudeLogin {
    weak var host: (any AccountProviderHost)?

    private let preferences: AccountPreferenceStore
    /// 로그인하고 있는 폴더. 정리하지 않는다.
    private var directory: URL?
    private var isCleaning = false
    private var needsAnotherCleaning = false
    private var isStopped = false

    init(preferences: AccountPreferenceStore) {
        self.preferences = preferences
    }

    func stop() { isStopped = true }

    // MARK: - 로그인

    /// - Parameter expected: 다시 로그인하는 계정. 새 계정이면 nil이다.
    func signIn(_ expected: CoreAccount?, run: LoginRun) async -> LoginResult {
        guard !isStopped, directory == nil, let directory = try? ClaudeLoginFolder.makeManaged() else {
            return .failed(String(localized: "로그인을 시작하지 못했습니다."))
        }
        self.directory = directory
        defer {
            self.directory = nil
            Task { await clean() }
        }
        guard await ClaudeCodeCLI.prepareManaged(directory), registerAttempt(directory) else {
            return .failed(String(localized: "Claude Code를 실행하지 못했습니다."))
        }
        let result = await run(directory.path).result
        guard case .finished = result else { return result }
        let owner: CoreOwner
        do {
            owner = try await Self.owner(of: directory)
        } catch UsageAccountFetchError.needsPermission {
            return .failed(String(localized: "키체인에서 로그인을 읽지 못했습니다."))
        } catch {
            return .failed(String(localized: "로그인한 계정을 확인하지 못했습니다."))
        }
        // 쓰지 않기로 하면 로그아웃할 수 있게 주인을 적어 둔다.
        preferences.change { $0.retiringManagedClaudeLogins[directory.path] = owner }
        if let refusal = host?.refusal(of: owner, expected: expected, service: .claude) {
            return .failed(refusal)
        }
        guard !isStopped, !Task.isCancelled else { return .cancelled }
        keep(directory, owner)
        self.directory = nil
        await host?.connected(owner, service: .claude)
        return .finished(owner)
    }

    /// 로그인한 폴더의 주인을 서버에 확인하고, 확인하는 사이 로그인이 바뀌지 않았는지 본다.
    private static func owner(of directory: URL) async throws -> CoreOwner {
        guard let status = await ClaudeCodeCLI.managedStatus(directory), ClaudeLoginFolder.ownsManaged(directory) else {
            throw UsageAccountFetchError.accountChanged
        }
        let slot = ClaudeCodeLoginSlot.folderSlot(directory, configDirectoryValue: directory.path)
        guard case .credential(let credential) = await slot.currentCredential(interactive: true), !credential.isExpired
        else { throw UsageAccountFetchError.needsPermission }
        let owner = try await ClaudeLoginOwner.ofToken(credential.accessToken)
        guard owner.key != nil, owner.email != nil, owner.organizationName != nil,
            CoreOwner(email: status.email).accepts(owner),
            case .credential(let current) = await slot.currentCredential(interactive: false), current == credential
        else { throw UsageAccountFetchError.accountChanged }
        return owner
    }

    private func keep(_ directory: URL, _ owner: CoreOwner) {
        preferences.change { preferences in
            for (path, previous) in preferences.managedClaudeLogins where previous.key == owner.key {
                preferences.managedClaudeLogins[path] = nil
                preferences.retiringManagedClaudeLogins[path] = previous
            }
            preferences.managedClaudeLogins[directory.path] = owner
            preferences.retiringManagedClaudeLogins[directory.path] = nil
        }
    }

    // MARK: - 연결 끊기와 정리

    /// 앱이 만든 이 계정의 로그인을 끊는다. 다른 로그인이 남아 있으면 계정은 목록에 남는다.
    func disconnect(_ account: CoreAccount) async -> Bool {
        guard let login = login(of: account) else { return false }
        preferences.change {
            $0.retiringManagedClaudeLogins[login.reference] = $0.managedClaudeLogins.removeValue(
                forKey: login.reference)
        }
        await host?.find()
        // 정리가 실패해도 끊은 연결을 되살리지 않는다. 다음 실행에서 다시 정리한다.
        await clean()
        return true
    }

    /// 앱이 만든 로그인을 모두 끊고 로그아웃한다. 하지 못한 계정의 이름을 돌려준다.
    func disconnectAll() async -> [String] {
        preferences.change { preferences in
            preferences.retiringManagedClaudeLogins.merge(preferences.managedClaudeLogins) { _, connected in connected }
            preferences.managedClaudeLogins = [:]
        }
        await clean()
        return preferences.current.retiringManagedClaudeLogins.values.compactMap(\.email).sorted()
    }

    func login(of account: CoreAccount) -> CoreLogin? {
        guard account.service == .claude, let owner = account.owner.key else { return nil }
        let connected = preferences.current.managedClaudeLogins
        return account.logins.first {
            $0.kind == .managed && connected[$0.reference]?.key == owner
        }
    }

    func clean() async {
        guard !isStopped else { return }
        guard !isCleaning else {
            needsAnotherCleaning = true
            return
        }
        isCleaning = true
        defer { isCleaning = false }
        repeat {
            needsAnotherCleaning = false
            for (path, owner) in preferences.current.retiringManagedClaudeLogins {
                func isRetired() -> Bool {
                    let current = preferences.current
                    return !isStopped && current.managedClaudeLogins[path] == nil && directory?.path != path
                        && current.retiringManagedClaudeLogins[path] == owner
                }
                guard isRetired() else { continue }
                let retired = CoreFound(login: .init(kind: .managed, reference: path), owner: owner)
                if owner.key != nil,
                    let account = UsageRules.accounts([.claude: [retired]], preferences.current.accountSettings).entries
                        .first?.account
                {
                    await host?.waitUntilIdle(account.id)
                }
                guard isRetired() else { continue }
                if await Self.retire(URL(fileURLWithPath: path), expected: owner) {
                    preferences.change { $0.retiringManagedClaudeLogins[path] = nil }
                } else {
                    Logger.warning(String(localized: "Claude: 쓰지 않는 로그인 폴더를 정리하지 못함"))
                }
            }
        } while needsAnotherCleaning && !isStopped
    }

    private static func retire(_ directory: URL, expected: CoreOwner) async -> Bool {
        guard ClaudeLoginFolder.ownsManaged(directory) else { return false }
        guard FileManager.default.fileExists(atPath: directory.path) else { return true }
        guard let fingerprint = fingerprint(of: directory) else { return false }
        let slot = ClaudeCodeLoginSlot.folderSlot(directory, configDirectoryValue: directory.path)
        let hasMarker = hasAttemptMarker(directory, fingerprint: fingerprint)
        guard expected.key != nil || hasMarker,
            await ClaudeCodeCLI.logoutManaged(
                configDirectory: directory,
                validateSlot: { status in
                    guard Self.fingerprint(of: directory) == fingerprint else { return false }
                    guard let owner = expected.key else {
                        return hasAttemptMarker(directory, fingerprint: fingerprint)
                    }
                    let actual = slot.owner()
                    if status.isEmpty(in: directory.path) { return hasMarker || actual?.key == owner }
                    guard let actual, actual.key == owner else { return false }
                    return CoreOwner(email: status.email).accepts(actual)
                }),
            Self.fingerprint(of: directory) == fingerprint
        else { return false }
        return (try? FileManager.default.trashItem(at: directory, resultingItemURL: nil)) != nil
    }

    // MARK: - 만들던 폴더 표시

    private static let attemptMarkerName = ".agentusage-login-attempt"

    private static func fingerprint(of directory: URL) -> String? {
        guard ClaudeLoginFolder.ownsManaged(directory),
            let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path),
            attributes[.type] as? FileAttributeType == .typeDirectory,
            let device = attributes[.systemNumber] as? NSNumber,
            let inode = attributes[.systemFileNumber] as? NSNumber
        else { return nil }
        return "\(device)-\(inode)"
    }

    private static func hasAttemptMarker(_ directory: URL, fingerprint: String) -> Bool {
        let marker = directory.appendingPathComponent(attemptMarkerName)
        guard let values = try? marker.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink == false
        else { return false }
        return (try? Data(contentsOf: marker)) == Data(fingerprint.utf8)
    }

    /// 로그인 도중 앱이 끝나도 다음 실행에서 이 폴더를 찾아 정리하게 한다.
    private func registerAttempt(_ directory: URL) -> Bool {
        guard !isStopped, let fingerprint = Self.fingerprint(of: directory),
            (try? Data(fingerprint.utf8).write(
                to: directory.appendingPathComponent(Self.attemptMarkerName), options: .withoutOverwriting)) != nil
        else { return false }
        preferences.change { $0.retiringManagedClaudeLogins[directory.path] = .init() }
        return true
    }
}
