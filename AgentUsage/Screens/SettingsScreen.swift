import SwiftUI

enum SettingsTab: String, CaseIterable {
    case accounts, preferences

    var title: String {
        self == .accounts ? String(localized: "계정(설정 화면)", defaultValue: "계정") : String(localized: "설정")
    }
}

/// 설정 창. 계정과 설정 두 화면뿐이다.
struct SettingsScreen<Accounts: View>: View {
    @Binding var tab: SettingsTab
    @Binding var preferences: AppPreferences
    let rows: [AccountRow]
    let app: AppSettingsState
    @ViewBuilder let accounts: Accounts

    var body: some View {
        Group {
            switch tab {
            case .accounts: accounts
            case .preferences: PreferencesForm(preferences: $preferences, rows: rows, app: app)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if app.isMenuBarFull {
                Label("메뉴바에 자리가 없어 이 앱이 보이지 않습니다. 아래에서 초기화 시각이나 서비스 아이콘을 끄면 좁아집니다.", systemImage: "menubar.rectangle")
                    .font(AppDesign.Typography.caption)
                    .foregroundStyle(AppDesign.Text.warning)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppDesign.Space.row)
                    .background(.bar)
            }
        }
        .frame(width: 520)
        .frame(minHeight: 420, idealHeight: 620)
        .tint(AppDesign.accent)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("화면", selection: $tab) { ForEach(SettingsTab.allCases, id: \.self) { Text($0.title) } }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
            }
        }
    }
}

/// 앱 자체의 상태. 값의 주인은 macOS와 업데이트 도구라 여기서는 보이고 바꾸기만 한다.
struct AppSettingsState {
    var isMenuBarFull = false
    var opensAtLogin = Binding.constant(false)
    var updatesAutomatically = Binding.constant(true)
    /// 자동 시작이 켜진 것처럼 보여도 실행되지 않을 때의 까닭
    var loginItemNotice: String?
    var openLoginItemSettings: () -> Void = {}
    /// macOS가 이 앱의 알림을 막음
    var isAlertDenied = false
    var openAlertSettings: () -> Void = {}
    var canUpdate = true
    var version = ""
    var isCommandInstalled = false
    var commandNote: String?
    var installCommand: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var resetAll: () -> Void = {}
    /// 자세한 로그가 꺼질 때까지 남은 시간. 꺼져 있으면 nil이다.
    var detailedLog: String?
    var setDetailedLog: (Bool) -> Void = { _ in }
    var saveLog: () -> Void = {}
}

struct PreferencesForm: View {
    @Binding var preferences: AppPreferences
    let rows: [AccountRow]
    let app: AppSettingsState

