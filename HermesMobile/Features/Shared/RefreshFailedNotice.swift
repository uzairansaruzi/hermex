import SwiftUI

struct RefreshFailedNotice: View {
    let message: LocalizedStringKey
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(AppFont.caption())
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)

                Text(message)
                    .font(AppFont.footnote(weight: .medium))
                    .foregroundStyle(.appPrimary)
                    .multilineTextAlignment(.leading)
            }

            if let detail {
                Text(verbatim: detail)
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(2)
            }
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
