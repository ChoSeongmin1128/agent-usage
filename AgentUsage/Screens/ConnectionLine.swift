import SwiftUI

/// 연결하면 사용량이 나올 서비스나 계정 한 줄. 팝오버와 설정이 함께 쓴다.
struct ConnectionLine: View {
    let service: UsageService
    let title: String
    let detail: String
    let action: String
    var isProminent = true
    let onConnect: () -> Void
    /// 숨길 수 있을 때만 있다.
    var onHide: (() -> Void)?

    var body: some View {
        HStack(spacing: AppDesign.Space.row) {
            ServiceLogo(service: service, size: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(AppDesign.Typography.body.weight(.medium))
                Text(detail).font(AppDesign.Typography.metadata).foregroundStyle(AppDesign.Text.label)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .help(title)
            Spacer(minLength: 0)
            HStack(spacing: AppDesign.Space.compact) {
                connect
                if let onHide { Button("숨기기", action: onHide).accessibilityLabel("\(title) 숨기기") }
            }
            .controlSize(.small)
            .fixedSize()
        }
        .frame(height: AppDesign.Control.settingsDetailRowHeight)
    }

    @ViewBuilder
    private var connect: some View {
        let button = Button(action, action: onConnect).accessibilityLabel("\(title) \(action)")
        if isProminent { button.buttonStyle(.borderedProminent) } else { button }
    }
}

extension ConnectionLine {
    /// 찾은 로그인이 없는 서비스
    init(
        missing service: UsageService, isProminent: Bool = true, onConnect: @escaping () -> Void,
        onHide: (() -> Void)? = nil
    ) {
        self.init(
            service: service, title: service.displayName, detail: String(localized: "로그인 안 됨"),
            action: String(localized: "로그인"), isProminent: isProminent,
            onConnect: onConnect, onHide: onHide)
    }
}
