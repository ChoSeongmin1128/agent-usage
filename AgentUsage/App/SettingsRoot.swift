import SwiftUI

/// 설정 창에서 보고 있는 화면. 다른 창에서도 고른 화면을 연다.
@MainActor
@Observable
final class SettingsState {
    var tab = SettingsTab.accounts

    init(tab: SettingsTab = .accounts) { self.tab = tab }
}

struct SettingsRoot: View {
    let app: AppController
    @Bindable var state: SettingsState
    @State private var installedCommand: URL?
    @State private var isAlertDenied = false
    @State private var isMenuBarFull = false
    @State private var detailedLog: CoreDetailedLog?

    var body: some View {
        @Bindable var preferences = app.preferences
        SettingsScreen(
            tab: $state.tab, preferences: $preferences.current, rows: app.rows, app: appSettings
        ) {
            AccountsForm(
                accounts: app.accountSettings, logins: app.actions.logins.lines,
                canImport: app.actions.canImport && !app.actions.isImporting, actions: accountsActions)
        }
        .task {
            await readSystemState()
            await app.accounts.findOrganizations()
        }
        // 터미널에서 로그인하거나 시스템 설정을 바꾸고 돌아왔을 때 다시 본다.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard note.object as? NSWindow === app.settings.window else { return }
            Task {
                await readSystemState()
                await app.accounts.find()
                if app.rows.contains(where: { $0.fix != nil }) { await app.monitor.refresh(access: .open) }
            }
        }
    }

    private func readSystemState() async {
        app.loginItem.refresh()
        isMenuBarFull = app.isMenuBarFull
        installedCommand = app.services.command.installed
        isAlertDenied = await app.services.notifications.isPermissionDenied()
        detailedLog = await app.services.core.detailedLog()
    }

    private var accountsActions: AccountsActions {
        let (accounts, actions, logins) = (app.accounts, app.actions, app.actions.logins)
        func on(_ work: @escaping (AccountManager.Entry) -> Void) -> (AccountSetting) -> Void {
            { account in accounts.entries.first { $0.id == account.id }.map(work) }
        }
        return AccountsActions(
            showInMenuBar: on(actions.showInMenuBar),
            useInTerminal: on { entry in Task { await actions.useInTerminal(entry) } },
            show: { account, isShown in on { accounts.show($0, isShown) }(account) },
            rename: { account, name in on { accounts.rename($0, to: name) }(account) },
            move: accounts.move, remove: on { entry in Task { await actions.remove(entry) } }, fix: actions.fix,
            signIn: { actions.signIn(to: $0) },
            importClaudeUsage: { Task { await actions.importClaudeUsage() } },
            login: LoginLineActions(
                openBrowser: logins.openBrowser, copyLink: logins.copyLink, send: logins.send,
                showWays: logins.showWays,
                choose: logins.choose, retry: logins.retry, cancel: logins.cancel))
    }

    private var appSettings: AppSettingsState {
        @Bindable var loginItem = app.loginItem
        return AppSettingsState(
            isMenuBarFull: isMenuBarFull, opensAtLogin: $loginItem.isOn,
            updatesAutomatically: Binding(
                get: { app.updater.updatesAutomatically }, set: { app.updater.updatesAutomatically = $0 }),
            loginItemNotice: loginItem.state.notice, openLoginItemSettings: loginItem.openSystemSettings,
            isAlertDenied: isAlertDenied, openAlertSettings: app.services.notifications.openSystemSettings,
            canUpdate: app.updater.isAvailable,
            version: AppController.version,
            isCommandInstalled: installedCommand != nil,
            commandNote: installedCommand.flatMap(CommandInstaller.pathNote),
            installCommand: {
                let outcome = app.services.command.install()
                installedCommand = app.services.command.installed
                app.actions.report(outcome)
            },
            checkForUpdates: app.updater.check,
            resetAll: { Task { await app.actions.resetEverything() } },
            detailedLog: detailedLog?.remaining,
            setDetailedLog: { isOn in
                Task {
                    await app.services.core.setDetailedLog(isOn)
                    detailedLog = await app.services.core.detailedLog()
                }
            },
            saveLog: {
                Task {
                    app.services.windows.save(
                        await app.services.core.logLines(.max).joined(separator: "\n") + "\n",
                        as: String(localized: "AgentUsage 로그.txt"))
                }
            })
    }
}
