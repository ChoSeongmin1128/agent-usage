import Foundation

/// 사용량을 보는 서비스. 화면에서도 이 순서로 나온다.
nonisolated enum UsageService: String, CaseIterable, Codable, Sendable {
    case claude, codex, antigravity

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }
}