    @State private var showsLog = false
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        Form {
            Section("메뉴바") {
                MenuBarContent(rows: rows, preferences: preferences)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppDesign.Space.compact)
                choice(String(localized: "모양"), $preferences.menuBarShape, \.title)
                choice(String(localized: "한도"), $preferences.menuBarLimits, \.title)
                Toggle("서비스 아이콘 보이기", isOn: $preferences.showsServiceIconsInMenuBar)
                Toggle("초기화 시각 보이기", isOn: $preferences.showsResetInMenuBar)
                Toggle("초기화권 수 보이기", isOn: $preferences.showsResetCreditsInMenuBar)
                Toggle("다른 계정을 작은 막대로 보이기", isOn: $preferences.showsOtherAccountsInMenuBar)
            }
            Section("팝오버") {
                HStack(spacing: AppDesign.Space.row) {
                    ForEach(AppPreferences.PopoverPreset.allCases, id: \.self) { preset in
                        PresetTile(preset: preset, isSelected: preferences.popoverPreset == preset) {
                            preferences.popoverPreset = preset
                        }
                    }
                }
                .padding(.vertical, AppDesign.Space.compact)
                choices(
                    String(localized: "보이는 항목"), AppPreferences.ScreenItem.allCases, $preferences.popoverItems, \.title)
            }
            Section("표시 형식") {
                choice(String(localized: "보이는 값"), $preferences.value, \.title)
                choice(String(localized: "초기화 시각"), $preferences.resetTime, \.example)
            }
            Section("알림") {
                let isRemaining = preferences.value == .remaining
                choices(
                    isRemaining ? String(localized: "남은 양이 줄면 알림") : String(localized: "사용한 양이 늘면 알림"),
                    AppPreferences.alertChoices,
                    $preferences.alertsAtRemaining
                ) { "\(isRemaining ? $0 : 100 - $0)%" }
                Toggle("초기화되면 알림", isOn: $preferences.alertsOnReset)
                choices(String(localized: "알릴 서비스"), UsageService.allCases, $preferences.alertServices, \.displayName)
                choices(String(localized: "알릴 한도"), AppPreferences.alertItemChoices, $preferences.alertItems, \.title)
                if app.isAlertDenied, preferences.wantsAlerts {
                    notice(String(localized: "macOS가 이 앱의 알림을 막고 있습니다."), open: app.openAlertSettings)
                }
            }
            Section("앱") {
                Toggle("Mac에 로그인하면 자동 시작", isOn: app.opensAtLogin)
                if let text = app.loginItemNotice { notice(text, open: app.openLoginItemSettings) }
                Toggle("자동 업데이트", isOn: app.updatesAutomatically).disabled(!app.canUpdate)
                LabeledContent("명령어 agentusage") {
                    if app.isCommandInstalled { Text("설치됨") } else { Button("설치", action: app.installCommand) }
                }
                if let note = app.commandNote {
                    Text(note).font(AppDesign.Typography.metadata).foregroundStyle(AppDesign.Text.label).textSelection(
                        .enabled)
                }
                LabeledContent("버전 \(app.version)") {
                    HStack(spacing: AppDesign.Space.row) {
                        Link("바뀐 점", destination: AppIdentifiers.releaseNotes)
                        Button("업데이트 확인", action: app.checkForUpdates).disabled(!app.canUpdate)
                    }
                }
                LabeledContent("설정과 연결한 로그인") { Button("모두 지우기", role: .destructive, action: app.resetAll) }
                // 문제를 찾을 때만 쓰므로 ⌥를 눌러야 나온다. 켜져 있으면 늘 보인다.
                if showsLog || app.detailedLog != nil {
                    LabeledContent("로그") { Button("파일로 저장…", action: app.saveLog) }
                    Toggle(isOn: Binding(get: { app.detailedLog != nil }, set: { app.setDetailedLog($0) })) {
                        Text("자세한 로그")
                        Text(
                            app.detailedLog.map { String(localized: "\($0) 뒤 자동으로 꺼짐") }
                                ?? String(localized: "켜면 2시간 뒤 자동으로 꺼짐"))
                    }
                }
            }
        }
        .formStyle(.grouped)
        // 다른 앱을 쓰면서 누른 ⌥에는 답하지 않는다.
        .onModifierKeysChanged(mask: .option) { _, keys in if !keys.isEmpty, activeState == .key { showsLog = true } }
    }

    private func notice(_ text: String, open: @escaping () -> Void) -> some View {
        LabeledContent {
            Button("시스템 설정 열기", action: open).controlSize(.small)
        } label: {
            Text(text).font(AppDesign.Typography.metadata).foregroundStyle(AppDesign.Text.warning)
        }
    }

    private func choice<Choice: Hashable & CaseIterable>(
        _ title: String, _ selection: Binding<Choice>, _ name: KeyPath<Choice, String>
    ) -> some View where Choice.AllCases: RandomAccessCollection {
        Picker(title, selection: selection) {
            ForEach(Choice.allCases, id: \.self) { Text($0[keyPath: name]) }
        }
        .pickerStyle(.segmented)
    }

    /// 여러 개를 고르는 단추. 같은 이름이 다른 줄에도 있어 소리로는 줄의 제목도 읽는다.
    private func choices<Choice: Hashable>(
        _ title: String, _ all: [Choice], _ chosen: Binding<Set<Choice>>, _ name: @escaping (Choice) -> String
    ) -> some View {
        LabeledContent(title) {
            HStack(spacing: AppDesign.Space.control) {
                ForEach(all, id: \.self) { choice in
                    Toggle(name(choice), isOn: contains(choice, in: chosen))
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .accessibilityLabel("\(title), \(name(choice))")
                }
            }
        }
    }

    private func contains<Element: Hashable>(_ element: Element, in set: Binding<Set<Element>>) -> Binding<Bool> {
        Binding(
            get: { set.wrappedValue.contains(element) },
            set: { isOn in
                if isOn { set.wrappedValue.insert(element) } else { set.wrappedValue.remove(element) }
            })
    }
}

/// 프리셋 모양을 줄여 그린 단추
struct PresetTile: View {
    let preset: AppPreferences.PopoverPreset
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: AppDesign.Space.heading) {
                sketch
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(AppDesign.Space.control)
                    .frame(height: 50)
                    .background(.background, in: .rect(cornerRadius: 5))
                Text(preset.title).font(AppDesign.Typography.caption)
            }
            .padding(AppDesign.Space.row)
            .background(
                isSelected ? AppDesign.Surface.selectedAccent : AppDesign.Surface.group,
                in: .rect(cornerRadius: AppDesign.Radius.card)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AppDesign.Radius.card)
                    .strokeBorder(AppDesign.accent, lineWidth: isSelected ? AppDesign.Control.selectionStrokeWidth : 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var sketch: some View {
        VStack(alignment: .leading, spacing: 3.5) {
            switch preset {
            case .compact:
                line(0.3)
                line(1)
                line(1)
                line(0.3)
                line(1)
                line(1)
            case .regular:
                line(0.3)
                line(1, height: 5)
                line(0.5)
                line(1, height: 5)
                line(0.5)
            case .continuous: ForEach(0..<7, id: \.self) { _ in line(1) }
            case .table:
                ForEach(0..<5, id: \.self) { _ in
                    HStack(spacing: 4) { ForEach(0..<3, id: \.self) { _ in line(1) } }
                }
            }
        }
    }

    private func line(_ width: CGFloat, height: CGFloat = 2.5) -> some View {
        Capsule().fill(.secondary.opacity(0.55))
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .scaleEffect(x: width, anchor: .leading)
    }
}
