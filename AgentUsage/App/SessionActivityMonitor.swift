import CoreServices
import Foundation

/// 세션 폴더의 변경 알림으로 "지금 쓰는 중"인지 판단한다. 파일 내용은 읽지 않는다.
@MainActor
final class SessionActivityMonitor {
    private var streams: [UsageService: FSEventStreamRef] = [:]
    private var watchedDirectories: [UsageService: URL] = [:]
    private(set) var lastActivityAt: [UsageService: Date] = [:]
    /// 쓰기 시작했을 때. 이어서 쓰는 동안에는 다시 부르지 않는다.
    var onActivity: (() -> Void)?

    static func defaultWatchedDirectories(home: URL = FileManager.default.homeDirectoryForCurrentUser)
        -> [UsageService: URL]
    {
        [
            .claude: home.appendingPathComponent(".claude/projects", isDirectory: true),
            .codex: home.appendingPathComponent(".codex/sessions", isDirectory: true),
        ]
    }

    func start(directories: [UsageService: URL] = SessionActivityMonitor.defaultWatchedDirectories()) {
        stop()
        watchedDirectories = directories
        watchNewDirectories()
    }

    /// 앱을 켠 뒤 처음 생긴 세션 폴더(설치나 첫 세션)도 감시를 시작한다.
    func watchNewDirectories() {
        for (service, directory) in watchedDirectories
        where streams[service] == nil && FileManager.default.fileExists(atPath: directory.path) {
            if let stream = makeStream(service: service, path: directory.path) {
                streams[service] = stream
            }
        }
    }

    func stop() {
        for stream in streams.values {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        streams.removeAll()
        watchedDirectories.removeAll()
    }

    var watchingServices: Set<UsageService> { Set(streams.keys) }

    fileprivate func record(_ service: UsageService) {
        let previous = lastActivityAt[service]
        lastActivityAt[service] = Date()
        if previous.map({ $0.timeIntervalSinceNow < -60 }) ?? true { onActivity?() }
    }

    private func makeStream(service: UsageService, path: String) -> FSEventStreamRef? {
        let box = Unmanaged.passRetained(SessionActivityCallbackBox(monitor: self, service: service))
        var context = FSEventStreamContext(
            version: 0, info: box.toOpaque(), retain: nil,
            release: { info in
                guard let info else { return }
                Unmanaged<SessionActivityCallbackBox>.fromOpaque(info).release()
            },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let box = Unmanaged<SessionActivityCallbackBox>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { box.monitor?.record(box.service) }
        }
        guard
            let stream = FSEventStreamCreate(
                kCFAllocatorDefault, callback, &context, [path] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 5.0,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        else {
            box.release()
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
        return stream
    }
}

private final class SessionActivityCallbackBox {
    weak var monitor: SessionActivityMonitor?
    let service: UsageService

    init(monitor: SessionActivityMonitor, service: UsageService) {
        self.monitor = monitor
        self.service = service
    }
}
