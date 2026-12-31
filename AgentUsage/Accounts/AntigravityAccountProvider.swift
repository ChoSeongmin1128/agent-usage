import Foundation

/// AGY는 로그인이 하나뿐이고 주인을 알려 주지 않는다. 설치돼 있으면 계정 하나로 보인다.
@MainActor
final class AntigravityAccountProvider: AccountProvider {
    let service = UsageService.antigravity
    private let executable: @Sendable () -> URL?

    init(executable: @escaping @Sendable () -> URL? = AntigravityAccountProvider.installed) {
        self.executable = executable
    }

    func find(_ preferences: AccountPreferences) async -> [CoreFound] {
        guard executable() != nil else { return [] }
        return [.init(login: .init(kind: .default, reference: "agy"), owner: .init())]
    }

    nonisolated static func installed() -> URL? {
        AntigravityExecutableFinder().candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
