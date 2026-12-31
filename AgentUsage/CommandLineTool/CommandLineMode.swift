import Foundation
import Security

/// 앱 실행 파일을 명령줄 도구로 쓴다. 앱과 같은 실행 파일이라야 앱이 저장한 로그인을 확인 창 없이 읽는다.
nonisolated enum CommandLineMode {
    static let flag = "--command-line"

    static func arguments(from arguments: [String] = CommandLine.arguments) -> [String]? {
        guard arguments.dropFirst().first == flag else { return nil }
        return Array(arguments.dropFirst(2))
    }

    static func run(_ arguments: [String]) -> Never {
        // 에이전트가 부를 때 사용자 화면에 키체인 확인 창을 띄우지 않는다.
        SecKeychainSetUserInteractionAllowed(false)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        stopCommandsOnSignals()
        // 계정을 찾는 코드가 main에서 돌아 main을 비워 둔다.
        Thread.detachNewThread {
            exit(UsageCore.shared.runCommand(arguments, version: version))
        }
        dispatchMain()
    }

    /// 외부 명령은 따로 만든 프로세스 그룹이라 Ctrl-C가 닿지 않는다.
    private static func stopCommandsOnSignals() {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler {
                Task {
                    await UsageCore.shared.stopCommands()
                    exit(128 + number)
                }
            }
            source.activate()
            // 명령이 끝날 때까지 본다.
            _ = Unmanaged.passRetained(source)
        }
    }
}
