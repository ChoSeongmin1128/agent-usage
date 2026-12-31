import CryptoKit
import Foundation

/// 앱에 저장한 claude.ai 로그인 하나. 세션 키는 Keychain에 따로 둔다.
nonisolated struct ClaudeWebLogin: Codable, Equatable, Identifiable, Sendable {
    enum Origin: Codable, Equatable, Sendable {
        case browser(ClaudeBrowserFamily)
        case inApp, sessionKey

        /// 다시 로그인할 때는 지난번에 쓴 방법으로 바로 들어간다. 세션 키는 다른 방법을 다시 고르게 한다.
        var start: WebLoginStart {
            switch self {
            case .browser(let family): .browser(family)
            case .inApp: .inApp
            case .sessionKey: .choose
            }
        }
    }

    /// 세션 키의 지문에서 만든다. 다시 로그인하면 바뀐다.
    let id: String
    var origin: Origin
    /// 이 로그인으로 보일 조직. 로그인한 계정은 모두 같다.
    var organizations: [CoreOwner]
}

/// claude.ai 로그인 목록. 계정 하나에 로그인 하나만 둔다.
nonisolated final class ClaudeWebLogins: Sendable {
    static let shared = ClaudeWebLogins()

    private static let key = "AgentUsage.claudeWebLogins"
    private let suite: String?
    private let vault: any ClaudeSessionKeyVault

    /// `suite`가 nil이면 앱 설정에 저장한다.
    init(suite: String? = nil, vault: any ClaudeSessionKeyVault = ClaudeKeychainStore.shared) {
        self.suite = suite
        self.vault = vault
    }

    private var defaults: UserDefaults { suite.flatMap(UserDefaults.init) ?? .standard }

    var all: [ClaudeWebLogin] { stored.compactMap(Self.login) }

    /// 저장된 그대로. 이 판이 모르는 로그인도 다시 저장할 때 잃지 않게 한다.
    private var stored: [Any] {
        defaults.data(forKey: Self.key).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] } ?? []
    }

    private static func login(_ value: Any) -> ClaudeWebLogin? {
        (try? JSONSerialization.data(withJSONObject: value)).flatMap {
            try? JSONDecoder().decode(ClaudeWebLogin.self, from: $0)
        }
    }

    func sessionKey(for id: String) throws -> String? {
        try vault.loadString(account: ClaudeKeychainStore.accountName(for: id))
    }

    /// 같은 계정의 예전 로그인이 있으면 보이던 조직을 이어받고 예전 키를 지운다.
    func save(_ sessionKey: String, owner: CoreOwner, origin: ClaudeWebLogin.Origin) throws {
        let id = Self.id(of: sessionKey)
        let previous = all.filter { $0.organizations.first?.accountId == owner.accountId }
        var organizations = previous.flatMap(\.organizations)
        if let index = organizations.firstIndex(where: { $0.key == owner.key }) {
            organizations[index] = owner
        } else {
            organizations.append(owner)
        }
        // 목록에 올리기 전에 키부터 저장해, 읽을 수 없는 로그인이 목록에 남지 않게 한다.
        try vault.saveString(sessionKey, account: ClaudeKeychainStore.accountName(for: id))
        let kept = all.filter { login in login.id != id && !previous.contains(login) }
        store(kept + [ClaudeWebLogin(id: id, origin: origin, organizations: organizations)])
        for login in previous where login.id != id { deleteKey(of: login.id) }
    }

    /// 키를 지우지 못하면 다시 지울 수 있게 목록에 남긴다.
    func remove(_ id: String) -> Bool {
        guard deleteKey(of: id) else { return false }
        store(all.filter { $0.id != id })
        return true
    }

    func show(_ organizations: [CoreOwner], for id: String) {
        // 조직이 없는 로그인은 화면에 나오지 않아 지울 수도 없다.
        guard !organizations.isEmpty else { return }
        store(
            all.map { login in
                guard login.id == id else { return login }
                return ClaudeWebLogin(id: login.id, origin: login.origin, organizations: organizations)
            })
    }

    static func id(of sessionKey: String) -> String { "web-\(ClaudeSessionKey.fingerprint(sessionKey).prefix(16))" }

    private func store(_ logins: [ClaudeWebLogin]) {
        let unknown = stored.filter { Self.login($0) == nil }
        guard let data = try? JSONEncoder().encode(logins),
            let known = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return }
        defaults.set(try? JSONSerialization.data(withJSONObject: known + unknown), forKey: Self.key)
    }

    @discardableResult
    private func deleteKey(of id: String) -> Bool {
        do {
            try vault.delete(account: ClaudeKeychainStore.accountName(for: id))
            return true
        } catch {
            Logger.warning(String(localized: "Claude: 쓰지 않는 세션 키를 지우지 못함"))
            return false
        }
    }
}

nonisolated protocol ClaudeSessionKeyVault: Sendable {
    func saveString(_ value: String, account: String) throws
    func loadString(account: String) throws -> String?
    func delete(account: String) throws
}

nonisolated enum ClaudeSessionKey {
    /// 키 자체를 적지 않고 같은 키인지 견주는 값
    static func fingerprint(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 쿠키 문자열(`sessionKey=...; ...`)이나 따옴표로 감싼 값을 붙여 넣어도 키만 남긴다.
    static func normalize(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prefix = value.range(of: "sessionKey=", options: [.anchored, .caseInsensitive]) {
            value = String(value[prefix.upperBound...])
        }
        value = String(value.prefix { $0 != ";" }).trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }
}
