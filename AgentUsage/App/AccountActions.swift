import AppKit
import Observation

/// 계정 화면에서 고른 일을 하고, 되돌리기 어려운 일은 먼저 묻는다.
@MainActor
@Observable
final class AccountActions {
    let logins: AccountLogins
    @ObservationIgnored var onLoginStarted: () -> Void = {}
    @ObservationIgnored var onLoginClosed: () -> Void = {}

    /// 로그인하는 중에는 앱을 다시 시작하지 않는다.
    var isLoggingIn: Bool { logins.isRunning || webLogin.isOpen }

    @ObservationIgnored private(set) lazy var webLogin = WebLoginWindow(
        onConnected: { [weak self] in
            await self?.accounts.connected($0, service: .claude)
            // 같은 로그인으로 볼 수 있는 다른 조직도 바로 고를 수 있게 한다.
            await self?.accounts.findOrganizations()
        },
        onClosed: { [weak self] in self?.onLoginClosed() })
    @ObservationIgnored private let accounts: AccountManager
    @ObservationIgnored private let monitor: UsageMonitor
    @ObservationIgnored private let preferences: AppPreferenceStore
    @ObservationIgnored private let services: AppServices
    private var core: UsageCore { services.core }

    init(accounts: AccountManager, monitor: UsageMonitor, preferences: AppPreferenceStore, services: AppServices) {
        self.accounts = accounts
        self.monitor = monitor
        self.preferences = preferences
        self.services = services
        logins = AccountLogins(accounts: accounts, services: services)
        canImport = services.defaults.string(forKey: Self.importKey) != "done" && services.claudeUsage() != nil
        logins.onOther = { [weak self] in self?.signIn(another: $0, $1, $2) }
        logins.onEnd = { [weak self] in self?.onLoginClosed() }
    }

    /// 계정이 멈춘 까닭을 푼다.
    func fix(_ row: AccountRow) {
        guard let fix = row.fix, let entry = accounts.entries.first(where: { $0.id == row.id }) else { return }
        switch fix.remedy {
        case .permit: Task { await monitor.refresh([entry.account], access: .permit) }
        case .signIn: signIn(to: entry.account.service, entry.account)
        }
    }

    /// 설정의 계정 화면에서 로그인한다. `account`는 다시 로그인하는 계정이다.
    func signIn(to service: UsageService, _ account: CoreAccount? = nil) {
        onLoginStarted()
        logins.start(service, account)
    }

    private func signIn(another way: LoginWay, _ service: UsageService, _ account: CoreAccount?) {
        switch way {
        case .cli: logins.start(service, account)
        case .web(let start): webLogin.show(start, reconnecting: account)
        case .folder(let variable): chooseFolder(for: service, variable: variable)
        }
    }

    /// 숨긴 계정을 메뉴바에 고르면 다시 보인다.
    func showInMenuBar(_ entry: AccountManager.Entry) {
        if !entry.isShown { accounts.show(entry, true) }
        monitor.selectForMenuBar(entry.account)
    }

    private func chooseFolder(for service: UsageService, variable: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.realHomeDirectory
        panel.message = String(localized: "\(variable)로 쓰는 폴더를 고르세요.")
        panel.prompt = String(localized: "추가")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task {
            let before = accounts.entries
            await accounts.addFolder(folder, service: service)
            if accounts.entries == before { tell(String(localized: "이 폴더에서 새 로그인을 찾지 못했습니다"), folder.path) }
        }
    }

    /// 끊긴 전환을 되돌린다. 다른 프로그램이 로그인을 쓰고 있으면 기다리지 않고 돌아온 뒤 풀릴 때까지 다시 해 본다.
    func settleInterruptedSwitch() async {
        var recovery = await core.recoverSwitch()
        guard recovery.kind == .waiting else { return askAboutUnfinishedSwitch(recovery.prompt) }
        Task {
            while recovery.kind == .waiting {
                // 강제로 끝난 앱이 남긴 잠금은 1분이 지나야 주인이 없는 것으로 본다.
                try? await Task.sleep(for: .seconds(15))
                recovery = await core.recoverSwitch()
            }
            await accounts.find()
            askAboutUnfinishedSwitch(recovery.prompt)
        }
    }

    /// 되돌리지 못한 전환이 남아 있으면 다음 전환이 막힌다. 보고 있던 로그인이 맞는지 사용자가 정한다.
    private func askAboutUnfinishedSwitch(_ prompt: CorePrompt?) {
        guard let prompt else { return }
        afterCurrentTask { [core] in
            guard self.confirm(prompt.title, prompt.message, prompt.confirm, isDestructive: true) else { return }
            Task { _ = await core.discardSwitch() }
        }
    }

    /// 누가 시킨 일인지. 명령이 시켰으면 확인 창에 알리고, 하지 못한 까닭은 명령에 돌려준다.
    enum Requester { case user, command }

    enum Outcome: Equatable {
        case done, declined
        case failed(String)
    }

