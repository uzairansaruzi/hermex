import SwiftUI

struct TaskRecentRunRowView: View {
    let completion: CronRecentCompletion

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let status = statusPresentation
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: status.symbol)
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(status.color)
                .accessibilityHidden(true)

            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(completion.displayName)
                        .font(AppFont.subheadline())
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    if [.stopped, .deliveryFailed, .deliveryQueued].contains(completion.outcome) {
                        Text(status.word)
                            .font(AppFont.footnote())
                            .foregroundStyle(.appSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(relativeTime)
                    .font(AppFont.footnote())
                    .monospacedDigit()
                    .foregroundStyle(.appSecondary)
                    .layoutPriority(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [completion.displayName, status.word, relativeTime].joined(separator: ", ")))
    }

    private var relativeTime: String {
        completion.completedAt.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
    }

    private var statusPresentation: (word: String, symbol: String, color: Color) {
        switch completion.outcome {
        case .completed: (String(localized: "Completed"), "checkmark.circle", .green)
        case .failed: (String(localized: "Failed"), "exclamationmark.circle.fill", .red)
        case .deliveryFailed: (String(localized: "Delivery failed"), "paperplane", .orange)
        case .deliveryQueued: (String(localized: "Delivery queued"), "clock", Color(.appTextSecondary))
        case .stopped: (String(localized: "Stopped"), "stop.circle", Color(.appTextSecondary))
        case .unknown: (String(localized: "Unknown Status"), "questionmark.circle", Color(.appTextSecondary))
        }
    }
}
