import Foundation
import Security

/// ClaudeUsage의 「옮기기」가 넘긴 것. ClaudeUsage는 이 앱만 읽을 수 있는 Keychain 항목을 만들고 이 앱을 켠다.
/// 이미 켜져 있으면 `requested`로 부른다. `finish`를 부르면 ClaudeUsage가 자동 시작을 끄고 종료한다.
nonisolated struct ClaudeUsageHandoff: Codable, Equatable, Sendable {
    /// 웹 로그인의 세션 키. ClaudeUsage의 계정 ID로 찾는다.
    var sessionKeys: [String: String]
    /// ClaudeUsage가 Mac에 로그인할 때 시작했는지
    var opensAtLogin: Bool

    static let service = "com.seongmin.ClaudeUsage.handoff"
    private static var receiver: String { AppDistribution.current.bundleIdentifier }
    static var requested: Notification.Name { .init("\(receiver).claudeUsageHandoffRequested") }
    static var finished: Notification.Name { .init("\(receiver).claudeUsageHandoffFinished") }

    static func read() -> Self? {
        var query = item
        query[kSecReturnData as String] = true
        KeychainAccessPreflight.applyNoUI(to: &query)
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func finish() {
        SecItemDelete(item as CFDictionary)
        DistributedNotificationCenter.default().postNotificationName(
            finished, object: nil, userInfo: nil, deliverImmediately: true)
    }

    private static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: receiver,
        ]
    }
}
