import Foundation

nonisolated enum AgentUsageReleaseChannel:
    String,
    Equatable,
    Sendable
{
    case prod
    case staging
}

nonisolated struct AppDistributionDescriptor:
    Equatable,
    Sendable
{
    static let releaseChannelInfoKey =
        AppIdentifiers.releaseChannelInfoKey

    let channel: AgentUsageReleaseChannel
    let appName: String
    let bundleIdentifier: String
    let applicationSupportDirectoryName: String

    static func resolve(
        releaseChannelValue: String?,
        bundleIdentifier: String?,
        displayName: String? = nil
    ) -> Self {
        let displayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let builtName = displayName?.isEmpty == false && displayName?.hasPrefix("$(") == false ? displayName : nil
        let normalizedChannel =
            releaseChannelValue?
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                .lowercased()
        let isStaging =
            normalizedChannel == "staging"
            || bundleIdentifier?
                .hasSuffix(".staging") == true

        if isStaging {
            return Self(
                channel: .staging,
                appName: builtName ?? "AgentUsage-stg",
                bundleIdentifier:
                    bundleIdentifier
                    ?? AppIdentifiers.stagingBundleIdentifier,
                applicationSupportDirectoryName:
                    AppIdentifiers.stagingSupportDirectoryName
            )
        }

        return Self(
            channel: .prod,
            appName: builtName ?? "AgentUsage",
            bundleIdentifier:
                bundleIdentifier
                ?? AppIdentifiers.productionBundleIdentifier,
            applicationSupportDirectoryName:
                AppIdentifiers.productionSupportDirectoryName
        )
    }
}

nonisolated enum AppDistribution {
    static var current: AppDistributionDescriptor {
        AppDistributionDescriptor.resolve(
            releaseChannelValue:
                Bundle.main.object(
                    forInfoDictionaryKey:
                        AppDistributionDescriptor
                            .releaseChannelInfoKey
                ) as? String,
            bundleIdentifier:
                Bundle.main.bundleIdentifier,
            displayName:
                Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        )
    }
}
