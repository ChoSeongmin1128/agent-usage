import Foundation

/// 터미널과 에이전트가 `agentusage`를 부를 수 있게 앱 안의 명령에 링크를 건다. Homebrew로 설치하면 Homebrew가 건다.
@MainActor
struct CommandInstaller {
    enum Outcome: Equatable {
        case installed(URL)
        /// 같은 이름의 다른 명령이 이미 있음
        case occupied(URL)
        case failed
    }

    var command = Bundle.main.url(forResource: "agentusage", withExtension: nil)
    /// 운영판은 시험판을 대신한다.
    var replacesStaging = AppDistribution.current.channel == .prod
    var directories = [
        URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin"),
        FileManager.default.realHomeDirectory.appendingPathComponent(".local/bin"),
    ]

    var installed: URL? {
        directories.map { $0.appendingPathComponent("agentusage") }.first(where: isOurs)
    }

    func install() -> Outcome {
        if let installed { return .installed(installed) }
        guard let command else { return .failed }
        // Homebrew가 없는 맥에는 쓸 수 있는 폴더가 하나도 없을 수 있다. 마지막 후보는 사용자 폴더라 만들어 쓴다.
        if !directories.contains(where: { FileManager.default.isWritableFile(atPath: $0.path) }),
            let last = directories.last
        {
            try? FileManager.default.createDirectory(at: last, withIntermediateDirectories: true)
        }
        for directory in directories where FileManager.default.isWritableFile(atPath: directory.path) {
            let link = directory.appendingPathComponent("agentusage")
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil,
                FileManager.default.fileExists(atPath: link.path)
            {
                return .occupied(link)
            }
            do {
                // 옮기거나 지운 이 앱을 가리키는 예전 링크와 시험판이 건 링크만 바꾼다.
                if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) {
                    let isLeftover = Self.isOfThisProduct(target) && !FileManager.default.fileExists(atPath: link.path)
                    guard isLeftover || replacesStaging && Self.isStaging(target) else { return .occupied(link) }
                    try FileManager.default.removeItem(at: link)
                }
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: command)
                return .installed(link)
            } catch { continue }
        }
        return .failed
    }

    /// 터미널이 보통 찾지 않는 자리에 걸었을 때 할 일
    static func pathNote(_ link: URL) -> String? {
        guard link.path.hasSuffix("/.local/bin/agentusage") else { return nil }
        return String(localized: "터미널에서 찾지 못하면 셸 설정에 이 줄을 넣으세요: export PATH=\"$HOME/.local/bin:$PATH\"")
    }

    private static func isOfThisProduct(_ path: String) -> Bool { path.contains("/AgentUsage.app/") || isStaging(path) }

    private static func isStaging(_ path: String) -> Bool { path.contains("/AgentUsage-stg.app/") }

    /// 이 앱이 건 링크만 지운다.
    func uninstall() {
        while let installed, (try? FileManager.default.removeItem(at: installed)) != nil {}
    }

    private func isOurs(_ link: URL) -> Bool {
        guard let command else { return false }
        return link.resolvingSymlinksInPath().path == command.resolvingSymlinksInPath().path
    }
}
