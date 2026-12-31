import Foundation
import Security

/// Claude Code Keychain 항목 읽기. 기본은 `/usr/bin/security`로 확인 창 없이 읽으며, 그 도구로 못 할 때만
/// 앱이 직접 접근한다(macOS가 암호를 묻는다). 테스트는 실제 Keychain 대신 바꿔 넣는다.
nonisolated struct ClaudeCodeKeychain: Sendable {
    var read: @Sendable (_ service: String) async -> ClaudeCodeKeychainCLI.Outcome
    var readInteractively: @Sendable (_ service: String, _ reason: String) -> KeychainAccessPreflight.ReadOutcome
    /// Claude Code 로그인 항목 이름. 비밀 값은 읽지 않는다. 확인하지 못하면 nil이다.
    var credentialServiceNames: @Sendable () async -> [String]? = { nil }
    var accountName: @Sendable (_ service: String) async -> String? = { _ in nil }

    static let system = ClaudeCodeKeychain(
        read: { await ClaudeCodeKeychainCLI.read(service: $0) },
        readInteractively: { service, reason in
            KeychainAccessPreflight.readGenericPasswordInteractively(
                service: service, account: nil, localizedReason: reason)
        },
        credentialServiceNames: { await ClaudeCodeKeychainCLI.credentialServiceNames() },
        accountName: { await ClaudeCodeKeychainCLI.accountName(service: $0) })

    /// Keychain에 항목이 없는 것으로 동작한다.
    static let none = ClaudeCodeKeychain(
        read: { _ in .notFound }, readInteractively: { _, _ in .notFound })
}

