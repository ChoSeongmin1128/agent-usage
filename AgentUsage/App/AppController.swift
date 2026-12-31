import AppKit
import SwiftUI

/// 앱의 상태와 창을 만들고 잇는다.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    let services: AppServices
    let monitor: UsageMonitor
    let preferences: AppPreferenceStore
    let updater = AppUpdater()
    let status: ServiceStatusMonitor
    let accounts: AccountManager
    let actions: AccountActions
    let loginItem: LaunchAtLoginController
    private let alerts: UsageAlerts
    private let popoverState: PopoverState
    private let settingsState = SettingsState()

    private(set) var menuBarItem: (any MenuBarPresenting)?
    private(set) lazy var requests = AppRequests(app: self)
    private(set) lazy var popover = PopoverWindow(
        rootView: PopoverRoot(app: self, state: popoverState), windows: services.windows)
    private(set) lazy var hover = HoverPanel(rootView: HoverRoot(app: self), windows: services.windows)
    private(set) lazy var settings = SettingsWindow(
        rootView: SettingsRoot(app: self, state: settingsState), windows: services.windows)
    private var observation: Task<Void, Never>?
    private var handoffs: (any NSObjectProtocol)?
    private var isRunning = false

    override convenience init() {
        #if DEBUG
        self.init(services: ScreenCaptures.purpose != nil ? ScreenSamples.services() : AppServices())
        #else
        self.init(services: AppServices())
        #endif
    }

    init(services: AppServices) {
        self.services = services
        monitor = UsageMonitor(core: services.core)
        preferences = AppPreferenceStore(defaults: services.defaults)
        status = ServiceStatusMonitor(fetch: services.serviceIssues)
        let accountPreferences = AccountPreferenceStore(defaults: services.defaults)
        accounts = AccountManager(
            monitor: monitor, core: services.core, preferences: accountPreferences,
            providers: services.providers(accountPreferences))
        actions = AccountActions(accounts: accounts, monitor: monitor, preferences: preferences, services: services)
        loginItem = LaunchAtLoginController(service: services.loginItem)
        alerts = UsageAlerts(deliverer: services.notifications, defaults: services.defaults)
        popoverState = PopoverState(defaults: services.defaults)
        super.init()
    }

    /// 화면에 그릴 계정
    var rows: [AccountRow] { monitor.rows(preferences.current) }

    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    /// 계정 표와 `agentusage accounts`가 보이는 것. 숨긴 계정도 들어 있다.
    var accountSettings: [AccountSetting] {
        let entries = accounts.entries
        // 숨긴 계정은 조회하지 않지만 지난 값은 보인다.
        let hidden = monitor.rows(of: entries.filter { !$0.isShown }.map(\.account), preferences.current)
        let rows = Dictionary((rows + hidden).map { ($0.id, $0) }) { shown, _ in shown }
        return entries.map { entry in
            let isSwitching = accounts.switching == entry.id
            let canSwitch = accounts.canSwitch(to: entry)
            return AccountSetting(
                row: rows[entry.id] ?? AccountRow(account: entry.account), isShown: entry.isShown,
                terminal: isSwitching
                    ? .switching : entry.account.isDefaultLogin ? .current : canSwitch ? .available : nil,
                alias: accounts.alias(of: entry),
                canRemove: accounts.provider(of: entry).removal(of: entry.account) != nil,
                isNew: actions.logins.added.contains(entry.id))
        }
    }

    // MARK: - 시작과 끝

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !AppRuntimeEnvironment.isRunningUnitTests, AppLaunchGate.ownsLease else { return }
        Task { if await !ApplicationsInstaller.moveIfNeeded(services.windows) { start() } }
    }

    func start() {
        isRunning = true
        let system = ProcessInfo.processInfo.operatingSystemVersion
        services.core.log(
            String(localized: "앱"),
            String(localized: "켬 \(Self.version), macOS \(system.majorVersion).\(system.minorVersion)"))
        // 도움말이 뜨는 데 걸리는 시간. macOS 기본값(약 1.5초)은 작은 숫자를 확인하기에 길다.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 500])
        menuBarItem = services.makeMenuBarItem(
            MenuBarItem.Handlers(
                onClick: { [weak self] in self?.togglePopover() },
                onMenu: { [weak self] in self?.closePopoverUnlessPinned() },
                onHover: { [weak self] in self?.hoverChanged($0) },
                menu: { [weak self] in self?.menu() ?? NSMenu() }))
        connect()
        monitor.start()
        status.start()
        updater.start()
        observation = Task { [weak self] in
            let contents = Observations { [weak self] in
                self.map {
                    MenuBarItem.Content(rows: $0.rows, preferences: $0.preferences.current)
                }
            }
            for await content in contents {
                guard let content else { return }
                self?.menuBarItem?.show(content)
            }
        }
        Task {
            await actions.settleInterruptedSwitch()
            await monitor.reload()
            await accounts.start()
            requests.start()
            #if DEBUG
            if ScreenCaptures.purpose != nil { return await ScreenCaptures(app: self).run() }
            #endif
            #if !DEBUG
            // 개발 빌드가 설치한 앱의 명령을 가로채지 않게 한다. 옮길 앱의 자리에도 걸지 않는다.
            if ApplicationsInstaller.isInstalled() { _ = services.command.install() }
            #endif
            watchHandoffs()
            let isHandedOver = await takeHandoff()
            if !isHandedOver { await actions.offerImport() }
            let isMoved = isHandedOver || CommandLine.arguments.contains(ApplicationsInstaller.movedFlag)
            if popoverState.isWelcoming || accounts.entries.isEmpty || isMoved { await openPopoverAtStart() }
        }
        askForAlertPermission()
    }

    private func takeHandoff() async -> Bool {
        await actions.takeHandoff { loginItem.request(true) }
    }

    /// 이 앱이 이미 켜져 있을 때 ClaudeUsage에서 「옮기기」를 누른 것
    private func watchHandoffs() {
        handoffs = DistributedNotificationCenter.default().addObserver(
            forName: ClaudeUsageHandoff.requested, object: nil, queue: .main
        ) { [weak self] _ in
            Task { if let self, await self.takeHandoff() { await self.openPopoverAtStart() } }
        }
    }

    /// 메뉴바 앱은 켜도 창이 없어 어디에 있는지 알기 어렵다. 메뉴바에 자리가 없으면 설정을 연다.
    private func openPopoverAtStart() async {
        for _ in 0..<30 where menuBarItem?.screenFrame == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard isRunning, !popover.isOpen, !settings.isOpen else { return }
        if menuBarItem?.screenFrame != nil { return togglePopover() }
        popoverState.finishWelcome()
        showSettings()
    }

    /// 메뉴바를 저절로 숨기는 화면에서는 항목의 자리를 알 수 없어 가득 찼다고 보지 않는다.
    var isMenuBarFull: Bool {
        guard let item = menuBarItem, let screen = NSScreen.screens.first else { return false }
        return screen.visibleFrame.maxY < screen.frame.maxY && item.screenFrame == nil
    }

    /// 알림을 하나라도 켰을 때만 권한을 묻는다. 이미 답했으면 macOS가 다시 묻지 않는다.
    /// 처음 켰을 때는 앱을 본 뒤에 묻는다.
    private func askForAlertPermission() {
        Task { [weak self] in
            let changes = Observations { [weak self] in
                self.map { $0.preferences.current.wantsAlerts && !$0.popoverState.isWelcoming } ?? false
            }
            for await isWanted in changes where isWanted {
                await self?.alerts.requestPermission()
                return
            }
        }
    }

    private func connect() {
        monitor.beforeCheck = { [weak self] in await self?.accounts.find() }
        monitor.onOwnerChange = { [weak self] in Task { await self?.accounts.find() } }
        monitor.onReading = { [weak self] account, reading in
            guard let self else { return }
            alerts.read(reading, of: account, preferences: preferences.current)
        }
        accounts.onRevertedSwitch = { [weak self] message in
            self?.alerts.notify(title: String(localized: "터미널 로그인이 바뀌었습니다"), body: message)
        }
        updater.mayRestart = { [weak self] in
            self.map { !$0.popover.isOpen && !$0.settings.isOpen && !$0.actions.isLoggingIn } ?? false
        }
        updater.onBusy = { [weak self] in
            self?.actions.tell(
                String(localized: "새 버전을 이미 확인하는 중입니다"), String(localized: "받기를 마치면 앱을 쓰지 않을 때 새 버전으로 바뀝니다."))
        }
        actions.onLoginStarted = { [weak self] in self?.showSettings(.accounts) }
        actions.onLoginClosed = { [weak self] in self?.updater.installIfIdle() }
        popover.anchorFrame = { [weak self] in self?.menuBarItem?.screenFrame }
        settings.onClose = { [weak self] in
            self?.actions.logins.forgetAdded()
            self?.updater.installIfIdle()
        }
        popover.onChange = { [weak self] isOpen in self?.popoverChanged(isOpen: isOpen) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard isRunning else { return .terminateNow }
        Task {
            let isIdle = await stop()
            await finishReset(isIdle: isIdle)
            AppSingleInstanceGuard.shared.release()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// 기다리는 동안 한 번 더 종료하면 macOS가 묻지 않고 바로 끝낸다. 지우기로 했으면 여기서라도 지운다.
    func applicationWillTerminate(_ notification: Notification) {
        guard AppDataResetRequest.pending != nil else { return }
        AppDataResetRequest.pending = nil
        _ = AppDataReset.production.perform()
    }

    /// 새 일을 받지 않고, 진행 중인 조회가 기록을 마치기를 기다린다. 시간 안에 끝나면 참이다.
    @discardableResult
    func stop() async -> Bool {
        isRunning = false
        requests.stop()
        handoffs.map(DistributedNotificationCenter.default().removeObserver)
        observation?.cancel()
        popover.close()
        hover.close()
        monitor.stop()
        status.stop()
        await actions.logins.stop()
        await accounts.stop()
        let isIdle = await monitor.waitUntilIdle(for: .seconds(5))
        Logger.flush()
        services.core.log(
            String(localized: "앱"), isIdle ? String(localized: "끝냄") : String(localized: "끝냄, 끝나지 않은 조회가 있음"))
        return isIdle
    }

    /// 기록을 쓰는 조회가 끝난 뒤에 지운다. 남은 조회가 지운 자리에 다시 쓰지 않게 한다.
    private func finishReset(isIdle: Bool) async {
        guard let request = AppDataResetRequest.pending else { return }
        AppDataResetRequest.pending = nil
        let problem =
            isIdle ? AppDataReset.production.perform().failureMessage : String(localized: "진행 중인 조회가 끝나지 않아 지우지 않았습니다.")
        guard let problem else { return }
        if let command = request.command { await services.core.answer(command, .failed(problem)) }
        _ = services.windows.ask(
            AlertText(
                title: String(localized: "모두 지우지 못했습니다"),
                message: problem + String(localized: "\n\n앱을 다시 열고 설정에서 다시 시도할 수 있습니다."),
                canCancel: false))
    }

    /// 메뉴바에 자리가 없어 항목이 가려져도 앱을 다시 열면 설정에 들어갈 수 있다.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if isRunning { showSettings() }
        return false
    }

    // MARK: - 창

    func togglePopover() {
        guard let anchor = menuBarItem?.anchor else { return }
        hover.close()
        popover.isPinned = popoverState.isPinned
        popover.toggle(from: anchor)
    }

    /// 팝오버에 같은 내용이 있으므로 열려 있으면 띄우지 않는다.
    private func hoverChanged(_ isHovering: Bool) {
        guard isHovering, !popover.isOpen, !monitor.accounts.isEmpty, let item = menuBarItem?.screenFrame else {
            return hover.close()
        }
        hover.show(below: item)
    }

    func setPinned(_ isPinned: Bool) {
        popoverState.isPinned = isPinned
        popover.isPinned = isPinned
    }

    func showSettings(_ tab: SettingsTab? = nil) {
        if let tab { settingsState.tab = tab }
        closePopoverUnlessPinned()
        settings.show()
        Task { await accounts.find() }
    }

    func closeKeyWindow() {
        if popover.isOpen, NSApp.keyWindow === popover.window { return popover.close("⌘W") }
        NSApp.keyWindow?.performClose(nil)
    }

    private func closePopoverUnlessPinned() {
        if !popoverState.isPinned { popover.close() }
    }

    func applicationDidResignActive(_ notification: Notification) {
        if isRunning { popover.appResignedActive() }
    }

    private func popoverChanged(isOpen: Bool) {
        monitor.popoverChanged(isOpen: isOpen)
        if isOpen {
            loginItem.refresh()
            Task {
                await accounts.find()
                await monitor.refresh(access: .open)
            }
        } else {
            popoverState.finishWelcome()
            updater.installIfIdle()
        }
    }

    // MARK: - 오른쪽 단추 메뉴

    private func menu() -> NSMenu {
        let menu = NSMenu()
        for service in UsageService.allCases {
            // 먼저 연결해야 하는 계정은 골라도 메뉴바에 보일 값이 없다.
            let candidates = rows.filter { $0.account.service == service && !$0.needsConnecting }
            guard candidates.count > 1 else { continue }
            menu.addItem(.sectionHeader(title: service.displayName))
            for row in candidates {
                let item = menu.add(row.account.name) { [weak self] in self?.monitor.selectForMenuBar(row.account) }
                item.state = row.isInMenuBar ? .on : .off
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.add(String(localized: "새로고침")) { [weak self] in Task { await self?.monitor.refresh() } }
        menu.add(String(localized: "설정…")) { [weak self] in self?.showSettings() }
        if let version = updater.readyVersion {
            menu.add(String(localized: "\(version)로 업데이트")) { [weak self] in self?.updater.installNow() }
        }
        menu.addItem(.separator())
        menu.add(String(localized: "AgentUsage 종료")) { [weak self] in self?.services.quit() }
        return menu
    }
}

extension NSMenu {
    @discardableResult
    fileprivate func add(_ title: String, _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let target = MenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
        item.target = target
        // 메뉴 항목은 target을 붙들지 않는다.
        item.representedObject = target
        addItem(item)
        return item
    }
}

private final class MenuAction: NSObject {
    private let action: @MainActor () -> Void

    init(_ action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    @objc func run() { action() }
}
