import XCTest
@testable import AgentUsage

final class ApplicationsInstallerTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
        "installer-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testOnlyTheApplicationsFoldersCountAsInstalled() {
        for (path, isInstalled) in [
            ("/Applications/AgentUsage.app", true), ("/Users/tester/Applications/AgentUsage.app", true),
            ("/Volumes/Install AgentUsage/AgentUsage.app", false),
            ("/private/var/folders/x/AppTranslocation/y/d/AgentUsage.app", false),
            ("/Users/tester/Downloads/AgentUsage.app", false), ("/Applications-old/AgentUsage.app", false),
        ] {
            XCTAssertEqual(
                ApplicationsInstaller.isInstalled(URL(fileURLWithPath: path), home: "/Users/tester"), isInstalled, path)
        }
    }

    func testTheInstalledCopyOpensWithoutAskingAgain() throws {
        let source = try makeApp("disk", build: "2")
        let mark = "0083;00000000;Safari;"
        XCTAssertEqual(setxattr(source.path, "com.apple.quarantine", mark, mark.utf8.count, 0, 0), 0)
        let installer = ApplicationsInstaller(source: source, folder: try makeFolder("Applications"))
        XCTAssertEqual(installer.occupant, .none)
        try installer.install()
        installer.clearQuarantine()
        XCTAssertEqual(installer.occupant, .current)
        XCTAssertEqual(getxattr(installer.destination.path, "com.apple.quarantine", nil, 0, 0, 0), -1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "원래 앱은 그대로 둠")
    }

    func testAnOlderInstalledCopyIsReplacedOnlyAfterAsking() throws {
        for (installed, occupant) in [("1", ApplicationsInstaller.Occupant.older), ("2", .current), ("10", .current)] {
            _ = try makeApp("Applications", build: installed)
            let installer = ApplicationsInstaller(
                source: try makeApp("disk", build: "2"), folder: folder.appendingPathComponent("Applications"))
            XCTAssertEqual(installer.occupant, occupant, installed)
        }
    }

    func testAnotherAppWithTheSameNameIsLeftAlone() throws {
        for build in ["1", "10"] {
            _ = try makeApp("Applications", build: build, identifier: "com.example.other")
            let installer = ApplicationsInstaller(
                source: try makeApp("disk", build: "2"), folder: folder.appendingPathComponent("Applications"))
            XCTAssertEqual(installer.occupant, .stranger, build)
        }
    }

    func testTheInstalledCopyStaysWhenCopyingFails() throws {
        let installed = try makeApp("Applications", build: "1")
        let installer = ApplicationsInstaller(
            source: folder.appendingPathComponent("disk/AgentUsage.app"),
            folder: folder.appendingPathComponent("Applications"))
        XCTAssertThrowsError(try installer.install())
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.path))
    }

    private func makeFolder(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeApp(_ name: String, build: String, identifier: String = "com.example.usage") throws -> URL {
        let app = try makeFolder(name).appendingPathComponent("AgentUsage.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try (["CFBundleVersion": build, "CFBundleIdentifier": identifier] as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }
}
