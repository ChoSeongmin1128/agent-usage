import CryptoKit
import Foundation

nonisolated struct ClaudeCodeOAuthCredential: Equatable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    /// 어디서 읽혔는지를 식별. 회전형 refresh token을 어느 저장소에
    /// write-back할지 결정하는 credential 경계다.
    let source: Source

    enum Source: Equatable, Sendable {
        case file(URL)
        case keychain(service: String)
        case refreshed
    }

    nonisolated init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        source: Source = .refreshed
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.source = source
    }

    /// 만료 직전 토큰으로 요청하다 실패하지 않도록 이만큼 일찍 만료로 본다.
    nonisolated static let expiryMargin: TimeInterval = 300

    nonisolated var isExpired: Bool {
        guard let expiresAt else { return false }
        return Date() >= expiresAt.addingTimeInterval(-Self.expiryMargin)
    }

}

/// Claude Code가 로그인을 저장하는 자리와 모양
nonisolated enum ClaudeCodeCredentialFormat {
    static let defaultKeychainService = "Claude Code-credentials"
    static let credentialFileNames = [".credentials.json", "credentials.json"]

    /// CLAUDE_CONFIG_DIR을 준 Claude Code가 쓰는 Keychain 이름. Claude Code는 변수 원문을 NFC로만 바꿔
    /// 해시하고 경로를 정리하지 않는다(2.1.288 확인). 그래서 끝 '/'나 링크 경로처럼 표기가 다르면 이름도 다르다.
    static func scopedKeychainServiceName(configDirectoryValue: String) -> String {
        let digest = SHA256.hash(data: Data(configDirectoryValue.precomposedStringWithCanonicalMapping.utf8))
        let suffix = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(defaultKeychainService)-\(suffix)"
    }

    static func shouldPreferKeychainCredential(
        _ keychainCredential: ClaudeCodeOAuthCredential,
        over fileCredential: ClaudeCodeOAuthCredential?
    ) -> Bool {
        guard let fileCredential else { return true }
        if !keychainCredential.isExpired { return true }

        switch (fileCredential.expiresAt, keychainCredential.expiresAt) {
        case let (fileExpiry?, keychainExpiry?):
            // A tie belongs to Keychain: it is Claude Code's authoritative
            // store on current macOS releases.
            return keychainExpiry >= fileExpiry
        case (_?, nil):
            // An unexpired file with a known deadline is safer than a
            // truncated/legacy Keychain payload with no expiry. An expired
            // file must not shadow a freshly logged-in Keychain credential.
            return fileCredential.isExpired
        case (nil, _?):
            return true
        case (nil, nil):
            return true
        }
    }

    static func parseCredential(
        from credentialsText: String,
        source: ClaudeCodeOAuthCredential.Source
    ) -> ClaudeCodeOAuthCredential? {
        if let data = credentialsText.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let oauth = json["claudeAiOauth"] as? [String: Any] {
            let token = firstNonEmptyString(oauth["accessToken"], json["accessToken"])
            let refreshToken = firstNonEmptyString(oauth["refreshToken"], json["refreshToken"])
            let expiresAt = firstDateValue(oauth["expiresAt"], json["expiresAt"])
            if let token, !token.isEmpty {
                return ClaudeCodeOAuthCredential(
                    accessToken: token,
                    refreshToken: refreshToken,
                    expiresAt: expiresAt,
                    source: source)
            }
        }

        if let token = extractAccessTokenByRegex(from: credentialsText) {
            return ClaudeCodeOAuthCredential(
                accessToken: token,
                refreshToken: nil,
                expiresAt: nil,
                source: source)
        }
        return nil
    }

    private static func extractAccessTokenByRegex(from text: String) -> String? {
        let pattern = #""accessToken"\s*:\s*"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let nsrange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsrange),
              match.numberOfRanges >= 2,
              let tokenRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let token = String(text[tokenRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    private static func firstNonEmptyString(_ values: Any?...) -> String? {
        for value in values {
            if let string = value as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func firstDateValue(_ values: Any?...) -> Date? {
        for value in values {
            if let string = value as? String {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = iso.date(from: string) {
                    return date
                }
                iso.formatOptions = [.withInternetDateTime]
                if let date = iso.date(from: string) {
                    return date
                }
            }
            if let timestamp = value as? TimeInterval {
                return Date(timeIntervalSince1970: Self.normalizedEpochSeconds(timestamp))
            }
        }
        return nil
    }

    private static func normalizedEpochSeconds(_ value: TimeInterval) -> TimeInterval {
        // Claude Code persists expiresAt in milliseconds. Retain compatibility
        // with sources that already use seconds without relying on JSON number type.
        abs(value) >= 10_000_000_000 ? value / 1_000 : value
    }
}
