import Foundation
import Observation
import SwiftUI

/// 이 Mac에서 찾은 계정 목록. 서비스마다 다른 일은 `AccountProvider`에 맡기고, 바뀐 목록은 `UsageMonitor`에 넘긴다.
@MainActor
@Observable
final class AccountManager {
    typealias Entry = UsageAccountDirectory.Entry

    private(set) var entries: [Entry] = []
    /// 찾은 로그인이 하나도 없는 서비스
    private(set) var missing: [CoreListing.Missing] = []

    /// 앱이 바꾼 기본 로그인을 다른 프로그램이 되돌렸을 때
    @ObservationIgnored var onRevertedSwitch: ((String) -> Void)?

    @ObservationIgnored private let directory: UsageAccountDirectory
    @ObservationIgnored private let preferences: AccountPreferenceStore
    @ObservationIgnored private let monitor: UsageMonitor
    @ObservationIgnored private let core: UsageCore
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherSearch = false
    @ObservationIgnored private var isStopped = false
    /// 기본 로그인으로 바꾸고 있는 계정
    private(set) var switching: String?

    init(
        monitor: UsageMonitor, core: UsageCore = .shared,
        preferences: AccountPreferenceStore = AccountPreferenceStore(),
        providers: [any AccountProvider]? = nil
    ) {
        let providers = providers ?? AccountProviders.all(preferences)
        self.monitor = monitor
        self.core = core
        self.preferences = preferences
        directory = UsageAccountDirectory(providers: providers, preferences: preferences)
        providers.forEach { $0.attach(self) }
    }

    func start() async {
        await find()
        Task { for provider in directory.providers { await provider.cleanUp() } }
    }

    /// 진행 중인 로그인과 전환을 멈춘다. 로그인을 바꾸기 시작했으면 끝나기를 기다린다.
    func stop() async {
        isStopped = true
        await core.stopSwitching()
        // 계정을 확인하는 중이었으면 바꾼 것이 없고, 바꾸다가 끊기면 다음에 켤 때 되돌린다.
        let deadline = ContinuousClock.now + .seconds(10)
        while switching != nil, .now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        for provider in directory.providers { await provider.stop() }
    }

    // MARK: - 찾기

    /// 찾는 중에 다시 부르면 끝난 뒤 한 번 더 찾는다. 늦게 끝난 결과가 새 결과를 덮지 않는다.
    func find() async {
        if let search {
            needsAnotherSearch = true
            return await search.value
        }
        let task = Task {
            repeat {
                needsAnotherSearch = false
                await findOnce()
            } while needsAnotherSearch && !isStopped
            search = nil
        }
        search = task
        await task.value
    }

    private func findOnce() async {
        let settings = preferences.current
        let list = await directory.list(settings)
        guard !isStopped else { return }
        // 찾는 사이 이름이나 순서를 바꿨으면 옛 값으로 덮지 않고 다시 찾는다.
        guard preferences.current == settings else {
            needsAnotherSearch = true
            return
        }
        preferences.change { $0.accountSettings = list.settings }
        // 주인을 모를 때는 찾은 자리로 계정을 가렸다. 주인을 알게 되면 메뉴바에 고른 것도 따라간다.
        for service in UsageService.allCases {
            guard let new = monitor.contents.menuBar[service.rawValue].flatMap({ list.renamed[$0] }) else { continue }
            monitor.selectForMenuBar(new, service)
        }
        let found = list.entries.map(Entry.init)
        list.reverted.forEach { onRevertedSwitch?($0) }
        if found != entries { entries = found }
        if list.missing != missing { missing = list.missing }
        monitor.show(found.filter(\.isShown).map(\.account))
    }

    /// 터미널에서 하던 로그인이 끝났을 때 부른다. 화면을 다시 열지 않아도 새 값이 나온다.
    func signedIn() async {
        await find()
        await monitor.refresh(access: .signedIn)
    }

    // MARK: - 보이는 방식

    func show(_ entry: Entry, _ isShown: Bool) { show(entry.id, isShown) }

