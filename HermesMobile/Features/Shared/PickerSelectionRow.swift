import SwiftUI

struct PickerSelectionRow: View {
    let title: String
    var details: String?
    var detailsLineLimit = 2
    var providerID: String?
    let isSelected: Bool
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
                    Text(verbatim: title)
                        .font(AppFont.body())
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

                    if let details {
                        Text(verbatim: details)
                            .font(AppFont.caption())
                            .foregroundStyle(isSelected ? Color(.appCanvas).opacity(0.7) : Color(.appTextSecondary))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? detailsLineLimit : 1)
                    }
                }

                Spacer(minLength: 0)

                if isSelected {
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
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
