import AgentUsageCore
import Foundation

/// 맥과 Windows가 함께 쓰는 Rust 조회 코드. 막히는 호출이라 전용 스레드에서 돌린다.
nonisolated struct UsageCore: Sendable {
    /// 뒤로 갈수록 할 수 있는 일이 많다.
    enum Access: String, Encodable, Comparable, CaseIterable, Sendable {
        /// 팝오버를 열 때. 2분 안에 읽은 값이 있으면 그대로 쓴다.
        case open
        /// 10초 안에 묻지 않았으면 다시 묻는다.
        case refresh
        /// 앱 밖에서 하던 로그인이 끝났다. 읽지 못하던 계정은 바로 다시 묻고 나머지는 `open`과 같다.
        case signedIn = "signed_in"
        /// 사용자가 로그인 읽기를 허용하려고 눌렀다. 키체인 확인 창이 뜰 수 있다.
        case permit

        static func < (first: Self, second: Self) -> Bool {
            allCases.firstIndex(of: first)! < allCases.firstIndex(of: second)!
        }
    }

    static let shared = UsageCore(
        directory: AppStoragePaths.applicationSupportDirectory().appendingPathComponent("usage", isDirectory: true),
        host: UsageCoreHost())

    let directoryURL: URL
    private let host: any UsageCoreHosting
    private var directory: String { directoryURL.path }

    init(directory: URL, host: any UsageCoreHosting) {
        directoryURL = directory
        self.host = host
    }

    /// 여러 계정을 한꺼번에 불러도 된다. 묻고 있는 계정을 다시 물으면 앞선 조회를 기다렸다가 그 결과로 모자랄 때만 묻는다.
    func ask(_ account: CoreAccount, _ access: Access) async -> CoreAnswer? {
        await call(CoreCall(kind: .ask, account: account, access: access))
    }

    func contents() async -> CoreContents {
        await call(CoreCall(kind: .contents)) ?? CoreContents()
    }

    /// 계정마다 자동으로 다시 물을 시각과 앱이 깨어날 시각
    func nextChecks(_ accounts: [CoreAccount], _ attention: CoreAttention) async -> CoreCheckPlan {
        await call(CoreCall(kind: .nextChecks, accounts: accounts, attention: attention)) ?? CoreCheckPlan()
    }

    /// Claude Code 토큰의 주인. 로그인을 연결하거나 바꿀 때만 확인한다.
    func claudeOwner(token: String) async throws(CoreProblem) -> CoreOwner {
        let answer: CoreClaudeOwner? = await call(CoreCall(kind: .claudeOwner, token: token))
        guard let owner = answer?.owner else { throw answer?.problem ?? .unavailable }
        return owner
    }

    /// 서비스 회사가 알린 장애. 확인하지 못한 서비스는 없고, 장애가 없으면 nil이다.
    func serviceIssues() async -> [UsageService: ServiceIssue?] {
        let found: [String: ServiceIssue?] = await call(CoreCall(kind: .serviceIssues)) ?? [:]
        return Dictionary(
            uniqueKeysWithValues: found.compactMap { key, issue in UsageService(rawValue: key).map { ($0, issue) } })
    }

    /// claude.ai 세션 키로 볼 수 있는 조직마다의 주인. 사용량을 볼 가능성이 큰 조직이 먼저다.
    /// - Parameter known: 이 로그인을 앞서 확인했을 때의 주인
    func webOrganizations(session: String, known: CoreOwner? = nil) async throws(WebLoginRefusal) -> [CoreOwner] {
        let answer: CoreWebOrganizations? = await call(
            CoreCall(kind: .webOrganizations, session: session, known: known))
        guard let answer else { throw .unreadable }
        if let refusal = answer.refusal { throw refusal }
        return answer.organizations
    }

    func selectMenuBarAccount(_ id: String, _ service: UsageService) async -> Bool {
        await call(CoreCall(kind: .selectMenuBarAccount, service: service, accountId: id)) ?? false
    }

    /// 지운 계정의 기록을 버린다.
    func forget(_ id: String) async -> Bool { await call(CoreCall(kind: .forget, accountId: id)) ?? false }

    // MARK: 로그인

    /// 공식 CLI로 로그인한다. 없으면 먼저 설치한다. 토큰은 CLI가 저장하고 앱은 단계만 본다.
    /// - Parameters:
    ///   - folder: 로그인을 둘 폴더. nil이면 CLI의 기본 자리다.
    ///   - onStage: 단계가 바뀔 때마다 부른다.
    func signIn(
        _ id: String, _ service: UsageService, folder: String?,
        onStage: @escaping @MainActor (CoreSignInStage) -> Void
    ) async -> CoreSignInOutcome {
        struct Next: Decodable, Sendable {
            let number: Int
            let stage: CoreSignInStage
        }
        let watching = Task {
            var number = 0
            while !Task.isCancelled {
                let next: Next? = await call(CoreCall(kind: .signInStage, id: id, after: number))
                guard let next, !Task.isCancelled else { continue }
                number = next.number
                await onStage(next.stage)
            }
        }
        defer { watching.cancel() }
        return await call(CoreCall(kind: .signIn, service: service, id: id, folder: folder))
            ?? CoreSignInOutcome(kind: .failed, message: String(localized: "로그인을 시작하지 못했습니다."))
    }

    /// 로그인 페이지가 보여 준 코드를 넘긴다.
    func sendSignInCode(_ id: String, _ code: String) async {
        let _: Bool? = await call(CoreCall(kind: .signInCode, id: id, code: code))
    }

    func cancelSignIn(_ id: String) async { let _: Bool? = await call(CoreCall(kind: .cancelSignIn, id: id)) }

    // MARK: 로그

    /// 문제를 찾을 때 볼 로그에 남긴다. 메일과 폴더, 키는 Rust가 가린다. 파일에 쓰는 동안 부른 스레드를 막는다.
    /// - Parameter isDetailed: 자세한 로그를 켰을 때만 남길지
    func log(_ topic: String, _ text: String, isDetailed: Bool = false) {
        let _: Bool? = callNow(CoreCall(kind: .log, topic: topic, text: text, isDetailed: isDetailed))
    }

    /// 자세한 로그가 꺼질 때까지 남은 시간. 꺼져 있으면 nil이다.
    func detailedLog() async -> CoreDetailedLog? { await call(CoreCall(kind: .detailedLogUntil)) }

    /// 켜 두면 스스로 꺼진다.
    func setDetailedLog(_ isOn: Bool) async {
        let _: Bool? = await call(CoreCall(kind: .setDetailedLog, isOn: isOn))
    }

    /// 최근 로그. 오래된 것이 먼저다.
    func logLines(_ count: Int) async -> [String] { await call(CoreCall(kind: .logLines, count: count)) ?? [] }

    // MARK: 명령이 맡긴 일

    var requestsURL: URL { directoryURL.appendingPathComponent("requests", isDirectory: true) }

    /// 아직 받지 않은 일. 한 번만 나온다.
    func takeRequests() async -> [CoreRequest] { await call(CoreCall(kind: .takeRequests)) ?? [] }

    func answer(_ id: String, _ reply: CoreReply) async {
        let _: Bool? = await call(CoreCall(kind: .answerRequest, id: id, reply: reply))
    }

    // MARK: 기본 로그인 전환

    /// 전환하기 전에 보여 줄 글. `name`은 새로 기본이 될 계정이다.
    func planSwitch(_ service: UsageService, to name: String) async -> CorePrompt? {
        await call(CoreCall(kind: .planSwitch, service: service, name: name))
    }

    /// 두 로그인의 주인을 확인하고 맞바꾼다. 하지 못하면 보여 줄 글을 돌려준다.
    /// - Parameter programs: 끝내도 된다고 사용자가 확인한 프로그램
    func switchDefault(_ exchange: CoreExchange, ending programs: [String]) async -> String? {
        struct Result: Decodable, Sendable { let problem: String? }
        let result: Result? = await call(CoreCall(kind: .switchDefault, exchange: exchange, programs: programs))
        return result.map(\.problem) ?? String(localized: "터미널 로그인을 바꾸지 못했습니다.")
    }

    /// 지난번에 끊긴 전환을 되돌린다.
    func recoverSwitch() async -> CoreRecovery {
        await call(CoreCall(kind: .recoverSwitch)) ?? CoreRecovery(kind: .settled)
    }

    /// 되돌리려고 보관하던 로그인을 버리고 다시 전환할 수 있게 한다.
    func discardSwitch() async -> Bool { await call(CoreCall(kind: .discardSwitch)) ?? false }

    /// 앱을 끝낼 때 부른다. 바꾸기 시작하지 않은 전환을 그만둔다.
    func stopSwitching() async { let _: Bool? = await call(CoreCall(kind: .stopSwitching)) }

    /// 앱이나 명령이 끝날 때 부른다. 진행 중인 외부 명령은 부모가 없으면 끝낼 사람이 없다.
    func stopCommands() async { await host.stopCommands() }

    /// 화면과 같은 언어. macOS가 앱마다 고른 언어까지 본다. 번역이 없는 시험용 앱은 원문인 한국어다.
    /// 무엇을 부르든 그 전에 한 번 정한다.
    nonisolated static let language: String = {
        let isTranslated = Bundle.main.localizations.contains("ko")
        let language = isTranslated && Bundle.main.preferredLocalizations.first == "en" ? "en" : "ko"
        agentusage_choose_language(CoreJSON.string(language))
        return language
    }()

    /// 명령줄로 실행하고 끝난 상태를 돌려준다. 부른 스레드를 막는다.
    func runCommand(_ arguments: [String], version: String) -> Int32 {
        withHost { callbacks in
            agentusage_command(
                CoreJSON.string(directory), CoreJSON.string(version), callbacks, CoreJSON.string(arguments))
        }
    }

    private func call<Value: Decodable & Sendable>(_ call: CoreCall) async -> Value? {
        await BlockingWork.run { callNow(call) }
    }

    private func callNow<Value: Decodable & Sendable>(_ call: CoreCall) -> Value? {
        withHost { callbacks in
            CoreJSON.take(agentusage_call(CoreJSON.string(directory), callbacks, CoreJSON.string(call)))
        }
    }

    private func withHost<Result>(_ body: (AgentUsageHost) -> Result) -> Result {
        _ = Self.language
        let box = HostBox(host: host)
        return withExtendedLifetime(box) {
            body(
                AgentUsageHost(
                    context: Unmanaged.passUnretained(box).toOpaque(),
                    call: { context, request in
                        guard let context else { return nil }
                        let host = Unmanaged<HostBox>.fromOpaque(context).takeUnretainedValue().host
                        return strdup(UsageCoreReply.make(host, request))
                    },
                    release: { _, text in free(text) }))
        }
    }
}

