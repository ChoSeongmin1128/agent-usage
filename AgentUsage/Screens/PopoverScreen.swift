import AppKit
import SwiftUI

/// 메뉴바를 누르면 나오는 화면. 모양만 프리셋마다 다르고 보이는 한도와 시각 형식은 같다.
struct PopoverScreen: View {
    struct Actions {
        var refresh: () -> Void = {}
        var select: (CoreAccount) -> Void = { _ in }
        var openSettings: () -> Void = {}
        /// 모양과 알림을 고르는 화면
        var openPreferences: () -> Void = {}
        var setPinned: (Bool) -> Void = { _ in }
        var signIn: (UsageService) -> Void = { _ in }
        var hideService: (UsageService) -> Void = { _ in }
        var fix: (AccountRow) -> Void = { _ in }
        var hideAccount: (AccountRow) -> Void = { _ in }
    }

    private let rows: [AccountRow]
    /// 로그인하거나 허용해야 새 값을 읽는 계정
    private let stopped: [AccountRow]
    /// 찾은 로그인이 없는 서비스
    private let missing: [UsageService]
    private let preferences: AppPreferences
    @Binding private var service: UsageService
    private let isPinned: Bool
    private let issues: [UsageService: ServiceIssue]
    /// 처음 켰을 때만 있다.
    private let opensAtLogin: Binding<Bool>?
    /// 화면보다 길어지면 목록만 스크롤한다.
    private let maximumListHeight: CGFloat
    private let actions: Actions

    init(
        rows: [AccountRow], missing: [UsageService] = [], preferences: AppPreferences, service: Binding<UsageService>,
        isPinned: Bool = false, issues: [UsageService: ServiceIssue] = [:], opensAtLogin: Binding<Bool>? = nil,
        maximumListHeight: CGFloat = 640, actions: Actions = Actions()
    ) {
        self.rows = rows.filter { !$0.needsConnecting }
        stopped = rows.filter { $0.fix != nil }
        self.missing = missing
        self.preferences = preferences
        _service = service
        self.isPinned = isPinned
        self.issues = issues
        self.opensAtLogin = opensAtLogin
        self.maximumListHeight = maximumListHeight
        self.actions = actions
    }

