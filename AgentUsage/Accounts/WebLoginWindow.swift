import AppKit
import SwiftUI

/// claude.ai 로그인 창을 열고, 확인한 로그인을 저장한다.
@MainActor
final class WebLoginWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var start = WebLoginStart.choose
    private var reconnecting: CoreAccount?
    private let onConnected: (CoreOwner) async -> Void
    private let onClosed: () -> Void

    var isOpen: Bool { window != nil }

    init(onConnected: @escaping (CoreOwner) async -> Void, onClosed: @escaping () -> Void) {
        self.onConnected = onConnected
        self.onClosed = onClosed
    }

    /// `account`가 있으면 그 계정으로 다시 로그인한다.
    func show(_ start: WebLoginStart = .choose, reconnecting account: CoreAccount? = nil) {
        // 확인 메일을 기다리다 가려진 창을 다시 찾는 것이면 하던 로그인을 버리지 않는다.
        if let window, self.start == start, reconnecting?.id == account?.id {
            NSApp.activate()
            return window.makeKeyAndOrderFront(nil)
        }
        close()
        (self.start, reconnecting) = (start, account)
        let view = WebLoginView(
            start: start,
            onSessionKey: { [weak self] key, origin in
                let owner = try await Self.connect(key, origin: origin, expected: account)
                await self?.onConnected(owner)
                return owner.email
            },
            onClose: { [weak self] in self?.close() })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = String(localized: "Claude 웹 로그인")
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        // 내용의 크기를 정한 뒤에 가운데로 옮긴다.
        window.layoutIfNeeded()
        window.center()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        // 창 안의 로그인 작업은 화면이 사라질 때 멈춘다.
        window?.contentViewController = nil
        window = nil
        onClosed()
    }

    private static func connect(
        _ key: String, origin: ClaudeWebLogin.Origin, expected: CoreAccount?
    ) async throws -> CoreOwner {
        let organizations = try await UsageCore.shared.webOrganizations(session: key)
        try Task.checkCancellation()
        let accepted = UsageRules.accept(.init(owners: organizations, expected: expected))
        guard let owner = accepted.owner else { throw RefusedLogin(errorDescription: accepted.refusal) }
        try ClaudeWebLogins.shared.save(key, owner: owner, origin: origin)
        return owner
    }
}

private struct RefusedLogin: LocalizedError {
    let errorDescription: String?
}
