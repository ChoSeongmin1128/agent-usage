import SwiftUI

struct ServiceLogo: View {
    let service: UsageService
    var size: CGFloat = 16

    var body: some View {
        // `NSImage`로 넣으면 앱의 밝기를 따라, 메뉴바의 밝기가 다를 때 로고가 묻힌다.
        Image(Self.assetName(service))
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel(service.displayName)
    }

    nonisolated static func assetName(_ service: UsageService) -> String {
        switch service {
        case .claude: "ProviderClaudeIcon"
        case .codex: "ProviderCodexIcon"
        case .antigravity: "ProviderAntigravityIcon"
        }
    }
}

extension Gauge.Level {
    var color: Color {
        switch self {
        case .unknown: .secondary
        case .plenty: .green
        case .caution: .yellow
        case .warning: .orange
        case .critical, .exhausted: .red
        }
    }
}

/// 사용량 막대. 세로 바는 한도 기간이 얼마나 지났는지를 같은 기준으로 보인다.
struct UsageBar: View {
    let gauge: Gauge
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            let markerWidth: CGFloat = height >= 6 ? 2.5 : 2
            ZStack(alignment: .leading) {
                Capsule().fill(AppDesign.Surface.track).frame(height: height)
                if let fill = gauge.fill {
                    Capsule().fill(gauge.level.color).frame(width: geometry.size.width * fill, height: height)
                }
                if let pace = gauge.pace {
                    RoundedRectangle(cornerRadius: markerWidth / 2)
                        .fill(AppDesign.Surface.paceMarker)
                        .frame(width: markerWidth, height: height + 4)
                        .offset(x: (geometry.size.width - markerWidth) * pace)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: height + 4)
        .accessibilityHidden(true)
    }
}

struct PercentText: View {
    let gauge: Gauge
    var font = AppDesign.Typography.compactMetricValue
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(gauge.percent)
            .font(font.monospacedDigit())
            .foregroundStyle(AppDesign.Text.status(gauge.level.color, scheme: scheme))
            .lineLimit(1)
            .fixedSize()
    }
}

/// 계정 이름. 누르면 메뉴바에 그 계정을 보인다.
struct AccountChip: View {
    let row: AccountRow
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: AppDesign.Space.control) {
            Button(action: onSelect) {
                Text(row.account.name)
                    .font(AppDesign.Typography.caption.weight(row.isInMenuBar ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, AppDesign.Space.control)
                    .frame(height: 20)
                    .background(
                        .primary.opacity(row.isInMenuBar ? 0.22 : 0.06),
                        in: .rect(cornerRadius: AppDesign.Radius.control)
                    )
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(row.selectionHelp)
            .accessibilityAddTraits(row.isInMenuBar ? .isSelected : [])
            Spacer(minLength: 0)
            if let note = row.note {
                Text(note)
                    .font(AppDesign.Typography.metadata)
                    .foregroundStyle(AppDesign.Text.label)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }
}

extension AccountRow {
    /// 이름이 잘려도 어느 계정인지 알 수 있게 이름을 모두 쓴다.
    var selectionHelp: String {
        "\(account.name)\n" + (isInMenuBar ? String(localized: "메뉴바에 보이는 계정") : String(localized: "메뉴바에 이 계정을 보이기"))
    }
}

struct ToolbarIcon: View {
    let symbol: String
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(AppDesign.Typography.icon)
                .frame(width: AppDesign.Control.compactHitSize, height: AppDesign.Control.compactHitSize)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(isOn ? AppDesign.accent : .secondary)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
