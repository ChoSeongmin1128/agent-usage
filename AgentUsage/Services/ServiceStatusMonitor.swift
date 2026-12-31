import Foundation
import Observation

/// 서비스 장애를 5분마다 확인한다.
@MainActor
@Observable
final class ServiceStatusMonitor {
    private(set) var issues: [UsageService: ServiceIssue] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let fetch: () async -> [UsageService: ServiceIssue?]

    init(fetch: @escaping () async -> [UsageService: ServiceIssue?]) {
        self.fetch = fetch
    }

    func start() {
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: .seconds(300), tolerance: .seconds(30))
            }
        }
    }

    func stop() { task?.cancel() }

    /// 확인하지 못한 서비스는 마지막으로 확인한 것이 남는다.
    private func check() async {
        for (service, issue) in await fetch() { issues[service] = issue }
    }
}
