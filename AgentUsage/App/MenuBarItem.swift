import AppKit
import SwiftUI

/// 메뉴바 항목. 내용은 SwiftUI로 그린 그림이라 여러 화면과 비활성 화면에서도 macOS가 다루는 방식 그대로 보인다.
@MainActor
final class MenuBarItem: NSObject, MenuBarPresenting {
    struct Handlers {
        var onClick: () -> Void
        /// 메뉴를 띄우기 직전에 부른다.
        var onMenu: () -> Void = {}
        /// 항목에 마우스를 잠깐 올려 두거나 벗어났을 때
        var onHover: (_ isHovering: Bool) -> Void = { _ in }
        var menu: () -> NSMenu
    }

    struct Content: Equatable {
        var rows: [AccountRow] = []
        var preferences = AppPreferences()
    }

    private var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let handlers: Handlers
    private var content = Content()
    private var isDark = false
    private var appearanceObservation: NSKeyValueObservation?
    /// 마지막으로 누르거나 마우스를 올린 때의 자리. 왼쪽 끝은 내용에 따라 움직인다.
    private var clickedFrame: NSRect?
    private lazy var hover = HoverWatcher(
        itemFrame: { [weak self] in self?.screenFrame },
        onEvent: { [weak self] event in
            guard let self else { return }
            clickedFrame = frame(from: event) ?? clickedFrame
        },
        onChange: handlers.onHover)

    var button: NSStatusBarButton? { item.button }
    var anchor: NSView? { item.button }

    init(_ handlers: Handlers) {
        self.handlers = handlers
        super.init()
        setUp()
        recreateIfMissing()
    }

    private func setUp() {
        item.autosaveName = "AgentUsage"
        guard let button = item.button else { return }
        // macOS와 메뉴바 관리 앱은 이 제목으로 같은 항목인지 가린다. 바꾸면 위치와 숨김 설정이 갈라진다.
        button.setAccessibilityTitle("AgentUsage")
        button.target = self
        button.action = #selector(clicked)
        // 누를 때 받으면 팝오버를 닫는 클릭과 겹친다.
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // 배경 화면이 바뀌면 메뉴바만 밝기가 바뀔 수 있다. 그림을 바꿔도 알림이 오므로 밝기가 다를 때만 그린다.
        appearanceObservation = button.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.isDark != self.isMenuBarDark else { return }
                self.draw()
            }
        }
        hover.attach(to: button)
        draw()
    }

    func show(_ content: Content) {
        guard content != self.content else { return }
        self.content = content
        draw()
    }

    private var isMenuBarDark: Bool {
        item.button?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func draw() {
        guard let button = item.button else { return }
        isDark = isMenuBarDark
        button.image = Self.picture(of: content, isDark: isDark)
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel("AgentUsage")
        button.setAccessibilityValue(MenuBarContent.spoken(content.rows))
    }

    static func picture(of content: Content, isDark: Bool) -> NSImage? {
        let renderer = ImageRenderer(
            content: MenuBarContent(rows: content.rows, preferences: content.preferences)
                .environment(\.colorScheme, isDark ? .dark : .light))
        renderer.scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        return renderer.nsImage
    }

    @objc private func clicked() {
        hover.stop()
        let event = NSApp.currentEvent
        clickedFrame = event.flatMap { frame(from: $0) } ?? clickedFrame
        // VoiceOver는 마우스 이벤트 없이 부른다.
        guard let event, event.type == .rightMouseUp || event.modifierFlags.contains(.control) else {
            return handlers.onClick()
        }
        handlers.onMenu()
        item.menu = handlers.menu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    // MARK: - 자리

    /// 항목이 화면에서 차지하는 자리. macOS 27에서는 항목의 창이 실제 자리와 다를 수 있어 누른 이벤트로도 구한다.
    var screenFrame: NSRect? {
        guard let button = item.button else { return nil }
        let converted = button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) }
        let sampled = clickedFrame.map {
            NSRect(x: $0.maxX - button.bounds.width, y: $0.minY, width: button.bounds.width, height: $0.height)
        }
        return [button.accessibilityFrame(), converted, sampled].compactMap { $0 }.first { frame in
            NSScreen.screens.contains { Self.isInMenuBar(frame, of: $0.frame) }
        }
    }

    static func isInMenuBar(_ frame: NSRect, of screen: NSRect, height: CGFloat = NSStatusBar.system.thickness) -> Bool {
        guard !frame.isEmpty, [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) else {
            return false
        }
        return NSRect(x: screen.minX, y: screen.maxY - height, width: screen.width, height: height)
            .contains(NSPoint(x: frame.midX, y: frame.midY))
    }

    /// 한 이벤트에 든 항목 안의 좌표와 화면 좌표를 견줘 항목의 자리를 구한다.
    private func frame(from event: NSEvent) -> NSRect? {
        guard let button = item.button, event.window === button.window, let point = event.cgEvent?.unflippedLocation
        else { return nil }
        let local = button.convert(event.locationInWindow, from: nil)
        guard button.bounds.contains(local) else { return nil }
        let above = button.isFlipped ? button.bounds.height - local.y : local.y
        return NSRect(origin: NSPoint(x: point.x - local.x, y: point.y - above), size: button.bounds.size)
    }

    /// 시작할 때 macOS가 항목을 만들지 못하는 일이 있어 한 번만 다시 만든다. 화면 밖에 있는 것은 사용자가 숨긴 것일 수 있어 두고 본다.
    private func recreateIfMissing() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, item.isVisible, item.button?.window == nil || (item.button?.frame.width ?? 0) <= 0 else { return }
            NSStatusBar.system.removeStatusItem(item)
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            setUp()
        }
    }
}
