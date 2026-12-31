import AppKit
import XCTest
@testable import AgentUsage

/// 앱 전체를 이 Mac의 화면, 로그인, 설정과 떨어뜨려 돌린다. 화면의 단추는 접근성 기능으로 실제로 누른다.
@MainActor
final class AppUnderTest {
    let server = FakeServer()
    let claude = FakeProvider(.claude)
    let antigravity = FakeProvider(.antigravity)
    let bar = FakeMenuBar()
    let windows = OffscreenWindows()
    let notifications = FakeNotifications()
    let loginItem = FakeLoginItem()
    var claudeUsage: ClaudeUsageImport?
    var importProblem: (any Error)?
    /// ClaudeUsage의 「옮기기」가 넘긴 것
    var handoff: ClaudeUsageHandoff?
    private(set) var importedKeys: [String: String] = [:]
    /// 앱을 한 번도 켜 보지 않은 사용자
    var isNew = false
    /// 브라우저로 연 링크
    private(set) var links: [URL] = []
    private(set) var copied: [String] = []
    private(set) var quits = 0

    let folder: URL
    let defaults: UserDefaults
    private let suite = "UserFlow-\(UUID().uuidString)"
    private(set) var app: AppController!
    private var hiding: (any NSObjectProtocol)?

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defaults = UserDefaults(suiteName: suite)!
        // 저절로 열린 팝오버도 개발자의 화면을 가리지 않게 한다.
        hiding = NotificationCenter.default.addObserver(forName: NSPopover.didShowNotification, object: nil, queue: nil)
        { note in
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { (note.object as? NSPopover)?.contentViewController?.view.window?.alphaValue = 0 }
        }
    }

    var core: UsageCore { UsageCore(directory: folder.appendingPathComponent("usage"), host: server) }

    /// 계정 하나를 이 Mac에서 찾은 것으로 만든다.
    func addClaude(_ user: String, used: Double) {
        server.used[user] = used
        claude.logins.append(
            .init(
                login: .init(kind: .folder, reference: user),
                owner: .init(accountId: user, organizationId: "org", email: "\(user)@example.com")))
    }

    func addAntigravity() {
        antigravity.logins = [.init(login: .init(kind: .default, reference: "agy"), owner: .init())]
    }

    /// 공식 CLI 대신 브라우저를 열어 달라고 하고 로그인이 끝나기를 기다리는 명령을 둔다.
    func installCLI(opening link: String = "https://claude.com/cai/oauth/authorize?a=b") throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = """
            #!/bin/sh
            "$BROWSER" "\(link)"
            while [ ! -e "$DONE" ]; do sleep 0.02; done
            read answer < "$DONE"
            rm "$DONE"
            [ "$answer" = yes ]
            """
        let program = folder.appendingPathComponent("claude")
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        server.signInProgram = CoreProgram(
            path: program.path,
            environment: ["PATH": "/usr/bin:/bin", "DONE": folder.appendingPathComponent("done").path])
    }

    /// 브라우저에서 로그인을 마치거나 거절한다.
    func finishLogin(_ isAccepted: Bool = true) throws {
        try Data((isAccepted ? "yes\n" : "no\n").utf8).write(
            to: folder.appendingPathComponent("done"), options: .atomic)
    }

    func launch() async {
        var services = AppServices()
        services.core = core
        services.defaults = defaults
        services.providers = { [claude, antigravity] _ in [claude, antigravity] }
        services.notifications = notifications
        services.loginItem = loginItem
        services.command = CommandInstaller(
            command: folder.appendingPathComponent("agentusage"), directories: [folder.appendingPathComponent("bin")])
        services.claudeUsage = { [weak self] in self?.claudeUsage }
        services.serviceIssues = { [:] }
        services.windows = windows
        services.connectImported = { [weak self] login, key in
            if let problem = self?.importProblem { throw problem }
            self?.importedKeys[login.id] = key
        }
        services.handoff = { [weak self] in self?.handoff }
        services.finishHandoff = { [weak self] in self?.handoff = nil }
        services.openLink = { [weak self] in self?.links.append($0) }
        services.copy = { [weak self] in self?.copied.append($0) }
        services.quit = { [weak self] in self?.quits += 1 }
        services.makeMenuBarItem = { [bar] handlers in
            bar.handlers = handlers
            return bar
        }
        if !isNew { defaults.set(true, forKey: "AgentUsage.welcomed") }
        app = AppController(services: services)
        app.start()
        let logins = claude.logins.count + antigravity.logins.count
        await settle("계정 찾기") { self.app.accounts.entries.count == logins }
        await settle("첫 조회") { self.app.monitor.checking.isEmpty && self.app.monitor.accounts.allSatisfy { self.app.monitor.contents.records[$0.id]?.attemptedAt != nil } }
    }

    func quit() async {
        await app?.stop()
        app?.settings.window.close()
        app = nil
    }

    func relaunch() async {
        await quit()
        await launch()
    }

    func cleanUp() async {
        await quit()
        bar.window.close()
        hiding.map(NotificationCenter.default.removeObserver)
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// 조건이 될 때까지 앱을 돌린다.
    func settle(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, _ isDone: () -> Bool
    ) async {
        for _ in 0..<400 where !isDone() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone(), "\(what), 화면: \(texts())", file: file, line: line)
    }

    /// 마지막 조회가 이만큼 전이었던 것으로 만든다.
    func age(by seconds: Double) async throws {
        let url = folder.appendingPathComponent("usage/ledger.json")
        var ledger = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var records = try XCTUnwrap(ledger["records"] as? [String: [String: Any]])
        for (id, var record) in records {
            if let time = record["attempted_at"] as? Double { record["attempted_at"] = time - seconds }
            if var reading = record["reading"] as? [String: Any], let time = reading["fetched_at"] as? Double {
                reading["fetched_at"] = time - seconds
                record["reading"] = reading
            }
            records[id] = record
        }
        ledger["records"] = records
        try JSONSerialization.data(withJSONObject: ledger).write(to: url, options: .atomic)
        await app.monitor.reload()
    }

    // MARK: - 화면

    var popover: PopoverWindow { app.popover }
    var isSettingsOpen: Bool { app.settings.isOpen }

    /// 사용자가 메뉴바 항목을 누를 때 macOS 27이 보내는 두 이벤트를 차례로 준다.
    func clickItem() async {
        windows.elsewhere?(globalClick(at: NSPoint(x: bar.frame.midX, y: bar.frame.midY)))
        bar.handlers?.onClick()
        await turn()
    }

    func hoverItem(_ isHovering: Bool = true) async {
        bar.handlers?.onHover(isHovering)
        await turn()
    }

    func rightClickItem() async -> NSMenu {
        windows.elsewhere?(globalClick(at: NSPoint(x: bar.frame.midX, y: bar.frame.midY)))
        bar.handlers?.onMenu()
        await turn()
        return bar.handlers?.menu() ?? NSMenu()
    }

    /// 터미널이나 시스템 설정에 다녀와 설정 창을 다시 누른다.
    func returnToSettings() async {
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: app.settings.window)
        await turn()
    }

    func clickOutside() async {
        windows.elsewhere?(globalClick(at: NSPoint(x: bar.frame.midX, y: bar.frame.midY - 300)))
        await turn()
    }

    func pressEscape() async {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        _ = windows.here?(event)
        await turn()
    }

    func turn() async { try? await Task.sleep(for: .milliseconds(120)) }

    private func globalClick(at point: NSPoint) -> NSEvent {
        let height = NSScreen.screens[0].frame.maxY
        return NSEvent(
            cgEvent: CGEvent(
                mouseEventSource: nil, mouseType: .leftMouseDown,
                mouseCursorPosition: CGPoint(x: point.x, y: height - point.y), mouseButton: .left)!)!
    }

    /// 화면에 보이는 글
    func texts() -> [String] {
        ScreenElement.all().flatMap(\.texts)
    }

    func shows(_ text: String) -> Bool { texts().contains { $0.contains(text) } }

    /// 이름이 같은 단추나 스위치를 누른다.
    func press(_ label: String, file: StaticString = #filePath, line: UInt = #line) async {
        guard let element = ScreenElement.all().first(where: { $0.isPressable && $0.names.contains(label) }) else {
            return XCTFail("화면에 '\(label)'이 없음: \(ScreenElement.all().filter(\.isPressable).flatMap(\.names))", file: file, line: line)
        }
        XCTAssertTrue(element.press(), "'\(label)'을 누르지 못함", file: file, line: line)
        await turn()
    }

    /// 설정에서 커서가 있는 칸의 글을 바꾸고 Enter를 누른다.
    func type(_ text: String, file: StaticString = #filePath, line: UInt = #line) async {
        guard let editor = app.settings.window.firstResponder as? NSTextView else {
            return XCTFail("커서가 있는 칸이 없음", file: file, line: line)
        }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        await turn()
        editor.doCommand(by: #selector(NSResponder.insertNewline))
        await turn()
    }
}

