import AppKit
import Observation

/// 계정마다 언제 물을지 정하고 앱과 명령줄이 함께 쓰는 기록을 화면에 옮긴다.
@MainActor
@Observable
final class UsageMonitor {
    /// 메뉴바, 팝오버, 명령줄에 보일 계정. 목록의 주인은 `AccountManager`다.
    private(set) var accounts: [CoreAccount] = []
    private(set) var contents = CoreContents()
    /// 묻고 있는 계정과 그 요청. 겹쳐 물었으면 여럿이고, 먼저 물은 것이 나중에 끝날 수도 있다.
    private var running: [String: [UsageCore.Access]] = [:]
    private(set) var nextChecks: [String: CoreNextCheck] = [:]
    /// 화면이 기준으로 삼는 지금. 분마다 바뀐다.
    private(set) var now = Date()

    /// 새 값이 들어왔을 때. 명령줄이 읽은 값도 온다. 알림이 쓴다.
    @ObservationIgnored var onReading: ((CoreAccount, CoreReading) -> Void)?
    /// 로그인의 주인이 바뀌었을 때
    @ObservationIgnored var onOwnerChange: (() -> Void)?
    /// 자동 조회 직전. 그사이 바뀐 로그인을 찾는다.
    @ObservationIgnored var beforeCheck: (() async -> Void)?

    @ObservationIgnored private var drawn: (screen: CoreScreen, rows: [AccountRow])?
    @ObservationIgnored private let core: UsageCore
    @ObservationIgnored private let activity = SessionActivityMonitor()
    @ObservationIgnored private var recordWatcher: FolderWatcher?
    @ObservationIgnored private var checkTimer: Timer?
    @ObservationIgnored private var clockTimer: Timer?
    @ObservationIgnored private var scheduling: Task<Void, Never>?
    @ObservationIgnored private var isPopoverOpen = false
    @ObservationIgnored private var lastPopoverOpenedAt: Date?
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    /// 이 앱이 마지막으로 물은 시각. 기록에 적지 못해도 쉬지 않고 다시 묻지 않게 한다.
    @ObservationIgnored private var askedAt: [String: Date] = [:]
    @ObservationIgnored private var announcedAt: [String: Date] = [:]
    @ObservationIgnored private var paused: Set<String> = []

    init(core: UsageCore = .shared) {
        self.core = core
    }

    var checking: Set<String> { Set(running.keys) }

    /// 화면에 그릴 계정. 바뀐 것이 없으면 앞서 계산한 것을 돌려준다.
    func rows(_ preferences: AppPreferences) -> [AccountRow] {
        let screen = CoreScreen(
            situation: .init(
                accounts: accounts, records: contents.records, menuBar: contents.menuBar, nextChecks: nextChecks,
                checking: checking),
            style: .init(preferences), now: now)
        if let drawn, drawn.screen == screen { return drawn.rows }
        let rows = UsageRules.rows(screen)
        drawn = (screen, rows)
        return rows
    }

    /// 조회하지 않는 계정의 지난 값
    func rows(of accounts: [CoreAccount], _ preferences: AppPreferences) -> [AccountRow] {
        guard !accounts.isEmpty else { return [] }
        let rows = UsageRules.rows(
            CoreScreen(
                situation: .init(accounts: accounts, records: contents.records), style: .init(preferences), now: now))
        return rows.map { row in
            var row = row
            row.isInMenuBar = false
            return row
        }
    }

    // MARK: - 시작과 끝