private nonisolated final class HostBox: Sendable {
    let host: any UsageCoreHosting

    init(host: any UsageCoreHosting) {
        self.host = host
    }
}

nonisolated struct CoreNextCheck: Codable, Equatable, Sendable {
    let at: Date
    /// 서버가 이 계정을 묻지 말라고 한 시각
    var blockedUntil: Date?
}

/// 다음 조회 시각을 정하는 데 쓰는, 사용자가 쓰는 모습
nonisolated struct CoreAttention: Encodable, Sendable {
    var isPopoverOpen = false
    var popoverOpenedAt: Date?
    /// 서비스의 세션 파일이 마지막으로 바뀐 시각
    var activeAt: [String: Date] = [:]
    /// 이 앱이 계정마다 마지막으로 물은 시각
    var askedAt: [String: Date] = [:]
    /// 지금 묻고 있거나 잠시 묻지 않기로 한 계정
    var busy: Set<String> = []
}

nonisolated struct CoreCheckPlan: Decodable, Equatable, Sendable {
    var checks: [String: CoreNextCheck] = [:]
    /// 다음에 깨어나 물을 시각. 모두 묻고 있으면 nil이다.
    var wakeAt: Date?
}

/// 되돌리기 어려운 일을 하기 전에 사용자에게 물어볼 글
nonisolated struct CorePrompt: Decodable, Equatable, Sendable {
    let title: String
    let message: String
    let confirm: String
    /// 확인하면 끝낼 프로그램. 확인받은 그대로 돌려준다.
    let programs: [String]
}