/// 이 시험 프로세스의 창에 있는 요소. 자기 프로세스는 손쉬운 사용 권한 없이 읽고 누를 수 있다.
@MainActor
struct ScreenElement {
    let element: AXUIElement

    static func all() -> [ScreenElement] {
        var found: [ScreenElement] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            let item = ScreenElement(element: element)
            guard item.string(kAXRoleAttribute) != kAXMenuBarRole, depth < 24 else { return }
            found.append(item)
            for child in item.value(kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
        }
        walk(AXUIElementCreateApplication(getpid()), 0)
        return found
    }

    var texts: [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap(string).filter { !$0.isEmpty }
    }

    /// 옆에 따로 있는 이름까지 더한 이름. 설정 양식의 스위치가 이렇게 되어 있다.
    var names: [String] {
        guard let title = value(kAXTitleUIElementAttribute) else { return texts }
        // 이 속성의 값은 늘 AXUIElement다.
        return texts + ScreenElement(element: title as! AXUIElement).texts
    }

    var isPressable: Bool {
        [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, "AXLink"].contains(string(kAXRoleAttribute) ?? "")
    }

    func press() -> Bool { AXUIElementPerformAction(element, kAXPressAction as CFString) == .success }

    private func string(_ name: String) -> String? { value(name) as? String }

