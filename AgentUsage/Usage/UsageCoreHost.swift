import Darwin
import Foundation
import Security

/// Rust 조회 코드가 맥에 맡기는 일. 어느 스레드에서든 불리고 끝날 때까지 막는다.
nonisolated protocol UsageCoreHosting: Sendable {
    func accounts() async -> [CoreAccount]
    func http(_ request: CoreHTTPRequest) async -> CoreHTTPResponse?
    func claudeToken(_ login: CoreLogin, mayPrompt: Bool) async throws(CoreProblem) -> CoreAccessToken
    func refreshClaudeLogin(_ login: CoreLogin) async throws(CoreProblem)
    func claudeSession(_ login: CoreLogin) async throws(CoreProblem) -> String
    func claudeVersion() async -> String?
    func codexCommand() async throws(CoreProblem) -> CoreProgram
    /// 로그인할 공식 CLI. 없으면 `executableNotFound`를 던지고, 그러면 Rust가 설치한 뒤 다시 묻는다.
    func signInProgram(_ service: UsageService) async throws(CoreProblem) -> CoreProgram
    /// 명령이 꺼져 있는 앱에 일을 맡기려고 켠다.
    func openApp() async
    func antigravityInstallation() async throws(CoreProblem) -> String
    /// 표준 오류에 `stopsAt`이 나오면 바로 끝내고 `loginExpired`로 답한다.
    func runAntigravity(_ arguments: [String], timeout: TimeInterval, stopsAt: String?) async throws(CoreProblem) -> String
    /// 끝나지 않은 전환의 기록. 토큰이 들어 있다.
    func switchRecord() async throws(CoreProblem) -> String?
    /// nil이면 지운다. 다시 읽어 확인한 뒤에 돌아온다.
    func saveSwitchRecord(_ text: String?) async throws(CoreProblem)
    func claudePlace(_ login: CoreLogin) async throws(CoreProblem) -> CoreClaudePlace
    func readSecret(service: String, account: String) async throws(CoreProblem) -> String?
    func writeSecret(_ value: String, service: String, account: String) async throws(CoreProblem)
    /// Codex 기본 로그인을 쓰고 있는 프로그램
    func codexPrograms() async -> CoreRunningPrograms
    /// 이 프로그램만 끝낸다. 모두 끝났으면 참이다.
    func endCodexPrograms(_ ids: [String]) async -> Bool
    /// 사용량을 묻는 외부 명령을 끝내고 더 실행하지 않는다. 토큰을 갱신하는 Claude Code는 끊지 않는다.
    func stopCommands() async
}

nonisolated struct CoreRunningPrograms: Encodable, Equatable, Sendable {
    /// 사용자에게 보일 이름
    var names: [String] = []
    /// 하나하나를 가리키는 값
    var ids: [String] = []
}

nonisolated struct CoreHTTPRequest: Decodable, Sendable {
    let url: URL
    let headers: [[String]]
    let timeoutSeconds: Double
}

nonisolated struct CoreHTTPResponse: Encodable, Sendable {
    let status: Int
    var retryAfter: String?
    let body: String
}

nonisolated struct CoreAccessToken: Encodable, Sendable {
    let value: String
    let isExpired: Bool
    let revision: String
}

/// 실행할 공식 CLI
nonisolated struct CoreProgram: Encodable, Sendable {
    let path: String
    /// 자식에게 넘길 환경 변수 전부. 로그인 폴더는 Rust가 로그인마다 더한다.
    let environment: [String: String]
}

/// Claude Code 로그인 한 벌이 있는 곳
nonisolated struct CoreClaudePlace: Encodable, Equatable, Sendable {
    struct Credential: Encodable, Equatable, Sendable {
        let kind: String
        var path: String?
        var service: String?
        var account: String?
    }

    let folder: String
    let profile: String
    let credential: Credential
}

// MARK: - 요청 읽기와 답 쓰기

