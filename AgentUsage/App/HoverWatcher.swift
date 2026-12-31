import AppKit

/// 마우스가 메뉴바 항목에 잠깐 머물렀는지 본다. 지나가기만 하면 알리지 않고, 벗어나면 바로 알린다.
@MainActor
final class HoverWatcher: NSResponder {
    private static let delay: TimeInterval = 0.35

    private let onChange: (_ isHovering: Bool) -> Void
    private let itemFrame: () -> NSRect?
    private let onEvent: (NSEvent) -> Void
    private var waiting: Timer?
    private var leaving: Timer?

    /// `onEvent`에는 항목 위에서 생긴 마우스 이벤트를 넘긴다. 항목의 자리를 구하는 데 쓴다.
    init(itemFrame: @escaping () -> NSRect?, onEvent: @escaping (NSEvent) -> Void, onChange: @escaping (Bool) -> Void) {
        self.itemFrame = itemFrame
        self.onEvent = onEvent
        self.onChange = onChange
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("코드로만 만든다") }

    func attach(to button: NSStatusBarButton) {
        button.addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        onEvent(event)
        guard leaving == nil else { return }
        waiting?.invalidate()
        waiting = timer(Self.delay, repeats: false) { $0.show() }
    }

    override func mouseMoved(with event: NSEvent) { onEvent(event) }

    override func mouseExited(with event: NSEvent) { stop() }

    /// 누르면 팝오버나 메뉴가 뜬다. 다시 들어올 때까지 띄우지 않는다.
    func stop() {
        waiting?.invalidate()
        waiting = nil
        guard leaving != nil else { return }
        leaving?.invalidate()
        leaving = nil
        onChange(false)
    }

    private func show() {
        waiting = nil
        onChange(true)
        // 항목을 다른 프로세스가 그려 벗어났다는 이벤트가 오지 않을 때가 있다.
        leaving = timer(0.1, repeats: true) { watcher in
            if watcher.itemFrame()?.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) != true { watcher.stop() }
        }
    }

    private func timer(_ interval: TimeInterval, repeats: Bool, _ work: @escaping @MainActor (HoverWatcher) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { [weak self] _ in
            MainActor.assumeIsolated { self.map(work) }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
