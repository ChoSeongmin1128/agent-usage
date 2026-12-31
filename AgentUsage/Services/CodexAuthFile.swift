import Foundation

/// CODEX_HOME의 `auth.json`. 로그인의 주인은 Codex CLI이고 앱은 읽기만 한다.
nonisolated struct CodexAuthFile {
    private let json: [String: Any]
    private let tokens: [String: Any]

    /// CLI는 로그인을 `tokens` 아래에 둔다. 오래된 파일은 맨 위에 둔다.
    init?(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.json = json
        tokens = json["tokens"] as? [String: Any] ?? json
    }

    /// 목록에 보일 주인. 맞는지는 조회하거나 전환할 때 서버에 확인한다.
    var owner: CoreOwner? {
        guard json["tokens"] is [String: Any] || (tokens["access_token"] as? String)?.isEmpty == false else {
            return nil
        }
        let email = (tokens["id_token"] as? String).flatMap(JWTClaims.decode)?["email"] as? String
        let workspace = (tokens["account_id"] as? String) ?? (json["account_id"] as? String)
        return CoreOwner(accountId: email, organizationId: workspace, email: email)
    }

    /// 기본 CODEX_HOME(`~/.codex`). Codex CLI와 ChatGPT 앱이 함께 쓴다.
    static var defaultHome: URL {
        FileManager.default.realHomeDirectory.appendingPathComponent(".codex", isDirectory: true)
    }
}
