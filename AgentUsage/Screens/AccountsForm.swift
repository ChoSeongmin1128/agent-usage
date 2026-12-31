import SwiftUI

/// 설정의 계정 표 한 줄
struct AccountSetting: Identifiable, Equatable {
    enum Terminal: Equatable {
        /// 터미널에서 쓰고 있는 로그인
        case current
        /// 이 계정으로 바꿀 수 있음
        case available
        case switching
    }

    var row: AccountRow
    /// 메뉴바, 팝오버, 명령줄에 보이는지
    var isShown = true
    /// 터미널의 로그인으로 쓸 수 없는 계정이면 nil이다.
    var terminal: Terminal?
    /// 사용자가 붙인 이름
    var alias = ""
    var canRemove = false
    /// 방금 로그인했는지
    var isNew = false

    var id: String { row.id }
    var name: String { row.account.name }
}

struct AccountsActions {
    var showInMenuBar: (AccountSetting) -> Void = { _ in }
    var useInTerminal: (AccountSetting) -> Void = { _ in }
    var show: (AccountSetting, Bool) -> Void = { _, _ in }
    var rename: (AccountSetting, String) -> Void = { _, _ in }
    /// 같은 서비스에서 몇 번째 자리로 옮길지
    var move: (String, Int) -> Void = { _, _ in }
    var remove: (AccountSetting) -> Void = { _ in }
    var fix: (AccountRow) -> Void = { _ in }
    var signIn: (UsageService) -> Void = { _ in }
    var importClaudeUsage: () -> Void = {}
    var login = LoginLineActions()
}

