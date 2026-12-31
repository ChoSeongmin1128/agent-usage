import SwiftUI

@main
enum AgentUsageMain {
    static func main() {
        if let arguments = CommandLineMode.arguments() { CommandLineMode.run(arguments) }
        AppLaunchGate.acquireOrExit()
        AgentUsageApp.main()
    }
}

/// 메뉴바 앱이라 창은 `AppController`가 연다. 이 Scene은 편집 단축키가 든 기본 메뉴를 위해 둔다.
struct AgentUsageApp: App {
    @NSApplicationDelegateAdaptor(AppController.self) private var controller

    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("설정…") { controller.showSettings() }.keyboardShortcut(",")
                    Button("닫기") { controller.closeKeyWindow() }.keyboardShortcut("w")
                }
            }
    }
}