    /// 로그인이 없는 서비스를 팝오버에서 숨긴다. 설정의 계정 화면에는 남는다.
    func hide(_ service: UsageService) { show(service.rawValue, false) }

    private func show(_ id: String, _ isShown: Bool) {
        preferences.change { if isShown { $0.hidden.remove(id) } else { $0.hidden.insert(id) } }
        Task { await find() }
    }

    func rename(_ entry: Entry, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        preferences.change { $0.aliases[entry.id] = name.isEmpty ? nil : name }
        Task { await find() }
    }

    /// ClaudeUsage에서 쓰던 이름, 순서, 폴더를 더한다. 이미 정한 것은 가져온 값으로 바꾼다.
    func adopt(_ imported: ClaudeUsageImport) async {
        preferences.change { preferences in
            preferences.aliases.merge(imported.aliases) { _, imported in imported }
            preferences.hidden.formUnion(imported.hidden)
            for (service, id) in imported.menuBar { monitor.selectForMenuBar(id, service) }
            for service in UsageService.allCases {
                if let order = imported.displayOrder[service], !order.isEmpty {
                    preferences[service].displayOrder = order
                }
                for folder in imported.directories[service] ?? []
                where !preferences[service].directories.contains(folder) {
                    preferences[service].directories.append(folder)
                }
            }
        }
        await find()
    }

    func alias(of entry: Entry) -> String { preferences.current.aliases[entry.id] ?? "" }

    /// 로그인 하나로 볼 수 있는 조직이 늘었으면 숨긴 줄로 더한다.
    func findOrganizations() async {
        for provider in directory.providers { await provider.findOrganizations() }
    }

    /// 같은 서비스 안에서 `index`번째 자리로 옮긴다. 메뉴바와 팝오버도 이 순서를 쓴다.
    func move(_ id: String, to index: Int) {
        guard let service = entries.first(where: { $0.id == id })?.account.service else { return }
        var ids = entries.filter { $0.account.service == service }.map(\.id)
        let moved = ids.remove(at: ids.firstIndex(of: id)!)
        ids.insert(moved, at: min(max(index, 0), ids.count))
        preferences.change { $0.accountSettings = UsageRules.arrange(ids, of: service, in: $0.accountSettings) }
        let ranks = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let sorted = entries.filter { $0.account.service == service }.sorted { ranks[$0.id]! < ranks[$1.id]! }
        entries = UsageService.allCases.flatMap { one in
            one == service ? sorted : entries.filter { $0.account.service == one }
        }
        monitor.show(entries.filter(\.isShown).map(\.account))
        // 찾는 중이었으면 옛 순서로 끝난다.
        Task { await find() }
    }

    // MARK: - 할 수 있는 일

    func provider(of entry: Entry) -> any AccountProvider {
        provider(for: entry.account.service)
    }

    func provider(for service: UsageService) -> any AccountProvider {
        // 서비스마다 하나씩 있다(`AccountProviders`).
        directory.providers.first { $0.service == service }!
    }

    /// 이 로그인을 지우면 함께 사라질 다른 계정
    func sharing(_ removal: LoginRemoval, with entry: Entry) -> [Entry] {
        guard case .webLogin(let reference) = removal else { return [] }
        return entries.filter { $0.id != entry.id && $0.account.logins.map(\.reference) == [reference] }
    }

    /// 이 계정으로 터미널의 로그인을 바꿀 수 있는지
    func canSwitch(to entry: Entry) -> Bool { exchange(for: entry) != nil }

    /// 지우지 못하면 보여 줄 글을 돌려준다.
    func remove(_ entry: Entry, _ removal: LoginRemoval) async -> String? {
        let provider = provider(of: entry)
        guard provider.removal(of: entry.account) == removal else {
            return String(localized: "그사이 로그인이 바뀌었습니다. 목록에서 다시 확인하세요.")
        }
        let gone = [entry] + sharing(removal, with: entry)
        let problem = await provider.remove(removal, of: entry.account)
        await find()
        // 다른 로그인으로 계속 보이는 계정의 기록은 남긴다.
        for entry in gone where !entries.contains(where: { $0.id == entry.id }) {
            await waitUntilIdle(entry.id)
            await monitor.forget(entry.id)
        }
        return problem
    }