/// 계정마다 어디에 쓸지를 표에서 바로 고른다.
struct AccountsForm: View {
    let accounts: [AccountSetting]
    let logins: [UsageService: AccountLogins.Line]
    var canImport = false
    let actions: AccountsActions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Space.section) {
                ForEach(UsageService.allCases, id: \.self) { service in
                    VStack(alignment: .leading, spacing: AppDesign.Space.control) {
                        header(service)
                        group(service)
                    }
                }
                if canImport { Button("ClaudeUsage에서 가져오기", action: actions.importClaudeUsage) }
            }
            .padding(AppDesign.Space.page)
        }
    }

    private func header(_ service: UsageService) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            Text(service.displayName).font(AppDesign.Typography.body.weight(.semibold)).accessibilityAddTraits(
                .isHeader)
            Spacer()
            if service == UsageService.allCases.first, !accounts.isEmpty {
                Group {
                    column(String(localized: "메뉴바"), "menubar.rectangle", String(localized: "메뉴바에 숫자가 나오는 계정"))
                    column(String(localized: "터미널"), "terminal", String(localized: "터미널에서 쓰는 로그인"))
                    column(String(localized: "보임"), "eye", String(localized: "팝오버와 메뉴바에 보일 계정"))
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, AppDesign.Space.content)
    }

    private func column(_ title: String, _ symbol: String, _ help: String) -> some View {
        VStack(spacing: AppDesign.Space.tight) {
            Image(systemName: symbol).font(AppDesign.Typography.icon)
            Text(title).font(AppDesign.Typography.metadata)
        }
        .foregroundStyle(AppDesign.Text.label)
        .frame(width: AccountLine.columnWidth)
        .help(help)
    }

    private func group(_ service: UsageService) -> some View {
        let mine = accounts.filter { $0.row.account.service == service }
        let login = logins[service]
        // 다시 로그인하는 계정이 그사이 목록에서 빠졌어도 로그인 줄은 보인다.
        let isInside = login?.account.map { account in mine.contains { $0.id == account.id } } ?? false
        return VStack(spacing: 0) {
            ForEach(Array(mine.enumerated()), id: \.element.id) { index, account in
                if index > 0 { Divider().padding(.leading, AccountLine.textInset) }
                Group {
                    if isInside, let login, login.account?.id == account.id {
                        LoginLine(line: login, name: account.name, actions: actions.login)
                    } else {
                        AccountLine(account: account, index: index, count: mine.count, actions: actions)
                    }
                }
                .dropDestination(for: String.self) { ids, point in
                    // 다른 서비스에서 끌어온 줄은 받지 않는다.
                    guard let id = ids.first, let from = mine.firstIndex(where: { $0.id == id }) else { return false }
                    let target = point.y > AccountLine.height / 2 ? index + 1 : index
                    actions.move(id, target > from ? target - 1 : target)
                    return true
                }
            }
            if !mine.isEmpty, login != nil, !isInside || service.canAddAccounts {
                Divider().padding(.leading, AccountLine.textInset)
            }
            if let login, !isInside {
                LoginLine(line: login, name: nil, actions: actions.login)
            } else if mine.isEmpty {
                empty(service)
            } else if service.canAddAccounts {
                if login == nil { Divider().padding(.leading, AccountLine.textInset) }
                add(service)
            }
        }
        .background(AppDesign.Surface.group, in: .rect(cornerRadius: AppDesign.Radius.card))
        .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
    }

    private func empty(_ service: UsageService) -> some View {
        HStack(spacing: AppDesign.Space.label) {
            AccountRing(service: service, gauge: nil)
            Text("로그인 안 됨").font(AppDesign.Typography.body)
            Spacer()
            Button("로그인") { actions.signIn(service) }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("\(service.displayName) 로그인")
        }
        .padding(.horizontal, AppDesign.Space.content)
        .frame(height: AccountLine.height)
    }

    private func add(_ service: UsageService) -> some View {
        Button {
            actions.signIn(service)
        } label: {
            HStack(spacing: AppDesign.Space.label) {
                Image(systemName: "plus").frame(width: AccountRing.size)
                Text("\(service.displayName) 계정 추가").font(AppDesign.Typography.body)
                Spacer()
            }
            .foregroundStyle(AppDesign.accent)
            .padding(.horizontal, AppDesign.Space.content)
            .frame(height: AppDesign.Control.settingsDetailRowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(service.displayName) 계정 추가")
    }
}

extension UsageService {
    /// AGY는 이 Mac에 로그인을 하나만 둔다.
    nonisolated var canAddAccounts: Bool { self != .antigravity }
}

struct AccountLine: View {
    static let height: CGFloat = 52
    static let columnWidth: CGFloat = 48
    static let textInset = AppDesign.Space.content + AccountRing.size + AppDesign.Space.label

    let account: AccountSetting
    let index: Int
    let count: Int
    let actions: AccountsActions

    @State private var isHovering = false
    @State private var newName: String?
    @FocusState private var isNaming: Bool
    @FocusState private var isAtTrash: Bool

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: AppDesign.Space.label) {
                AccountRing(service: account.row.account.service, gauge: gauge).help(ringHelp)
                VStack(alignment: .leading, spacing: 1) {
                    name
                    Text(detail).font(AppDesign.Typography.metadata).foregroundStyle(detailColor)
                }
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .opacity(account.isShown ? 1 : 0.55)
            Spacer(minLength: AppDesign.Space.row)
            if account.canRemove { trash }
            if let fix = account.row.fix, account.isShown {
                Button(fix.title) { actions.fix(account.row) }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                    .frame(minWidth: Self.columnWidth * 2, alignment: .center)
                    .accessibilityLabel("\(account.name) \(fix.title)")
            } else {
                radio(String(localized: "메뉴바에 보이기"), isOn: account.row.isInMenuBar) { actions.showInMenuBar(account) }
                terminal
            }
            Toggle("\(account.name) 보이기", isOn: Binding(get: { account.isShown }, set: { actions.show(account, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .frame(width: Self.columnWidth)
        }
        .padding(.horizontal, AppDesign.Space.content)
        .frame(height: Self.height)
        .background(isHovering ? AppDesign.Surface.group : .clear)
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .draggable(account.id) { Text(account.name).padding(AppDesign.Space.row) }
        .contextMenu { moreActions }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(account.name)
        .accessibilityActions { moreActions }
    }

    /// 끌거나 마우스를 올려야 하는 일을 키보드와 화면 읽기로도 한다.
    @ViewBuilder
    private var moreActions: some View {
        Button("이름 바꾸기", action: beginNaming)
        if index > 0 { Button("위로 옮기기") { actions.move(account.id, index - 1) } }
        if index < count - 1 { Button("아래로 옮기기") { actions.move(account.id, index + 1) } }
        if account.canRemove { Button("로그인 지우기", role: .destructive) { actions.remove(account) } }
    }

    /// 로그인이 풀린 계정의 옛 값을 지금 값처럼 보이지 않는다.
    private var gauge: Gauge? {
        account.row.fix == nil ? account.row.fiveHour ?? account.row.weekly ?? account.row.gauges.first : nil
    }

    /// 값과 다음 조회까지 남은 시간
    private var ringHelp: String {
        let value = gauge.map { "\($0.title) \($0.percent)" }
        return [value, hasProblem ? nil : account.row.status].compactMap { $0 }.filter { !$0.isEmpty }.joined(
            separator: ", ")
    }

    private var hasProblem: Bool { account.isShown && account.row.hasProblem && !account.row.status.isEmpty }

    private var detail: String {
        if hasProblem { return account.row.status }
        return account.isNew ? String(localized: "방금 로그인함") : account.row.detail
    }

    private var detailColor: Color {
        if hasProblem { return AppDesign.Text.warning }
        return account.isNew ? AppDesign.accent : AppDesign.Text.label
    }

    // MARK: 이름

    @ViewBuilder
    private var name: some View {
        if let newName {
            TextField(
                account.row.account.owner.email ?? account.name,
                text: Binding(get: { newName }, set: { self.newName = $0 })
            )
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .focused($isNaming)
            .frame(maxWidth: 200)
            .onSubmit(finishNaming)
            .onExitCommand { self.newName = nil }
            .onChange(of: isNaming) { _, isNaming in if !isNaming { finishNaming() } }
            .accessibilityLabel("\(account.name)의 새 이름")
        } else {
            Button(action: beginNaming) {
                Text(account.name)
                    .font(AppDesign.Typography.body.weight(.medium))
                    .padding(.horizontal, AppDesign.Space.compact)
                    .background(
                        .primary.opacity(isHovering ? 0.08 : 0), in: .rect(cornerRadius: AppDesign.Space.compact)
                    )
                    .padding(.horizontal, -AppDesign.Space.compact)
            }
            .buttonStyle(.plain)
            .help("\(account.name)\n눌러서 이름 바꾸기")
            .accessibilityLabel("\(account.name) 이름 바꾸기")
        }
    }

    private func beginNaming() {
        newName = account.alias
        // 칸이 나온 뒤에 넣는다.
        Task { isNaming = true }
    }

    /// 비우면 메일을 이름으로 쓴다.
    private func finishNaming() {
        guard let newName else { return }
        self.newName = nil
        if newName != account.alias { actions.rename(account, newName) }
    }

    // MARK: 칸

    private var trash: some View {
        // 숨겨도 화면 읽기에는 남기고, 키보드로 옮겨 왔을 때도 보인다.
        Button {
            actions.remove(account)
        } label: {
            Image(systemName: "trash").foregroundStyle(isHovering || isAtTrash ? .red : .clear)
        }
        .buttonStyle(.borderless)
        .focused($isAtTrash)
        .frame(width: AppDesign.Control.compactHitSize)
        .help("로그인 지우기")
        .accessibilityLabel("\(account.name) 로그인 지우기")
    }

    @ViewBuilder
    private var terminal: some View {
        switch account.terminal {
        case .current: radio(String(localized: "터미널에서 쓰기"), isOn: true) {}
        case .available: radio(String(localized: "터미널에서 쓰기"), isOn: false) { actions.useInTerminal(account) }
        case .switching:
            ProgressView().controlSize(.small).frame(width: Self.columnWidth).accessibilityLabel(
                "\(account.name)으로 바꾸는 중")
        case nil:
            Color.clear.frame(width: Self.columnWidth, height: Self.height).contentShape(.rect)
                .help("터미널에서 쓸 수 없는 로그인입니다.")
        }
    }

    private func radio(_ title: String, isOn: Bool, _ choose: @escaping () -> Void) -> some View {
        Button {
            if !isOn { choose() }
        } label: {
            Circle()
                .strokeBorder(isOn ? AppDesign.accent : .primary.opacity(0.35), lineWidth: isOn ? 5 : 1.2)
                .background(Circle().fill(isOn ? Color.white : .clear).padding(3))
                .frame(width: 16, height: 16)
                .frame(width: Self.columnWidth, height: Self.height)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(account.name) \(title)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// 서비스 아이콘을 감싼 고리. 값을 모르면 점선이다.
struct AccountRing: View {
    static let size: CGFloat = 32

    let service: UsageService
    let gauge: Gauge?
    var isBusy = false

    @State private var turn = 0.0

    var body: some View {
        ZStack {
            if isBusy {
                Circle().stroke(AppDesign.Surface.track, lineWidth: 3)
                Circle().trim(from: 0, to: 0.25)
                    .stroke(AppDesign.accent, style: .init(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(turn))
                    .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { turn = 360 } }
            } else if let fill = gauge?.fill {
                Circle().stroke(AppDesign.Surface.track, lineWidth: 3)
                Circle().trim(from: 0, to: fill)
                    .stroke(gauge?.level.color ?? .secondary, style: .init(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                Circle().stroke(.primary.opacity(0.3), style: .init(lineWidth: 1.5, dash: [3, 3]))
            }
            ServiceLogo(service: service, size: 14)
        }
        .padding(1.5)
        .frame(width: Self.size, height: Self.size)
        .help(gauge.map { "\($0.title) \($0.percent)" } ?? "")
        .accessibilityElement()
        .accessibilityLabel(
            [service.displayName, gauge.map { "\($0.title) \($0.percent)" }].compactMap { $0 }.joined(separator: ", "))
    }
}