/// 끊긴 전환을 되돌려 본 결과
nonisolated struct CoreRecovery: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable {
        case settled
        /// 다른 프로그램이 로그인을 쓰고 있어 나중에 다시 해야 한다.
        case waiting
        case stuck
    }

    let kind: Kind
    var prompt: CorePrompt?
}

private nonisolated struct CoreCall: Encodable, Sendable {
    enum Kind: String, Encodable, Sendable {
        case ask, contents
        case nextChecks = "next_checks"
        case serviceIssues = "service_issues"
        case claudeOwner = "claude_owner"
        case webOrganizations = "web_organizations"
        case selectMenuBarAccount = "select_menu_bar_account"
        case forget
        case signIn = "sign_in"
        case signInStage = "sign_in_stage"
        case signInCode = "sign_in_code"
        case cancelSignIn = "cancel_sign_in"
        case log
        case detailedLogUntil = "detailed_log_until"
        case setDetailedLog = "set_detailed_log"
        case logLines = "log_lines"
        case takeRequests = "take_requests"
        case answerRequest = "answer_request"
        case planSwitch = "plan_switch"
        case switchDefault = "switch"
        case recoverSwitch = "recover_switch"
        case discardSwitch = "discard_switch"
        case stopSwitching = "stop_switching"
    }

    var kind: Kind
    var account: CoreAccount?
    var accounts: [CoreAccount]?
    var attention: CoreAttention?
    var access: UsageCore.Access?
    var service: UsageService?
    var accountId: String?
    var token: String?
    var session: String?
    var known: CoreOwner?
    var name: String?
    var exchange: CoreExchange?
    var programs: [String]?
    var id: String?
    var folder: String?
    var after: Int?
    var code: String?
    var topic: String?
    var text: String?
    var isDetailed: Bool?
    var isOn: Bool?
    var count: Int?
    var reply: CoreReply?
}

