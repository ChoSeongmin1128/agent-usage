import AppKit
import SwiftUI

/// 웹 로그인 창을 어디에서 시작할지
nonisolated enum WebLoginStart: Hashable, Sendable {
    case choose, inApp, sessionKey
    /// nil이면 로그인이 있는 브라우저를 찾는다.
    case browser(ClaudeBrowserFamily?)
}

/// claude.ai 로그인을 연결하는 창. 한 화면에서 한 가지만 고른다.
struct WebLoginView: View {
    let start: WebLoginStart
    /// 연결한 계정의 이메일을 돌려준다.
    let onSessionKey: (String, ClaudeWebLogin.Origin) async throws -> String?
    let onClose: () -> Void

    // MARK: - Types

    /// 로그인 흐름 상태. View 의 분기 단일 진실의 출처.
    enum Step: Equatable {
        case methodSelection
        case importing
        case candidates([ClaudeBrowserImportedSession])
        case unavailable(message: String)
        case fullDiskAccess
        case connecting
        case embeddedWeb
        case sessionKey
        case sessionKeyConnecting
        case success(ActivationSummary)
        case failure(FailureContext)
    }

    struct ActivationSummary: Equatable, Sendable {
        let title: String
        let detail: String?
    }

    /// failure 화면에서 "다시 시도" 버튼이 어디로 돌려보낼지 가리키는 식별자.
    /// Step 자체를 담으면 Step → FailureContext → Step 재귀로 value type 무한 크기가 되므로,
    /// 가벼운 case enum 으로 분리한다.
    enum RetryDestination: Equatable {
        case browserImport
        case embeddedWeb
        case sessionKey
    }

    struct FailureContext: Equatable {
        let message: String
        let retryDestination: RetryDestination?
    }

    // MARK: - State

    @State var step: Step = .methodSelection
    @State private var taskScope = LoginTaskScope()
    @State private var didStartOnAppearFlow = false
    @State private var sessionKey = ""
    @State private var embeddedStatusMessage: String?
    @State private var embeddedErrorMessage: String?
    @State private var isEmbeddedActivating = false
    @State private var resolvedFamily: ClaudeBrowserFamily?

    /// 웹 페이지를 보일 때만 넓힌다.
    private var size: CGSize { step == .embeddedWeb ? AppDesign.Window.login : AppDesign.Window.loginStep }

    /// 저장이 끝나 취소할 것이 없는지
    private var isDone: Bool { if case .success = step { true } else { false } }

