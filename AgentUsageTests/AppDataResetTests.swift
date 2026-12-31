import XCTest
@testable import AgentUsage

final class AppDataResetTests: XCTestCase {
    private static let bundleIdentifier = "com.example.AgentUsage.reset-test"
    private static let directoryName = "AgentUsage-reset-test"

    private var library: URL!

    override func setUpWithError() throws {
        library = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppDataResetTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: library)
    }

    func testResetRemovesStoredDataWhilePreservingTheLockDirectory() throws {
        let keychain = KeychainStub(accounts: [
            "claude-session-key.account", "claude-session-key.other",
        ])
        let recorder = SystemRecorder()
        let reset = makeReset(keychain: keychain, recorder: recorder)
        try createAll(reset.storageLocations)
        let untouched = [
            "Application Support/AgentUsage",
            "Application Support/AgentUsageShared",
            "Caches/com.example.AgentUsage",
            "Application Support/Claude",
        ].map { library.appendingPathComponent($0, isDirectory: true) }
        try createAll(untouched)

        XCTAssertEqual(reset.perform(), .completed)

        for location in reset.storageLocations {
            if location == reset.applicationSupportDirectory {
                XCTAssertTrue(FileManager.default.fileExists(atPath: location.path))
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: location.path), [])
            } else {
                XCTAssertFalse(FileManager.default.fileExists(atPath: location.path), location.path)
            }
        }
        for location in untouched {
            XCTAssertTrue(FileManager.default.fileExists(atPath: location.path), location.path)
        }
        XCTAssertEqual(Set(keychain.deleted.map(\.account)), Set(keychain.accounts))
        XCTAssertEqual(Set(keychain.deleted.map(\.service)), [Self.bundleIdentifier])
        XCTAssertEqual(recorder.events, ["login-item", "defaults:\(Self.bundleIdentifier)", "notifications"])
    }

    /// 기본 로그인을 전환하면 사용자가 원래 쓰던 Codex 로그인이 앱의 폴더에 들어온다.
    func testLoginsInTheAppFolderGoToTheTrash() throws {
        var reset = makeReset(keychain: KeychainStub(accounts: []), recorder: SystemRecorder())
        let trash = library.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        reset.trashFile = { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) }
        let login = reset.applicationSupportDirectory.appendingPathComponent("codex-accounts/one", isDirectory: true)
        try createAll([login, reset.applicationSupportDirectory.appendingPathComponent("usage", isDirectory: true)])

        XCTAssertEqual(reset.perform(), .completed)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: reset.applicationSupportDirectory.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), ["codex-accounts"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("codex-accounts/one/item").path))
    }

    func testEveryLocationBelongsToThisChannel() {
        let reset = makeReset(keychain: KeychainStub(accounts: []), recorder: SystemRecorder())

        for location in reset.storageLocations {
            XCTAssertTrue(location.path.hasPrefix(library.path + "/"), location.path)
            XCTAssertTrue(
                location.lastPathComponent.hasPrefix(Self.bundleIdentifier)
                    || location.lastPathComponent == Self.directoryName,
                location.path)
        }
    }

    func testResetPreservesHeldInodeAndSingleInstanceExclusion() throws {
        let reset = makeReset(keychain: KeychainStub(accounts: []), recorder: SystemRecorder())
        try createAll(reset.storageLocations)
        let owner = AppSingleInstanceGuard()
        let contender = AppSingleInstanceGuard()
        defer { owner.release(); contender.release() }
        XCTAssertEqual(owner.acquire(applicationSupportDirectoryURL: reset.applicationSupportDirectory), .acquired)
        let lockURL = reset.applicationSupportDirectory.appendingPathComponent(AppSingleInstanceGuard.lockFileName)
        let before = try FileManager.default.attributesOfItem(atPath: lockURL.path)[.systemFileNumber] as? NSNumber

        XCTAssertEqual(reset.perform(), .completed)

        let after = try FileManager.default.attributesOfItem(atPath: lockURL.path)[.systemFileNumber] as? NSNumber
        XCTAssertNotNil(before)
        XCTAssertEqual(before, after)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: reset.applicationSupportDirectory.path),
            [AppSingleInstanceGuard.lockFileName])
        XCTAssertEqual(
            contender.acquire(applicationSupportDirectoryURL: reset.applicationSupportDirectory), .alreadyRunning)
        owner.release()
        XCTAssertEqual(contender.acquire(applicationSupportDirectoryURL: reset.applicationSupportDirectory), .acquired)
        XCTAssertEqual(
            try FileManager.default.attributesOfItem(atPath: lockURL.path)[.systemFileNumber] as? NSNumber, before)
    }

    func testSymlinkSupportRootIsRejectedBeforeAnyResetSideEffect() throws {
        let keychain = KeychainStub(accounts: ["fixture"])
        let recorder = SystemRecorder()
        let reset = makeReset(keychain: keychain, recorder: recorder)
        let foreign = library.appendingPathComponent("foreign", isDirectory: true)
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        let preserved = foreign.appendingPathComponent("data")
        try Data("keep".utf8).write(to: preserved)
        try FileManager.default.createDirectory(
            at: reset.applicationSupportDirectory.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: reset.applicationSupportDirectory, withDestinationURL: foreign)

        XCTAssertEqual(reset.perform(), .blocked(.files))
        XCTAssertEqual(try String(contentsOf: preserved, encoding: .utf8), "keep")
        XCTAssertEqual(keychain.deleted, [])
        XCTAssertEqual(recorder.events, [])
    }

    func testReadOnlyDirectoryBlocksResetBeforeAnyMutation() throws {
        let keychain = KeychainStub(accounts: ["fixture"])
        let recorder = SystemRecorder()
        let reset = makeReset(keychain: keychain, recorder: recorder)
        try createAll(reset.storageLocations)
        let folder = reset.applicationSupportDirectory.appendingPathComponent("restricted", isDirectory: true)
        try createAll([folder])
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        XCTAssertEqual(reset.perform(), .blocked(.files))
        XCTAssertTrue(manager.fileExists(atPath: folder.appendingPathComponent("item").path))
        XCTAssertTrue(manager.fileExists(atPath: reset.storageLocations[1].path))
        XCTAssertEqual(keychain.deleted, [])
        XCTAssertEqual(recorder.events, [])
    }

    func testKeychainInventoryFailurePreservesTheOtherStores() throws {
        let recorder = SystemRecorder()
        let reset = makeReset(
            keychain: KeychainStub(accounts: ["fixture"]), recorder: recorder,
            accountsError: .keychain)
        try createAll(reset.storageLocations)

        XCTAssertEqual(reset.perform(), .blocked(.keychain))
        XCTAssertTrue(FileManager.default.fileExists(atPath: reset.storageLocations[1].path))
        XCTAssertEqual(recorder.events, [])
    }

    func testLoginItemFailureStopsBeforeDeletingFilesOrCredentials() throws {
        let keychain = KeychainStub(accounts: ["fixture"])
        let recorder = SystemRecorder()
        let reset = makeReset(keychain: keychain, recorder: recorder, loginItemError: .loginItem)
        try createAll(reset.storageLocations)

        XCTAssertEqual(
            reset.perform(),
            .incomplete(completed: [], failed: .loginItem))
        XCTAssertEqual(keychain.deleted, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: reset.storageLocations[1].path))
        XCTAssertEqual(recorder.events, ["login-item"])
    }

    func testKeychainDeletionFailureReportsPartialProgressAndCanRetry() throws {
        let keychain = KeychainStub(accounts: ["first", "second"])
        let recorder = SystemRecorder()
        let reset = makeReset(keychain: keychain, recorder: recorder, failingAccount: "second")
        try createAll(reset.storageLocations)

        XCTAssertEqual(reset.perform(), .incomplete(completed: [.loginItem], failed: .keychain))
        XCTAssertEqual(keychain.deleted.map(\.account), ["first"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: reset.storageLocations[1].path))
        XCTAssertEqual(recorder.events, ["login-item"])

        let retry = makeReset(keychain: keychain, recorder: recorder, loginItemStatus: .notRegistered)
        XCTAssertEqual(retry.perform(), .completed)
        XCTAssertEqual(keychain.deleted.map(\.account), ["first", "second"])
        XCTAssertEqual(recorder.events, ["login-item", "defaults:\(Self.bundleIdentifier)", "notifications"])
    }

    func testFileRemovalFailurePreservesSettingsAndCanRetry() throws {
        let keychain = KeychainStub(accounts: ["fixture"])
        let recorder = SystemRecorder()
        var reset = makeReset(keychain: keychain, recorder: recorder)
        try createAll(reset.storageLocations)
        let failedLocation = reset.storageLocations[1]
        reset.removeFile = { location in
            guard location != failedLocation else { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: location)
        }

        let result = reset.perform()
        XCTAssertEqual(result, .incomplete(completed: [.loginItem, .keychain], failed: .files))
        XCTAssertTrue(try XCTUnwrap(result.failureMessage).contains(AppDataResetTarget.files.title))
        XCTAssertTrue(try XCTUnwrap(result.failureMessage).contains(AppDataResetTarget.keychain.title))
        XCTAssertTrue(FileManager.default.fileExists(atPath: failedLocation.path))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: reset.applicationSupportDirectory.path), ["item"],
            "명령은 이 폴더가 비면 모두 지운 것으로 안다")
        XCTAssertEqual(recorder.events, ["login-item"])

        let retry = makeReset(keychain: keychain, recorder: recorder, loginItemStatus: .notRegistered)
        XCTAssertEqual(retry.perform(), .completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: failedLocation.path))
        XCTAssertEqual(recorder.events, ["login-item", "defaults:\(Self.bundleIdentifier)", "notifications"])
    }

    private func makeReset(
        keychain: KeychainStub, recorder: SystemRecorder,
        accountsError: AppDataResetTarget? = nil, failingAccount: String? = nil,
        loginItemStatus: LoginItemStatus = .enabled, loginItemError: AppDataResetTarget? = nil
    ) -> AppDataReset {
        AppDataReset(
            bundleIdentifier: Self.bundleIdentifier,
            directoryName: Self.directoryName,
            libraryDirectory: library,
            keychainAccounts: { service in
                if let accountsError { throw accountsError }
                return service == Self.bundleIdentifier ? keychain.remainingAccounts : []
            },
            deleteKeychainItem: { service, account in
                guard account != failingAccount else { throw AppDataResetTarget.keychain }
                keychain.delete(service: service, account: account)
            },
            loginItemStatus: { loginItemStatus },
            unregisterLoginItem: {
                recorder.record("login-item")
                if let loginItemError { throw loginItemError }
            },
            removeNotifications: { recorder.record("notifications") },
            removeDefaults: { domain in recorder.record("defaults:\(domain)") }
        )
    }

    private func createAll(_ locations: [URL]) throws {
        for location in locations {
            if location.pathExtension == "binarycookies" {
                try FileManager.default.createDirectory(
                    at: location.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: location.path, contents: Data())
            } else {
                try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: location.appendingPathComponent("item").path, contents: Data())
            }
        }
    }
}

private final class KeychainStub: @unchecked Sendable {
    struct Item: Equatable {
        let service: String
        let account: String
    }

    let accounts: [String]
    private let lock = NSLock()
    private var deletedItems: [Item] = []

    init(accounts: [String]) {
        self.accounts = accounts
    }

    var deleted: [Item] { lock.withLock { deletedItems } }

    var remainingAccounts: [String] {
        lock.withLock { accounts.filter { account in !deletedItems.contains { $0.account == account } } }
    }

    func delete(service: String, account: String) {
        lock.withLock { deletedItems.append(Item(service: service, account: account)) }
    }
}

private final class SystemRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var events: [String] { lock.withLock { recorded } }

    func record(_ event: String) {
        lock.withLock { recorded.append(event) }
    }
}