    private var services: [UsageService] { UsageService.allCases.filter { hasRows($0) } }
    private var shown: UsageService { hasRows(service) ? service : services.first ?? service }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                header {
                    Text(hasConnections ? String(localized: "쓰는 서비스에 로그인") : String(localized: "보이는 계정 없음")).font(
                        AppDesign.Typography.body.weight(.semibold))
                }
                scrolling { if !hasConnections { empty } }
            } else {
                switch preferences.popoverPreset {
                case .compact, .regular:
                    header { tabs }
                    notices(for: [shown])
                    scrolling { list(rows.filter { $0.account.service == shown }, showsLogo: false) }
                case .continuous:
                    header { Text("모든 계정").font(AppDesign.Typography.body.weight(.semibold)) }
                    notices(for: services)
                    scrolling { list(rows, showsLogo: true) }
                case .table:
                    notices(for: services)
                    UsageTable(
                        rows: rows, preferences: preferences, maximumHeight: maximumListHeight, onSelect: actions.select
                    ) {
                        toolbar
                    } below: {
                        below
                    }
                }
            }
        }
        .padding(AppDesign.Space.content)
        .frame(width: width)
        .tint(AppDesign.accent)
    }

    private var width: CGFloat {
        // 연결할 것의 단추 두 개가 들어가는 너비
        let minimum: CGFloat = hasConnections || opensAtLogin != nil ? 330 : 300
        return switch preferences.popoverPreset {
        case .compact, .continuous: minimum
        case .regular: 330
        case .table: max(minimum, UsageTable<EmptyView, EmptyView>.width(rows, preferences))
        }
    }

    /// 사용량과 그 아래의 연결할 것. 계정이 많아도 마지막 단추까지 갈 수 있게 함께 스크롤한다.
    private func scrolling(@ViewBuilder _ limits: () -> some View) -> some View {
        ScrollingList(maximumHeight: maximumListHeight) {
            VStack(alignment: .leading, spacing: 0) {
                limits()
                below
            }
        }
    }

    @ViewBuilder
    private var below: some View {
        connections
        if let opensAtLogin { welcome(opensAtLogin) }
    }

    private func hasRows(_ service: UsageService) -> Bool { rows.contains { $0.account.service == service } }

    private func header(@ViewBuilder title: () -> some View) -> some View {
        HStack(spacing: AppDesign.Space.compact) {
            title()
            Spacer(minLength: AppDesign.Space.row)
            toolbar
        }
        .padding(.bottom, AppDesign.Space.row)
    }

    private var toolbar: some View {
        HStack(spacing: AppDesign.Space.compact) {
            ToolbarIcon(symbol: "arrow.clockwise", label: String(localized: "새로고침"), action: actions.refresh)
                .keyboardShortcut("r")
            ToolbarIcon(symbol: isPinned ? "pin.fill" : "pin", label: String(localized: "열어 두기"), isOn: isPinned) {
                actions.setPinned(!isPinned)
            }
            ToolbarIcon(symbol: "gearshape", label: String(localized: "설정"), action: actions.openSettings)
                .keyboardShortcut(",")
        }
    }

    private var tabs: some View {
        HStack(spacing: AppDesign.Space.compact) {
            ForEach(services, id: \.self) { item in
                Button {
                    service = item
                } label: {
                    ServiceLogo(service: item)
                        .padding(AppDesign.Space.compact)
                        .background(
                            item == shown ? AppDesign.Surface.selected : .clear,
                            in: .rect(cornerRadius: AppDesign.Radius.control)
                        )
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(item.displayName)
                .accessibilityAddTraits(item == shown ? .isSelected : [])
            }
        }
    }

    /// 장애가 있을 때만 나온다. 누르면 상태 페이지를 연다.
    @ViewBuilder
    private func notices(for services: [UsageService]) -> some View {
        ForEach(services, id: \.self) { service in
            if let issue = issues[service] {
                Link(destination: issue.page) {
                    Label(issue.line(for: service), systemImage: "exclamationmark.triangle.fill")
                        .font(AppDesign.Typography.caption)
                        .foregroundStyle(AppDesign.Text.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .help(issue.line(for: service))
                .padding(.bottom, AppDesign.Space.row)
            }
        }
    }

    private func list(_ rows: [AccountRow], showsLogo: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider().padding(.vertical, AppDesign.Space.control) }
                HStack(spacing: AppDesign.Space.heading) {
                    if showsLogo { ServiceLogo(service: row.account.service, size: 14) }
                    AccountChip(row: row) { actions.select(row.account) }
                }
                .padding(.bottom, AppDesign.Space.tight)
                AccountLimits(row: row, preferences: preferences)
                    .padding(.leading, AppDesign.Space.control)
            }
        }
    }

    private var hasConnections: Bool { !missing.isEmpty || !stopped.isEmpty }

    /// 로그인하면 새 값이 나올 것. 연결할 것이 있을 때만 나온다.
    @ViewBuilder
    private var connections: some View {
        if hasConnections, !rows.isEmpty { Divider().padding(.top, AppDesign.Space.row) }
        ForEach(UsageService.allCases, id: \.self) { service in
            ForEach(stopped.filter { $0.account.service == service }) { row in
                ConnectionLine(
                    service: service, title: row.account.name, detail: row.status, action: row.fix?.title ?? "",
                    onConnect: { actions.fix(row) },
                    // 값이 있는 계정은 쓰던 것이라 실수로 숨기지 않게 한다.
                    onHide: row.needsConnecting ? { actions.hideAccount(row) } : nil)
            }
            if missing.contains(service) {
                ConnectionLine(
                    missing: service, onConnect: { actions.signIn(service) }, onHide: { actions.hideService(service) })
            }
        }
    }

    private func welcome(_ opensAtLogin: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Space.row) {
            Divider()
            HStack {
                Text("Mac에 로그인하면 자동 시작")
                Spacer()
                Toggle("Mac에 로그인하면 자동 시작", isOn: opensAtLogin).toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            .font(AppDesign.Typography.body)
            HStack {
                Text(
                    rows.isEmpty
                        ? String(localized: "메뉴바의 아이콘을 누르면\n언제든 이 화면이 열립니다.")
                        : String(localized: "메뉴바의 숫자를 누르면\n언제든 이 화면이 열립니다.")
                )
                .font(AppDesign.Typography.metadata)
                .foregroundStyle(AppDesign.Text.label)
                Spacer()
                Button("모양과 알림 고르기", action: actions.openPreferences).controlSize(.small)
            }
        }
        .padding(.top, AppDesign.Space.row)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: AppDesign.Space.row) {
            Text("설정의 계정 화면에서 보일 계정을 고를 수 있습니다.")
                .font(AppDesign.Typography.body)
                .foregroundStyle(AppDesign.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("계정 화면 열기", action: actions.openSettings)
        }
    }
}

