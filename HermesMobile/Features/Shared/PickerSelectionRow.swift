import SwiftUI

struct PickerSelectionRow: View {
    let title: String
    var details: String?
    var detailsLineLimit = 2
    var providerID: String?
    var badge: String?
    let isSelected: Bool
    var isBusy = false
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if ProviderGlyphKind.resolve(providerID: providerID) != nil {
                    ProviderGlyph(providerID: providerID)
                        .frame(width: 17, height: 17)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: title)
                            .font(AppFont.body())
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                        if let badge {
                            badgeLabel(badge)
                        }
                    }

                    if let details {
                        Text(verbatim: details)
                            .font(AppFont.caption())
                            .foregroundStyle(isSelected ? Color(.appCanvas).opacity(0.7) : Color(.appTextSecondary))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? detailsLineLimit : 1)
                    }
                }

                Spacer(minLength: 0)

                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(isSelected ? Color(.appCanvas) : Color(.appText))
                } else if isSelected {
                    Image(systemName: "checkmark")
                        .font(AppFont.body(weight: .semibold))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: PickerRowMetrics.minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pickerSelectionPill(isSelected: isSelected)
        .accessibilityLabel([title, details].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(badge ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func badgeLabel(_ badge: String) -> some View {
        Text(verbatim: badge)
            .font(AppFont.caption2(weight: .semibold))
            .foregroundStyle(isSelected ? Color(.appCanvas) : Color.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                isSelected ? Color(.appCanvas).opacity(0.22) : Color.accentColor.opacity(0.12),
                in: Capsule(style: .continuous)
            )
    }
}
