import CryptoKit
import Foundation

/// Claude 로그인의 주인을 서버에 확인한다. 로그인을 연결하거나 바꿀 때만 쓰고, 사용량은 묻지 않는다.
nonisolated enum ClaudeLoginOwner {
    /// 토큰 주인. 서버가 계정과 조직을 주지 않으면 확인하지 못한 것으로 본다.
    static func ofToken(_ accessToken: String) async throws -> CoreOwner {
        do {
            return try await UsageCore.shared.claudeOwner(token: accessToken)
        } catch {
            throw error == .loginExpired ? UsageAccountFetchError.loginExpired : .unavailable
        }
    }

    /// 캐시를 거치는 토큰 주인 조회. 확인하지 못하면 nil이다.
    static func cached() -> ClaudeCodeFolderKeychain.TokenOwner {
        { token in await ClaudeCodeTokenOwnerCache.shared.owner(of: token) { try? await ofToken($0) } }
    }

    /// 자격 증명이 그사이 바뀌지 않았는지 견주는 값
    static func revision(of credential: ClaudeCodeOAuthCredential) -> String {
        let source: String =
            switch credential.source {
            case .file(let url): "file:" + url.path
            case .keychain(let service): "keychain:" + service
            case .refreshed: "refreshed"
            }
        let values = [
            source, credential.accessToken, credential.refreshToken ?? "",
            credential.expiresAt.map { String($0.timeIntervalSince1970) } ?? "",
        ]
        let digest = SHA256.hash(data: Data(values.joined(separator: "\u{1f}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