nonisolated struct CoreDetailedLog: Decodable, Equatable, Sendable {
    let until: Date
    /// 1h 40m
    let remaining: String
}

/// 명령이 앱에 맡긴 일
nonisolated struct CoreRequest: Decodable, Sendable {
    struct Body: Decodable, Sendable {
        let kind: String
        var key: String?
        var value: String?
        var account: String?
        var service: UsageService?
        var place: Int?
    }

    let id: String
    let request: Body
}

/// 명령에 하는 답. 기다리는 것과 하지 않은 까닭은 이름만 주고, 글은 `core/src/cli/app.rs`가 정한다.
nonisolated struct CoreReply: Encodable, Sendable {
    enum Step: String, Encodable, Sendable { case confirm, browser, code, install }

    enum Refusal: String, Encodable, Sendable {
        case declined
        case accountNotFound = "account_not_found"
        case notForTerminal = "not_for_terminal"
        case webLogin = "web_login"
        case chooseInApp = "choose_in_app"
        case loginCancelled = "login_cancelled"
        case settingNotSaved = "setting_not_saved"
        case noUpdates = "no_updates"
        case unknown
    }

    let state: String
    var step: Step?
    var reason: Refusal?
    var message: String?
    var data: JSONValue?

    static func waiting(_ step: Step) -> Self { Self(state: "waiting", step: step) }
    static func done(_ data: JSONValue = .null) -> Self { Self(state: "done", data: data) }
    static func refused(_ reason: Refusal) -> Self { Self(state: "refused", reason: reason) }
    /// 하다가 실패한 까닭
    static func failed(_ message: String) -> Self { Self(state: "failed", message: message) }
}

/// 로그인이 어디까지 왔는지. 글과 순서는 `core/src/sign_in.rs`에 있다.
nonisolated struct CoreSignInStage: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable { case starting, installing, waiting, checking }

    let kind: Kind
    /// 브라우저에서 열 로그인 페이지. 기다리는 단계에만 있다.
    var link: URL?
    /// CLI가 브라우저를 이미 열었는지
    var isOpen: Bool?
    /// 페이지가 보여 준 코드를 앱에 넣어야 끝나는지
    var showsCode: Bool?
}

nonisolated struct CoreSignInOutcome: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable { case finished, cancelled, failed }

    let kind: Kind
    var message: String?
}

private nonisolated struct CoreClaudeOwner: Decodable, Sendable {
    var owner: CoreOwner?
    var problem: CoreProblem?
}

private nonisolated struct CoreWebOrganizations: Decodable, Sendable {
    let organizations: [CoreOwner]
    var refusal: WebLoginRefusal?
}

/// 웹 로그인의 주인을 확인하지 못한 까닭. 글은 `core/src/web_login.rs`에 있다.
nonisolated struct WebLoginRefusal: LocalizedError, Decodable, Equatable, Sendable {
    let reason: String
    let message: String

    var errorDescription: String? { message }
    var isOffline: Bool { reason == "offline" }

    static let unreadable = Self(
        reason: "unreadable", message: String(localized: "로그인한 계정을 확인하지 못했습니다. 잠시 뒤 다시 시도하세요."))
}

nonisolated enum CoreJSON {
    /// Rust가 준 답을 읽고 돌려준다. 답이 없으면 nil이다.
    static func take<Value: Decodable>(_ reply: UnsafeMutablePointer<CChar>?) -> Value? {
        guard let reply else { return nil }
        defer { agentusage_release(reply) }
        return value(Value.self, from: reply)
    }

    static func string(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .secondsSince1970
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    static func value<Value: Decodable>(_ type: Value.Type, from text: UnsafePointer<CChar>) -> Value? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: Data(bytes: text, count: strlen(text)))
    }
}