/// 화면보다 길 때만 스크롤하는 목록
struct ScrollingList<Content: View>: View {
    let maximumHeight: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxHeight: maximumHeight)
    }
}

/// 계정 하나의 한도를 위에서 아래로
struct AccountLimits: View {
    let row: AccountRow
    let preferences: AppPreferences

    private var isRegular: Bool { preferences.popoverPreset == .regular }

    var body: some View {
        VStack(alignment: .leading, spacing: isRegular ? AppDesign.Space.control : 0) {
            ForEach(row.gauges) { gauge in
                if isRegular { regular(gauge) } else { compact(gauge) }
            }
            ForEach(row.extras) { extra($0) }
        }
    }

    /// 초기화권, 한도를 넘긴 뒤 돈을 내고 쓰는 양, 남은 크레딧. 있는 계정에만 나온다.
    private func extra(_ extra: AccountRow.Extra) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Space.compact) {
            Text(extra.title).font(AppDesign.Typography.caption.weight(.medium))
            if let detail = extra.detail {
                Text(detail).font(AppDesign.Typography.metadata).foregroundStyle(AppDesign.Text.label)
            }
            Spacer(minLength: 0)
            Text(extra.value).font(AppDesign.Typography.compactMetricValue)
        }
        .frame(height: 20)
        .accessibilityElement(children: .combine)
    }

    private func compact(_ gauge: Gauge) -> some View {
        HStack(spacing: AppDesign.Space.row) {
            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Space.compact) {
                Text(gauge.shortTitle).font(AppDesign.Typography.caption.weight(.medium))
                if let reset = gauge.reset {
                    Text(reset).font(AppDesign.Typography.metadata).foregroundStyle(AppDesign.Text.label)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            UsageBar(gauge: gauge).frame(width: 72)
            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Space.compact) {
                PercentText(gauge: gauge).frame(width: 40, alignment: .trailing)
                suffix
            }
        }
        .frame(height: 20)
        .accessibilityElement(children: .combine)
    }

    private func regular(_ gauge: Gauge) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Space.tight) {
            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Space.compact) {
                Text(gauge.shortTitle)
                    .font(AppDesign.Typography.body.weight(.medium))
                    .foregroundStyle(AppDesign.Text.label)
                    .lineLimit(1)
                Spacer(minLength: 0)
                PercentText(gauge: gauge, font: AppDesign.Typography.number)
                suffix
            }
            UsageBar(gauge: gauge, height: 6)
            HStack(spacing: AppDesign.Space.compact) {
                if let remaining = gauge.remaining {
                    Text("\(remaining) 뒤")
                    if preferences.resetTime != .remaining, let reset = gauge.reset {
                        Text(reset).foregroundStyle(AppDesign.Text.label)
                    }
                } else {
                    Text(gauge.resetOrReason).foregroundStyle(AppDesign.Text.label)
                }
            }
            .font(AppDesign.Typography.caption)
        }
        .accessibilityElement(children: .combine)
    }

    private var suffix: some View {
        Text(preferences.value.suffix)
            .font(AppDesign.Typography.metadata)
            .foregroundStyle(AppDesign.Text.label)
            .fixedSize()
    }
}

/// 계정마다 한 줄. 5시간과 주간을 나란히 두고 나머지는 이름 아래에 작게 쓴다.
struct UsageTable<Toolbar: View, Below: View>: View {
    let rows: [AccountRow]
    let preferences: AppPreferences
    let maximumHeight: CGFloat
    let onSelect: (CoreAccount) -> Void
    @ViewBuilder let toolbar: Toolbar
    /// 계정 아래에 이어서 스크롤할 것
    @ViewBuilder let below: Below

