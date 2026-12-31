import SwiftUI

/// 메뉴바에 보일 서비스 하나. 고른 계정의 값과, 켜 두었으면 나머지 계정의 작은 막대를 그린다.
struct MenuBarContent: View {
    let rows: [AccountRow]
    let preferences: AppPreferences

    var body: some View {
        let selected = rows.filter(\.isInMenuBar)
        // 아이콘이 없으면 어디서 다음 서비스가 시작하는지 간격으로만 안다.
        HStack(spacing: preferences.showsServiceIconsInMenuBar ? 7 : 12) {
            // 모두 로그인이 풀려도 누를 곳은 남긴다.
            if selected.isEmpty {
                Image(systemName: "gauge.with.dots.needle.50percent").font(.system(size: 13, weight: .medium))
            }
            ForEach(selected) { row in
                let others = rows.filter { $0.account.service == row.account.service && $0.id != row.id }
                MenuBarAccount(
                    row: row, others: preferences.showsOtherAccountsInMenuBar ? others : [], preferences: preferences)
            }
        }
        .frame(height: 22)
        .fixedSize()
    }

    /// 화면을 보지 않고도 알 수 있게 읽어 주는 글
    static func spoken(_ rows: [AccountRow]) -> String {
        let selected = rows.filter(\.isInMenuBar)
        return selected.isEmpty ? String(localized: "연결된 계정 없음") : selected.map(\.bar.spoken).joined(separator: ". ")
    }
}

struct MenuBarAccount: View {
    let row: AccountRow
    var others: [AccountRow] = []
    let preferences: AppPreferences
    @Environment(\.colorScheme) private var scheme

    private static let font = AppDesign.Typography.text(12, .medium).monospacedDigit()

    var body: some View {
        HStack(spacing: 5) {
            if preferences.showsServiceIconsInMenuBar { ServiceLogo(service: row.account.service, size: 14) }
            gauge
            if row.staleReason != nil {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.orange)
            }
            if preferences.showsResetInMenuBar, let reset = row.bar.reset { Text(reset).font(Self.font) }
            if let credits = row.bar.credits {
                Text(credits.text).font(Self.font).foregroundStyle(
                    credits.expiresSoon ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            }
            if !others.isEmpty {
                HStack(spacing: 1.5) { ForEach(others) { OtherAccountBar(bar: $0.bar) } }
            }
        }
    }

    private var gauges: [Gauge] { row.bar.gauges }

    @ViewBuilder
    private var gauge: some View {
        if gauges.isEmpty {
            Text("-").font(Self.font)
        } else {
            switch preferences.menuBarShape {
            case .number: number
            case .battery: battery
            case .ring: ring
            }
        }
    }

    private func number(_ gauge: Gauge, size: CGFloat) -> some View {
        Text(gauge.percent)
            .font(AppDesign.Typography.text(size, .semibold).monospacedDigit())
            .foregroundStyle(MenuBarColor.text(gauge, isBlocked: row.bar.isBlocked, scheme: scheme))
    }

    @ViewBuilder
    private var number: some View {
        if gauges.count == 1 {
            number(gauges[0], size: 12)
        } else {
            VStack(alignment: .trailing, spacing: -1.5) { ForEach(gauges) { number($0, size: 9) } }
        }
    }

    @ViewBuilder
    private var battery: some View {
        if gauges.count == 1 {
            // 숫자가 채운 곳과 빈 곳에 걸쳐도 한 색으로 읽히게 어두운 메뉴바에서는 빈 곳을 밝게 한다.
            let track = scheme == .dark ? 0.5 : 0.3
            HStack(spacing: MacBattery.gap) {
                ZStack {
                    fill(gauges[0], track: track).clipShape(MacBattery.shape)
                    Text(gauges[0].number)
                        .font(AppDesign.Typography.text(10.5, .semibold).monospacedDigit())
                        .foregroundStyle(.black.opacity(0.82))
                }
                .frame(width: MacBattery.size.width, height: MacBattery.size.height)
                .overlay {
                    if row.bar.isBlocked { MacBattery.shape.strokeBorder(MenuBarColor.blocked, lineWidth: 1) }
                }
                MacBattery.cap.fill(.primary.opacity(track)).frame(
                    width: MacBattery.capSize.width, height: MacBattery.capSize.height)
            }
        } else {
            VStack(spacing: 2.5) {
                ForEach(gauges) { gauge in
                    fill(gauge).clipShape(.capsule).frame(width: 24, height: 5)
                        .overlay {
                            if row.bar.isBlocked { Capsule().strokeBorder(MenuBarColor.blocked, lineWidth: 1) }
                        }
                }
            }
        }
    }

    private func fill(_ gauge: Gauge, track: Double = 0.22) -> some View {
        GeometryReader { geometry in
            Rectangle().fill(.primary.opacity(track))
            Rectangle().fill(MenuBarColor.gauge(gauge)).frame(width: geometry.size.width * (gauge.fill ?? 0))
        }
    }

    private var ring: some View {
        ZStack {
            ForEach(Array(gauges.enumerated()), id: \.element.id) { index, gauge in
                let size: CGFloat = index == 0 ? 14 : 7
                let width: CGFloat = index == 0 ? 2.2 : 1.8
                Circle().stroke(.primary.opacity(0.22), lineWidth: width).frame(width: size, height: size)
                Circle().trim(from: 0, to: gauge.fill ?? 0)
                    .stroke(MenuBarColor.gauge(gauge), style: .init(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: size, height: size)
                if row.bar.isBlocked {
                    Circle().stroke(MenuBarColor.blocked, lineWidth: width).frame(width: size, height: size)
                }
            }
        }
        .frame(width: 17, height: 17)
    }
}

/// 메뉴바에 나란히 놓이는 macOS 27 배터리에서 잰 크기와 모양
private enum MacBattery {
    static let size = CGSize(width: 23, height: 12)
    static let gap: CGFloat = 1
    static let capSize = CGSize(width: 1.5, height: 4)
    static let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
    static let cap = UnevenRoundedRectangle(bottomTrailingRadius: 1.5, topTrailingRadius: 1.5)
}

/// 다른 계정이 남았는지만 보인다. 순서는 팝오버와 같다.
struct OtherAccountBar: View {
    let bar: AccountRow.Bar

    var body: some View {
        ZStack(alignment: .bottom) {
            Capsule().fill(.primary.opacity(0.22))
            if !bar.isBlocked, let gauge = bar.tightest, let fill = gauge.fill {
                Capsule().fill(MenuBarColor.gauge(gauge)).frame(height: max(3.5, 13 * fill))
            }
            if bar.isBlocked { Capsule().strokeBorder(MenuBarColor.blocked, lineWidth: 1) }
        }
        .frame(width: 3.5, height: 13)
    }
}

enum MenuBarColor {
    static let blocked = adaptive(light: 0xB12D3B, dark: 0xFF646C)
    private static let blockedText = adaptive(light: 0xB12D3B, dark: 0xFF8189)

    static func gauge(_ gauge: Gauge) -> Color { gauge.level == .exhausted ? .gray : gauge.level.color }

    static func text(_ gauge: Gauge, isBlocked: Bool, scheme: ColorScheme) -> Color {
        isBlocked ? blockedText : AppDesign.Text.status(Self.gauge(gauge), scheme: scheme)
    }

    private static func adaptive(light: Int, dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(
                srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1)
        }
        return Color(
            nsColor: NSColor(name: nil) {
                $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? color(dark) : color(light)
            })
    }
}