nonisolated enum UsageCoreReply {
    private struct Request: Decodable, Sendable {
        let kind: String
        var request: CoreHTTPRequest?
        var login: CoreLogin?
        var mayPrompt: Bool?
        var arguments: [String]?
        var timeoutSeconds: Double?
        var stopsAt: String?
        var text: String?
        var service: String?
        var account: String?
        var value: String?
        var ids: [String]?
    }

    private struct Reply<Value: Encodable>: Encodable {
        var value: Value?
        var problem: CoreProblem?
    }

    static func make(_ host: any UsageCoreHosting, _ text: UnsafePointer<CChar>) -> String {
        guard let request = CoreJSON.value(Request.self, from: text) else { return problem(.unavailable) }
        return waiting { await answer(host, request) }
    }

    private static func answer(_ host: any UsageCoreHosting, _ request: Request) async -> String {
        do throws(CoreProblem) {
            switch (request.kind, request.login) {
            case ("accounts", _): return value(await host.accounts())
            case ("http", _):
                guard let http = request.request, let response = await host.http(http) else { throw .unavailable }
                return value(response)
            case ("claude_token", let login?):
                return value(try await host.claudeToken(login, mayPrompt: request.mayPrompt ?? false))
            case ("refresh_claude_login", let login?):
                try await host.refreshClaudeLogin(login)
                return value(String?.none)
            case ("claude_session", let login?): return value(try await host.claudeSession(login))
            case ("claude_version", _): return value(await host.claudeVersion())
            case ("codex_command", _): return value(try await host.codexCommand())
            case ("sign_in_program", _):
                guard let service = request.service.flatMap(UsageService.init) else { throw .unavailable }
                return value(try await host.signInProgram(service))
            case ("open_app", _):
                await host.openApp()
                return value(String?.none)
            case ("antigravity_installation", _): return value(try await host.antigravityInstallation())
            case ("run_antigravity", _):
                return value(
                    try await host.runAntigravity(
                        request.arguments ?? [], timeout: request.timeoutSeconds ?? 0, stopsAt: request.stopsAt))
            case ("switch_record", _): return value(try await host.switchRecord())
            case ("save_switch_record", _):
                try await host.saveSwitchRecord(request.text)
                return value(String?.none)
            case ("claude_place", let login?): return value(try await host.claudePlace(login))
            case ("read_secret", _):
                guard let service = request.service, let account = request.account else { throw .unavailable }
                return value(try await host.readSecret(service: service, account: account))
            case ("write_secret", _):
                guard let service = request.service, let account = request.account, let secret = request.value
                else { throw .unavailable }
                try await host.writeSecret(secret, service: service, account: account)
                return value(String?.none)
            case ("codex_programs", _): return value(await host.codexPrograms())
            case ("end_codex_programs", _): return value(await host.endCodexPrograms(request.ids ?? []))
            default: throw .unavailable
            }
        } catch {
            return problem(error)
        }
    }

    private static func value(_ value: some Encodable) -> String { CoreJSON.string(Reply(value: value)) }
    private static func problem(_ problem: CoreProblem) -> String {
        CoreJSON.string(Reply<String>(problem: problem))
    }

    /// Rust 스레드는 Swift 협력 스레드가 아니라서 기다려도 다른 작업을 막지 않는다.
    private static func waiting(_ work: @escaping @Sendable () async -> String) -> String {
        let result = Box()
        let finished = DispatchSemaphore(value: 0)
        Task.detached(priority: .utility) {
            result.value = await work()
            finished.signal()
        }
        finished.wait()
        return result.value
    }

    private final class Box: @unchecked Sendable {
        var value = ""
    }
}

// MARK: - 맥

