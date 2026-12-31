import AppKit
import SwiftUI

@MainActor
final class SettingsWindow {
    let window: NSWindow
    var onClose: (() -> Void)?

    private let windows: any WindowPresenting
    private var observers: [any NSObjectProtocol] = []

    var isOpen: Bool { window.isVisible || window.isMiniaturized }

    init(rootView: some View, windows: any WindowPresenting = SystemWindows()) {
        self.windows = windows
        let controller = NSHostingController(rootView: rootView)
        controller.sceneBridgingOptions = [.toolbars]
        window = NSWindow(contentViewController: controller)
        window.title = "AgentUsage"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 520, height: 640))
        window.center()
        window.setFrameAutosaveName("AgentUsage.settings")
        observe(NSWindow.willCloseNotification) { $0.onClose?() }
        // 시트가 떠 있으면 macOS가 종료를 거절한다. 로그인 화면을 두고 종료해도 꺼지게 한다.
        observe(NSWindow.willBeginSheetNotification) {
            $0.window.attachedSheet?.preventsApplicationTerminationWhenModal = false
        }
    }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// 알림이 온 때에는 아직 바뀌기 전이라 하던 일이 끝난 뒤에 부른다.
    private func observe(_ name: Notification.Name, _ work: @escaping @MainActor (SettingsWindow) -> Void) {
        observers.append(
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                RunLoop.main.perform { MainActor.assumeIsolated { self.map(work) } }
            })
    }

    func show() { windows.show(window) }
}
