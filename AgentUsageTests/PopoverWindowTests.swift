import AppKit
import SwiftUI
import XCTest
@testable import AgentUsage

@MainActor
final class PopoverWindowTests: XCTestCase {
    private let itemFrame = NSRect(x: 100, y: 200, width: 80, height: 24)

    private func globalClick(at point: NSPoint) throws -> NSEvent {
        let primary = try XCTUnwrap(NSScreen.screens.first)
        let event = CGEvent(
            mouseEventSource: nil, mouseType: .leftMouseDown,
            mouseCursorPosition: CGPoint(x: point.x, y: primary.frame.maxY - point.y), mouseButton: .left)
        return try XCTUnwrap(NSEvent(cgEvent: XCTUnwrap(event)))
    }

    private func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    /// macOS 27은 메뉴바 항목을 다른 프로세스가 그린다. 항목을 누른 것을 바깥 클릭으로 보면 닫힌 뒤 같은 클릭으로 다시 열린다.
    func testPressingTheMenuBarItemIsNotAnOutsideClick() throws {
        func closes(_ point: NSPoint, frame: NSRect?) throws -> Bool {
            PopoverDismissal.closes(
                try globalClick(at: point), isGlobal: true, anchor: nil, anchorFrame: frame, popover: nil)
        }
        XCTAssertFalse(try closes(NSPoint(x: 140, y: 212), frame: itemFrame))
        XCTAssertTrue(try closes(NSPoint(x: 184, y: 212), frame: itemFrame))
        XCTAssertTrue(try closes(NSPoint(x: 140, y: 212), frame: nil))
    }

    func testClicksInsideTheAppCloseOnlyOutsideThePopoverAndTheItem() throws {
        let (popover, bar, other) = (window(), window(), window())
        let item = NSView(frame: NSRect(x: 50, y: 0, width: 80, height: 24))
        bar.contentView?.addSubview(item)
        func closes(_ window: NSWindow, _ point: NSPoint) throws -> Bool {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return PopoverDismissal.closes(event, isGlobal: false, anchor: item, anchorFrame: nil, popover: popover)
        }
        XCTAssertFalse(try closes(popover, NSPoint(x: 5, y: 5)))
        XCTAssertFalse(try closes(bar, NSPoint(x: 60, y: 10)))
        XCTAssertTrue(try closes(bar, NSPoint(x: 10, y: 10)))
        XCTAssertTrue(try closes(other, NSPoint(x: 5, y: 5)))
    }

    func testLeavingTheAppClosesUnlessTheItemIsBeingPressed() {
        func closes(isPressed: Bool, at point: NSPoint, frame: NSRect? = nil) -> Bool {
            PopoverDismissal.closesOnDeactivation(isMousePressed: isPressed, pointer: point, anchorFrame: frame ?? itemFrame)
        }
        XCTAssertTrue(closes(isPressed: false, at: NSPoint(x: 140, y: 212)))
        XCTAssertFalse(closes(isPressed: true, at: NSPoint(x: 140, y: 212)))
        XCTAssertTrue(closes(isPressed: true, at: NSPoint(x: 10, y: 10)))
    }

    func testOnlyAPlainEscapeCloses() throws {
        func isEscape(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
            PopoverDismissal.isEscape(
                try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)))
        }
        XCTAssertTrue(try isEscape(53))
        XCTAssertTrue(try isEscape(53, .capsLock))
        XCTAssertFalse(try isEscape(53, .command))
        XCTAssertFalse(try isEscape(36))
    }

    /// 여닫을 때마다 너비가 늘어나던 적이 있다.
    func testReopeningKeepsTheSize() async throws {
        let bar = window()
        bar.setFrameOrigin(NSPoint(x: -4_000, y: -4_000))
        bar.orderBack(nil)
        let popover = PopoverWindow.make(Text("내용").frame(width: 300, height: 120))
        let anchor = try XCTUnwrap(bar.contentView)
        var sizes: Set<String> = []
        for _ in 0..<4 {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            try await Task.sleep(for: .milliseconds(60))
            sizes.insert(NSStringFromSize(popover.contentSize))
            popover.close()
            try await Task.sleep(for: .milliseconds(60))
        }
        bar.close()
        XCTAssertEqual(sizes.count, 1, "\(sizes)")
    }
}
