import AppKit
import SwiftUI

/// 메뉴바 항목 아래에 잠깐 뜨는 요약. 클릭과 키 입력을 받지 않아 쓰던 앱을 방해하지 않는다.
///
/// 창의 크기는 앱이 정한다. SwiftUI에 맡기면(`sizingOptions`) 내용이 바뀔 때 SwiftUI와 AppKit이 창 크기를
/// 끝없이 고쳐 앱이 죽는다(macOS 27.3에서 확인).
@MainActor
final class HoverPanel {
    private let panel: NSPanel
    private let content: NSViewController
    private let measure: () -> NSSize
    private let windows: any WindowPresenting
    private var item: NSRect?

    var isOpen: Bool { panel.isVisible }

    init(rootView: some View, windows: any WindowPresenting) {
        self.windows = windows
        let resized = Resized()
        let content = NSHostingController(
            rootView: rootView
                .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: AppDesign.Radius.card))
                .overlay { RoundedRectangle(cornerRadius: AppDesign.Radius.card).strokeBorder(.primary.opacity(0.12)) }
                .onGeometryChange(for: CGSize.self, of: \.size) { _ in resized.action?() })
        content.sizingOptions = []
        self.content = content
        measure = { content.sizeThatFits(in: NSSize(width: 1_000, height: 1_000)) }
        panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.contentView = content.view
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // 배치하는 중에 창을 고치지 않게 하던 일이 끝난 뒤에 맞춘다.
        resized.action = { [weak self] in RunLoop.main.perform { MainActor.assumeIsolated { self?.fit() } } }
    }

    func show(below item: NSRect) {
        self.item = item
        place(below: item)
    }

    func close() { panel.orderOut(nil) }

    /// 떠 있는 동안 내용이 달라지면 창도 따라간다.
    private func fit() {
        if isOpen, let item { place(below: item) }
    }

    private func place(below item: NSRect) {
        let size = measure()
        panel.setContentSize(NSSize(width: size.width.rounded(.up), height: size.height.rounded(.up)))
        windows.show(panel, below: item)
    }

    /// 항목의 왼쪽에 맞추고 화면 밖으로 나가지 않게 당긴다.
    static func origin(of size: NSSize, below item: NSRect, on screen: NSRect) -> NSPoint {
        let left = min(item.minX, screen.maxX - size.width - 4)
        return NSPoint(x: max(screen.minX + 4, left), y: item.minY - size.height - 4)
    }

    /// 내용의 크기가 달라진 것을 화면에서 창으로 전한다.
    private final class Resized {
        var action: (() -> Void)?
    }
}

struct HoverRoot: View {
    let app: AppController

    var body: some View {
        HoverSummary(
            rows: app.rows, preferences: app.preferences.current, issues: app.status.issues)
    }
}
