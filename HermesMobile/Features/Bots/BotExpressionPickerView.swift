import SwiftUI

@MainActor struct BotExpressionPickerView: View {
    let name: String
    let appearance: BotProfileAppearance
    let onPick: (BotAvatarExpression) -> Void

    @ScaledMetric(relativeTo: .caption) private var columnWidth: CGFloat = 76
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var selected: BotAvatarExpression { BotAvatarExpression.resolve(appearance.expression) }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                BotAnimatedFaceView(name: name, appearance: appearance, size: 132)
                    .padding(.top, 20)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(selected.localizedName)
                let column = GridItem(.adaptive(minimum: min(180, max(72, columnWidth))), spacing: 10)
                LazyVGrid(columns: [column], spacing: 10) {
                    ForEach(BotAvatarExpression.allCases) { expression in
                        Button { onPick(expression) } label: {
                            VStack(spacing: 4) {
                                BotAvatarMarkView(name: name, appearance: appearance(expression), size: 52)
                                Text(expression.localizedName).font(AppFont.caption(weight: .medium))
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(.vertical, 10).padding(.horizontal, 4)
                            .frame(maxWidth: .infinity, minHeight: 94)
                            .background(Color(.appSurface), in: .rect(cornerRadius: 14))
                            .overlay {
                                if selected == expression {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.tint, lineWidth: 2)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(expression.localizedName)
                        .accessibilityAddTraits(selected == expression ? .isSelected : [])
                    }
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .appCanvas))
        .themedPageBackground()
        .navigationTitle("Expression")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func appearance(_ expression: BotAvatarExpression) -> BotProfileAppearance {
        var appearance = appearance
        appearance.expression = expression.rawValue
        return appearance
    }
}
