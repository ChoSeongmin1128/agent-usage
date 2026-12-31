import Darwin
import SwiftUI
import XCTest
@testable import AgentUsage

final class LoginFoldersTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        // Foundation keeps macOS's /var alias even after resolvingSymlinksInPath().
        let temporaryDirectory = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporaryDirectory) }
        home = URL(fileURLWithPath: String(cString: temporaryDirectory), isDirectory: true)
            .appendingPathComponent("accounts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    private func write(_ object: Any, to path: String) throws {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    func testManagedCodexRevisionPinsCredentialContentsAndFileIdentity() throws {
        let root = home.appendingPathComponent("managed", isDirectory: true)
        let folder = root.appendingPathComponent("owner", isDirectory: true)
        let auth = CodexHomeAccount.authFile(in: folder)
        try write(
            ["tokens": ["access_token": "fixture-token", "account_id": "workspace"]], to: "managed/owner/auth.json")
        let original = try XCTUnwrap(CodexHomeAccount.managedLoginRevision(home: folder, root: root))
        XCTAssertEqual(original.owner.organizationId, "workspace")

        let data = try Data(contentsOf: auth)
        try data.write(to: auth, options: .atomic)
        let replacement = try XCTUnwrap(CodexHomeAccount.managedLoginRevision(home: folder, root: root))
        XCTAssertNotEqual(replacement.revision, original.revision)
        XCTAssertEqual(replacement.owner, original.owner)

        try write(
            ["tokens": ["access_token": "updated-token", "account_id": "workspace"]], to: "managed/owner/auth.json")
        XCTAssertNotEqual(
            CodexHomeAccount.managedLoginRevision(home: folder, root: root)?.revision, replacement.revision)
        let link = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        XCTAssertNil(CodexHomeAccount.managedLoginRevision(home: link, root: root))
    }

    func testManagedCodexDeletionRejectsSymlinkedStorageAncestor() throws {
        try write(
            ["tokens": ["access_token": "fixture", "account_id": "workspace"]], to: "external/root/owner/auth.json")
        let external = home.appendingPathComponent("external", isDirectory: true)
        let link = home.appendingPathComponent("channel", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
        let root = link.appendingPathComponent("root", isDirectory: true)
        let folder = root.appendingPathComponent("owner", isDirectory: true)
        let realRoot = external.appendingPathComponent("root", isDirectory: true)
        let revision = try XCTUnwrap(
            CodexHomeAccount.managedLoginRevision(
                home: realRoot.appendingPathComponent("owner", isDirectory: true), root: realRoot))

        XCTAssertNil(CodexHomeAccount.managedLoginRevision(home: folder, root: root))
        XCTAssertEqual(
            CodexHomeAccount.trashManagedLogin(
                home: folder, root: root, expected: revision,
                trash: { _ in
                    XCTFail("An external folder must never be sent to Trash")
                }), .changed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: CodexHomeAccount.authFile(in: folder).path))
    }

    func testManagedCodexDeletionRestoresReplacementCapturedAfterLastCheck() throws {
        try write(["tokens": ["access_token": "original", "account_id": "first"]], to: "root/owner/auth.json")
        try write(["tokens": ["access_token": "replacement", "account_id": "second"]], to: "replacement/auth.json")
        let root = home.appendingPathComponent("root", isDirectory: true)
        let folder = root.appendingPathComponent("owner", isDirectory: true)
        let held = home.appendingPathComponent("held", isDirectory: true)
        let replacement = home.appendingPathComponent("replacement", isDirectory: true)
        let revision = try XCTUnwrap(CodexHomeAccount.managedLoginRevision(home: folder, root: root))

        let result = CodexHomeAccount.trashManagedLogin(
            home: folder, root: root, expected: revision,
            beforeCapture: {
                try FileManager.default.moveItem(at: folder, to: held)
                try FileManager.default.moveItem(at: replacement, to: folder)
            },
            trash: { _ in XCTFail("A replacement must never be sent to Trash") })

        XCTAssertEqual(result, .changed)
        XCTAssertEqual(CodexHomeAccount.owner(home: folder)?.organizationId, "second")
        XCTAssertEqual(CodexHomeAccount.owner(home: held)?.organizationId, "first")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["owner"])
    }

    func testManagedCodexRestartRestoresAnInterruptedMoveWhenOriginalSlotIsFree() throws {
        let (root, folder, staged) = try stageInterruptedCodexLogin()
        let newLogin = home.appendingPathComponent("new-login", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: newLogin)

        XCTAssertEqual(CodexHomeAccount.recoverManagedLoginMoves(root: root), [])
        XCTAssertEqual(CodexHomeAccount.owner(home: folder)?.organizationId, "first")
        XCTAssertEqual(CodexHomeAccount.owner(home: newLogin)?.organizationId, "second")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
    }

    func testManagedCodexRestartPreservesBothLoginsWhenOriginalSlotIsOccupied() throws {
        let (root, folder, staged) = try stageInterruptedCodexLogin()

        XCTAssertEqual(CodexHomeAccount.recoverManagedLoginMoves(root: root).map(\.path), [staged.path])
        XCTAssertEqual(CodexHomeAccount.owner(home: folder)?.organizationId, "second")
        XCTAssertEqual(CodexHomeAccount.owner(home: staged)?.organizationId, "first")
    }

    func testManagedCodexRestartIgnoresAnUnmarkedStagingDirectory() throws {
        let stagingName = ".pending-trash-\(UUID().uuidString)"
        try write(
            ["tokens": ["access_token": "unmarked", "account_id": "other"]], to: "root/\(stagingName)/owner/auth.json")
        let root = home.appendingPathComponent("root", isDirectory: true)

        XCTAssertEqual(CodexHomeAccount.recoverManagedLoginMoves(root: root), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("owner").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(stagingName).path))
    }

    private func stageInterruptedCodexLogin() throws -> (root: URL, folder: URL, staged: URL) {
        try write(["tokens": ["access_token": "original", "account_id": "first"]], to: "root/owner/auth.json")
        let root = home.appendingPathComponent("root", isDirectory: true)
        let folder = root.appendingPathComponent("owner", isDirectory: true)
        let revision = try XCTUnwrap(CodexHomeAccount.managedLoginRevision(home: folder, root: root))

        let result = CodexHomeAccount.trashManagedLogin(
            home: folder, root: root, expected: revision,
            trash: { staged in
                XCTAssertNotEqual(staged, folder)
                XCTAssertEqual(CodexHomeAccount.owner(home: staged)?.organizationId, "first")
                try self.write(["tokens": ["access_token": "new", "account_id": "second"]], to: "root/owner/auth.json")
                throw CocoaError(.fileWriteNoPermission)
            })

        let recovery: URL? = if case .retained(let location) = result { location } else { nil }
        let staged = try XCTUnwrap(recovery, "Missing the login recovery location")
        XCTAssertEqual(CodexHomeAccount.owner(home: folder)?.organizationId, "second")
        XCTAssertEqual(CodexHomeAccount.owner(home: staged)?.organizationId, "first")
        return (root, folder, staged)
    }

    func testClaudeSiblingFoldersExposeIdentityFromTheirOwnProfile() throws {
        try write(
            ["oauthAccount": ["accountUuid": "acc", "organizationUuid": "org", "emailAddress": "lab@example.com"]],
            to: ".claude-lab/.claude.json")
        try write(["projects": [:]], to: ".claude-empty/.claude.json")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".claudebar"), withIntermediateDirectories: true)

        let found = ClaudeLoginFolder.siblings(home: home)
        XCTAssertEqual(found.map(\.lastPathComponent), [".claude-empty", ".claude-lab"])
        XCTAssertNil(ClaudeCodeLoginSlot.folderSlot(found[0], home: home).owner())
        let owner = try XCTUnwrap(ClaudeCodeLoginSlot.folderSlot(found[1], home: home).owner())
        XCTAssertEqual(owner.key, "acc|org")
        XCTAssertEqual(owner.email, "lab@example.com")
    }

    func testCurrentCredentialPrefersFresherKeychainOverStaleFile() async throws {
        let slot = ClaudeCodeLoginSlot.folderSlot(home.appendingPathComponent(".claude-x"), home: home)
        try write(
            ["claudeAiOauth": ["accessToken": "file-token", "expiresAt": 1_000_000_000_000]],
            to: ".claude-x/.credentials.json")
        let fresh = #"{"claudeAiOauth":{"accessToken":"keychain-token","expiresAt":4102444800000}}"#
        var keychain = ClaudeCodeKeychain.none
        keychain.read = { _ in .payload(fresh) }

        guard case .credential(let credential) = await slot.currentCredential(interactive: false, keychain: keychain)
        else { return XCTFail("로그인을 읽지 못했습니다") }
        XCTAssertEqual(credential.accessToken, "keychain-token")
    }

    func testCurrentCredentialNeverPromptsWhenNotInteractive() async {
        let slot = ClaudeCodeLoginSlot.folderSlot(home.appendingPathComponent(".claude-y"), home: home)
        var keychain = ClaudeCodeKeychain.none
        keychain.read = { _ in .failed }
        keychain.readInteractively = { _, _ in
            XCTFail("자동 조회에서 확인 창을 띄우면 안 됩니다")
            return .cancelled
        }

        let read = await slot.currentCredential(interactive: false, keychain: keychain)
        XCTAssertEqual(read, .needsPermission)
    }

    /// 로그인을 바꿀 때는 Claude Code가 실제로 쓰는 자리 하나만 바꾼다.
    func testTheLoginToExchangeIsWhereClaudeCodeKeepsIt() async throws {
        try write(["claudeAiOauth": ["accessToken": "file-token"]], to: ".claude-z/.credentials.json")
        let folder = home.appendingPathComponent(".claude-z")
        let slot = ClaudeCodeLoginSlot.folderSlot(folder, home: home)
        var keychain = ClaudeCodeKeychain.none
        let file = await slot.credentialPlace(keychain: keychain)
        XCTAssertEqual(file, .init(kind: "file", path: folder.appendingPathComponent(".credentials.json").path))

        keychain.read = { _ in .payload("{}") }
        keychain.accountName = { _ in "me" }
        let place = await slot.credentialPlace(keychain: keychain)
        let secret = try XCTUnwrap(place)
        XCTAssertEqual([secret.kind, secret.service, secret.account], ["secret", slot.keychainService, "me"])

        keychain.read = { _ in .failed }
        let unreadable = await slot.credentialPlace(keychain: keychain)
        XCTAssertNil(unreadable, "읽지 못한 항목 대신 오래된 파일을 바꾸지 않습니다")
    }

    func testClaudeCLIEnvironmentCarriesUserSoClaudeCodeFindsItsKeychainLogin() {
        let folder = URL(fileURLWithPath: "/tmp/.claude-work")
        let scoped = ClaudeCodeCLI.environment(configDirectoryValue: folder.path + "/", home: home)
        let main = ClaudeCodeCLI.environment(configDirectoryValue: nil, home: home)

        XCTAssertEqual(scoped["USER"], NSUserName())
        XCTAssertEqual(
            scoped["CLAUDE_CONFIG_DIR"], folder.path + "/", "Keychain 이름이 원문으로 정해지므로 끝 '/'를 지키지 않으면 다른 항목을 봅니다")
        XCTAssertEqual(main["USER"], NSUserName())
        XCTAssertNil(main["CLAUDE_CONFIG_DIR"])
        XCTAssertTrue(main["PATH"]?.contains("/opt/homebrew/bin") == true, "npm으로 설치한 CLI가 node를 찾아야 합니다")
    }

    func testCodexHomesNeedAuthFileAndSkipLookalikeFolders() throws {
        let claims = Data(#"{"email":"me@example.com"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        try write(["tokens": ["account_id": "ws-1", "id_token": "x.\(claims).y"]], to: ".codex-work/auth.json")
        try write(["tokens": [:]], to: ".codexbar/auth.json")
        let managed = home.appendingPathComponent("managed")

        let homes = CodexHomeAccount.discoverHomes(home: home, managedRoot: managed)
        XCTAssertEqual(homes.map(\.lastPathComponent), [".codex-work"])
        let owner = try XCTUnwrap(CodexHomeAccount.owner(home: homes[0]))
        XCTAssertEqual(owner.email, "me@example.com")
        XCTAssertEqual(owner.organizationId, "ws-1")
    }
}



