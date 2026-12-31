import Darwin
import Foundation

/// 설치된 AGY를 찾는다. 셸을 부르거나 후보를 실행하지 않는다.
nonisolated struct AntigravityExecutableFinder: Sendable {
    enum Result: Equatable {
        case found(AntigravityExecutable)
        case notFound
        /// 있지만 Google의 서명이 아니거나 다른 사용자가 고칠 수 있다.
        case rejected
    }

    static let caskrooms = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    }

    /// 먼저 볼 자리부터
    let candidates: [URL]
    private let files: any AntigravityFileInspecting
    private let signatures: any AntigravitySignatureInspecting

    init(
        home: URL = FileManager.default.realHomeDirectory,
        environment: [String: String] = ProcessInfo.processInfo.environment, caskrooms: [URL] = Self.caskrooms,
        files: any AntigravityFileInspecting = AntigravityFileInspector(),
        signatures: any AntigravitySignatureInspecting = AntigravitySignatureInspector()
    ) {
        let chosen = environment["ANTIGRAVITY_CLI_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let known = [home.path + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        let inPath = (environment["PATH"] ?? "").split(separator: ":").map { "\($0)/agy" }
        let paths = [chosen] + known + Self.homebrewExecutables(in: caskrooms) + inPath
        var seen: Set<String> = []
        candidates = paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0, isDirectory: false).standardizedFileURL }
            .filter { seen.insert($0.path).inserted }
        (self.files, self.signatures) = (files, signatures)
    }

    /// Homebrew의 `agy`는 실제 파일을 부르는 셸 스크립트다. 스크립트 대신 설치된 파일을 바로 쓴다.
    private static func homebrewExecutables(in caskrooms: [URL]) -> [String] {
        caskrooms.flatMap { caskroom in
            let cask = caskroom.appendingPathComponent("antigravity-cli", isDirectory: true)
            let versions = (try? FileManager.default.contentsOfDirectory(atPath: cask.path)) ?? []
            return versions.filter { !$0.hasPrefix(".") }
                .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
                .map { "\(cask.path)/\($0)/antigravity" }
        }
    }

    func find() -> Result {
        for url in candidates {
            // 링크를 따라가지 않아야 확인한 파일과 실행할 파일이 같다.
            guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.path, Self.isMachO(url),
                signatures.signature(at: url, meeting: AntigravitySignature.requirement) == .official,
                let identity = files.identity(at: url)
            else { continue }
            return .found(AntigravityExecutable(url: url, identity: identity))
        }
        var status = stat()
        return candidates.contains { lstat($0.path, &status) == 0 } ? .rejected : .notFound
    }

    /// 파일을 읽지 않고 설치가 그대로인지 견주는 값. 이 값이 바뀔 때만 서명과 해시를 다시 본다.
    static func fingerprint(of url: URL) -> String {
        var status = stat()
        guard lstat(url.path, &status) == 0 else { return "\(url.path):missing:\(errno)" }
        let values: [any CustomStringConvertible] = [
            url.path, url.resolvingSymlinksInPath().path, status.st_dev, status.st_ino, status.st_size, status.st_mode,
            status.st_uid, status.st_gid, status.st_nlink, status.st_ctimespec.tv_sec, status.st_ctimespec.tv_nsec,
            status.st_mtimespec.tv_sec, status.st_mtimespec.tv_nsec,
        ]
        return values.map(\.description).joined(separator: ":")
    }

    private static func isMachO(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        return magicNumbers.contains((try? file.read(upToCount: 4)) ?? Data())
    }

    private static let magicNumbers: Set<Data> = [
        Data([0xCE, 0xFA, 0xED, 0xFE]), Data([0xCF, 0xFA, 0xED, 0xFE]),
        Data([0xFE, 0xED, 0xFA, 0xCE]), Data([0xFE, 0xED, 0xFA, 0xCF]),
        Data([0xCA, 0xFE, 0xBA, 0xBE]), Data([0xBE, 0xBA, 0xFE, 0xCA]),
        Data([0xCA, 0xFE, 0xBA, 0xBF]), Data([0xBF, 0xBA, 0xFE, 0xCA]),
    ]
}
