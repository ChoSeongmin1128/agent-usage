import Darwin
import Foundation

// PATH is /bin only: AGY reads its keychain entry through the absolute
// /usr/bin/security, while `open` and MCP servers configured by command name
// cannot be found, so a report can neither open a browser sign-in nor start
// the user's MCP servers.
nonisolated enum AntigravityCLIReportEnvironment {
    static func values(
        homeDirectory: URL = FileManager.default.realHomeDirectory,
        userName: String? = NSUserName()
    ) -> [String: String] {
        var values = [
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
            "HOME": homeDirectory.standardizedFileURL.path,
            "LANG": "en_US.UTF-8",
            "LC_ALL": "en_US.UTF-8",
            "PATH": "/bin",
        ]
        if let userName = userName?.trimmingCharacters(in: .whitespacesAndNewlines),
            !userName.isEmpty
        {
            values["USER"] = userName
        }
        return values
    }
}

nonisolated enum AntigravityCLIReportWorkspaceError: Error, Equatable {
    case notAPrivateDirectory
    case unavailable
}

nonisolated enum AntigravityCLIReportWorkspace {
    static func url(in stateDirectory: URL) -> URL {
        stateDirectory.appendingPathComponent("cli-report", isDirectory: true)
    }

    static func prepare(
        at url: URL,
        fileManager: FileManager = .default,
        expectedUserID: uid_t = geteuid()
    ) throws -> URL {
        let path = url.standardizedFileURL.path
        var metadata = stat()
        if lstat(path, &metadata) != 0 {
            guard errno == ENOENT else {
                throw AntigravityCLIReportWorkspaceError.unavailable
            }
            do {
                try fileManager.createDirectory(
                    at: url,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw AntigravityCLIReportWorkspaceError.unavailable
            }
            guard lstat(path, &metadata) == 0 else {
                throw AntigravityCLIReportWorkspaceError.unavailable
            }
        }
        guard metadata.st_mode & S_IFMT == S_IFDIR,
            metadata.st_uid == expectedUserID,
            metadata.st_mode & 0o077 == 0
        else {
            throw AntigravityCLIReportWorkspaceError.notAPrivateDirectory
        }
        return url.standardizedFileURL
    }
}
