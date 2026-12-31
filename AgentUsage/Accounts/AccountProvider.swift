import Foundation

/// 서비스 하나의 로그인을 찾고, 더하고, 지우는 방법.
/// 화면과 `AccountManager`는 서비스 종류를 묻지 않고 이 규약만 쓴다. 서비스를 더할 때는 이 규약을 구현해 `AccountProviders`에 넣는다.
@MainActor
protocol AccountProvider: AnyObject, Sendable {
    var service: UsageService { get }

    /// 이 Mac에서 찾은 로그인. 같은 계정의 로그인이 여럿이면 여러 개다.
    func find(_ preferences: AccountPreferences) async -> [CoreFound]
    /// 지난번에 끝내지 못한 로그인 정리를 마친다.
    func cleanUp() async
    /// 앱이 끝날 때 하던 정리를 마친다.
    func stop() async
    /// 앱이 만든 로그인을 모두 로그아웃한다. 하지 못한 계정의 이름을 돌려준다.
    func logOutEverything() async -> [String]
    func attach(_ host: any AccountProviderHost)

    /// 로그인하는 방법. 권하는 순서다. `account`는 다시 로그인하는 계정이고, 새 계정이면 nil이다.
    func ways(toSignIn account: CoreAccount?) -> [LoginWay]
    /// 공식 CLI로 로그인하고 확인한다. 하지 못했으면 만들던 것을 치운다.
    func signIn(_ account: CoreAccount?, run: LoginRun) async -> LoginResult
    /// 로그인 하나로 볼 수 있는 조직이 늘었는지 본다.
    func findOrganizations() async
    /// 지울 수 있는 로그인. 이 Mac의 기본 로그인은 지우지 않는다.
    func removal(of account: CoreAccount) -> LoginRemoval?
    /// 지우지 못하면 보여 줄 글을 돌려준다.
    func remove(_ removal: LoginRemoval, of account: CoreAccount) async -> String?
}

extension AccountProvider {
    func cleanUp() async {}
    func stop() async {}
    func logOutEverything() async -> [String] { [] }
    func attach(_ host: any AccountProviderHost) {}
    func ways(toSignIn account: CoreAccount?) -> [LoginWay] { [.cli] }
    func signIn(_ account: CoreAccount?, run: LoginRun) async -> LoginResult { await run(nil).result }
    func findOrganizations() async {}
    func removal(of account: CoreAccount) -> LoginRemoval? { nil }
    func remove(_ removal: LoginRemoval, of account: CoreAccount) async -> String? { nil }
}

/// 로그인을 바꾼 뒤 목록을 다시 찾게 하고, 조회 중인 로그인을 건드리지 않게 기다린다.
@MainActor
protocol AccountProviderHost: AnyObject {
    func find() async
    /// 로그인을 더하거나 다시 로그인한 뒤에 부른다. 숨긴 계정이면 다시 보이고 새 값을 묻는다.
    func connected(_ owner: CoreOwner, service: UsageService) async
    /// 방금 한 로그인을 쓸 수 없는 까닭. `expected`는 다시 로그인하는 계정이고, 새 계정이면 nil이다.
    func refusal(of owner: CoreOwner, expected: CoreAccount?, service: UsageService) -> String?
    /// 목록에 없던 계정은 숨긴 채로 더한다.
    func addHidden(_ owners: [CoreOwner], service: UsageService)
    func waitUntilIdle(_ accountID: String) async
}

@MainActor
enum AccountProviders {
    static func all(_ preferences: AccountPreferenceStore = AccountPreferenceStore()) -> [any AccountProvider] {
        [
            ClaudeAccountProvider(preferences: preferences), CodexAccountProvider(preferences: preferences),
            AntigravityAccountProvider(),
        ]
    }
}

nonisolated enum LoginWay: Hashable, Sendable {
    /// 공식 CLI와 사용자의 브라우저
    case cli
    case web(WebLoginStart)
    /// 다른 로그인이 든 CLI 폴더를 고른다. `variable`은 그 폴더를 가리키는 환경 변수다.
    case folder(variable: String)
}

/// 공식 CLI가 이 폴더에 로그인하게 하고 끝날 때까지 기다린다. nil이면 CLI의 기본 자리다.
/// Claude Code는 받은 글자 그대로를 키체인 항목의 이름에 쓰므로 경로를 다듬지 않는다.
typealias LoginRun = @MainActor (String?) async -> CoreSignInOutcome

nonisolated enum LoginResult: Equatable, Sendable {
    /// 앱이 확인한 주인. 사용자의 자리에 로그인했으면 확인하지 않아 nil이다.
    case finished(CoreOwner? = nil)
    case cancelled
    case failed(String)
}

extension CoreSignInOutcome {
    nonisolated var result: LoginResult {
        switch kind {
        case .finished: .finished()
        case .cancelled: .cancelled
        case .failed: .failed(message ?? String(localized: "로그인을 마치지 못했습니다."))
        }
    }
}

/// 지울 로그인 하나
nonisolated enum LoginRemoval: Equatable, Sendable {
    case managedClaude
    case webLogin(reference: String)
    case managedCodex([URL])
    /// 사용자가 추가한 폴더
    case addedFolder([String])

    var login: CoreLogin.Kind {
        switch self {
        case .managedClaude, .managedCodex: .managed
        case .webLogin: .web
        case .addedFolder: .folder
        }
    }
}

nonisolated enum UsageAccountFetchError: Error, Equatable {
    case loginExpired
    case needsPermission
    case unavailable
    case accountChanged
}

nonisolated enum ManagedLoginMoveResult: Equatable, Sendable {
    case moved
    case changed
    case failed
    case retained(URL)
}

nonisolated struct ManagedLoginRevision: Equatable, Sendable {
    let owner: CoreOwner
    let revision: String
}
