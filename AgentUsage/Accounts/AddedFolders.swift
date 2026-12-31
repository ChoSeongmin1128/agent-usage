import Foundation

/// 사용자가 직접 추가한 CLI 폴더. 어느 서비스든 같은 방식으로 기억하고 뺀다.
@MainActor
struct AddedFolders {
    let service: UsageService
    let preferences: AccountPreferenceStore

    func add(_ path: String) {
        preferences.change {
            if !$0[service].directories.contains(path) { $0[service].directories.append(path) }
        }
    }

    func removal(of account: CoreAccount) -> LoginRemoval? {
        let added = preferences.current[service].directories
        let paths = account.logins.map(\.reference).filter(added.contains)
        return paths.isEmpty ? nil : .addedFolder(paths)
    }

    func remove(_ paths: [String]) {
        preferences.change { $0[service].directories.removeAll(where: paths.contains) }
    }
}
