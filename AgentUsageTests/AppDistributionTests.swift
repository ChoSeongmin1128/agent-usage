import XCTest
@testable import AgentUsage

final class AppDistributionTests: XCTestCase {
    func testProductionDescriptorUsesProductionIdentity() {
        XCTAssertEqual(
            AppDistributionDescriptor.resolve(
                releaseChannelValue: "prod",
                bundleIdentifier:
                    "com.seongmin.AgentUsage"
            ),
            AppDistributionDescriptor(
                channel: .prod,
                appName: "AgentUsage",
                bundleIdentifier:
                    "com.seongmin.AgentUsage",
                applicationSupportDirectoryName:
                    "AgentUsage"
            )
        )
    }

    func testStagingDescriptorUsesSeparateIdentity() {
        XCTAssertEqual(
            AppDistributionDescriptor.resolve(
                releaseChannelValue: "staging",
                bundleIdentifier:
                    "com.seongmin.AgentUsage.staging"
            ),
            AppDistributionDescriptor(
                channel: .staging,
                appName: "AgentUsage-stg",
                bundleIdentifier:
                    "com.seongmin.AgentUsage.staging",
                applicationSupportDirectoryName:
                    "AgentUsage-stg"
            )
        )
    }

    func testStagingBundleIdentifierWinsWhenInfoKeyIsMissing() {
        XCTAssertEqual(
            AppDistributionDescriptor.resolve(
                releaseChannelValue: nil,
                bundleIdentifier:
                    "com.seongmin.AgentUsage.staging"
            ).channel,
            .staging
        )
    }

    func testDisplayNameFollowsBuildSettingButStorageNamesStayFixed() {
        let renamed = AppDistributionDescriptor.resolve(
            releaseChannelValue: "prod", bundleIdentifier: nil, displayName: "Usage Meter")
        XCTAssertEqual(renamed.appName, "Usage Meter")
        XCTAssertEqual(renamed.bundleIdentifier, AppIdentifiers.productionBundleIdentifier)
        XCTAssertEqual(renamed.applicationSupportDirectoryName, AppIdentifiers.productionSupportDirectoryName)

        let unexpanded = AppDistributionDescriptor.resolve(
            releaseChannelValue: "staging", bundleIdentifier: nil, displayName: "$(AGENTUSAGE_APP_NAME)")
        XCTAssertEqual(unexpanded.appName, "AgentUsage-stg")
        XCTAssertEqual(unexpanded.applicationSupportDirectoryName, AppIdentifiers.stagingSupportDirectoryName)
    }
}