nonisolated struct UsageCoreHost: UsageCoreHosting {
    private let antigravity = VerifiedAntigravity()

    func accounts() async -> [CoreAccount] {
        await UsageAccountDirectory(providers: AccountProviders.all(), preferences: AccountPreferenceStore())
            .accounts()
    }

    func http(_ request: CoreHTTPRequest) async -> CoreHTTPResponse? {
        var target = URLRequest(url: request.url, timeoutInterval: request.timeoutSeconds)
        target.httpShouldHandleCookies = false
        for header in request.headers where header.count == 2 {
            target.setValue(header[1], forHTTPHeaderField: header[0])
        }
        guard let (data, response) = try? await PrivateSession.shared.data(for: target), let http = response as? HTTPURLResponse
        else { return nil }
        return CoreHTTPResponse(
            status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
            body: String(decoding: data, as: UTF8.self))
    }

    // MARK: Claude Code

    func claudeToken(_ login: CoreLogin, mayPrompt: Bool) async throws(CoreProblem) -> CoreAccessToken {
        let credential = try await credential(of: slot(for: login), mayPrompt: mayPrompt)
        return CoreAccessToken(
            value: credential.accessToken, isExpired: credential.isExpired,
            revision: ClaudeLoginOwner.revision(of: credential))
    }

    func refreshClaudeLogin(_ login: CoreLogin) async throws(CoreProblem) {
        let slot = try await slot(for: login)
        guard slot.canRunCLI else { throw .unavailable }
        switch await ClaudeCodeCLI.refreshLogin(configDirectoryValue: slot.cliConfigDirectoryValue) {
        case .refreshed: return
        case .notLoggedIn: throw .loginExpired
        case .executableNotFound: throw .executableNotFound
        case .unavailable: throw .unavailable
        }
    }

    func claudeVersion() async -> String? { await ClaudeCodeCLI.installedVersion() }

    private func slot(for login: CoreLogin) async throws(CoreProblem) -> ClaudeCodeLoginSlot {
        if login.kind == .default { return .defaultSlot() }
        if login.kind == .managed,
            !ClaudeLoginFolder.ownsManaged(URL(fileURLWithPath: login.reference))
        {
            throw .accountChanged
        }
        return await ClaudeLoginFolder.slot(login.reference)
    }

    private func credential(of slot: ClaudeCodeLoginSlot, mayPrompt: Bool) async throws(CoreProblem)
        -> ClaudeCodeOAuthCredential
    {
        switch await slot.currentCredential(interactive: mayPrompt) {
        case .credential(let credential): return credential
        case .needsPermission: throw .needsPermission
        case .missing: throw .loginExpired
        }
    }

    // MARK: 기본 로그인 전환

    /// 모두 지우기가 끊긴 전환의 원래 로그인까지 지우지 않게 다른 비밀 값과 따로 둔다.
    private var switchVault: SecurityFrameworkOAuthCredentialVault {
        SecurityFrameworkOAuthCredentialVault(
            service: AppIdentifiers.credentialRecoveryService(bundleIdentifier: AppDistribution.current.bundleIdentifier))
    }
    private static let switchReference = "oauth.account-switch-recovery.v1"

    func switchRecord() async throws(CoreProblem) -> String? {
        do {
            return try switchVault.loadPayload(reference: Self.switchReference).map { String(decoding: $0, as: UTF8.self) }
        } catch { throw .unavailable }
    }

    func saveSwitchRecord(_ text: String?) async throws(CoreProblem) {
        do {
            if let text {
                try switchVault.savePayload(Data(text.utf8), reference: Self.switchReference)
            } else {
                try switchVault.deletePayload(reference: Self.switchReference)
            }
        } catch { throw .unavailable }
        guard try await switchRecord() == text else { throw .unavailable }
    }

    func claudePlace(_ login: CoreLogin) async throws(CoreProblem) -> CoreClaudePlace {
        let slot = try await slot(for: login)
        // 어느 항목인지 짐작한 폴더에는 쓰지 않는다.
        guard slot.canRunCLI, let credential = await slot.credentialPlace() else { throw .unavailable }
        return CoreClaudePlace(folder: slot.configDirectory.path, profile: slot.profileFile.path, credential: credential)
    }

    func readSecret(service: String, account: String) async throws(CoreProblem) -> String? {
        switch await ClaudeCodeKeychainCLI.read(service: service, account: account) {
        case .payload(let value): return value
        case .notFound: return nil
        case .failed: throw .needsPermission
        }
    }

    func writeSecret(_ value: String, service: String, account: String) async throws(CoreProblem) {
        guard await ClaudeCodeKeychainCLI.update(service: service, account: account, payload: value) else {
            throw .unavailable
        }
    }

    func codexPrograms() async -> CoreRunningPrograms {
        let running = RunningCodex.now()
        return CoreRunningPrograms(names: running.names, ids: running.ids)
    }
    func endCodexPrograms(_ ids: [String]) async -> Bool { await RunningCodex.end(ids) }

    // MARK: 웹 로그인

    func claudeSession(_ login: CoreLogin) async throws(CoreProblem) -> String {
        guard ClaudeWebLogins.shared.all.contains(where: { $0.id == login.reference }) else { throw .accountChanged }
        let key: String?
        do {
            key = try ClaudeWebLogins.shared.sessionKey(for: login.reference)
        } catch ClaudeKeychainStoreError.unexpectedStatus(let status)
            where [errSecAuthFailed, errSecInteractionNotAllowed].contains(status)
        {
            throw .needsPermission
        } catch {
            throw .unavailable
        }
        guard let key else { throw .loginExpired }
        return key
    }

    // MARK: Codex, Antigravity

    func codexCommand() async throws(CoreProblem) -> CoreProgram {
        guard let path = CodexCLI.executable()?.path else { throw .executableNotFound }
        return CoreProgram(
            path: path,
            environment: [
                "HOME": FileManager.default.realHomeDirectory.path, "PATH": CodexCLI.searchPath,
                "LANG": "en_US.UTF-8",
            ])
    }

    func signInProgram(_ service: UsageService) async throws(CoreProblem) -> CoreProgram {
        // 시험과 개발용 화면에서는 설치된 CLI를 쓰지도, 새로 설치하지도 않는다.
        guard AppRuntimeEnvironment.mayRunInstalledClaudeCode else { throw .unavailable }
        switch service {
        case .claude:
            guard let program = await ClaudeCodeCLI.program() else { throw .executableNotFound }
            return program
        case .codex: return try await codexCommand()
        case .antigravity: return try await antigravity.program()
        }
    }

    /// 쓰던 앱을 가리지 않게 뒤에서 켠다.
    func openApp() async {
        _ = await ExternalCommand.run(
            URL(fileURLWithPath: "/usr/bin/open"), arguments: ["-g", Bundle.main.bundlePath],
            environment: ["PATH": "/usr/bin:/bin"],
            currentDirectory: FileManager.default.temporaryDirectory, timeout: 10)
    }

    func antigravityInstallation() async throws(CoreProblem) -> String { try await antigravity.installation() }

    func runAntigravity(_ arguments: [String], timeout: TimeInterval, stopsAt: String?) async throws(CoreProblem) -> String {
        try await antigravity.run(arguments, timeout: timeout, stopsAt: stopsAt)
    }

    func stopCommands() async { await antigravity.stop() }
}

