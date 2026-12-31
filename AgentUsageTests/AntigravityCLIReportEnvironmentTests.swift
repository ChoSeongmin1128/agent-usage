import Darwin
import XCTest
@testable import AgentUsage

final class AntigravityCLIReportEnvironmentTests: XCTestCase {
    func testReportEnvironmentHidesBrowserAndUserTools() {
        let values = AntigravityCLIReportEnvironment.values(
            homeDirectory: URL(fileURLWithPath: "/Users/test"), userName: "tester")

        XCTAssertEqual(
            values,
            [
                "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
                "HOME": "/Users/test",
                "LANG": "en_US.UTF-8",
                "LC_ALL": "en_US.UTF-8",
                "PATH": "/bin",
                "USER": "tester",
            ])
        XCTAssertFalse(FileManager.default.isExecutableFile(atPath: "/bin/open"))
        XCTAssertNil(AntigravityCLIReportEnvironment.values(userName: "  ")["USER"])
    }

    func testWorkspaceIsCreatedPrivateAndRejectsUnsafeDirectories() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CLIReportWorkspaceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let created = try AntigravityCLIReportWorkspace.prepare(at: root.appendingPathComponent("new"))
        var metadata = stat()
        XCTAssertEqual(lstat(created.path, &metadata), 0)
        XCTAssertEqual(metadata.st_mode & 0o777, 0o700)
        XCTAssertEqual(try AntigravityCLIReportWorkspace.prepare(at: created), created)

        let shared = root.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: false)
        XCTAssertEqual(chmod(shared.path, 0o755), 0)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: created)
        let file = root.appendingPathComponent("file")
        try Data().write(to: file)
        XCTAssertEqual(chmod(file.path, 0o600), 0)

        for unsafe in [shared, link, file] {
            XCTAssertThrowsError(try AntigravityCLIReportWorkspace.prepare(at: unsafe)) {
                XCTAssertEqual($0 as? AntigravityCLIReportWorkspaceError, .notAPrivateDirectory)
            }
        }
        XCTAssertThrowsError(
            try AntigravityCLIReportWorkspace.prepare(at: created, expectedUserID: getuid() + 1)
        ) {
            XCTAssertEqual($0 as? AntigravityCLIReportWorkspaceError, .notAPrivateDirectory)
        }
    }
}