    private static var cellWidth: CGFloat { 88 }

    static func width(_ rows: [AccountRow], _ preferences: AppPreferences) -> CGFloat {
        let columns = [AppPreferences.ScreenItem.fiveHour, .weekly].filter(preferences.popoverItems.contains).count
        // 제목 줄의 단추 세 개가 들어갈 너비보다 좁아지지 않게 한다.
        return max(300, nameWidth(rows) + CGFloat(columns) * cellWidth + 48)
    }

    /// 같은 이메일에 조직만 다른 계정이 있어, 가장 긴 이름이 잘리지 않는 너비로 맞춘다.
    private static func nameWidth(_ rows: [AccountRow]) -> CGFloat {
        let font = AppDesign.Typography.measuringFont(AppDesign.FontSize.body, .semibold)
        let longest = rows.map { ($0.account.name as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let logoAndSpacing = 16 + AppDesign.Space.row * 2
        return min(max(136, longest.rounded(.up) + logoAndSpacing), 260)
    }

    private var nameWidth: CGFloat { Self.nameWidth(rows) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("계정").frame(width: nameWidth, alignment: .leading)
                ForEach(columns, id: \.self) { column in
                    Text(column.title).frame(width: column == columns.last ? nil : Self.cellWidth, alignment: .leading)
                }
                Spacer(minLength: 0)
                toolbar
            }
            .font(AppDesign.Typography.metadata)
            .foregroundStyle(AppDesign.Text.label)
            .padding(.bottom, AppDesign.Space.compact)
            ScrollingList(maximumHeight: maximumHeight) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0, rows[index - 1].account.service != row.account.service {
                            Divider().padding(.vertical, AppDesign.Space.compact)
                        }
                        line(row)
                    }
                    below
                }
                // 고른 줄의 배경이 양옆으로 나온 만큼 스크롤할 때 잘리지 않게 한다.
                .padding(.horizontal, AppDesign.Space.row)
            }
            .padding(.horizontal, -AppDesign.Space.row)
        }
    }

    private var columns: [AppPreferences.ScreenItem] {
        [.fiveHour, .weekly].filter(preferences.popoverItems.contains)
    }

    private func line(_ row: AccountRow) -> some View {
        Button {
            onSelect(row.account)
        } label: {
            HStack(spacing: 0) {
                HStack(spacing: AppDesign.Space.row) {
                    ServiceLogo(service: row.account.service)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.account.name)
                            .font(AppDesign.Typography.body.weight(row.isInMenuBar ? .semibold : .regular))
                            .truncationMode(.middle)
                        if let note = row.tableNote {
                            Text(note)
                                .font(AppDesign.Typography.metadata)
                                .foregroundStyle(AppDesign.Text.label)
                        }
                    }
                    .lineLimit(1)
                }
                .frame(width: nameWidth - AppDesign.Space.row, alignment: .leading)
                .padding(.trailing, AppDesign.Space.row)
                ForEach(columns, id: \.self) { column in
                    cell(column == .fiveHour ? row.fiveHour : row.weekly).frame(
                        width: Self.cellWidth, alignment: .leading)
                }
                Spacer(minLength: 0)
                if row.isInMenuBar {
                    Image(systemName: "menubar.rectangle")
                        .font(AppDesign.Typography.icon)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 40)
            .padding(.horizontal, AppDesign.Space.row)
            .background(.green.opacity(row.isInMenuBar ? 0.1 : 0), in: .rect(cornerRadius: AppDesign.Radius.control))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -AppDesign.Space.row)
        .help(row.selectionHelp)
        .accessibilityLabel(row.tableSpoken)
        .accessibilityAddTraits(row.isInMenuBar ? .isSelected : [])
    }

    @ViewBuilder
    private func cell(_ gauge: Gauge?) -> some View {
        if let gauge {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: AppDesign.Space.heading) {
                    PercentText(gauge: gauge).frame(width: 37, alignment: .leading)
                    UsageBar(gauge: gauge).frame(width: 34)
                }
                Text(gauge.resetOrReason)
                    .font(AppDesign.Typography.metadata)
                    .foregroundStyle(AppDesign.Text.label)
            }
        } else {
            Text("-").foregroundStyle(AppDesign.Text.faint)
        }
    }
}
