import Foundation

/// 저장과 배포에 쓰는 식별자. 바꾸면 계정, Keychain 접근, 권한, 업데이트 경로를 잃는다.
/// 화면에 보이는 이름은 `AppDistribution.current.appName`을 쓴다.
nonisolated enum AppIdentifiers {
    static let productionBundleIdentifier = "com.seongmin.AgentUsage"
    static let stagingBundleIdentifier = "com.seongmin.AgentUsage.staging"
    static let productionSupportDirectoryName = "AgentUsage"
    static let stagingSupportDirectoryName = "AgentUsage-stg"
    static let releaseChannelInfoKey = "AgentUsageReleaseChannel"
    static let releaseNotes = URL(string: "https://github.com/ChoSeongmin1128/agent-usage/releases")!

    /// 기본 로그인 전환 기록. 모두 지우기가 끊긴 전환의 원래 로그인까지 지우지 않게 따로 둔다.
    static func credentialRecoveryService(bundleIdentifier: String) -> String {
        bundleIdentifier + ".credential-recovery"
    }
}