/// 서명을 확인한 AGY만 실행한다. 설치가 그대로면 확인한 결과를 다시 쓴다.
private actor VerifiedAntigravity {
    private typealias Run = Task<AntigravityCLIReportProcessResult, any Error>

    private var verified: (installation: [String], executable: AntigravityExecutable)?
    private var runs: [UUID: Run] = [:]
    /// 확인한 실행 파일을 기억하므로 하나를 계속 쓴다.
    private let runner = AntigravityCLIReportProcessRunner()
    private var isStopped = false

    /// 앱과 터미널은 PATH가 달라 찾은 후보도 다르다. 실행할 파일만 적어야 둘이 같은 설치로 본다.
    func installation() throws(CoreProblem) -> String {
        AntigravityExecutableFinder.fingerprint(of: try verifiedExecutable().url)
    }

    func program() throws(CoreProblem) -> CoreProgram {
        CoreProgram(
            path: try verifiedExecutable().url.path, environment: AntigravityCLIReportEnvironment.values())
    }

    func stop() async {
        isStopped = true
        for run in runs.values { run.cancel() }
        for run in runs.values { _ = await run.result }
    }

    func run(_ arguments: [String], timeout: TimeInterval, stopsAt: String?) async throws(CoreProblem) -> String {
        let executable = try verifiedExecutable()
        guard !isStopped else { throw .unavailable }
        let workspace = AntigravityCLIReportWorkspace.url(in: AppStoragePaths.antigravityDirectory())
        do {
            var request = AntigravityCLIReportProcessRequest(
                executable: executable, arguments: arguments, environment: AntigravityCLIReportEnvironment.values(),
                workingDirectoryURL: try AntigravityCLIReportWorkspace.prepare(at: workspace),
                timeout: .seconds(timeout))
            request.stopsAtError = stopsAt
            let (id, run) = (UUID(), Run { [runner] in try await runner.run(request) })
            runs[id] = run
            defer { runs[id] = nil }
            let result = try await run.value
            // 실패해도 모델이 답했는지는 출력에 있다.
            if result.exitStatus != 0, result.standardOutput.isEmpty { throw CoreProblem.reportFailed }
            return String(decoding: result.standardOutput, as: UTF8.self)
        } catch AntigravityCLIReportProcessError.timedOut {
            throw .reportFailed
        } catch AntigravityCLIReportProcessError.stopped {
            throw .loginExpired
        } catch let problem as CoreProblem {
            throw problem
        } catch {
            throw .unavailable
        }
    }

    private func verifiedExecutable() throws(CoreProblem) -> AntigravityExecutable {
        let finder = AntigravityExecutableFinder()
        let installation = finder.candidates.map(AntigravityExecutableFinder.fingerprint)
        if let verified, verified.installation == installation { return verified.executable }
        switch finder.find() {
        case .notFound: throw .executableNotFound
        case .rejected: throw .executableRejected
        case .found(let executable):
            verified = (installation, executable)
            return executable
        }
    }
}