    func addFolder(_ folder: URL, service: UsageService) async {
        AddedFolders(service: service, preferences: preferences).add(folder.path)
        await find()
        let account = entries.map(\.account).first { $0.logins.contains { $0.reference == folder.path } }
        if let account { await connected(account.owner, service: service) }
    }

    func logOutEverything() async -> [String] {
        var left: [String] = []
        for provider in directory.providers { left += await provider.logOutEverything() }
        return left
    }

    // MARK: - 기본 로그인 전환

    /// ClaudeUsage의 폴더에 다른 로그인을 넣으면 ClaudeUsage가 그 계정을 조회하지 못한다.
    private func exchange(for entry: Entry) -> CoreExchange? {
        entry.exchange.flatMap { ClaudeUsageImport.ownsFolder($0.chosen.login.reference) ? nil : $0 }
    }

    /// 전환하지 못하면 보여 줄 글을 돌려준다.
    func switchDefault(to entry: Entry, ending programs: [String]) async -> String? {
        guard switching == nil else { return String(localized: "다른 계정으로 바꾸는 중입니다. 끝난 뒤 다시 시도하세요.") }
        guard let exchange = exchange(for: entry) else { return String(localized: "그사이 로그인이 바뀌었습니다. 목록에서 다시 확인하세요.") }
        switching = entry.id
        let service = entry.account.service
        let before = preferences.current[service].expectedDefault
        // 확인하는 동안에는 바뀐 로그인을 다른 프로그램이 되돌린 것으로 보지 않는다.
        preferences.change { $0[service].expectedDefault = nil }
        // 자리를 바꾼 뒤 목록을 다시 찾기 전에 옛 자리로 묻지 않는다.
        let involved = entries.filter {
            $0.id == entry.id || $0.account.service == service && $0.account.isDefaultLogin
        }
        monitor.pause(Set(involved.map(\.id)))
        let problem = await core.switchDefault(exchange, ending: programs)
        switching = nil
        preferences.change { $0[service].expectedDefault = problem == nil ? entry.account.owner : before }
        if problem == nil { await find() }
        monitor.pause([])
        return problem
    }
}

extension AccountManager: AccountProviderHost {
    func connected(_ owner: CoreOwner, service: UsageService) async {
        if let key = owner.key { preferences.change { $0.hidden.remove("\(service.rawValue):\(key)") } }
        await find()
        guard let account = entries.first(where: { $0.account.service == service && $0.account.owner.key == owner.key })
        else { return }
        // 방금 실패한 계정은 새로고침이 그 실패를 그대로 돌려준다.
        let access: UsageCore.Access = monitor.contents.records[account.id]?.problem == nil ? .refresh : .signedIn
        // 다른 계정까지 다 물을 때까지 로그인 화면을 붙들지 않는다.
        Task { await monitor.refresh([account.account], access: access) }
    }

    func refusal(of owner: CoreOwner, expected: CoreAccount?, service: UsageService) -> String? {
        let shown = entries.filter { $0.isShown && $0.account.service == service }.map(\.account)
        let problems = monitor.contents.records.compactMapValues(\.problem)
        return UsageRules.accept(.init(owners: [owner], expected: expected, shown: shown, problems: problems)).refusal
    }

    func addHidden(_ owners: [CoreOwner], service: UsageService) {
        let ids = owners.compactMap(\.key).map { "\(service.rawValue):\($0)" }
        preferences.change { $0.hidden.formUnion(ids.filter { id in !entries.contains { $0.id == id } }) }
    }

    func waitUntilIdle(_ accountID: String) async {
        while monitor.checking.contains(accountID), !isStopped { try? await Task.sleep(for: .milliseconds(200)) }
    }
}
