import AppKit

/// 같은 채널의 두 번째 실행은 설정, 계정 자료, 이전 자료 정리를 만지기 전에 끝낸다.
enum AppLaunchGate {
    private(set) static var ownsLease = false

    static func acquireOrExit() {
        guard !AppRuntimeEnvironment.isRunningUnitTests else { return }
        switch acquire() {
        case .acquired:
            ownsLease = true
        case .alreadyRunning:
            Logger.warning(String(localized: "\(AppDistribution.current.appName) 동일 채널 인스턴스가 이미 실행 중입니다."))
            if replaceOtherCopy(), case .acquired = acquire() {
                ownsLease = true
                return
            }
            runningInstance?.activate()
            exit(0)
        case .failed(let code):
            Logger.error(String(localized: "단일 인스턴스 잠금을 만들지 못했습니다: \(String(code))"))
            exit(1)
        }
    }

    private static func acquire() -> AppSingleInstanceAcquireResult {
        AppSingleInstanceGuard.shared.acquire(
            applicationSupportDirectoryURL: AppStoragePaths.applicationSupportDirectory())
    }

    private static var runningInstance: NSRunningApplication? {
        guard let bundleIdentifier = Bundle.main.bundleIdentifier else { return nil }
        let current = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first { $0.processIdentifier != current && !$0.isTerminated }
    }

    /// DMG에서 켠 뒤 Applications로 옮겨 다시 켜면 앞의 앱이 계속 돌아 옮긴 앱이 켜지지 않는다.
    /// 다른 자리의 사본이면 바꿀지 묻고, 바꿨으면 참이다.
    private static func replaceOtherCopy() -> Bool {
        guard let other = runningInstance, let place = other.bundleURL?.standardizedFileURL,
            place != Bundle.main.bundleURL.standardizedFileURL
        else { return false }
        // DMG의 앱을 다시 열었을 뿐이면 묻지 않고, 설치해서 쓰고 있는 앱을 보여 준다.
        if !ApplicationsInstaller.isInstalled(), ApplicationsInstaller.isInstalled(place),
            ApplicationsInstaller.isCurrent(place, comparedTo: Bundle.main.bundleURL)
        {
            NSWorkspace.shared.open(place)
            return false
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let text = AlertText(
            title: String(localized: "다른 위치의 \(AppDistribution.current.appName)가 켜져 있습니다"),
            message: String(localized: "그 앱을 종료하고 지금 연 앱으로 바꿀까요? 설정과 계정은 그대로입니다.\n\n켜져 있는 앱: \(place.path)"),
            action: String(localized: "바꾸기"))
        guard SystemWindows().ask(text) else { return false }
        other.terminate()
        let deadline = Date().addingTimeInterval(20)
        while !other.isTerminated, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return other.isTerminated
    }
}
