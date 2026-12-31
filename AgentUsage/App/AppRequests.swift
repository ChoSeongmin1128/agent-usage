import Foundation

/// 명령(`agentusage set`, `agentusage account` 등)이 맡긴 일을 한다. 화면에서 하는 것과 같은 코드를 쓰고, 되돌리기 어려운 일은 사용자에게 묻는다.
@MainActor
final class AppRequests {
    private unowned let app: AppController
    private var watcher: FolderWatcher?

    init(app: AppController) { self.app = app }

    private var core: UsageCore { app.services.core }

    func start() {
        watcher = FolderWatcher(directory: core.requestsURL) { [weak self] in Task { await self?.take() } }
        // 명령이 앱을 켜면서 맡긴 일
        Task { await take() }
    }

    func stop() { watcher = nil }

    func take() async {
        for request in await core.takeRequests() {
            // 사용자를 기다리는 일이 다음 일을 막지 않게 한다.
            Task {
                core.log(
                    String(localized: "명령"), "\(request.request.kind)\(request.request.key.map { " \($0)" } ?? "")")
                if let reply = await perform(request) { await core.answer(request.id, reply) }
            }
        }
    }

    /// 지금 답할 것이 없으면 nil이다.
    private func perform(_ request: CoreRequest) async -> CoreReply? {
        let body = request.request
        switch body.kind {
        case "settings": return .done(UsageRules.settings(app.preferences.current, system: systemSettings))
        case "set": return set(body.key ?? "", body.value ?? "")
        case "accounts":
            await app.accounts.find()
            return .done(.array(app.accountSettings.map(summary)))
        case "login": return await signIn(body, request.id)
        case "import": return reply(await waiting(request.id) { await app.actions.importClaudeUsage(by: .command) })
        case "update":
            guard app.updater.isAvailable else { return .refused(.noUpdates) }
            app.updater.check()
            return .done()
        case "reset":
            // 지우는 것은 앱이 끝나면서 한다. 그때까지 명령을 기다리게 둔다.
            let outcome = await waiting(request.id) { await app.actions.resetEverything(command: request.id) }
            return outcome == .done ? nil : reply(outcome)
        default: break
        }
        guard let entry = app.accounts.entries.first(where: { $0.id == body.account }) else {
            return .refused(.accountNotFound)
        }
        switch body.kind {
        case "rename": app.accounts.rename(entry, to: body.value ?? "")
        case "show", "hide": app.accounts.show(entry, body.kind == "show")
        case "move": app.accounts.move(entry.id, to: body.place ?? 0)
        case "terminal":
            guard app.accounts.canSwitch(to: entry) else { return .refused(.notForTerminal) }
            return reply(await waiting(request.id) { await app.actions.useInTerminal(entry, by: .command) })
        case "remove": return reply(await waiting(request.id) { await app.actions.remove(entry, by: .command) })
        // 명령이 앱보다 새 판일 수 있다.
        default: return .refused(.unknown)
        }
        await app.accounts.find()
        return .done()
    }

    private func waiting(_ id: String, _ work: () async -> AccountActions.Outcome) async -> AccountActions.Outcome {
        await core.answer(id, .waiting(.confirm))
        return await work()
    }

    private func reply(_ outcome: AccountActions.Outcome) -> CoreReply {
        switch outcome {
        case .done: .done()
        case .declined: .refused(.declined)
        case .failed(let problem): .failed(problem)
        }
    }

    // MARK: - 설정

    /// macOS와 Sparkle이 맡은 설정
    private var systemSettings: [String: Bool] {
        app.loginItem.refresh()
        var settings = ["app.open-at-login": app.loginItem.isOn]
        if app.updater.isAvailable { settings["app.auto-update"] = app.updater.updatesAutomatically }
        return settings
    }

    private func set(_ key: String, _ value: String) -> CoreReply {
        guard let change = UsageRules.setting(key, to: value, in: app.preferences.current, system: systemSettings)
        else { return .refused(.settingNotSaved) }
        if change.isRefused == true { return .failed(change.text) }
        if let preferences = change.preferences?.decoded(as: AppPreferences.self) {
            app.preferences.current = preferences
        }
        if case .bool(let isOn)? = change.system?.last {
            if key == "app.auto-update" { app.updater.updatesAutomatically = isOn } else { app.loginItem.isOn = isOn }
            if key == "app.open-at-login", let notice = app.loginItem.state.notice { return .failed(notice) }
        }
        return .done(.object(["text": .string(change.text)]))
    }

    // MARK: - 계정

    private func summary(_ account: AccountSetting) -> JSONValue {
        let (row, owner) = (account.row, account.row.account.owner)
        let terminal =
            switch account.terminal {
            case .current: "current"
            case .available, .switching: "available"
            case nil: "none"
            }
        return .object([
            "id": .string(account.id), "service": .string(row.account.service.rawValue), "name": .string(account.name),
            "email": owner.email.map(JSONValue.string) ?? .null,
            "organization": owner.organizationName.map(JSONValue.string) ?? .null,
            "detail": .string(row.detail), "is_shown": .bool(account.isShown), "is_in_menu_bar": .bool(row.isInMenuBar),
            "terminal": .string(terminal), "can_remove": .bool(account.canRemove),
            "status": .string(row.hasProblem ? row.status : ""),
        ])
    }

    /// 로그인은 사용자가 브라우저에서 마친다.
    private func signIn(_ body: CoreRequest.Body, _ id: String) async -> CoreReply {
        guard let service = body.service else { return .refused(.unknown) }
        let entry = app.accounts.entries.first { $0.id == body.account }
        let logins = app.actions.logins
        switch logins.start(service, entry?.account) {
        case .opened: return .refused(.webLogin)
        case .choosing:
            app.showSettings(.accounts)
            return .refused(.chooseInApp)
        case .running(let line, let task):
            await tell(id, about: line)
            switch await task.value {
            case .signedIn(let name): return .done(.object(["name": .string(name)]))
            case .cancelled: return .refused(.loginCancelled)
            case .failed(let problem):
                logins.cancel(service)
                return .failed(problem)
            }
        }
    }

    /// 로그인하는 동안 사용자가 할 일을 명령에 알린다.
    private func tell(_ id: String, about line: AccountLogins.Line) async {
        let logins = app.actions.logins
        var told: AccountLogins.Line.Stage?
        while let now = logins.lines[line.service], now.id == line.id, now.isRunning {
            if now.stage != told {
                told = now.stage
                switch now.stage {
                case .waiting(_, isOpen: false, _): logins.openBrowser(line.service)
                case .waiting(_, _, needsCode: true):
                    app.showSettings(.accounts)
                    await core.answer(id, .waiting(.code))
                case .waiting: await core.answer(id, .waiting(.browser))
                case .installing: await core.answer(id, .waiting(.install))
                case .choosing, .starting, .checking, .failed: break
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
