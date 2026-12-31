#if DEBUG
import AppKit
import SwiftUI

/// 사용자의 화면과 입력을 건드리지 않고 화면을 확인하는 개발용 기능. 견본 계정으로 그린다.
/// `AGENTUSAGE_CAPTURE`를 넣어 실행하면 화면을 다른 창 뒤에 하나씩 띄우고 이름과 창 번호를 출력한 뒤 끝난다.
@MainActor
struct ScreenCaptures {
    enum Purpose: String {
        /// 모든 화면을 확인한다. 장애와 만료된 로그인도 넣는다.
        case check
        /// README에 넣을 그림. 문제가 없는 계정만 넣는다.
        case readme
        /// Claude 계정 하나만 쓰는 README 그림
        case readmeClaude

        var isForReadme: Bool { self != .check }
    }

    static let purpose = ProcessInfo.processInfo.environment["AGENTUSAGE_CAPTURE"].flatMap(Purpose.init)

    let app: AppController

    func run() async {
        for _ in 0..<80 where app.rows.isEmpty || !app.monitor.checking.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        await ScreenSamples.fill(app)
        try? await Task.sleep(for: .milliseconds(500))
        for isDark in [false, true] {
            let content = MenuBarItem.Content(rows: app.rows, preferences: app.preferences.current)
            guard let image = MenuBarItem.picture(of: content, isDark: isDark)?.tiffRepresentation else { continue }
            print("menubar-\(isDark ? "dark" : "light") \(image.base64EncodedString())")
        }
        let original = app.preferences.current
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let suffix = appearance == .aqua ? "light" : "dark"
            for preset in AppPreferences.PopoverPreset.allCases {
                app.preferences.current.popoverPreset = preset
                if Self.purpose?.isForReadme == true {
                    await showPopover(
                        PopoverRoot(app: app, state: PopoverState(defaults: app.services.defaults)),
                        "\(preset.rawValue)-\(suffix)")
                    continue
                }
                for service in UsageService.allCases
                where preset == .compact || preset == .regular || service == .claude {
                    let state = PopoverState(defaults: app.services.defaults)
                    state.service = service
                    await showPopover(
                        PopoverRoot(app: app, state: state), "popover-\(preset.rawValue)-\(service.rawValue)-\(suffix)")
                }
            }
            guard Self.purpose?.isForReadme != true else { continue }
            for tab in SettingsTab.allCases {
                await showWindow(SettingsRoot(app: app, state: SettingsState(tab: tab)), "settings-\(tab)-\(suffix)")
            }
            await showStart(suffix)
            await showHover(suffix)
            await showLogins(suffix)
        }
        app.preferences.current = original
        // 메인 큐에서 바로 끝내면 종료를 기다리는 동안 메인 큐가 돌지 않는다.
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }

    /// 연결된 계정이 없을 때 처음 켠 화면
    private func showStart(_ suffix: String) async {
        let view = PopoverScreen(
            rows: [], missing: UsageService.allCases, preferences: app.preferences.current, service: .constant(.claude),
            opensAtLogin: .constant(true))
        await showPopover(view, "popover-first-\(suffix)")
    }

    private func showHover(_ suffix: String) async {
        let view = HoverRoot(app: app).background(Color(nsColor: .windowBackgroundColor))
        await showWindow(view, "hover-\(suffix)")
    }

    /// 시작 단추를 누르기 전의 화면만 띄워 로그인을 시작하지 않는다.
    private func showLogins(_ suffix: String) async {
        for (name, step) in [
            ("choose", WebLoginView.Step.methodSelection), ("safari", .fullDiskAccess), ("key", .sessionKey),
        ] {
            let view = WebLoginView(start: .choose, onSessionKey: { _, _ in nil }, onClose: {}, step: step)
            await showWindow(view, "login-web-\(name)-\(suffix)")
        }
    }

    private func showPopover(_ view: some View, _ name: String) async {
        // 화소가 촘촘한 모니터에서 그려야 그림이 흐리지 않다.
        let screen = NSScreen.screens.max { $0.backingScaleFactor < $1.backingScaleFactor }?.visibleFrame ?? .zero
        let place = NSRect(x: screen.midX, y: screen.maxY - 40, width: 40, height: 24)
        let anchor = NSWindow(contentRect: place, styleMask: .borderless, backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false
        anchor.orderBack(nil)
        let popover = PopoverWindow.make(view)
        guard let content = anchor.contentView else { return }
        popover.show(relativeTo: content.bounds, of: content, preferredEdge: .minY)
        await capture(popover.contentViewController?.view.window, name)
        popover.close()
        anchor.close()
    }

    private func showWindow(_ view: some View, _ name: String) async {
        let settings = SettingsWindow(rootView: view)
        settings.window.orderBack(nil)
        await capture(settings.window, name)
        settings.window.close()
    }

    private func capture(_ window: NSWindow?, _ name: String) async {
        guard let window else { return }
        try? await Task.sleep(for: .milliseconds(400))
        print("capture \(name) \(window.windowNumber)")
        fflush(stdout)
        try? await Task.sleep(for: .milliseconds(700))
    }
}
#endif