    /// 터미널에서 쓰는 로그인을 이 계정으로 바꾼다.
    @discardableResult
    func useInTerminal(_ entry: AccountManager.Entry, by requester: Requester = .user) async -> Outcome {
        guard let plan = await core.planSwitch(entry.account.service, to: entry.account.name) else {
            return .failed(String(localized: "그사이 로그인이 바뀌었습니다."))
        }
        guard await ask(plan, by: requester) else { return .declined }
        let problem = await accounts.switchDefault(to: entry, ending: plan.programs)
        if problem != nil { Task { await settleInterruptedSwitch() } }
        return finish(String(localized: "터미널 로그인을 바꾸지 못했습니다"), problem, by: requester)
    }

    @discardableResult
    func remove(_ entry: AccountManager.Entry, by requester: Requester = .user) async -> Outcome {
        guard let removal = accounts.provider(of: entry).removal(of: entry.account) else {
            return .failed(String(localized: "이 앱에서 지울 수 없는 로그인입니다. 숨길 수는 있습니다."))
        }
        let others = accounts.sharing(removal, with: entry).map(\.account.name)
        let prompt = UsageRules.removalPrompt(entry.account, removal.login, sharing: others)
        guard await ask(prompt, isDestructive: true, by: requester) else { return .declined }
        return finish(String(localized: "로그인을 지우지 못했습니다"), await accounts.remove(entry, removal), by: requester)
    }

    private func ask(_ prompt: CorePrompt?, isDestructive: Bool = false, by requester: Requester) async -> Bool {
        guard let prompt else { return false }
        let origin = requester == .command ? String(localized: "터미널의 agentusage 명령이 요청했습니다.\n\n") : ""
        return await answer {
            self.confirm(prompt.title, origin + prompt.message, prompt.confirm, isDestructive: isDestructive)
        }
    }

    private func finish(_ title: String, _ problem: String?, by requester: Requester) -> Outcome {
        guard let problem else { return .done }
        if requester == .user { tell(title, problem) }
        return .failed(problem)
    }

    // MARK: - ClaudeUsage에서 가져오기

    private static let importKey = "AgentUsage.claudeUsageImport"

    /// 가져오기를 끝낼 때까지 계정 화면에 단추를 둔다.
    private(set) var canImport = false

    private(set) var isImporting = false

    /// 처음 켰을 때 한 번만 먼저 묻는다. 가져왔으면 마친 뒤에 돌아온다.
    func offerImport() async {
        guard canImport, services.defaults.string(forKey: Self.importKey) == nil else { return }
        services.defaults.set("offered", forKey: Self.importKey)
        await importClaudeUsage()
    }

    @discardableResult
    func importClaudeUsage(by requester: Requester = .user) async -> Outcome {
        guard !isImporting, let imported = services.claudeUsage() else {
            return .failed(String(localized: "가져올 ClaudeUsage 설정이 없습니다."))
        }
        var message = [String(localized: "화면 표시, 알림, 계정 이름과 순서를 가져옵니다. ClaudeUsage의 설정과 로그인은 그대로 둡니다.")]
        if !imported.webLogins.isEmpty {
            message.append(
                String(
                    localized: "ClaudeUsage에 저장된 웹 로그인 \(imported.webLogins.count)개도 가져옵니다. macOS가 키체인 접근을 물으면 허용하세요."))
        }
        if imported.usesClaudeUsageFolders {
            message.append(
                String(localized: "ClaudeUsage에서 만든 로그인은 그 폴더를 함께 씁니다. ClaudeUsage에서 모든 데이터를 초기화하면 이 로그인도 사라집니다."))
        }
        isImporting = true
        defer { isImporting = false }
        let prompt = CorePrompt(
            title: String(localized: "ClaudeUsage 설정을 가져올까요?"), message: message.joined(separator: "\n\n"),
            confirm: String(localized: "가져오기"), programs: [])
        guard await ask(prompt, by: requester) else { return .declined }
        let problem = await adopt(imported)
        await answer { self.finishImport(problem) }
        return problem.map(Outcome.failed) ?? .done
    }

    /// ClaudeUsage의 「옮기기」에서 이미 정했으므로 묻지 않고 가져온다. 넘겨받은 것이 있었으면 참이다.
    func takeHandoff(opensAtLogin: () -> Void) async -> Bool {
        guard !isImporting, let handoff = services.handoff() else { return false }
        isImporting = true
        defer { isImporting = false }
        guard let imported = services.claudeUsage() else { return false }
        let problem = await adopt(imported, sessionKeys: handoff.sessionKeys)
        if handoff.opensAtLogin { opensAtLogin() }
        services.finishHandoff()
        if let problem { tell(String(localized: "ClaudeUsage 설정을 가져왔습니다"), problem) }
        return true
    }

