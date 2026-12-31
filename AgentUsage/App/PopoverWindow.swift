import AppKit
import OSLog
import SwiftUI

/// 메뉴바 항목 아래에 뜨는 팝오버. 밖을 누르면 닫히고, 열어 두기를 켜면 닫히지 않는다.
@MainActor
final class PopoverWindow: NSObject, NSPopoverDelegate {
    var onChange: ((_ isOpen: Bool) -> Void)?
    var isPinned = false
    /// 메뉴바 항목이 화면에서 차지하는 자리
    var anchorFrame: () -> NSRect? = { nil }

    private let popover: NSPopover
    private let windows: any WindowPresenting
    private weak var anchor: NSView?
    private var stopWatching: (() -> Void)?

    var isOpen: Bool { popover.isShown }
    var window: NSWindow? { popover.contentViewController?.view.window }

    init(rootView: some View, windows: any WindowPresenting = SystemWindows()) {
        self.windows = windows
        popover = Self.make(rootView)
        super.init()
        // 시스템이 닫게 하면 메뉴바 항목을 누를 때 닫힌 뒤 같은 클릭으로 다시 열린다.
        popover.behavior = .applicationDefined
        popover.delegate = self
    }

    /// 시스템 배경은 뒤 화면이 비쳐 작은 글씨가 읽히지 않는다. 화살표까지 불투명하게 칠한다.
    static func make(_ rootView: some View) -> NSPopover {
        let controller = NSHostingController(
            rootView: rootView.background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() })
        controller.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.hasFullSizeContent = true
        popover.animates = false
        return popover
    }

    func toggle(from anchor: NSView) {
        if isOpen { close(String(localized: "항목 클릭")) } else { open(from: anchor) }
    }

    func open(from anchor: NSView) {
        self.anchor = anchor
        onChange?(true)
        // 활성 앱이 아니면 팝오버가 키 입력을 받지 못한다.
        windows.activate()
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        window?.makeKey()
        stopWatching = windows.watchEvents(
            elsewhere: { [weak self] in self?.clicked($0, isGlobal: true) },
            here: { [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown { return pressed(event) ? nil : event }
                clicked(event, isGlobal: false)
                return event
            })
        Logger.debug(
            String(
                localized:
                    "팝오버 열림, 메뉴바 항목 자리를 \(anchorFrame() == nil ? String(localized: "모름") : String(localized: "앎"))"))
    }

    func close(_ reason: String = String(localized: "앱")) {
        guard isOpen else { return }
        Logger.debug(String(localized: "팝오버 닫음: \(reason)"))
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        stopWatching?()
        stopWatching = nil
        onChange?(false)
    }

    /// 다른 앱으로 넘어가면 닫는다.
    func appResignedActive() {
        let isPressed = NSEvent.pressedMouseButtons & 0b11 != 0
        guard
            !isPinned,
            PopoverDismissal.closesOnDeactivation(
                isMousePressed: isPressed, pointer: NSEvent.mouseLocation, anchorFrame: anchorFrame())
        else { return }
        close(String(localized: "다른 앱으로 넘어감"))
    }

    /// 팝오버가 받아 닫는 데 썼으면 참이다.
    private func pressed(_ event: NSEvent) -> Bool {
        // 활성화가 거부되면 키 입력이 창 없이 온다. 다른 창의 Esc는 그 창에 맡긴다.
        let isInPopover = event.window == nil || event.window === window
        guard isOpen, isInPopover, !isPinned, PopoverDismissal.isEscape(event) else { return false }
        close("Esc")
        return true
    }

    private func clicked(_ event: NSEvent, isGlobal: Bool) {
        guard isOpen, !isPinned,
            PopoverDismissal.closes(
                event, isGlobal: isGlobal, anchor: anchor, anchorFrame: anchorFrame(), popover: window)
        else { return }
        close(String(localized: "바깥 클릭"))
    }
}

/// 팝오버를 언제 닫을지. 메뉴바 항목을 누른 것은 바깥 클릭이 아니고, 손을 뗄 때 항목의 동작이 닫는다.
@MainActor
enum PopoverDismissal {
    /// macOS 27은 메뉴바 항목을 다른 프로세스가 그려, 항목을 누른 것도 다른 앱의 클릭으로 온다. 그때는 화면 좌표로 가린다.
    static func closes(
        _ event: NSEvent, isGlobal: Bool, anchor: NSView?, anchorFrame: NSRect?, popover: NSWindow?
    ) -> Bool {
        if !isGlobal, let window = event.window {
            if window === popover { return false }
            if let anchor, window === anchor.window {
                return !anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil))
            }
            return true
        }
        let point = event.cgEvent?.unflippedLocation ?? event.locationInWindow
        return anchorFrame?.contains(point) != true
    }

    /// 항목을 누르는 중에 앱이 비활성화되면 손을 뗄 때의 동작에 맡긴다.
    static func closesOnDeactivation(isMousePressed: Bool, pointer: NSPoint, anchorFrame: NSRect?) -> Bool {
        !isMousePressed || anchorFrame?.contains(pointer) != true
    }

    static func isEscape(_ event: NSEvent) -> Bool {
        event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }
}