    func start() {
        activity.onActivity = { [weak self] in self?.reschedule() }
        activity.start()
        recordWatcher = FolderWatcher(directory: core.directoryURL) { [weak self] in
            Task { await self?.reload() }
        }
        let clock = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        clock.tolerance = 5
        RunLoop.main.add(clock, forMode: .common)
        clockTimer = clock
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// 타이머는 맥이 잠든 시간을 세지 않는다. 자는 동안 밀린 조회가 있으면 바로 다시 정한다.
    private func tick() {
        now = Date()
        if nextChecks.values.contains(where: { $0.at <= now }) { reschedule() }
    }

    func stop() {
        isStopped = true
        activity.stop()
        recordWatcher = nil
        checkTimer?.invalidate()
        clockTimer?.invalidate()
        wakeObserver.map(NSWorkspace.shared.notificationCenter.removeObserver)
        wakeObserver = nil
    }

    /// 끝내기 전에 진행 중인 조회가 기록을 마치기를 기다린다. 시간 안에 끝나면 참이다.
    func waitUntilIdle(for limit: Duration) async -> Bool {
        await core.stopCommands()
        let deadline = ContinuousClock.now + limit
        while !running.isEmpty, .now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        return running.isEmpty
    }

    func show(_ accounts: [CoreAccount]) {
        guard accounts != self.accounts else { return }
        self.accounts = accounts
        announceReadings()
        reschedule()
    }

    func popoverChanged(isOpen: Bool) {
        isPopoverOpen = isOpen
        if isOpen {
            now = Date()
            lastPopoverOpenedAt = now
        }
        reschedule()
    }

    // MARK: - 조회

    /// 사용자가 시킨 새로고침. 방금 읽은 계정은 묻지 않고 그 값을 그대로 둔다.
    func refresh(_ accounts: [CoreAccount]? = nil, access: UsageCore.Access = .refresh) async {
        await check(accounts ?? self.accounts, access)
    }

    func selectForMenuBar(_ account: CoreAccount) { selectForMenuBar(account.id, account.service) }

    func selectForMenuBar(_ id: String, _ service: UsageService) {
        contents.menuBar[service.rawValue] = id
        Task {
            _ = await core.selectMenuBarAccount(id, service)
            await reload()
        }
    }

    /// 사용자가 지운 계정. 조회가 끝난 뒤에 부른다.
    func forget(_ id: String) async {
        askedAt[id] = nil
        announcedAt[id] = nil
        _ = await core.forget(id)
        await reload()
    }

    /// 로그인의 자리를 바꾸는 동안 이 계정을 묻지 않는다.
    func pause(_ accounts: Set<String>) {
        paused = accounts
        reschedule()
    }

    private func check(_ accounts: [CoreAccount], _ access: UsageCore.Access) async {
        guard !isStopped else { return }
        // 묻고 있는 조회가 할 수 없는 일이면 겹쳐 묻는다. 차례와 한꺼번에 묻는 수는 Rust가 지킨다.
        let asked = accounts.filter { account in
            !paused.contains(account.id) && running[account.id]?.max().map { $0 < access } ?? true
        }
        guard !asked.isEmpty else { return }
        for account in asked {
            running[account.id, default: []].append(access)
            askedAt[account.id] = Date()
        }
        await withTaskGroup(of: (CoreAccount, CoreAnswer?).self) { group in
            for account in asked { group.addTask { [core] in (account, await core.ask(account, access)) } }
            for await (account, answer) in group { accept(answer, for: account, access) }
        }
        await reload()
    }

    private func accept(_ answer: CoreAnswer?, for account: CoreAccount, _ access: UsageCore.Access) {
        if let index = running[account.id]?.firstIndex(of: access) { running[account.id]?.remove(at: index) }
        if running[account.id]?.isEmpty == true { running[account.id] = nil }
        now = Date()
        guard let answer, !isStopped else { return }
        contents.records[answer.account.id] = answer.record
        announceReadings()
        if answer.outcome.problem == .accountChanged { onOwnerChange?() }
    }

    /// 명령줄이 바꾼 기록도 여기로 들어온다.
    func reload() async {
        let latest = await core.contents()
        guard !isStopped else { return }
        if latest != contents { contents = latest }
        announceReadings()
        reschedule()
    }

    private func announceReadings() {
        for account in accounts {
            guard let reading = contents.records[account.id]?.reading,
                reading.fetchedAt > announcedAt[account.id] ?? .distantPast
            else { continue }
            announcedAt[account.id] = reading.fetchedAt
            onReading?(account, reading)
        }
    }

    // MARK: - 일정

    /// 언제 물을지는 Rust가 정한다. 앱은 사용자가 쓰는 모습을 알려 주고 그 시각에 맞춰 깨어난다.
    private func reschedule() {
        guard !isStopped else { return }
        activity.watchNewDirectories()
        let attention = CoreAttention(
            isPopoverOpen: isPopoverOpen, popoverOpenedAt: lastPopoverOpenedAt,
            activeAt: Dictionary(uniqueKeysWithValues: activity.lastActivityAt.map { ($0.key.rawValue, $0.value) }),
            askedAt: askedAt, busy: paused.union(running.keys))
        scheduling?.cancel()
        scheduling = Task { [accounts] in
            let plan = await core.nextChecks(accounts, attention)
            // 묻는 사이에 다시 정하기 시작했으면 그쪽을 따른다.
            guard !isStopped, !Task.isCancelled else { return }
            if plan.checks != nextChecks { nextChecks = plan.checks }
            wake(at: plan.wakeAt)
        }
    }

    private func wake(at time: Date?) {
        checkTimer?.invalidate()
        checkTimer = nil
        guard let time else { return }
        let timer = Timer(fire: time, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDue() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        checkTimer = timer
    }

    private func isIdle(_ account: CoreAccount) -> Bool { running[account.id] == nil && !paused.contains(account.id) }

    private func checkDue() {
        Task {
            await beforeCheck?()
            let limit = Date().addingTimeInterval(1)
            let ready = accounts.filter { isIdle($0) && nextChecks[$0.id]?.at ?? .distantPast <= limit }
            if ready.isEmpty { reschedule() } else { await check(ready, .refresh) }
        }
    }
}

/// 폴더 안의 파일이 바뀌면 알린다. 짧은 사이의 변경은 한 번으로 모은다.
@MainActor
final class FolderWatcher {
    private let source: any DispatchSourceFileSystemObject
    private var isPending = false

    init?(directory: URL, onChange: @escaping @MainActor () -> Void) {
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setCancelHandler { close(descriptor) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isPending else { return }
                self.isPending = true
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    self.isPending = false
                    onChange()
                }
            }
        }
        source.activate()
    }

    isolated deinit {
        source.cancel()
    }
}