    /// 가져오지 못한 웹 로그인이 있으면 사용자에게 알릴 말을 돌려준다.
    /// - Parameter sessionKeys: 넘겨받은 키. 있으면 빠진 로그인의 Keychain 접근을 사용자에게 묻지 않는다.
    private func adopt(_ imported: ClaudeUsageImport, sessionKeys: [String: String]? = nil) async -> String? {
        preferences.current = imported.preferences
        var (failed, isOffline) = (0, false)
        for login in imported.webLogins {
            if let sessionKeys, sessionKeys[login.id] == nil {
                failed += 1
                continue
            }
            do {
                try await services.connectImported(login, sessionKeys?[login.id])
            } catch {
                failed += 1
                if (error as? WebLoginRefusal)?.isOffline == true { isOffline = true }
            }
        }
        await accounts.adopt(imported)
        // 인터넷이 끊겨 못 가져온 것은 다시 해 볼 수 있게 단추를 남긴다.
        if !isOffline {
            services.defaults.set("done", forKey: Self.importKey)
            canImport = false
        }
        let advice =
            isOffline
            ? String(localized: "인터넷에 연결한 뒤 「ClaudeUsage에서 가져오기」를 다시 누르세요.") : String(localized: "계정 화면에서 다시 로그인하세요.")
        Task { await monitor.refresh(access: .open) }
        return failed == 0 ? nil : String(localized: "웹 로그인 \(failed)개는 가져오지 못했습니다. \(advice)")
    }

    private func finishImport(_ problem: String?) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: ClaudeUsageImport.bundleIdentifier)
        guard !running.isEmpty else {
            let done = AlertText(
                title: String(localized: "ClaudeUsage 설정을 가져왔습니다"), message: problem ?? "", canCancel: false)
            _ = services.windows.ask(done)
            return
        }
        let advice = String(
            localized: "두 앱을 함께 켜 두면 같은 계정을 두 번 조회합니다. 앞으로 켜지지 않게 하려면 시스템 설정의 로그인 항목에서 ClaudeUsage를 끄세요.")
        let message = [problem, advice].compactMap { $0 }.joined(separator: "\n\n")
        if confirm(String(localized: "가져왔습니다. ClaudeUsage를 종료할까요?"), message, String(localized: "ClaudeUsage 종료")) {
            running.forEach { $0.terminate() }
        }
    }

    // MARK: - 앱

    private var isResetting = false

    func report(_ outcome: CommandInstaller.Outcome) {
        switch outcome {
        case .installed(let link):
            tell(
                String(localized: "agentusage 명령을 설치했습니다"), String(localized: "터미널에서 agentusage를 실행하세요.\n\(link.path)"))
        case .occupied(let link):
            tell(String(localized: "agentusage 명령을 설치하지 못했습니다"), String(localized: "같은 이름의 다른 명령이 있습니다.\n\(link.path)"))
        case .failed: tell(String(localized: "agentusage 명령을 설치하지 못했습니다"), String(localized: "링크를 만들 수 있는 폴더가 없습니다."))
        }
    }

    /// 지우는 일은 앱이 끝나면서 한다. 그래서 `done`은 지웠다는 뜻이 아니라 지우러 끝낸다는 뜻이다.
    /// - Parameter command: 명령이 시켰으면 그 부탁
    @discardableResult
    func resetEverything(command: String? = nil) async -> Outcome {
        let requester = command == nil ? Requester.user : .command
        guard !isResetting else { return .failed(String(localized: "이미 지우고 있습니다.")) }
        isResetting = true
        defer { isResetting = false }
        let codex = accounts.entries.map(\.account).filter { $0.service == .codex && $0.login(.managed) != nil }
        let prompt = UsageRules.resetPrompt(codex: codex.map(\.name))
        guard await ask(prompt, isDestructive: true, by: requester) else { return .declined }
        let left = await accounts.logOutEverything()
        if !left.isEmpty {
            let prompt = UsageRules.resetAnywayPrompt(signedIn: left)
            guard await ask(prompt, isDestructive: true, by: requester) else { return .declined }
        }
        AppDataResetRequest.pending = AppDataResetRequest(command: command)
        services.command.uninstall()
        services.quit()
        return .done
    }

    private func confirm(_ title: String, _ message: String, _ action: String, isDestructive: Bool = false) -> Bool {
        services.windows.ask(AlertText(title: title, message: message, action: action, isDestructive: isDestructive))
    }

    func tell(_ title: String, _ message: String) {
        afterCurrentTask {
            _ = self.services.windows.ask(AlertText(title: title, message: message, canCancel: false))
        }
    }

    /// Task 안에서 바로 창을 띄우면 닫을 때까지 메인 큐가 멈춰 조회와 메뉴바도 멈춘다.
    private func afterCurrentTask(_ work: @escaping @MainActor () -> Void) {
        RunLoop.main.perform { MainActor.assumeIsolated(work) }
    }

    /// 창을 닫을 때까지 이 Task만 기다린다.
    private func answer<Answer: Sendable>(to work: @escaping @MainActor () -> Answer) async -> Answer {
        await withCheckedContinuation { continuation in afterCurrentTask { continuation.resume(returning: work()) } }
    }
}
