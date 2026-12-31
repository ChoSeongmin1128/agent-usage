import Foundation
import XCTest

@testable import AgentUsage

final class ClaudeCodeBrowserLoginTests: XCTestCase {
    private let directory = "/app/managed/AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"

    func testBrowserLoginRequiresAnEmptyAndExplicitlyScopedSlot() throws {
        let empty = try status(loggedIn: false, method: "none", directory: directory)
        XCTAssertTrue(empty.isEmpty(in: directory))
        XCTAssertFalse(empty.isEmpty(in: directory + "/"))
        XCTAssertFalse(try status(loggedIn: false, method: "none", directory: nil).isEmpty(in: directory))
        XCTAssertFalse(try status(loggedIn: true, method: "claude.ai", directory: directory).isEmpty(in: directory))
    }

    func testBrowserLoginRequiresSubscriptionEmailInTheSameSlot() throws {
        let loggedIn = try status(loggedIn: true, method: "claude.ai", directory: directory, email: "user@example.com")
        XCTAssertTrue(loggedIn.isSubscriptionLogin(in: directory))
        XCTAssertFalse(loggedIn.isSubscriptionLogin(in: "/home/user/.claude"))
        for method in ["api_key", "oauth_token", "third_party"] {
            let other = try status(loggedIn: true, method: method, directory: directory, email: "user@example.com")
            XCTAssertFalse(other.isSubscriptionLogin(in: directory))
        }
        for email in [nil, " \n"] {
            let anonymous = try status(loggedIn: true, method: "claude.ai", directory: directory, email: email)
            XCTAssertFalse(anonymous.isSubscriptionLogin(in: directory))
        }
    }

    private func status(loggedIn: Bool, method: String, directory: String?, email: String? = nil) throws
        -> ClaudeCodeCLI.AuthStatus
    {
        var fields: [String: Any] = ["loggedIn": loggedIn, "authMethod": method]
        fields["configDirectory"] = directory
        fields["email"] = email
        return try XCTUnwrap(ClaudeCodeCLI.AuthStatus(data: JSONSerialization.data(withJSONObject: fields)))
    }
}
