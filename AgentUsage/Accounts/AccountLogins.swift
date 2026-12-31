import Foundation
import Observation

/// 계정 목록의 줄 안에서 하는 로그인. 서비스마다 하나씩 하고, 설정 창을 닫아도 이어진다.
@MainActor
@Observable
final class AccountLogins {
    struct Line: Equatable, Identifiable {
        enum Stage: Equatable {
            /// 로그인하는 방법을 고른다.
            case choosing
            case starting, installing, checking
            /// `needsCode`는 사용자가 연 페이지가 코드를 보여 줄 때만 참이다. CLI가 연 페이지는 저절로 끝난다.
            case waiting(URL, isOpen: Bool, needsCode: Bool)
            case failed(String)

            /// 글을 정할 때 쓰는 이름(`core/src/prompts.rs`의 `SignInStep`)과 실패한 까닭
            nonisolated var step: (name: String, problem: String?) {
                switch self {
                case .choosing: ("choosing", nil)
                case .starting: ("starting", nil)
                case .installing: ("installing", nil)
                case .checking: ("checking", nil)
                case .waiting(_, isOpen: false, _): ("ready", nil)
                case .waiting(_, _, needsCode: true): ("code", nil)
                case .waiting: ("browser", nil)
                case .failed(let problem): ("failed", problem)
                }
            }
        }

        let id: String
        let service: UsageService
        /// 다시 로그인하는 계정. 새 계정이면 nil이다.
        let account: CoreAccount?
        /// 이 줄에서 고를 수 있는 방법
        let ways: [LoginWay]
        var stage: Stage
        /// 앱이 가진 링크의 페이지가 코드를 보여 주는지
        var showsCode = false

        var isRunning: Bool {
            switch stage {
            case .choosing, .failed: false
            case .starting, .installing, .checking, .waiting: true
            }
        }

        /// 지금 하는 것 말고 고를 수 있는 방법
        var otherWays: [LoginWay] { ways.filter { $0 != .cli } }
    }

    /// 로그인 한 번이 끝난 모습. 화면의 줄은 다음 로그인이 덮을 수 있어 시도마다 따로 돌려준다.
    enum Ending: Equatable {
        case signedIn(name: String)
        case cancelled
        case failed(String)
    }

    /// 로그인을 시작한 모습
    enum Start {
        /// 공식 CLI로 하고 있다.
        case running(Line, Task<Ending, Never>)
        /// 줄에서 방법을 고르게 했다.
        case choosing
        /// 고를 것 없이 다른 창을 열었다.
        case opened(LoginWay)
    }

    private(set) var lines: [UsageService: Line] = [:]
    /// 방금 로그인한 계정. 다음 로그인을 시작하거나 설정 창을 닫으면 지운다.
    private(set) var added: Set<String> = []

    /// CLI가 아닌 방법을 고르면 부른다.
    @ObservationIgnored var onOther: (LoginWay, UsageService, CoreAccount?) -> Void = { _, _, _ in }
    /// 로그인이 끝나거나 그만두면 부른다.
    @ObservationIgnored var onEnd: () -> Void = {}

    @ObservationIgnored private let accounts: AccountManager
    @ObservationIgnored private let services: AppServices
    @ObservationIgnored private var tasks: [String: Task<Ending, Never>] = [:]
    /// 공식 CLI가 돌고 있는 로그인. 앱이 계정을 확인하는 동안에는 들어 있지 않다.
    @ObservationIgnored private var inCommand: Set<String> = []

    init(accounts: AccountManager, services: AppServices) {
        self.accounts = accounts
        self.services = services
    }

    var isRunning: Bool { lines.values.contains(where: \.isRunning) }

    /// 새 계정이면 `account`가 nil이다. 앞서 하던 같은 서비스의 로그인은 그만둔다.
    @discardableResult
    func start(_ service: UsageService, _ account: CoreAccount? = nil) -> Start {
        if let line = lines[service], line.isRunning, line.account?.id == account?.id, let task = tasks[line.id] {
            return .running(line, task)
        }
        let provider = accounts.provider(for: service)
        let ways = provider.ways(toSignIn: account)
        cancel(service)
        added = []
        guard ways.first == .cli else {
            if let only = ways.first, ways.count == 1 {
                onOther(only, service, account)
                return .opened(only)
            }
            lines[service] = Line(
                id: UUID().uuidString, service: service, account: account, ways: ways, stage: .choosing)
            return .choosing
        }
        let line = Line(id: UUID().uuidString, service: service, account: account, ways: ways, stage: .starting)
        lines[service] = line
        let task = Task {
            let before = Set(accounts.entries.map(\.id))
            let result = await provider.signIn(account) { [self] in await runCommand(line, folder: $0) }
            // 취소하면 확인하던 일이 끊겨 실패로 나온다.
            if case .failed = result, Task.isCancelled { return await finish(line, .cancelled, before) }
            return await finish(line, result, before)
        }
        tasks[line.id] = task
        return .running(line, task)
    }

