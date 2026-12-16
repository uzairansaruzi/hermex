import SwiftUI

struct ProviderLimitsSection: View {
    let cards: [ProviderLimitCard]
    let isLoading: Bool
    let refreshFailed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Limits")
                .font(AppFont.title3(weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 4)

            if refreshFailed, !cards.isEmpty {
                refreshFailureNotice
            }

            if !cards.isEmpty {
                ForEach(cards) { card in
                    ProviderLimitsCard(card: card)
                }
            } else if isLoading {
                ProviderLimitsPlaceholderCard()
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: cards)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: refreshFailed)
    }

    private var refreshFailureNotice: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(AppFont.caption())
                .foregroundStyle(.orange)
                .accessibilityHidden(true)

            Text("Couldn't refresh limits. Showing the last values loaded.")
                .font(AppFont.footnote(weight: .medium))
                .foregroundStyle(.appPrimary)
                .multilineTextAlignment(.leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.14))
        )
        .accessibilityElement(children: .combine)
    }
}

private struct ProviderLimitsPlaceholderCard: View {
    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                Text(verbatim: "Provider")
                    .font(AppFont.headline())
                    .foregroundStyle(.appPrimary)
                row
                row
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .redacted(reason: .placeholder)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Limits"))
        .accessibilityValue(Text("Loading"))
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "Session")
                    .font(AppFont.subheadline())

                Spacer(minLength: 8)

                Text(verbatim: "100% left")
                    .font(AppFont.subheadline(weight: .semibold))
            }

            Text(verbatim: "Resets in 12h 00m")
                .font(AppFont.caption())
            ProviderLimitBar(fraction: 0, tint: .normal)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ProviderLimitsCard: View {
    let card: ProviderLimitCard

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var minimumRowWidth: CGFloat = 240

    var body: some View {
        let now = Date()
        let sizing: GridItem.Size = card.rows.count > 1 && !dynamicTypeSize.isAccessibilitySize
            ? .adaptive(minimum: minimumRowWidth)
            : .flexible()

        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                header(now: now)
                LazyVGrid(columns: [GridItem(sizing, spacing: 20, alignment: .topLeading)], spacing: 14) {
                    ForEach(card.rows) { row in
                        ProviderLimitRowView(row: row, now: now)
                    }
                }
            }
        }
    }

    private func header(now: Date) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                provider
                Spacer(minLength: 0)
                updatedTime(now)
            }
            VStack(alignment: .leading, spacing: 3) {
                provider
                updatedTime(now)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var provider: some View {
        Text(card.title)
            .font(AppFont.headline())
        if let plan = card.plan {
            Text(plan)
                .font(AppFont.footnote())
                .foregroundStyle(.appSecondary)
        }
    }

    @ViewBuilder
    private func updatedTime(_ now: Date) -> some View {
        if let updated = providerLimitUpdatedText(card.updatedAt, now: now) {
            Text(updated)
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
        }
    }
}

private struct ProviderLimitRowView: View {
    let row: ProviderLimitRow
    let now: Date

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let resetText = providerLimitResetText(row.resetAt, now: now)

        VStack(alignment: .leading, spacing: 5) {
            amountRow

            if let detail = resetText ?? row.note {
                Text(detail)
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
            }

            if let fraction = row.fraction {
                ProviderLimitBar(fraction: fraction, tint: tint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private var amountRow: some View {
        let label = Text(row.label)
            .font(AppFont.subheadline())
            .foregroundStyle(.appPrimary)

        let amount = Group {
            if let amount = row.amount {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if tint != .normal {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(AppFont.caption())
                            .foregroundStyle(tint.color)
                    }
                    Text(amount)
                        .font(AppFont.subheadline(weight: .semibold))
                        .monospacedDigit()
                }
                .layoutPriority(1)
            }
        }

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                label
                amount
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                label
                Spacer(minLength: 8)
                amount
            }
        }
    }

    private var tint: ProviderLimitTint {
        providerLimitTint(remainingPercent: row.remainingPercent)
    }

    private var accessibilityLabel: String {
        [
            row.label,
            row.amount,
            providerLimitResetText(row.resetAt, now: now, width: .wide) ?? row.note
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }
}

private struct ProviderLimitBar: View {
    let fraction: Double
    let tint: ProviderLimitTint

    var body: some View {
        Capsule()
            .fill(Color(.appFillTertiary))
            .frame(height: 6)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(tint.color)
                        .frame(width: proxy.size.width * min(max(fraction, 0), 1))
                }
            }
            .accessibilityHidden(true)
    }
}

private extension ProviderLimitTint {
    var color: Color {
        switch self {
        case .normal:
            .accentColor
        case .warning:
            .orange
        case .critical:
            .red
        }
    }
}
