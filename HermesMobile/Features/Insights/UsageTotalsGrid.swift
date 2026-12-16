import SwiftUI

struct UsageTotalsGrid: View {
    let cells: [UsageTotalsCell]

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var minimumCellWidth: CGFloat = 135

    var body: some View {
        let sizing: GridItem.Size = dynamicTypeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: minimumCellWidth)
        let columns = [GridItem(sizing, spacing: 16, alignment: .topLeading)]
        SectionCard(title: String(localized: "Totals")) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ForEach(cells) { cell in
                    UsageMetricCell(cell: cell)
                }
            }
        }
    }
}

private struct UsageMetricCell: View {
    let cell: UsageTotalsCell

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(cell.label)
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)

            Text(cell.value)
                .font(AppFont.title3(weight: .semibold))
                .monospacedDigit()
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            if let detail = cell.detail {
                Text(detail)
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
