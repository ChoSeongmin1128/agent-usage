import Foundation

/// 문제를 찾을 때 볼 로그에 남긴다. 파일과 크기, 가릴 말은 `core/src/log.rs`가 맡는다.
nonisolated enum Logger {
    private static let queue = DispatchQueue(label: "AgentUsage.log", qos: .utility)

    /// 자세한 로그를 켰을 때만 남긴다.
    static func debug(_ message: String) { write(message, isDetailed: true) }
    static func info(_ message: String) { write(message) }
    static func warning(_ message: String) { write(String(localized: "주의: \(message)")) }
    static func error(_ message: String) { write(String(localized: "오류: \(message)")) }

    private static func write(_ message: String, isDetailed: Bool = false) {
        guard !AppRuntimeEnvironment.isRunningUnitTests else { return }
        queue.async { UsageCore.shared.log(String(localized: "앱"), message, isDetailed: isDetailed) }
    }

    /// 앱을 끝내기 전에 남은 것을 다 쓴다.
    static func flush() { queue.sync {} }
}