final class ClaudeCodeCredentialTests: XCTestCase {
    private func parse(_ text: String) -> ClaudeCodeOAuthCredential? {
        ClaudeCodeCredentialFormat.parseCredential(from: text, source: .refreshed)
    }

    func testExpiryIsReadFromMillisecondsSecondsAndText() throws {
        for value in ["4102444800000", "4102444800", "\"2100-01-01T00:00:00Z\"", "\"2100-01-01T00:00:00.000Z\""] {
            let credential = try XCTUnwrap(
                parse(#"{"claudeAiOauth":{"accessToken":"a","refreshToken":"b","expiresAt":\#(value)}}"#))
            XCTAssertEqual(credential.expiresAt, Date(timeIntervalSince1970: 4_102_444_800), value)
            XCTAssertFalse(credential.isExpired)
        }
    }

    func testATokenAboutToEndCountsAsExpired() {
        let soon = Date().addingTimeInterval(299)
        XCTAssertTrue(ClaudeCodeOAuthCredential(accessToken: "a", expiresAt: soon).isExpired)
        XCTAssertFalse(ClaudeCodeOAuthCredential(accessToken: "a").isExpired)
    }

    func testTextWithoutATokenIsNotALogin() {
        XCTAssertNil(parse("{}"))
        XCTAssertNil(parse(#"{"claudeAiOauth":{"accessToken":" "}}"#))
        XCTAssertEqual(parse(#"broken "accessToken": "a" text"#)?.accessToken, "a")
    }
}
