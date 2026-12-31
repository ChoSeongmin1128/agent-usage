import AppKit
import ServiceManagement

/// 시스템 설정에서 이 앱에 필요한 화면을 연다. macOS가 바꾸는 이름이라 여기에만 적는다.
/// 26.6과 27.3에서 열리는 화면을 확인했다. 옛 이름(com.apple.preference.*)은 27.3이 지원하지 않는다.
@MainActor
enum SystemSettings {
    /// 이 앱의 알림
    static func openNotifications() {
        open("com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")
    }

    /// 전체 디스크 접근. 27.3은 개인정보 보호 및 보안까지만 연다.
    static func openFullDiskAccess() { open("com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") }

    static func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    private static func open(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:" + page) { NSWorkspace.shared.open(url) }
    }
}
