import SwiftUI

struct LoginLineActions {
    var openBrowser: (UsageService) -> Void = { _ in }
    var copyLink: (UsageService) -> Void = { _ in }
    var send: (String, UsageService) -> Void = { _, _ in }
    var showWays: (UsageService) -> Void = { _ in }
    var choose: (LoginWay, UsageService) -> Void = { _, _ in }
    var retry: (UsageService) -> Void = { _ in }
    var cancel: (UsageService) -> Void = { _ in }
}

/// 계정 표의 줄 안에서 하는 로그인. 끝나면 그 자리가 계정이 된다.
struct LoginLine: View {
    let line: AccountLogins.Line
    /// 다시 로그인하는 계정의 이름
    let name: String?
    let actions: LoginLineActions

    @State private var code = ""
    @State private var isCopied = false

    private var service: UsageService { line.service }

    var body: some View {
        let text = UsageRules.signInText(line, name: name)
        VStack(alignment: .leading, spacing: AppDesign.Space.row) {
            HStack(spacing: AppDesign.Space.label) {
                AccountRing(service: service, gauge: nil, isBusy: isBusy)
                VStack(alignment: .leading, spacing: 1) {
                    Text(text.title).font(AppDesign.Typography.body.weight(.medium)).truncationMode(.middle).lineLimit(
                        1)
                    Text(text.detail)
                        .font(AppDesign.Typography.metadata)
                        .foregroundStyle(isFailed ? AppDesign.Text.warning : AppDesign.Text.label)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.vertical, AppDesign.Space.row)
                Spacer(minLength: AppDesign.Space.row)
                HStack(spacing: AppDesign.Space.control) {
                    buttons
                    Button {
                        actions.cancel(service)
                    } label: {
                        Image(systemName: "xmark").foregroundStyle(AppDesign.Text.label).padding(
                            AppDesign.Space.compact
                        ).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("취소")
                    .accessibilityLabel("\(text.title) 취소")
                }
                .fixedSize()
            }
            .frame(minHeight: AccountLine.height)
            if line.stage == .choosing { ways }
            if case .waiting(_, true, true) = line.stage { codeField }
        }
        .padding(.horizontal, AppDesign.Space.content)
        .padding(.bottom, needsRoom ? AppDesign.Space.content : 0)
        .accessibilityElement(children: .contain)
    }

    private var needsRoom: Bool {
        if case .waiting(_, true, true) = line.stage { return true }
        return line.stage == .choosing
    }

    private var isFailed: Bool { if case .failed = line.stage { true } else { false } }

    private var isBusy: Bool {
        if case .waiting(_, let isOpen, _) = line.stage { return isOpen }
        return line.isRunning
    }

    @ViewBuilder
    private var buttons: some View {
        switch line.stage {
        case .waiting(_, let isOpen, _):
            others
            Button {
                actions.copyLink(service)
                isCopied = true
            } label: {
                Image(systemName: isCopied ? "checkmark" : "link")
            }
            .help(isCopied ? String(localized: "복사함") : String(localized: "링크 복사. 다른 브라우저나 프로필에서 열 수 있습니다."))
            .accessibilityLabel(isCopied ? String(localized: "로그인 링크 복사함") : String(localized: "로그인 링크 복사"))
            if isOpen {
                Button("다시 열기") { actions.openBrowser(service) }
            } else {
                Button("브라우저 열기") { actions.openBrowser(service) }.buttonStyle(.borderedProminent)
            }
        case .failed:
            others
            Button("다시 시도") { actions.retry(service) }.buttonStyle(.borderedProminent)
        case .choosing, .starting, .installing, .checking: EmptyView()
        }
    }

    /// 다른 방법이 하나뿐이면 그것을 바로 고른다.
    @ViewBuilder
    private var others: some View {
        let ways = line.otherWays
        if ways.count == 1 {
            Button(ways[0].title) { actions.choose(ways[0], service) }.buttonStyle(.borderless).foregroundStyle(
                AppDesign.Text.label)
        } else if ways.count > 1 {
            Button("다른 방법") { actions.showWays(service) }.buttonStyle(.borderless).foregroundStyle(AppDesign.Text.label)
        }
    }

    private var ways: some View {
        HStack(spacing: AppDesign.Space.row) {
            ForEach(line.ways, id: \.self) { way in
                Button {
                    actions.choose(way, service)
                } label: {
                    VStack(spacing: AppDesign.Space.control) {
                        Image(systemName: way.symbol).font(AppDesign.Typography.headline).frame(height: 20)
                        Text(way.title).font(AppDesign.Typography.metadata).multilineTextAlignment(.center).lineLimit(2)
                            .padding(.horizontal, AppDesign.Space.row)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 62)
                    .background(AppDesign.Surface.track, in: .rect(cornerRadius: AppDesign.Radius.card))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(way.help)
            }
        }
    }

    private var codeField: some View {
        HStack(spacing: AppDesign.Space.control) {
            TextField("코드", text: $code).textFieldStyle(.roundedBorder).onSubmit(send)
            Button("확인", action: send).disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.leading, AccountRing.size + AppDesign.Space.label)
    }

    private func send() {
        actions.send(code.trimmingCharacters(in: .whitespacesAndNewlines), service)
        code = ""
    }
}

extension LoginWay {
    var title: String {
        switch self {
        case .cli: String(localized: "브라우저로 로그인")
        case .web(.browser): String(localized: "브라우저에서 가져오기")
        case .web(.inApp), .web(.choose): String(localized: "앱에서 로그인")
        case .web(.sessionKey): String(localized: "세션 키 입력")
        case .folder: String(localized: "폴더에서 추가")
        }
    }

    var help: String {
        switch self {
        case .cli: String(localized: "Claude Code로 새로 로그인합니다.")
        case .web(.browser): String(localized: "브라우저나 Claude 앱에 있는 로그인을 가져옵니다. macOS가 암호를 물을 수 있습니다.")
        case .web(.inApp), .web(.choose): String(localized: "이 앱의 창에서 claude.ai에 로그인합니다.")
        case .web(.sessionKey): String(localized: "claude.ai 쿠키의 sessionKey 값을 넣습니다.")
        case .folder: String(localized: "다른 폴더에 있는 CLI 로그인을 추가합니다.")
        }
    }

    var symbol: String {
        switch self {
        case .cli: "safari"
        case .web(.browser): "square.and.arrow.down"
        case .web(.inApp), .web(.choose): "macwindow"
        case .web(.sessionKey): "key"
        case .folder: "folder"
        }
    }
}
