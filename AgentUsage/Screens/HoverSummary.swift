import SwiftUI

/// 메뉴바에 마우스를 올리면 보이는 요약. 메뉴바에 있는 계정마다 한 줄이고, 알릴 것이 있을 때만 줄이 는다.
struct HoverSummary: View {
    let rows: [AccountRow]
    let preferences: AppPreferences
    var issues: [UsageService: ServiceIssue] = [:]

    private var columns: [AppPreferences.ScreenItem] {
        [.fiveHour, .weekly].filter(preferences.popoverItems.contains)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Space.compact) {
            Grid(alignment: .leading, horizontalSpacing: AppDesign.Space.label, verticalSpacing: 3) {
                ForEach(rows.filter(\.isInMenuBar)) { line($0) }
            }
            ForEach(UsageService.allCases.filter { issues[$0] != nil }, id: \.self) { service in
                WidthLimit(width: 300) {
                    Label(issues[service]?.line(for: service) ?? "", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(AppDesign.Text.warning)
                        .lineLimit(2)
                }
            }
        }
        .font(AppDesign.Typography.metadata)
        .padding(.horizontal, AppDesign.Space.label)
        .padding(.vertical, AppDesign.Space.row)
        .fixedSize()
    }

    @ViewBuilder
    private func line(_ row: AccountRow) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            HStack(spacing: AppDesign.Space.heading) {
                ServiceLogo(service: row.account.service, size: 12).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                Text(row.account.name)
                    .font(AppDesign.Typography.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 170, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
            }
            ForEach(columns, id: \.self) { column in
                if let gauge = column == .fiveHour ? row.fiveHour : row.weekly { value(gauge) } else { Text("") }
            }
        }
        if let note = row.summaryNote {
            GridRow {
                Text(note.text)
                    .foregroundStyle(note.isWarning ? AnyShapeStyle(AppDesign.Text.warning) : AnyShapeStyle(AppDesign.Text.label))
                    .padding(.leading, 12 + AppDesign.Space.heading)
                    .gridCellColumns(columns.count + 1)
            }
        }
    }

    private func value(_ gauge: Gauge) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(gauge.shortTitle).foregroundStyle(AppDesign.Text.label)
            PercentText(gauge: gauge)
            Text(gauge.resetOrReason).foregroundStyle(AppDesign.Text.label)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// 글이 짧으면 글의 너비, 길면 `width`에서 줄을 바꾼 크기가 된다.
/// `frame(maxWidth:)`는 너비를 정하지 않고 재면 높이를 한 줄로 답해, 접힌 줄이 창 밖으로 나간다.
private struct WidthLimit: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first.map { $0.sizeThatFits(limited($0)) } ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first.map { $0.place(at: bounds.origin, proposal: limited($0)) }
    }

    private func limited(_ subview: LayoutSubview) -> ProposedViewSize {
        ProposedViewSize(width: min(subview.sizeThatFits(.unspecified).width, width), height: nil)
    }
}
