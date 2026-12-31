import AppKit
import Security

/// DMG처럼 응용 프로그램 폴더 밖에서 연 앱을 그 폴더에 복사하고 그 앱을 연다.
/// 다른 자리에서는 자동 업데이트가 되지 않고 `agentusage` 명령도 설치하지 않는다.
nonisolated struct ApplicationsInstaller: Sendable {
    /// 옮긴 앱을 열 때 붙인다. 그 앱은 다시 옮기지 않고 팝오버를 보여 준다.
    static let movedFlag = "--moved"

    let source: URL
    let destination: URL

    init(source: URL = Bundle.main.bundleURL, folder: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)) {
        self.source = source
        destination = folder.appendingPathComponent(source.lastPathComponent, isDirectory: true)
    }

    static func isInstalled(_ app: URL = Bundle.main.bundleURL, home: String = NSHomeDirectory()) -> Bool {
        ["/Applications/", home + "/Applications/"].contains { app.standardizedFileURL.path.hasPrefix($0) }
    }

    /// 그 자리에 있는 앱
    enum Occupant: Equatable {
        case none
        case older
        /// 같은 판이나 더 새 판
        case current
        /// 이름만 같은 다른 앱. 열지도 바꾸지도 않는다.
        case stranger
    }

    var occupant: Occupant {
        guard FileManager.default.fileExists(atPath: destination.path) else { return .none }
        guard isSameProduct(destination) else { return .stranger }
        return Self.isCurrent(destination, comparedTo: source) ? .current : .older
    }

    /// 식별자가 같고, 이 앱이 서명됐으면 서명한 곳도 같은지
    private func isSameProduct(_ other: URL) -> Bool {
        guard let identifier = Bundle(url: source)?.bundleIdentifier, Bundle(url: other)?.bundleIdentifier == identifier
        else {
            return false
        }
        var (mine, theirs): (SecStaticCode?, SecStaticCode?)
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(source as CFURL, [], &mine) == errSecSuccess, let mine,
            SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let requirement
        else { return true }
        guard SecStaticCodeCreateWithPath(other as CFURL, [], &theirs) == errSecSuccess, let theirs else {
            return false
        }
        return SecStaticCodeCheckValidity(theirs, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement)
            == errSecSuccess
    }

    static func isCurrent(_ installed: URL, comparedTo app: URL) -> Bool {
        guard let installed = build(of: installed), let build = build(of: app) else { return false }
        return installed >= build
    }

    private static func build(of app: URL) -> Int? {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return (info?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    /// 복사하다 실패해도 설치된 앱이 남게 다 복사한 뒤에 바꾼다.
    func install() throws {
        let files = FileManager.default
        let work = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: work) }
        let copy = work.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        try files.copyItem(at: source, to: copy)
        if files.fileExists(atPath: destination.path) { try files.trashItem(at: destination, resultingItemURL: nil) }
        try files.moveItem(at: copy, to: destination)
    }

    /// 이 앱을 열 때 이미 받은 확인을 한 번 더 받지 않게 한다. 표시가 남아 있으면 macOS가 옮긴 앱도 임시 자리에서 연다.
    func clearQuarantine() {
        let contents =
            FileManager.default.enumerator(at: destination, includingPropertiesForKeys: nil)?.allObjects ?? []
        for file in [destination] + contents.compactMap({ $0 as? URL }) {
            removexattr(file.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
    }

    @MainActor
    private func open() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = [Self.movedFlag]
        // 식별자가 같은 이 앱이 아직 켜져 있어, 없으면 새로 열지 않고 이 앱을 앞으로 가져온다.
        configuration.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: destination, configuration: configuration)
    }

    /// 다른 자리의 앱을 대신 열었으면 참이고, 이 앱은 끝난다.
    @MainActor
    static func moveIfNeeded(_ windows: any WindowPresenting) async -> Bool {
        #if DEBUG
        return false
        #else
        guard !isInstalled(), !CommandLine.arguments.contains(movedFlag) else { return false }
        let installer = ApplicationsInstaller()
        let occupant = installer.occupant
        guard occupant != .stranger else {
            _ = windows.ask(
                AlertText(
                    title: String(localized: "응용 프로그램 폴더에 이름이 같은 다른 앱이 있습니다"),
                    message: String(
                        localized:
                            "그 앱을 옮기거나 이름을 바꾼 뒤 이 앱을 다시 여세요. 그때까지는 지금 위치에서 실행하고 자동 업데이트는 하지 않습니다.\n\n\(installer.destination.path)"
                    ),
                    canCancel: false))
            return false
        }
        do {
            if occupant != .current {
                let question = AlertText(
                    title: String(localized: "응용 프로그램 폴더로 옮길까요?"),
                    message: String(localized: "옮긴 뒤 자동으로 다시 열립니다. 옮기지 않으면 자동 업데이트가 되지 않습니다."),
                    action: String(localized: "옮기고 열기"), cancel: String(localized: "나중에"))
                guard windows.ask(question) else { return false }
                try await Task.detached { try installer.install() }.value
                installer.clearQuarantine()
            }
            // 새로 여는 앱이 이 앱을 이미 켜진 앱으로 보지 않게 한다.
            AppSingleInstanceGuard.shared.release()
            try await installer.open()
        } catch {
            Logger.warning(String(localized: "응용 프로그램 폴더로 옮기지 못함: \(error.localizedDescription)"))
            AppLaunchGate.acquireOrExit()
            let help = String(
                localized: "Finder에서 앱 아이콘을 응용 프로그램 폴더로 끌어다 놓은 뒤 그곳에서 여세요.\n\n\(error.localizedDescription)")
            _ = windows.ask(AlertText(title: String(localized: "옮기지 못했습니다"), message: help, canCancel: false))
            return false
        }
        NSApp.terminate(nil)
        return true
        #endif
    }
}
