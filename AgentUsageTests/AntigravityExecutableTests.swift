import XCTest
@testable import AgentUsage

/// 가짜 서명을 단 진짜 파일로 본다.
final class AntigravityExecutableTests: XCTestCase {
    private var root: URL!
    private var signatures: FakeSignatures!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Antigravity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        signatures = FakeSignatures()
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    /// `chosen`에 둔 것과 Homebrew에 둔 것만 본다. 이 Mac에 설치된 AGY는 서명이 없는 것으로 나온다.
    private func finder(_ chosen: URL? = nil, path: String = "") -> AntigravityExecutableFinder {
        AntigravityExecutableFinder(
            home: root.appendingPathComponent("home"),
            environment: ["ANTIGRAVITY_CLI_PATH": chosen?.path ?? "", "PATH": path],
            caskrooms: [root.appendingPathComponent("Caskroom")], signatures: signatures)
    }

    private func install(
        _ path: String, mode: mode_t = 0o755, content: [UInt8] = [0xCF, 0xFA, 0xED, 0xFE, 1],
        signature: AntigravitySignature? = .official
    ) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content).write(to: url)
        XCTAssertEqual(chmod(url.path, mode), 0)
        signatures.known[url.path] = signature
        return url
    }

    private func found(_ finder: AntigravityExecutableFinder) -> String? {
        guard case .found(let executable) = finder.find() else { return nil }
        return executable.url.path
    }

    func testCandidatesAreAskedInOrderAndOnlyOnce() {
        let paths = AntigravityExecutableFinder(
            home: URL(fileURLWithPath: "/Users/example"),
            environment: ["ANTIGRAVITY_CLI_PATH": " /custom/google/agy ", "PATH": "relative:/custom/bin:/opt/homebrew/bin"],
            caskrooms: []
        ).candidates.map(\.path)
        XCTAssertEqual(
            paths,
            [
                "/custom/google/agy", "/Users/example/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy",
                "/custom/bin/agy",
            ])
        let relative = AntigravityExecutableFinder(
            home: URL(fileURLWithPath: "/Users/example"), environment: ["ANTIGRAVITY_CLI_PATH": "agy"], caskrooms: [])
        XCTAssertEqual(relative.candidates.count, 3)
    }

    /// Homebrew의 `agy`는 셸 스크립트라 실행하지 않고, 설치된 파일 가운데 새 판부터 본다.
    func testHomebrewInstallationsAreFoundNewestFirst() throws {
        _ = try install("Caskroom/antigravity-cli/1.9.0,1/antigravity")
        let newest = try install("Caskroom/antigravity-cli/1.10.2,2/antigravity")
        _ = try install("Caskroom/antigravity-cli/.metadata/antigravity")
        XCTAssertEqual(found(finder()), newest.path)
    }

    func testOnlyAnUntouchedOfficialFileIsAccepted() throws {
        let official = try install("agy")
        XCTAssertEqual(found(finder(official)), official.path)

        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: official)
        signatures.known[link.path] = .official
        let refused = [
            link,
            try install("script", content: Array("#!/bin/sh".utf8)),
            try install("shared", mode: 0o775),
            try install("data", mode: 0o644),
            try install("unsigned", signature: nil),
            try install("other-team", signature: .init(identifier: "cli", team: "WRONGTEAM")),
            try install("other-name", signature: .init(identifier: "other", team: AntigravitySignature.official.team)),
        ]
        for url in refused { XCTAssertEqual(finder(url).find(), .rejected, url.lastPathComponent) }

        // 이름이 둘이면 다른 이름으로 고칠 수 있다.
        try FileManager.default.linkItem(at: official, to: root.appendingPathComponent("second-name"))
        XCTAssertEqual(finder(official).find(), .rejected)
    }

    func testAFileChangedAfterItWasFoundDoesNotRun() throws {
        let url = try install("agy")
        guard case .found(let executable) = finder(url).find() else { return XCTFail("찾지 못함") }
        let asked = signatures.count
        let check = AntigravityExecutableCheck(signatures: signatures)
        XCTAssertTrue(check.isTrusted(executable))
        XCTAssertTrue(check.isTrusted(executable))
        XCTAssertEqual(signatures.count, asked + 1, "그대로인 파일은 서명을 한 번만 봄")

        signatures.known[url.path] = nil
        XCTAssertFalse(AntigravityExecutableCheck(signatures: signatures).isTrusted(executable))
        signatures.known[url.path] = .official

        _ = try install("agy", content: [0xCF, 0xFA, 0xED, 0xFE, 2])
        XCTAssertFalse(check.isTrusted(executable), "내용이 바뀜")
        XCTAssertFalse(AntigravityExecutableCheck(signatures: signatures).isTrusted(executable))
    }
}

private final class FakeSignatures: AntigravitySignatureInspecting, @unchecked Sendable {
    var known: [String: AntigravitySignature] = [:]
    private(set) var count = 0

    func signature(at url: URL, meeting requirement: String) -> AntigravitySignature? {
        XCTAssertEqual(requirement, AntigravitySignature.requirement)
        count += 1
        return known[url.path]
    }
}