    private func value(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}

// MARK: - 바깥을 대신하는 것

@MainActor
final class FakeMenuBar: MenuBarPresenting {
    var handlers: MenuBarItem.Handlers?
    private(set) var content = MenuBarItem.Content()
    let frame = NSRect(x: 600, y: 700, width: 90, height: 24)
    let window: NSWindow

    init() {
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.orderBack(nil)
    }

    var anchor: NSView? { window.contentView }
    var screenFrame: NSRect? { frame }
    func show(_ content: MenuBarItem.Content) { self.content = content }

    /// 메뉴바에 값이 나오는 계정
    var accounts: [String] { content.rows.filter(\.isInMenuBar).map(\.account.name) }
}

@MainActor
final class OffscreenWindows: WindowPresenting {
    private(set) var asked: [AlertText] = []
    private(set) var panel: NSPanel?
    var answers: [Bool] = []
    var onAsk: () -> Void = {}
    /// 실제 클릭과 키가 섞이지 않게 시험이 직접 보낸다. 앱이 보고 있을 때만 있다.
    private(set) var elsewhere: ((NSEvent) -> Void)?
    private(set) var here: ((NSEvent) -> NSEvent?)?

    func activate() {}

    private(set) var saved: [String] = []
    func save(_ text: String, as name: String) { saved.append(text) }

    func watchEvents(
        elsewhere: @escaping (NSEvent) -> Void, here: @escaping (NSEvent) -> NSEvent?
    ) -> () -> Void {
        (self.elsewhere, self.here) = (elsewhere, here)
        return { [weak self] in
            self?.elsewhere = nil
            self?.here = nil
        }
    }

    func show(_ window: NSWindow) {
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -6_000, y: -6_000))
        window.orderBack(nil)
    }

    func show(_ panel: NSPanel, below item: NSRect) {
        self.panel = panel
        show(panel)
    }

    func ask(_ alert: AlertText) -> Bool {
        asked.append(alert)
        onAsk()
        return answers.isEmpty ? false : answers.removeFirst()
    }

}

final class FakeNotifications: NotificationDelivering {
    private(set) var delivered: [String] = []
    private(set) var permissionRequests = 0
    private(set) var openedSettings = 0
    var isDenied = false

    func requestPermission() async { permissionRequests += 1 }
    func isPermissionDenied() async -> Bool { isDenied }
    func openSystemSettings() { openedSettings += 1 }
    func deliver(title: String, body: String) { delivered.append("\(title): \(body)") }
}

