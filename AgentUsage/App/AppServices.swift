import AppKit

/// 앱이 바깥과 닿는 것. 시험은 이것만 바꿔 이 Mac의 화면, 로그인, 설정을 건드리지 않고 앱 전체를 돌린다.
@MainActor
struct AppServices {
    var core = UsageCore.shared
    var defaults = UserDefaults.standard
    var providers: (AccountPreferenceStore) -> [any AccountProvider] = { AccountProviders.all($0) }
    var notifications: any NotificationDelivering = UserNotificationDeliverer()
    var loginItem: any LoginItemManaging = SystemLoginItemService()
    var command = CommandInstaller()
    var claudeUsage: () -> ClaudeUsageImport? = { ClaudeUsageImport.read() }
    /// 가져온 웹 로그인을 서버에 확인하고 저장한다.
    var connectImported: (ClaudeUsageImport.WebLogin, _ sessionKey: String?) async throws -> Void = { login, key in
        let key = if let key { key } else { try await ClaudeUsageImport.sessionKey(of: login) }
        try await ClaudeUsageImport.connect(login, key: key, to: .shared)
    }
    var handoff: () -> ClaudeUsageHandoff? = { ClaudeUsageHandoff.read() }
    var finishHandoff: () -> Void = { ClaudeUsageHandoff.finish() }
    var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var copy: (String) -> Void = {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString($0, forType: .string)
    }
    /// `terminate`는 정리가 끝날 때까지 돌아오지 않는다. Task 안에서 바로 부르면 메인 큐가 막혀 정리도 끝나지 않는다.
    var quit: () -> Void = { RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
    var serviceIssues: () async -> [UsageService: ServiceIssue?] = { await UsageCore.shared.serviceIssues() }
    var windows: any WindowPresenting = SystemWindows()
    var makeMenuBarItem: (MenuBarItem.Handlers) -> any MenuBarPresenting = { MenuBarItem($0) }
}

/// 창과 안내를 사용자의 화면에 띄우는 방법
@MainActor
protocol WindowPresenting {
    func activate()
    func show(_ window: NSWindow)
    /// 쓰던 앱을 그대로 둔 채 메뉴바 항목 아래에 띄운다.
    func show(_ panel: NSPanel, below item: NSRect)
    /// 누른 단추가 앞의 것이면 참이다. 닫을 때까지 돌아오지 않는다.
    func ask(_ alert: AlertText) -> Bool
    /// 사용자가 고른 자리에 저장한다.
    func save(_ text: String, as name: String)
    /// 다른 앱의 클릭과 이 앱의 클릭, 키를 본다. 돌려준 것을 부르면 그만 본다.
    func watchEvents(
        elsewhere: @escaping (NSEvent) -> Void, here: @escaping (NSEvent) -> NSEvent?
    ) -> () -> Void
}

nonisolated struct AlertText: Equatable, Sendable {
    let title: String
    let message: String
    var action = String(localized: "확인")
    var cancel = String(localized: "취소")
    var isDestructive = false
    /// 고를 것이 없는 안내면 거짓이다.
    var canCancel = true
}

@MainActor
struct SystemWindows: WindowPresenting {
    func activate() { NSApp.activate() }

    func show(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func show(_ panel: NSPanel, below item: NSRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(item) } ?? NSScreen.main
        guard let screen else { return }
        panel.setFrameOrigin(HoverPanel.origin(of: panel.frame.size, below: item, on: screen.visibleFrame))
        panel.orderFrontRegardless()
    }

    func ask(_ text: AlertText) -> Bool { alert(text).runModal() == .alertFirstButtonReturn }

    func save(_ text: String, as name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func watchEvents(
        elsewhere: @escaping (NSEvent) -> Void, here: @escaping (NSEvent) -> NSEvent?
    ) -> () -> Void {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: elsewhere),
            NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown), handler: here),
        ].compactMap { $0 }
        return { monitors.forEach(NSEvent.removeMonitor) }
    }

    private func alert(_ text: AlertText) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.message
        alert.addButton(withTitle: text.action).hasDestructiveAction = text.isDestructive
        if text.canCancel { alert.addButton(withTitle: text.cancel).keyEquivalent = "\u{1b}" }
        // Dock에 없는 앱은 Finder에서 열어도 Finder가 앞에 남는다. 그래도 창이 키를 받게 한다.
        alert.window.styleMask.insert(.nonactivatingPanel)
        NSApp.activate()
        return alert
    }
}

/// 메뉴바에 놓인 항목
@MainActor
protocol MenuBarPresenting: AnyObject {
    /// 팝오버가 붙을 자리
    var anchor: NSView? { get }
    var screenFrame: NSRect? { get }
    func show(_ content: MenuBarItem.Content)
}
