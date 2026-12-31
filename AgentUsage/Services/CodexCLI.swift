import AppKit
import Darwin
import Foundation

/// 설치된 Codex CLI. 사용량과 계정은 `core/src/codex_api.rs`가 app-server에 묻는다.
nonisolated enum CodexCLI {
    static var searchPath: String { ExternalCommand.searchPath() }

    /// Codex가 들어 있는 ChatGPT 앱
    static let chatGPTBundleIdentifier = "com.openai.codex"

    /// 찾지 못하면 nil이다.
    static func executable() -> URL? {
        let home = FileManager.default.realHomeDirectory
        // ChatGPT 앱은 Codex CLI를 앱 안에 담는다. bin/codex는 실행 스크립트라 실제 파일을 쓴다.
        let chatGPTApp = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chatGPTBundleIdentifier)
            .map { $0.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex") }
        let candidates =
            [
                URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
                URL(fileURLWithPath: "/usr/local/bin/codex"),
                URL(fileURLWithPath: "/Applications/Codex.app/Contents/Resources/codex"),
            ] + [chatGPTApp].compactMap { $0 } + [
                home.appendingPathComponent(".npm-global/bin/codex"),
                home.appendingPathComponent(".local/bin/codex"),
            ]
            + ExternalCommand.searchDirectories(home: home).map {
                URL(fileURLWithPath: $0).appendingPathComponent("codex")
            }
        return ExternalCommand.firstTrustedExecutable(in: candidates)
    }
}

/// 기본 Codex 로그인을 쓰고 있는 프로그램
nonisolated struct RunningCodex: Equatable, Sendable {
    struct Process: Equatable, Sendable {
        let pid: pid_t
        let parent: pid_t
        /// 번호가 다시 쓰여도 다른 프로세스로 구분한다.
        var startedAt: UInt64 = 0
        let path: String

        var id: String { "\(pid):\(startedAt)" }
    }

    var applications: [pid_t]
    var processes: [Process]
    var isEmpty: Bool { applications.isEmpty && processes.isEmpty }

    /// ChatGPT 앱은 이름으로 확인받으므로 프로세스가 바뀌어도 같은 것이다.
    var ids: [String] { (applications.isEmpty ? [] : [CodexCLI.chatGPTBundleIdentifier]) + processes.map(\.id) }

    var names: [String] {
        [
            applications.isEmpty ? nil : String(localized: "ChatGPT 앱"),
            processes.isEmpty ? nil : String(localized: "터미널의 codex \(processes.count)개"),
        ].compactMap { $0 }
    }

    /// ChatGPT 앱 안에 든 codex는 앱을 종료하면 함께 끝나므로 터미널 실행으로 세지 않는다.
    static func now() -> Self {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: CodexCLI.chatGPTBundleIdentifier)
        let appPIDs = apps.map(\.processIdentifier)
        let terminal = terminalProcesses(
            currentUserProcesses(), appPIDs: appPIDs,
            appBundlePaths: apps.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path })
        return Self(applications: appPIDs, processes: terminal)
    }

    /// 이 앱이 사용량 조회로 띄운 app-server(부모가 이 앱)는 기본 로그인을 계속 쓰는 프로그램이 아니라 뺀다.
    static func terminalProcesses(
        _ processes: [Process], appPIDs: [pid_t], appBundlePaths: [String], ownPID: pid_t = getpid()
    ) -> [Process] {
        processes.filter { process in
            URL(fileURLWithPath: process.path).lastPathComponent == "codex" && !appPIDs.contains(process.pid)
                && process.parent != ownPID && !appBundlePaths.contains { process.path.hasPrefix($0 + "/") }
        }
    }

    /// 이 가운데 `ids`에 든 것만
    func only(_ ids: [String]) -> Self {
        Self(
            applications: ids.contains(CodexCLI.chatGPTBundleIdentifier) ? applications : [],
            processes: processes.filter { ids.contains($0.id) })
    }

    /// 사용자가 끝내도 된다고 확인한 것만 끝낸다. 모두 끝났으면 참이다.
    static func end(_ ids: [String], timeout: TimeInterval = 5) async -> Bool {
        let running = now().only(ids)
        for pid in running.applications { NSRunningApplication(processIdentifier: pid)?.terminate() }
        for process in running.processes { kill(process.pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(timeout)
        while !now().only(ids).isEmpty {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return true
    }

    private static func currentUserProcesses() -> [Process] {
        let capacity = Int(proc_listallpids(nil, 0))
        guard capacity > 0 else { return [] }
        // 목록을 받는 사이 새로 뜬 프로세스를 위해 여유를 둔다.
        var pids = [pid_t](repeating: 0, count: capacity * 2)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let uid = getuid()
        return pids.prefix(max(0, count)).compactMap { pid in
            guard pid > 0, pid != getpid() else { return nil }
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0,
                info.pbi_uid == uid
            else { return nil }
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            let bytes = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return Process(
                pid: pid, parent: pid_t(info.pbi_ppid),
                startedAt: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec,
                path: String(decoding: bytes, as: UTF8.self))
        }
    }
}