@MainActor
final class FakeLoginItem: LoginItemManaging {
    var status = LoginItemStatus.notRegistered
    /// 시스템 설정에서 끈 적이 있으면 승인을 기다린다.
    var needsApproval = false
    var refusesToTurnOff = false
    func register() throws { status = needsApproval ? .requiresApproval : .enabled }
    func unregister() throws {
        if refusesToTurnOff { throw CocoaError(.fileWriteNoPermission) }
        status = .notRegistered
    }
    func openSystemSettings() {}
}

/// Claude 서버와 AGY CLI를 대신한다. 로그인의 주소가 곧 계정이다.
nonisolated final class FakeServer: UsageCoreHosting, @unchecked Sendable {
    private let lock = NSLock()
    private var state = State()

    private struct State {
        var used: [String: Double] = [:]
        var isDown = false
        var isSignedOutOfAntigravity = false
        var delay: TimeInterval = 0
        var requests: [String] = []
        var antigravityRuns = 0
        var signInProgram: CoreProgram?
    }

    var signInProgram: CoreProgram? {
        get { lock.withLock { state.signInProgram } }
        set { lock.withLock { state.signInProgram = newValue } }
    }

    var used: [String: Double] {
        get { lock.withLock { state.used } }
        set { lock.withLock { state.used = newValue } }
    }
    var isDown: Bool {
        get { lock.withLock { state.isDown } }
        set { lock.withLock { state.isDown = newValue } }
    }
    var isSignedOutOfAntigravity: Bool {
        get { lock.withLock { state.isSignedOutOfAntigravity } }
        set { lock.withLock { state.isSignedOutOfAntigravity = newValue } }
    }
    var delay: TimeInterval {
        get { lock.withLock { state.delay } }
        set { lock.withLock { state.delay = newValue } }
    }
    /// 사용량을 물은 계정
    var requests: [String] { lock.withLock { state.requests } }
    var antigravityRuns: Int { lock.withLock { state.antigravityRuns } }

    func accounts() async -> [CoreAccount] { [] }

    func http(_ request: CoreHTTPRequest) async -> CoreHTTPResponse? {
        guard let token = request.headers.first(where: { $0[0] == "Authorization" })?[1].dropFirst("Bearer ".count) else {
            return nil
        }
        let user = String(token), isProfile = request.url.path.hasSuffix("profile")
        let (used, isDown, delay) = lock.withLock {
            if !isProfile { state.requests.append(user) }
            return (state.used[user], state.isDown, state.delay)
        }
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        guard !isDown, let used else { return nil }
        let reset = Date.now.timeIntervalSince1970.rounded() + 9_000
        return CoreHTTPResponse(
            status: 200,
            body: isProfile
                ? #"{"account":{"uuid":"\#(user)","email":"\#(user)@example.com"},"organization":{"uuid":"org","organization_type":"claude_max"}}"#
                : #"{"five_hour":{"utilization":\#(used),"resets_at":\#(reset)},"seven_day":{"utilization":50,"resets_at":\#(reset + 90_000)}}"#)
    }

    func claudeToken(_ login: CoreLogin, mayPrompt: Bool) async throws(CoreProblem) -> CoreAccessToken {
        CoreAccessToken(value: login.reference, isExpired: false, revision: "1")
    }

    func refreshClaudeLogin(_ login: CoreLogin) async throws(CoreProblem) { throw .unavailable }
    func claudeSession(_ login: CoreLogin) async throws(CoreProblem) -> String { throw .unavailable }
    func claudeVersion() async -> String? { nil }
    func codexCommand() async throws(CoreProblem) -> CoreProgram { throw .unavailable }
    func signInProgram(_ service: UsageService) async throws(CoreProblem) -> CoreProgram {
        guard let signInProgram else { throw .unavailable }
        return signInProgram
    }
    func openApp() async {}
    func antigravityInstallation() async throws(CoreProblem) -> String { "agy-1" }
    func stopCommands() async {}

    func runAntigravity(_ arguments: [String], timeout: TimeInterval, stopsAt: String?) async throws(CoreProblem) -> String {
        if arguments.first == "--version" { return "1.2.12" }
        let (isDown, isSignedOut) = lock.withLock {
            state.antigravityRuns += 1
            return (state.isDown, state.isSignedOutOfAntigravity)
        }
        guard !isSignedOut else { throw .loginExpired }
        guard !isDown else { throw .unavailable }
        return #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"id":"w","window":"weekly","remaining_fraction":0.7}]}]}}}"#
    }
}
