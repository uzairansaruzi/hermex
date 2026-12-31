import SwiftUI

struct AppFilterStrip<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    let pick: (Option) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(options, id: \.self) { option in
                        AppFilterChip(title: title(option), isSelected: selection == option) {
                            pick(option)
                        }
                        .id(option)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: selection, initial: true) { _, selected in
                proxy.scrollTo(selected)
            }
        }
    }
}

struct AppFilterBar<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(options, id: \.self) { option in
                    let selected = option == selection
                    Button {
                        selection = option
                    } label: {
                        Text(title(option))
                            .font(AppFont.subheadline(weight: selected ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(selected ? .appPrimary : .appSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(selected ? Color(.appFillSecondary) : .clear, in: Capsule())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            Menu {
                Picker("Filter", selection: $selection) {
                    ForEach(options, id: \.self) { option in
                        Text(title(option)).tag(option)
                    }
                }
            } label: {
                Label(title(selection), systemImage: "line.3.horizontal.decrease.circle")
                    .font(AppFont.body(weight: .medium))
                    .foregroundStyle(.appPrimary)
                    .frame(minHeight: 44)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Filter"))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(.appMaterial(.bar))
    }
}

extension View {
    func filterStripListRow() -> some View {
        scrollClipDisabled()
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

struct AppFilterChip: View {
    let title: String
    let isSelected: Bool
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(AppFont.caption(weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(verbatim: title)
            }
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(isSelected ? Color(.appCanvas) : Color(.appText))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color(.appText).opacity(isSelected ? 1 : 0.07), in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.chatTactile(.compactControl))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct SectionCard<Content: View, Footer: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let title: String?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer
    private let hasFooter: Bool

    init(
        title: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.content = content()
        self.footer = footer()
        self.hasFooter = true
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .textCase(.uppercase)
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appSecondary)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 8)
            }

            VStack(spacing: 0) {
                content
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if hasFooter {
                    Divider()
                    footer
                }
            }
            .background {
                shape.fill(Color(.appSurface).opacity(reduceTransparency ? 1 : 0.34))
            }
            .adaptiveGlass(fallbackMaterial: .regularMaterial, in: shape)
            .clipShape(shape)
            .overlay {
                shape
                    .stroke(Color(.appText).opacity(colorSchemeContrast == .increased ? 0.16 : 0.06), lineWidth: 0.7)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension SectionCard where Footer == EmptyView {
    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
        self.footer = EmptyView()
        self.hasFooter = false
    }
}