/// Claude Code 로그인 한 벌이 있는 곳: 자격 증명(Keychain 항목 또는 파일)과 `.claude.json`의 계정 정보.
/// 기본 로그인은 `~/.claude`와 홈의 `.claude.json`, 다른 폴더(CLAUDE_CONFIG_DIR)는 그 폴더 안을 쓴다.
nonisolated struct ClaudeCodeLoginSlot: Equatable, Sendable {
    enum CredentialRead: Equatable, Sendable {
        case credential(ClaudeCodeOAuthCredential)
        case needsPermission
        case missing
    }

    /// Keychain 항목을 어떻게 찾았는지. Claude Code는 CLAUDE_CONFIG_DIR 원문으로 항목 이름을 정한다.
    enum KeychainMatch: Equatable, Sendable {
        /// CLAUDE_CONFIG_DIR 없이 실행한 기본 로그인
        case defaultLogin
        /// 이 원문을 CLAUDE_CONFIG_DIR로 준 Claude Code가 쓰는 항목
        case configDirectoryValue(String)
        /// 원문은 모르고 토큰 주인이 이 폴더 계정과 같은 항목. `claude`로 갱신할 수 없고 전환에도 쓰지 않는다.
        case accountOwner
    }

    let configDirectory: URL
    let profileFile: URL
    let keychainService: String
    let keychainMatch: KeychainMatch

    static func defaultSlot(home: URL = FileManager.default.realHomeDirectory) -> Self {
        let directory = home.appendingPathComponent(".claude", isDirectory: true)
        return Self(
            configDirectory: directory, profileFile: home.appendingPathComponent(".claude.json"),
            keychainService: ClaudeCodeCredentialFormat.defaultKeychainService, keychainMatch: .defaultLogin)
    }

    /// 경로를 정리한 표기로 계산한 이름. 실제로 쓰인 표기는 `ClaudeCodeFolderKeychain.resolve`가 찾는다.
    static func folderSlot(_ directory: URL, home: URL = FileManager.default.realHomeDirectory) -> Self {
        folderSlot(directory, configDirectoryValue: directory.standardizedFileURL.path)
    }

    static func folderSlot(_ directory: URL, configDirectoryValue: String) -> Self {
        Self(
            configDirectory: directory, profileFile: directory.appendingPathComponent(".claude.json"),
            keychainService: ClaudeCodeCredentialFormat.scopedKeychainServiceName(
                configDirectoryValue: configDirectoryValue),
            keychainMatch: .configDirectoryValue(configDirectoryValue))
    }

    /// CLI에 넘길 CLAUDE_CONFIG_DIR 원문. 기본 로그인은 넘기지 않는다(넘기면 Keychain 이름이 달라진다).
    var cliConfigDirectoryValue: String? {
        if case .configDirectoryValue(let value) = keychainMatch { return value }
        return nil
    }

    /// `claude`로 이 로그인을 갱신하거나 확인할 수 있는지. 원문을 모르면 다른 항목을 보게 된다.
    var canRunCLI: Bool { keychainMatch != .accountOwner }

    var credentialFiles: [URL] {
        ClaudeCodeCredentialFormat.credentialFileNames.map { configDirectory.appendingPathComponent($0) }
    }

    func owner() -> CoreOwner? {
        guard let data = try? Data(contentsOf: profileFile),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let account = object["oauthAccount"] as? [String: Any]
        else { return nil }
        return CoreOwner(
            accountId: account["accountUuid"] as? String, organizationId: account["organizationUuid"] as? String,
            email: account["emailAddress"] as? String, organizationName: account["organizationName"] as? String)
    }

    /// 지금 로그인을 읽는다. 파일과 Keychain이 둘 다 있으면 메뉴바 계정 조회와 같은 기준으로 고른다
    /// (Claude Code는 Keychain만 갱신하고 파일은 오래된 채로 둘 수 있다).
    /// interactive가 아니면 macOS 확인 창이 뜰 수 있는 직접 접근은 하지 않는다.
    func currentCredential(interactive: Bool, keychain: ClaudeCodeKeychain = .system) async -> CredentialRead {
        let file = credentialFiles.lazy.compactMap { url -> ClaudeCodeOAuthCredential? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return ClaudeCodeCredentialFormat.parseCredential(from: text, source: .file(url))
        }.first
        let stored: ClaudeCodeOAuthCredential?
        switch await keychain.read(keychainService) {
        case .payload(let payload):
            stored = parseKeychain(payload)
        case .notFound:
            stored = nil
        case .failed:
            guard interactive else { return file.map(CredentialRead.credential) ?? .needsPermission }
            switch keychain.readInteractively(keychainService, String(localized: "다른 Claude Code 계정의 사용량을 확인합니다.")) {
            case .value(let payload): stored = parseKeychain(payload)
            case .interactionRequired, .cancelled: return file.map(CredentialRead.credential) ?? .needsPermission
            case .notFound, .invalidData, .failure: stored = nil
            }
        }
        if let stored, ClaudeCodeCredentialFormat.shouldPreferKeychainCredential(stored, over: file) {
            return .credential(stored)
        }
        return file.map(CredentialRead.credential) ?? .missing
    }

    private func parseKeychain(_ payload: String) -> ClaudeCodeOAuthCredential? {
        ClaudeCodeCredentialFormat.parseCredential(from: payload, source: .keychain(service: keychainService))
    }

    /// 기본 로그인을 전환할 때 바꿀 자리. Claude Code와 같이 Keychain 항목이 있으면 그것을, 없으면 파일을 쓴다.
    /// 로그인이 없거나 항목을 읽지 못하면 nil이다.
    func credentialPlace(keychain: ClaudeCodeKeychain = .system) async -> CoreClaudePlace.Credential? {
        switch await keychain.read(keychainService) {
        case .payload:
            guard let account = await keychain.accountName(keychainService) else { return nil }
            return .init(kind: "secret", service: keychainService, account: account)
        case .notFound:
            let file = credentialFiles.first { FileManager.default.fileExists(atPath: $0.path) }
            return file.map { .init(kind: "file", path: $0.path) }
        case .failed: return nil
        }
    }
}
