import LocalAuthentication
import Security
import XCTest
@testable import AgentUsage

final class OAuthCredentialVaultTests: XCTestCase {
    func testExactQueriesKeepAppServiceAndDeviceOnlyAccessibility() {
        let service = "com.example.AgentUsage"
        let reference = "oauth.antigravity.v2.reference"
        let payload = Data("secret".utf8)
        let exact = SecurityFrameworkOAuthCredentialVault.exactItemQuery(
            service: service,
            reference: reference
        )
        let add = SecurityFrameworkOAuthCredentialVault.addItemAttributes(
            service: service,
            reference: reference,
            payload: payload
        )

        XCTAssertEqual(exact[kSecAttrService as String] as? String, service)
        XCTAssertEqual(exact[kSecAttrAccount as String] as? String, reference)
        XCTAssertEqual(exact[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertNil(exact[kSecReturnData as String])
        XCTAssertEqual(add[kSecValueData as String] as? Data, payload)
        XCTAssertEqual(
            add[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertEqual(add[kSecAttrSynchronizable as String] as? Bool, false)
        assertReachableKeychainDomain(exact)
        assertReachableKeychainDomain(add)
        assertNoUI(exact)
        XCTAssertNil(add[kSecUseAuthenticationContext as String])
        XCTAssertNil(add[kSecUseAuthenticationUI as String])
    }

    func testInvalidReferencesAreRejectedBeforeAnySecurityFrameworkAccess() throws {
        let vault = SecurityFrameworkOAuthCredentialVault(
            service: "com.example.AgentUsage"
        )

        for reference in ["", " leading", "trailing ", "with\nnewline"] {
            XCTAssertThrowsError(try vault.loadPayload(reference: reference)) { error in
                XCTAssertEqual(error as? OAuthCredentialVaultError, .invalidReference)
            }
            XCTAssertThrowsError(
                try vault.savePayload(Data("secret".utf8), reference: reference)
            ) { error in
                XCTAssertEqual(error as? OAuthCredentialVaultError, .invalidReference)
            }
            XCTAssertThrowsError(try vault.deletePayload(reference: reference)) { error in
                XCTAssertEqual(error as? OAuthCredentialVaultError, .invalidReference)
            }
        }
    }

    /// A Developer ID build carries no provisioning profile, so the Data
    /// Protection Keychain is unreachable and no query may opt into it or name
    /// an access group.
    private func assertReachableKeychainDomain(
        _ attributes: [String: Any],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertNil(
            attributes[kSecUseDataProtectionKeychain as String],
            file: file,
            line: line
        )
        XCTAssertNil(
            attributes[kSecAttrAccessGroup as String],
            file: file,
            line: line
        )
    }

    private func assertNoUI(
        _ query: [String: Any],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let context = query[kSecUseAuthenticationContext as String] as? LAContext
        XCTAssertEqual(context?.interactionNotAllowed, true, file: file, line: line)
        XCTAssertEqual(
            query[kSecUseAuthenticationUI as String] as? String,
            "u_AuthUIF",
            file: file,
            line: line
        )
    }
}
