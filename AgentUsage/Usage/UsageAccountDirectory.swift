import Foundation

/// 이 Mac에서 찾은 계정 목록. 앱과 명령줄이 함께 쓰며, 설정은 읽기만 한다.
@MainActor
struct UsageAccountDirectory {
    struct Entry: Identifiable, Equatable {
        /// 조회할 계정과 화면에 쓸 이름
        let account: CoreAccount
        let isShown: Bool
        let exchange: CoreExchange?

        var id: String { account.id }

        init(_ entry: CoreListing.Entry) {
            account = entry.account
            isShown = entry.isShown
            exchange = entry.exchange
        }
    }

    let providers: [any AccountProvider]
    let preferences: AccountPreferenceStore

    /// 메뉴바, 팝오버, 명령줄에 보일 계정
    func accounts() async -> [CoreAccount] {
        await list(preferences.current).entries.filter(\.isShown).map(\.account)
    }

    /// 사용자가 정한 순서. 숨긴 계정도 들어 있다.
    func list(_ preferences: AccountPreferences) async -> CoreListing {
        var found: [UsageService: [CoreFound]] = [:]
        for provider in providers { found[provider.service] = await provider.find(preferences) }
        return UsageRules.accounts(found, preferences.accountSettings)
    }
}
