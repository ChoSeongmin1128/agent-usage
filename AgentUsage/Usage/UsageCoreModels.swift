import Foundation

// Rust 조회 코드와 주고받는 값. 이름과 뜻은 `core/src`의 같은 구조체를 따른다.

nonisolated struct CoreLogin: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case `default`, folder, managed, web
    }

    let kind: Kind
    /// 폴더 경로나 웹 로그인 식별자
    let reference: String
}

/// 서버가 확인해 준 계정 주인
nonisolated struct CoreOwner: Codable, Equatable, Sendable {
    var accountId: String?
    var organizationId: String?
    var email: String?
    var organizationName: String?

    /// 설정과 키체인에는 `accountID`로 저장하고, `core`는 `account_id`를 `accountId`로 읽게 준다.
    private enum CodingKeys: String, CodingKey {
        case accountId = "accountID"
        case organizationId = "organizationID"
        case email, organizationName
    }

    private enum CoreKeys: String, CodingKey { case accountId, organizationId }
}

nonisolated extension CoreOwner {
    init(from decoder: any Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self)
        let sent = try decoder.container(keyedBy: CoreKeys.self)
        accountId = try stored.decodeIfPresent(String.self, forKey: .accountId) ?? sent.decodeIfPresent(String.self, forKey: .accountId)
        organizationId =
            try stored.decodeIfPresent(String.self, forKey: .organizationId)
            ?? sent.decodeIfPresent(String.self, forKey: .organizationId)
        email = try stored.decodeIfPresent(String.self, forKey: .email)
        organizationName = try stored.decodeIfPresent(String.self, forKey: .organizationName)
    }
}

/// 규칙은 `core/src/account.rs`에 있는 것과 같다.
nonisolated extension CoreOwner {
    /// 계정과 조직이 모두 있어야 같은 계정으로 합친다. 확인하지 못하면 따로 보인다.
    var key: String? {
        guard let accountId, !accountId.isEmpty, let organizationId, !organizationId.isEmpty else { return nil }
        return "\(accountId)|\(organizationId)"
    }

    /// 여기서 아는 것이 모두 `observed`와 같은지
    func accepts(_ observed: Self) -> Bool {
        if let organizationId, observed.organizationId != organizationId { return false }
        // 이메일은 바뀔 수 있어 사용자 식별자가 있으면 그것으로 본다.
        if let accountId { return observed.accountId == accountId }
        if let email { return observed.email?.caseInsensitiveCompare(email) == .orderedSame }
        return true
    }
}

nonisolated struct CoreAccount: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let service: UsageService
    let name: String
    var owner = CoreOwner()
    let logins: [CoreLogin]

    var isDefaultLogin: Bool { login(.default) != nil }

    func login(_ kind: CoreLogin.Kind) -> CoreLogin? { logins.first { $0.kind == kind } }
}

/// 찾은 로그인 하나와 그 주인
nonisolated struct CoreFound: Codable, Equatable, Sendable {
    let login: CoreLogin
    let owner: CoreOwner
}

/// 방금 한 로그인. 뜻은 `core/src/accounts.rs`의 `NewLogin`에 있다.
nonisolated struct CoreNewLogin: Encodable {
    let owners: [CoreOwner]
    let expected: CoreAccount?
    var shown: [CoreAccount] = []
    var problems: [String: CoreProblem] = [:]
}

nonisolated struct CoreAcceptance: Decodable {
    let owner: CoreOwner?
    let refusal: String?
}

/// 계정 표의 로그인 줄에 보일 글
nonisolated struct CoreSignInText: Decodable {
    let title: String
    let detail: String
}

/// 기본 로그인을 바꿀 때 맞바꿀 두 로그인. 계정 목록에서 받은 것을 그대로 돌려준다.
nonisolated struct CoreExchange: Codable, Equatable, Sendable {
    let service: UsageService
    let current: CoreFound
    let chosen: CoreFound
}

nonisolated struct CoreLimit: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let shortTitle: String
    /// 화면의 5시간, 주간 칸에 나올 한도. AGY는 Gemini 묶음이다.
    let isBase: Bool
    let periodSeconds: Int?
    let usedPercent: Double?
    let resetsAt: Date?
    let isIdentifiable: Bool
}

nonisolated struct CoreReading: Codable, Equatable, Sendable {
    struct ResetCredits: Codable, Equatable, Sendable {
        /// 다시 채우는 한도마다 하나씩
        struct Kind: Codable, Equatable, Sendable {
            let scope: String
            let count: Int
            let expiresAt: Date?
        }

        let count: Int
        let expiresAt: Date?
        let observedAt: Date
        var kinds: [Kind]?
    }

    struct ExtraUsage: Codable, Equatable, Sendable {
        let isEnabled: Bool
        let used: Double
        let limit: Double?
        let isDepleted: Bool
        let currency: String
        let decimalPlaces: Int
    }

    struct Credits: Codable, Equatable, Sendable {
        let hasCredits: Bool
        let isUnlimited: Bool
        let balance: Double?
    }

    var limits: [CoreLimit]
    let plan: String?
    let resetCredits: ResetCredits?
    let extraUsage: ExtraUsage?
    let credits: Credits?
    /// 서버가 알려 준 계정 전체의 제한 이유
    let restriction: String?
    let fetchedAt: Date
}

nonisolated enum CoreProblem: String, Codable, Error, Sendable {
    case loginExpired = "login_expired"
    case refreshRequired = "refresh_required"
    case needsPermission = "needs_permission"
    case executableNotFound = "executable_not_found"
    case executableRejected = "executable_rejected"
    case unsupportedVersion = "unsupported_version"
    case reportDisabled = "report_disabled"
    case reportFailed = "report_failed"
    case accountChanged = "account_changed"
    case unavailable
}

nonisolated struct CoreRecord: Codable, Equatable, Sendable {
    var reading: CoreReading?
    var attemptedAt: Date?
    var failures = 0
    var problem: CoreProblem?
}

nonisolated struct CoreOutcome: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case fetched, recent, blocked, failed, busy
    }

    let kind: Kind
    var until: Date?
    var problem: CoreProblem?
}

nonisolated struct CoreAnswer: Codable, Equatable, Sendable {
    let account: CoreAccount
    let record: CoreRecord
    let outcome: CoreOutcome
}

/// 앱과 명령줄이 함께 쓰는 기록
nonisolated struct CoreContents: Codable, Equatable, Sendable {
    var records: [String: CoreRecord] = [:]
    var menuBar: [String: String] = [:]
}