    private var familyName: String { resolvedFamily?.displayName ?? String(localized: "브라우저") }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !isDone {
                Divider()
                footerBar
            }
        }
        .frame(width: size.width)
        // 안내가 길면 잘리지 않게 창이 길어진다.
        .frame(minHeight: size.height, maxHeight: step == .embeddedWeb ? size.height : nil)
        .fixedSize(horizontal: false, vertical: true)
        .tint(AppDesign.accent)
        .onAppear {
            guard !didStartOnAppearFlow else { return }
            didStartOnAppearFlow = true
            applyOpenIntent()
        }
        .onDisappear { taskScope.cancel() }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: AppDesign.Space.content) {
            if canGoBack {
                Button(action: { goBack() }) {
                    Image(systemName: "chevron.left")
                        .font(AppDesign.Typography.body.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .help("뒤로")
            }

            VStack(alignment: .leading, spacing: AppDesign.Space.tight) {
                Text(headerTitle)
                    .font(AppDesign.Typography.headline)
                if let subtitle = headerSubtitle {
                    Text(subtitle)
                        .font(AppDesign.Typography.caption)
                        .foregroundStyle(AppDesign.Text.secondary)
                }
            }

            Spacer()

            if case .embeddedWeb = step, isEmbeddedActivating {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, AppDesign.Space.section)
        .padding(.vertical, AppDesign.Space.content)
        .background(.bar)
    }

    private var canGoBack: Bool {
        switch step {
        case .methodSelection: return false
        case .success: return false
        default: return true
        }
    }

    private var headerTitle: String {
        switch step {
        case .methodSelection: return String(localized: "Claude 로그인")
        case .importing, .candidates, .unavailable, .fullDiskAccess, .connecting:
            return String(localized: "\(familyName)에서 가져오기")
        case .embeddedWeb: return String(localized: "앱에서 로그인")
        case .sessionKey, .sessionKeyConnecting: return String(localized: "세션 키 입력")
        case .success: return String(localized: "연결 완료")
        case .failure: return String(localized: "로그인 실패")
        }
    }

    private var headerSubtitle: String? {
        if case .embeddedWeb = step { return String(localized: "로그인이 끝나면 자동으로 가져옵니다") }
        return nil
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: AppDesign.Space.label) {
            Spacer()
            Button("취소", action: onClose)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, AppDesign.Space.section)
        .padding(.vertical, AppDesign.Space.label)
    }

    // MARK: - Content router

    @ViewBuilder
    private var contentArea: some View {
        switch step {
        case .methodSelection:
            methodSelectionView
        case .importing:
            importingView
        case .candidates(let candidates):
            candidatesView(candidates)
        case .unavailable(let message):
            unavailableView(message: message)
        case .fullDiskAccess:
            fullDiskAccessView
        case .connecting:
            activatingView(message: String(localized: "로그인을 확인하는 중…"))
        case .embeddedWeb:
            embeddedWebView
        case .sessionKey:
            sessionKeyView
        case .sessionKeyConnecting:
            activatingView(message: String(localized: "로그인을 확인하는 중…"))
        case .success(let summary):
            successView(summary)
        case .failure(let context):
            failureView(context)
        }
    }

    // MARK: - Step 1: 방법 선택

    private var methodSelectionView: some View {
        ScrollView {
            VStack(spacing: AppDesign.Space.content) {
                methodCard(
                    way: .web(.browser(nil)),
                    badge: String(localized: "권장"),
                    action: { startBrowserImport() }
                )

                methodCard(
                    way: .web(.inApp),
                    badge: nil,
                    action: { startEmbeddedWeb() }
                )

                Button(action: { step = .sessionKey }) {
                    HStack(spacing: AppDesign.Space.compact) {
                        Image(systemName: LoginWay.web(.sessionKey).symbol)
                            .imageScale(.small)
                        Text(LoginWay.web(.sessionKey).title)
                            .font(AppDesign.Typography.caption)
                    }
                    .foregroundStyle(AppDesign.Text.secondary)
                }
                .buttonStyle(.borderless)
                .padding(.top, AppDesign.Space.row)
            }
            .padding(AppDesign.Space.page)
        }
    }

    private func methodCard(way: LoginWay, badge: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: AppDesign.Space.content) {
                Image(systemName: way.symbol)
                    .font(AppDesign.Typography.title)
                    .foregroundStyle(AppDesign.Text.secondary)
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: AppDesign.Space.compact) {
                    HStack(spacing: AppDesign.Space.control) {
                        Text(way.title).font(AppDesign.Typography.headline)
                        if let badge {
                            Text(badge)
                                .font(AppDesign.Typography.metadata.weight(.semibold))
                                .padding(.horizontal, AppDesign.Space.control)
                                .padding(.vertical, AppDesign.Space.tight)
                                .background(AppDesign.accent.opacity(0.16))
                                .foregroundStyle(AppDesign.accent)
                                .clipShape(Capsule())
                        }
                        Spacer()
                    }
                    Text(way.help)
                        .font(AppDesign.Typography.caption)
                        .foregroundStyle(AppDesign.Text.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Image(systemName: "chevron.right")
                    .foregroundStyle(AppDesign.Text.secondary)
                    .font(AppDesign.Typography.caption)
            }
            .padding(AppDesign.Space.content)
            .frame(maxWidth: .infinity)
            .background(AppDesign.Surface.strongGroup, in: .rect(cornerRadius: AppDesign.Radius.card))
            .overlay(
                RoundedRectangle(cornerRadius: AppDesign.Radius.card)
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 2A: 브라우저에서 가져오기

    private var importingView: some View {
        VStack(spacing: AppDesign.Space.section) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text("찾는 중…")
                .font(AppDesign.Typography.body)
                .foregroundStyle(AppDesign.Text.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func candidatesView(_ candidates: [ClaudeBrowserImportedSession]) -> some View {
        ScrollView {
            VStack(spacing: AppDesign.Space.row) {
                Text("가져올 프로필을 고르세요")
                    .font(AppDesign.Typography.body)
                    .foregroundStyle(AppDesign.Text.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppDesign.Space.compact)

                ForEach(candidates) { candidate in
                    Button(action: { connect(candidate) }) {
                        HStack(spacing: AppDesign.Space.content) {
                            Image(systemName: "person.crop.circle")
                                .font(AppDesign.Typography.headline)
                                .foregroundStyle(AppDesign.accent)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: AppDesign.Space.micro) {
                                Text(candidate.readableProfileName)
                                    .font(AppDesign.Typography.body.weight(.semibold))
                                Text(candidate.sourceDetail)
                                    .font(AppDesign.Typography.metadata)
                                    .foregroundStyle(AppDesign.Text.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(AppDesign.Text.secondary)
                                .font(AppDesign.Typography.caption)
                        }
                        .padding(AppDesign.Space.content)
                        .background(
                            RoundedRectangle(cornerRadius: AppDesign.Radius.card)
                                .fill(AppDesign.Surface.strongGroup)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(AppDesign.Space.page)
        }
    }

    private func unavailableView(message: String) -> some View {
        VStack(spacing: AppDesign.Space.section) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(AppDesign.Typography.setupIcon)
                .foregroundStyle(AppDesign.Text.secondary)
            Text("\(familyName)에서 가져올 수 없습니다")
                .font(AppDesign.Typography.headline)
            Text(message)
                .font(AppDesign.Typography.body)
                .foregroundStyle(AppDesign.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, AppDesign.Space.page)
            HStack(spacing: AppDesign.Space.label) {
                // 가져올 수 없는 기본 브라우저를 열어도 로그인을 가져올 수 없다.
                if resolvedFamily != nil {
                    Button("\(familyName)에서 Claude 열기") {
                        openBrowserForClaude()
                    }
                }
                Button("다른 방법으로 로그인") { step = .methodSelection }
            }
            .padding(.top, AppDesign.Space.row)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var fullDiskAccessView: some View {
        VStack(alignment: .leading, spacing: AppDesign.Space.content) {
            Text("Safari에 저장된 로그인을 읽으려면 전체 디스크 접근 권한이 필요합니다")
                .font(AppDesign.Typography.headline)
            Label("설정 열기를 누르고 전체 디스크 접근 권한으로 들어갑니다.", systemImage: "1.circle")
            // Safari 파일을 읽으려 해도 macOS가 이 앱을 목록에 올리지 않는다(26.6, 27.3에서 확인).
            Label(
                "목록에서 \(AppDistribution.current.appName) 항목을 켭니다. 없으면 추가(+) 버튼으로 응용 프로그램 폴더에서 추가합니다.",
                systemImage: "2.circle")
            Label("macOS가 다시 열라고 하면 앱을 종료한 뒤 다시 엽니다.", systemImage: "3.circle")
            Text("이 권한을 주면 앱이 Mac의 모든 파일을 읽을 수 있습니다. 주지 않으려면 앱에서 로그인하세요.")
                .font(AppDesign.Typography.caption).foregroundStyle(AppDesign.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AppDesign.Space.label) {
                Button("설정 열기", action: SystemSettings.openFullDiskAccess).buttonStyle(.borderedProminent)
                Button("다시 확인") { startBrowserImport(family: resolvedFamily) }
                Button("앱에서 로그인") { startEmbeddedWeb() }
            }
        }
        .font(AppDesign.Typography.body)
        .padding(AppDesign.Space.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Step 2B: 임베드 웹뷰

    private var embeddedWebView: some View {
        ZStack {
            LoginWebView(
                onSessionKeyFound: { key in
                    activateEmbeddedSessionKey(key)
                },
                onError: { message in
                    embeddedErrorMessage = message
                },
                onStatusChanged: { status in
                    embeddedStatusMessage = status
                }
            )

            if isEmbeddedActivating {
                Color.black.opacity(0.25).ignoresSafeArea()
                ProgressView("확인 중…")
                    .padding(AppDesign.Space.page)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppDesign.Radius.card))
            }
        }
        .overlay(alignment: .bottom) {
            if let embeddedErrorMessage {
                HStack(spacing: AppDesign.Space.row) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(AppDesign.Text.warning)
                    Text(embeddedErrorMessage)
                        .font(AppDesign.Typography.caption)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("닫기") { self.embeddedErrorMessage = nil }
                        .font(AppDesign.Typography.caption)
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, AppDesign.Space.content)
                .padding(.vertical, AppDesign.Space.row)
                .background(Color.orange.opacity(0.16))
            } else if let embeddedStatusMessage {
                Text(embeddedStatusMessage)
                    .font(AppDesign.Typography.caption)
                    .foregroundStyle(AppDesign.Text.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppDesign.Space.content)
                    .padding(.vertical, AppDesign.Space.row)
                    .background(.bar)
            }
        }
    }

    // MARK: - Step 2C: 연결 확인

    private func activatingView(message: String) -> some View {
        VStack(spacing: AppDesign.Space.section) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text(message)
                .font(AppDesign.Typography.body)
                .foregroundStyle(AppDesign.Text.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, AppDesign.Space.page)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step 3: 결과

    private func successView(_ summary: ActivationSummary) -> some View {
        VStack(spacing: AppDesign.Space.section) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(AppDesign.Typography.successIcon)
                .foregroundStyle(Color.green)
            Text(summary.title)
                .font(AppDesign.Typography.headline.weight(.semibold))
            if let detail = summary.detail {
                Text(detail)
                    .font(AppDesign.Typography.body)
                    .foregroundStyle(AppDesign.Text.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, AppDesign.Space.page)
            }
            Button("완료", action: onClose)
                .controlSize(.large)
                .padding(.top, AppDesign.Space.row)
                .keyboardShortcut(.defaultAction)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background {
            // 취소 단추가 없어도 Esc로 닫는다.
            Button("닫기", action: onClose).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true)
        }
    }

    private func failureView(_ context: FailureContext) -> some View {
        VStack(spacing: AppDesign.Space.section) {
            Spacer()
            Image(systemName: "xmark.octagon.fill")
                .font(AppDesign.Typography.failureIcon)
                .foregroundStyle(Color.red)
            Text(context.message)
                .font(AppDesign.Typography.body)
                .foregroundStyle(AppDesign.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, AppDesign.Space.page)
            HStack(spacing: AppDesign.Space.label) {
                if let destination = context.retryDestination {
                    Button("다시 시도") { retry(to: destination) }
                        .keyboardShortcut(.defaultAction)
                }
                Button("다른 방법으로 로그인") { step = .methodSelection }
            }
            .padding(.top, AppDesign.Space.row)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Step transitions

    private func goBack() {
        taskScope.cancel()
        // 단순한 룰: 어디서든 뒤로 → 방법 선택. 사용자가 길을 잃지 않도록 단일 anchor 유지.
        step = .methodSelection
        embeddedErrorMessage = nil
        embeddedStatusMessage = nil
        isEmbeddedActivating = false
    }

    private func applyOpenIntent() {
        switch start {
        case .choose: break
        case .browser(let family): startBrowserImport(family: family)
        case .inApp: startEmbeddedWeb()
        case .sessionKey: step = .sessionKey
        }
    }

    /// family가 없으면 기본 브라우저, Claude 앱, 다른 브라우저 순으로 로그인이 있는 곳을 찾는다.
    private func startBrowserImport(family requested: ClaudeBrowserFamily? = nil) {
        embeddedErrorMessage = nil
        step = .importing
        taskScope.run {
            let work = Task.detached(priority: .userInitiated) {
                () -> (ClaudeBrowserFamily?, Result<ClaudeBrowserImportOutcome, Error>) in
                let family: ClaudeBrowserFamily
                if let requested {
                    family = requested
                } else if let finding = ClaudeBrowserLoginDetector.findLogin(), finding.presence != .absent {
                    family = finding.family
                } else {
                    // 로그인이 없다고 확인한 브라우저의 Keychain은 읽지 않는다.
                    let app = ClaudeBrowserLoginDetector.defaultBrowserApp()
                    let message = Self.noLoginMessage(
                        unsupportedDefault: ClaudeBrowserLoginDetector.unsupportedBrowserName(app: app))
                    return (
                        app.flatMap(ClaudeBrowserLoginDetector.family(ofApp:)), .success(.unavailable(message: message))
                    )
                }
                // 창을 닫았으면 Keychain 확인 창을 띄우지 않는다.
                guard !Task.isCancelled else { return (family, .failure(CancellationError())) }
                return (family, Result { try ClaudeBrowserLoginDetector.importer(for: family).attemptImport() })
            }
            return await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
        } apply: { result in
            resolvedFamily = result.0
            apply(result.1)
        }
    }

    nonisolated static func noLoginMessage(unsupportedDefault: String?) -> String {
        if let unsupportedDefault {
            return String(
                localized: "\(unsupportedDefault)에서는 로그인을 가져올 수 없고, Claude 앱과 다른 브라우저에서도 로그인을 찾지 못했습니다. 앱에서 로그인하세요.")
        }
        return String(localized: "기본 브라우저와 Claude 앱에서 Claude 로그인을 찾지 못했습니다. 브라우저에서 claude.ai에 로그인한 뒤 잠시 후 다시 시도하세요.")
    }

    @MainActor
    private func apply(_ outcome: Result<ClaudeBrowserImportOutcome, Error>) {
        switch outcome {
        case .success(.importedSession(let session)):
            connect(session)
        case .success(.importedSessionCandidates(let candidates)):
            if candidates.count == 1, let only = candidates.first {
                connect(only)
            } else {
                step = .candidates(candidates)
            }
        case .success(.unavailable(let message)):
            step = .unavailable(message: message)
        case .success(.needsFullDiskAccess):
            step = .fullDiskAccess
        case .failure(let error):
            step = .unavailable(message: error.localizedDescription)
        }
    }

    private func connect(_ session: ClaudeBrowserImportedSession) {
        let place =
            session.family == .claudeApp
            ? String(localized: "Claude 앱") : String(localized: "\(session.family.displayName) 프로필")
        step = .connecting
        runActivation(retryDestination: .browserImport) {
            let email = try await onSessionKey(session.sessionKey, .browser(session.family))
            return ActivationSummary(title: String(localized: "\(place) 로그인을 연결했습니다"), detail: email)
        }
    }

    private func startEmbeddedWeb() {
        embeddedErrorMessage = nil
        embeddedStatusMessage = nil
        step = .embeddedWeb
    }

    private func activateEmbeddedSessionKey(_ key: String) {
        guard !isEmbeddedActivating else { return }
        isEmbeddedActivating = true
        runActivation(retryDestination: .embeddedWeb) {
            let email = try await onSessionKey(key, .inApp)
            return ActivationSummary(title: String(localized: "claude.ai 로그인을 연결했습니다"), detail: email)
        }
    }

    private var sessionKeyView: some View {
        VStack(alignment: .leading, spacing: AppDesign.Space.content) {
            Text("claude.ai 쿠키의 sessionKey 값을 붙여 넣으세요.")
                .font(AppDesign.Typography.body)
                .foregroundStyle(AppDesign.Text.secondary)
            SecureField("sk-ant-sid...", text: $sessionKey)
                .textFieldStyle(.roundedBorder)
                .onSubmit(activateSessionKey)
            Button("연결", action: activateSessionKey)
                .keyboardShortcut(.defaultAction)
                .disabled(ClaudeSessionKey.normalize(sessionKey).isEmpty)
            Spacer()
        }
        .padding(AppDesign.Space.page)
    }

    private func activateSessionKey() {
        let key = ClaudeSessionKey.normalize(sessionKey)
        guard !key.isEmpty else { return }
        step = .sessionKeyConnecting
        runActivation(retryDestination: .sessionKey) {
            let email = try await onSessionKey(key, .sessionKey)
            sessionKey = ""
            return ActivationSummary(title: String(localized: "claude.ai 로그인을 연결했습니다"), detail: email)
        }
    }

    private func runActivation(
        retryDestination: RetryDestination, operation: @escaping @MainActor () async throws -> ActivationSummary
    ) {
        taskScope.run {
            do { return Result<ActivationSummary, Error>.success(try await operation()) } catch {
                return Result<ActivationSummary, Error>.failure(error)
            }
        } apply: { result in
            isEmbeddedActivating = false
            switch result {
            case .success(let summary): step = .success(summary)
            case .failure(is CancellationError): step = .methodSelection
            case .failure(let error):
                step = .failure(FailureContext(message: error.localizedDescription, retryDestination: retryDestination))
            }
        }
    }

    /// failure 화면에서 "다시 시도" 클릭 시, 어디로 돌려보낼지 결정하고 진입 부수효과를 발동한다.
    private func retry(to destination: RetryDestination) {
        switch destination {
        case .browserImport:
            startBrowserImport(family: resolvedFamily)
        case .embeddedWeb:
            startEmbeddedWeb()
        case .sessionKey:
            step = .sessionKey
        }
    }

    private func openBrowserForClaude() {
        let targetURL = URL(string: "https://claude.ai/settings/usage")!
        let family = resolvedFamily
        if let appURL = family?.bundleIdentifiers.lazy.compactMap({
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }).first {
            NSWorkspace.shared.open(
                [targetURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        NSWorkspace.shared.open(targetURL)
    }
}
