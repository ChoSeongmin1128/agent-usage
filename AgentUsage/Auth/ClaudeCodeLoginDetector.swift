import Foundation

/// 기본 Claude Code 로그인이 있는지 본다. 파일 존재와 Keychain 항목의 속성만 `/usr/bin/security`로 확인하고
/// 토큰 값은 읽지 않으므로 확인 창이 뜨지 않는다. 값을 읽는 연결은 사용자가 누를 때 한다.
nonisolated enum ClaudeCodeLoginDetector {
    enum Result: Equatable, Sendable {
        case found(CoreFound)
        case none
        /// 파일을 쓰는 중이거나 키체인이 답하지 않음
        case unreadable
    }

    static func defaultLogin(
        _ slot: ClaudeCodeLoginSlot = .defaultSlot(),
        itemExists: (_ service: String) async -> Bool? = { await ClaudeCodeKeychainCLI.itemExists(service: $0) }
    ) async -> Result {
        guard let profile = try? Data(contentsOf: slot.profileFile) else {
            return FileManager.default.fileExists(atPath: slot.profileFile.path) ? .unreadable : .none
        }
        guard (try? JSONSerialization.jsonObject(with: profile)) != nil else { return .unreadable }
        guard let owner = slot.owner() else { return .none }
        let login = Result.found(
            CoreFound(login: CoreLogin(kind: .default, reference: slot.configDirectory.path), owner: owner))
        if slot.credentialFiles.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) { return login }
        return switch await itemExists(slot.keychainService) {
        case true?: login
        case false?: .none
        case nil: .unreadable
        }
    }
}