    private func runCommand(_ line: Line, folder: String?) async -> CoreSignInOutcome {
        guard !Task.isCancelled else { return CoreSignInOutcome(kind: .cancelled) }
        inCommand.insert(line.id)
        defer { inCommand.remove(line.id) }
        return await services.core.signIn(line.id, line.service, folder: folder) { [weak self] stage in
            self?.show(stage, on: line)
        }
    }

    private func finish(_ line: Line, _ result: LoginResult, _ before: Set<String>) async -> Ending {
        var account: AccountManager.Entry?
        if case .finished(let owner) = result {
            await accounts.signedIn()
            let entries = accounts.entries.filter { $0.account.service == line.service }
            // 다시 로그인하면서 다른 계정으로 로그인했으면 그 계정이 새로 나온다.
            account =
                entries.first { owner?.key != nil && $0.account.owner.key == owner?.key }
                ?? entries.first { !before.contains($0.id) } ?? entries.first { $0.id == line.account?.id }
        }
        tasks[line.id] = nil
        let ending: Ending =
            switch result {
            case .finished: .signedIn(name: account?.account.name ?? line.service.displayName)
            case .cancelled: .cancelled
            case .failed(let problem): .failed(problem)
            }
        guard lines[line.service]?.id == line.id else { return ending }
        if case .failed(let problem) = ending { lines[line.service]?.stage = .failed(problem) } else { lines[line.service] = nil }
        if let account { added = [account.id] }
        onEnd()
        return ending
    }

    private func show(_ stage: CoreSignInStage, on line: Line) {
        guard lines[line.service]?.id == line.id else { return }
        let (isOpen, showsCode) = (stage.isOpen ?? false, stage.showsCode ?? false)
        lines[line.service]?.showsCode = showsCode
        lines[line.service]?.stage =
            switch stage.kind {
            case .starting: .starting
            case .installing: .installing
            case .checking: .checking
            case .waiting:
                stage.link.map { .waiting($0, isOpen: isOpen, needsCode: showsCode && !isOpen) } ?? .starting
            }
    }

    func openBrowser(_ service: UsageService) { use(service) { services.openLink($0) } }

    /// 다른 브라우저나 프로필에서 열 수 있게 한다.
    func copyLink(_ service: UsageService) { use(service) { services.copy($0.absoluteString) } }

    private func use(_ service: UsageService, _ link: (URL) -> Void) {
        guard let line = lines[service], case .waiting(let url, _, _) = line.stage else { return }
        link(url)
        lines[service]?.stage = .waiting(url, isOpen: true, needsCode: line.showsCode)
    }

    func send(_ code: String, _ service: UsageService) {
        guard let line = lines[service], !code.isEmpty else { return }
        Task { await services.core.sendSignInCode(line.id, code) }
    }

    func choose(_ way: LoginWay, _ service: UsageService) {
        let account = lines[service]?.account
        guard way != .cli else {
            start(service, account)
            return
        }
        cancel(service)
        onOther(way, service, account)
    }

    func showWays(_ service: UsageService) {
        guard let line = lines[service] else { return }
        cancel(service)
        lines[service] = Line(
            id: UUID().uuidString, service: service, account: line.account, ways: line.ways, stage: .choosing)
    }

    func retry(_ service: UsageService) {
        let account = lines[service]?.account
        lines[service] = nil
        start(service, account)
    }

    func cancel(_ service: UsageService) {
        guard let line = lines.removeValue(forKey: service) else { return }
        stop(line.id)
        if line.isRunning { onEnd() }
    }

    func forgetAdded() { added = [] }

    /// 앱을 끝낼 때 로그인 명령까지 끝나기를 기다린다. 부모가 없으면 끝낼 사람이 없다.
    func stop() async {
        let running = tasks
        lines = [:]
        running.keys.forEach(stop)
        for task in running.values { _ = await task.value }
    }

    /// 공식 CLI가 끝나 계정을 확인하는 중이면 저장하지 않게만 한다.
    private func stop(_ id: String) {
        tasks[id]?.cancel()
        if inCommand.contains(id) { Task { await services.core.cancelSignIn(id) } }
    }
}
