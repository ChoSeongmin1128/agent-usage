import AppKit
import Observation
import Sparkle

/// Sparkle로 새 버전을 확인하고 설치한다. 확인 주기와 설치 여부는 Sparkle이 저장한다.
@MainActor
@Observable
final class AppUpdater: NSObject {
    /// 받아 둔 새 버전. 앱을 다시 시작하면 바뀐다.
    private(set) var readyVersion: String?

    /// 창이 열려 있거나 로그인하는 중이면 다시 시작하지 않는다.
    @ObservationIgnored var mayRestart: () -> Bool = { true }
    /// 뒤에서 이미 받고 있어 사용자가 시킨 확인을 시작할 수 없을 때
    @ObservationIgnored var onBusy: () -> Void = {}

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var restart: (() -> Void)?

    /// 업데이트 주소를 넣지 않은 개발 빌드는 확인하지 않는다.
    var isAvailable: Bool { controller != nil }

    func start() {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty,
            let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty
        else { return }
        controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }

    var updatesAutomatically: Bool {
        get {
            access(keyPath: \.updatesAutomatically)
            return controller?.updater.automaticallyChecksForUpdates ?? false
        }
        set {
            withMutation(keyPath: \.updatesAutomatically) {
                controller?.updater.automaticallyChecksForUpdates = newValue
                controller?.updater.automaticallyDownloadsUpdates = newValue
            }
        }
    }

    func check() {
        if readyVersion != nil { return installNow() }
        guard let updater = controller?.updater, updater.canCheckForUpdates else { return onBusy() }
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    func installNow() { restart?() }

    /// 메뉴바 앱은 스스로 끝나는 일이 드물어, 화면이 닫혀 있을 때 새 버전으로 다시 시작한다.
    /// 창 하나를 닫고 다른 창을 여는 중일 수 있어 지금 하는 일이 끝난 뒤에 본다.
    func installIfIdle() {
        guard restart != nil else { return }
        RunLoop.main.perform {
            MainActor.assumeIsolated { if self.mayRestart() { self.restart?() } }
        }
    }

    func prepared(_ version: String, restart: @escaping () -> Void) {
        Logger.info(String(localized: "새 버전 \(version) 받음"))
        readyVersion = version
        self.restart = restart
        installIfIdle()
    }

    /// 설치 도우미가 끊기면 받아 둔 처리기는 더 일하지 않는다. 다시 확인할 수 있게 비운다.
    func forgetPrepared() {
        readyVersion = nil
        restart = nil
    }
}

extension AppUpdater: SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        prepared(item.displayVersionString, restart: immediateInstallHandler)
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        Logger.info(String(localized: "업데이트 멈춤: \(String((error as NSError).code))"))
        forgetPrepared()
    }

    /// 자동으로 찾은 업데이트가 다른 앱 위로 창을 띄우지 않게 한다.
    var supportsGentleScheduledUpdateReminders: Bool { true }
}
