import SwiftUI

enum ChatComposerMetrics {
    static let cardCornerRadius: CGFloat = 26
    static let actionSize: CGFloat = 44
    static let pillInset: CGFloat = 5
    static let panelMaximumHeight: CGFloat = 280
}

extension View {
    func composerPanelHeight(_ height: CGFloat) -> some View {
        modifier(ComposerPanelHeight(contentHeight: height))
    }
}

extension EnvironmentValues {
    @Entry var showsComposerShortcutSearch = false
}

private struct ComposerPanelHeight: ViewModifier {
    @Environment(\.showsComposerShortcutSearch) private var browsing
    @Environment(\.composerViewportIsShort) private var viewportIsShort
    let contentHeight: CGFloat

    func body(content: Content) -> some View {
        let compactLimit: CGFloat = browsing ? 240 : 144
        let limit = viewportIsShort ? compactLimit : ChatComposerMetrics.panelMaximumHeight
        content.frame(minHeight: 0, maxHeight: min(limit, contentHeight))
    }
}

struct ComposerSuggestionSurface: ViewModifier {
    @Environment(\.showsComposerShortcutSearch) private var browsing

    func body(content: Content) -> some View {
        if browsing {
            content
        } else {
            content.modifier(ChatComposerSurfaceStyle(isExpanded: true))
        }
    }
}

struct ChatComposerSurfaceStyle: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let isExpanded: Bool
    var fillsViewport = false

    private var shape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: isExpanded ? ChatComposerMetrics.cardCornerRadius
                : (ChatComposerMetrics.actionSize + ChatComposerMetrics.pillInset * 2) / 2,
            style: .continuous
        )
    }

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(Color(.appCanvas).opacity(reduceTransparency || fillsViewport ? 1 : 0.80))
                    .adaptiveGlass(fallbackMaterial: .regularMaterial, in: shape)
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color(.appSeparator).opacity(contrast == .increased ? 1 : 0.52),
                                   lineWidth: contrast == .increased ? 1.5 : 0.6)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.09), radius: 10, y: 4)
    }
}

struct ComposerStartMark: View {
    static func path(height: CGFloat) -> Path {
        Path { path in
            let points: [(CGFloat, CGFloat)] = [
                (0, 0), (4, 0), (4, 2), (5, 2), (5, 4), (7, 4), (7, 2), (8, 2),
                (8, 0), (12, 0), (12, 12), (10, 12), (8, 14), (8, 10), (7, 10),
                (7, 8), (5, 8), (5, 10), (4, 10), (4, 12), (0, 12)
            ]
            path.addLines(points.map { CGPoint(x: $0 * height / 14, y: $1 * height / 14) })
            path.closeSubpath()
        }
    }

    @Environment(\.composerViewportHeight) private var viewportHeight
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            let space = viewportHeight - proxy.size.height
            if space.isFinite && space > 58 {
                let height = min(64, space * 0.42)
                let shadow = tint.mix(with: .black, by: 0.48)
                let mark = Self.path(height: height)
                ZStack {
                    mark.fill(shadow).offset(y: height / 16)
                    mark.fill(.linearGradient(
                        colors: [tint.mix(with: .white, by: 0.24), tint, tint.mix(with: .orange, by: 0.55)],
                        startPoint: .top, endPoint: .bottom
                    ))
                    mark.stroke(shadow.opacity(0.8), lineWidth: 1)
                }
                .environment(\.layoutDirection, .leftToRight)
                .frame(width: height * 12 / 14, height: height)
                .position(x: proxy.size.width / 2, y: -space / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension ComposerTool {
    var label: LocalizedStringKey {
        switch self {
        case .commands: "Commands"
        case .skills: "Skills"
        case .files: "Files"
        }
    }

    var prompt: LocalizedStringKey {
        switch self {
        case .commands: "Search commands"
        case .skills: "Search skills"
        case .files: "Search files"
        }
    }

    @ViewBuilder var icon: some View {
        switch self {
        case .commands: Text(verbatim: "/").fontWeight(.bold)
        case .skills: Image(systemName: "hammer")
        case .files: Image(systemName: "at")
        }
    }
}

struct ComposerToolButtons: View {
    let tools: [ComposerTool]
    var inMenu = false
    let onSelect: (ComposerTool) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if inMenu {
            let list = dynamicTypeSize.isAccessibilitySize
            let stack = list ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            stack {
                ForEach(tools, id: \.self) { tool in
                    let label: LocalizedStringKey = tool == .files ? "Workspace" : tool.label
                    Button {
                        onSelect(tool)
                    } label: {
                        let layout = list ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 3))
                        layout {
                            tool.icon
                                .font(AppFont.body(weight: .semibold))
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            Text(label).font(AppFont.footnote(weight: .medium))
                        }
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(Color(.appText).opacity(0.065), in: .rect(cornerRadius: 15))
                    }
                    .accessibilityLabel(Text(label))
                }
            }
            .buttonStyle(.chatTactile(.compactControl))
            .foregroundStyle(.appPrimary)
        } else {
            ViewThatFits(in: .horizontal) {
                shortcuts(icons: true, titles: true)
                shortcuts(icons: false, titles: true)
                shortcuts(icons: true, titles: false)
            }
            .buttonStyle(.chatTactile(.compactControl))
            .foregroundStyle(.appPrimary)
        }
    }

    private func shortcuts(icons: Bool, titles: Bool) -> some View {
        HStack(spacing: 8) {
            ForEach(tools, id: \.self) { tool in
                Button {
                    onSelect(tool)
                } label: {
                    HStack(spacing: 6) {
                        if icons {
                            tool.icon
                                .font(AppFont.callout(weight: .semibold))
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        }
                        if titles { Text(tool.label).font(AppFont.subheadline(weight: .medium)) }
                    }
                    .lineLimit(1)
                    .padding(.horizontal, titles ? 13 : 0)
                    .padding(.vertical, 9)
                    .frame(width: titles ? nil : 72)
                    .background(Color(.appText).opacity(0.07), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(tool.prompt))
                .accessibilityShowsLargeContentViewer { Text(tool.label) }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct ComposerFirstPrompts: View {
    let prompts: [HermesAgentPrompt]
    let onSelect: (HermesAgentPrompt) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(Array(prompts.enumerated()), id: \.offset) { _, prompt in
                    Button { onSelect(prompt) } label: { card(prompt) }
                        .accessibilityLabel(Text(verbatim: prompt.title))
                        .accessibilityValue(Text(verbatim: prompt.text))
                        .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.8, 320) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, 13, for: .scrollContent)
        .buttonStyle(.chatTactile(.compactControl))
    }

    private func card(_ prompt: HermesAgentPrompt) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: prompt.title)
                .font(AppFont.subheadline(weight: .semibold))
                .foregroundStyle(.appPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            if !dynamicTypeSize.isAccessibilitySize {
                Text(verbatim: prompt.text)
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(3)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.appText).opacity(0.07), in: .rect(cornerRadius: 22))
        .contentShape(.rect(cornerRadius: 22))
    }
}

struct ComposerToolField: View {
    let search: ComposerToolSearch
    @Binding var text: String
    let onClose: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            if let parent = search.parentFolder {
                Button {
                    text = parent
                    focused = true
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Parent folder")
            } else {
                search.tool.icon
                    .font(AppFont.title3(weight: .semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(Color(.appAccent))
                    .frame(width: 44)
                    .accessibilityHidden(true)
            }

            TextField(search.tool.prompt, text: $text)
                .font(AppFont.body())
                .foregroundStyle(.appPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($focused)
                .accessibilityLabel(Text(search.tool.prompt))
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.appPrimary)
                    .frame(width: 33, height: 33)
                    .background(Color(.appFillTertiary), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Close")
            .keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.chatTactile(.compactControl))
        .padding(5)
        .onAppear { focused = true }
        .accessibilityAction(.escape, onClose)
    }
}

struct ChatComposerActionAppearance {
    let isStop: Bool
    let isDisabled: Bool
    let colorScheme: ColorScheme
    let tintsPrimaryActions: Bool
    let tint: (fill: Color, label: Color)

    private var usesTheme: Bool {
        tintsPrimaryActions && !isDisabled
    }

    var background: Color {
        if isStop { return Color.red.opacity(colorScheme == .dark ? 0.22 : 0.14) }
        if usesTheme { return tint.fill }
        if isDisabled { return colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.12) }
        return colorScheme == .dark ? .white : .black
    }

    var foreground: Color {
        if isStop { return .red }
        if usesTheme { return tint.label }
        if isDisabled { return Color(.appTextSecondary) }
        return colorScheme == .dark ? .black : .white
    }
}

protocol SendChoice: Hashable {
    var title: String { get }
    var systemImage: String { get }
}

struct SendChoiceCard<Choice: SendChoice>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isVisible = false
    @State private var isDismissing = false
    @State private var transitionTask: Task<Void, Never>?

    let choices: [Choice]
    let onPick: (Choice) -> Void
    let onDismiss: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = HermexAttachmentPickerLayoutMetrics.menuWidth(containerWidth: proxy.size.width)
            ZStack(alignment: .bottomTrailing) {
                Button(action: dismiss) {
                    Color.black.opacity(isVisible ? 0.08 : 0)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDismissing)
                .accessibilityLabel("Close send choices")

                VStack(spacing: 0) {
                    ForEach(choices, id: \.self) { choice in
                        HermexAttachmentMenuRow(title: Text(choice.title), systemImage: choice.systemImage) {
                            finish { onPick(choice) }
                        }
                    }
                }
                .padding(.vertical, 12)
                .frame(width: width)
                .modifier(HermexAttachmentPanelSurface(reduceTransparency: reduceTransparency))
                .compositingGroup()
                .clipShape(.rect(cornerRadius: 46, style: .continuous))
                .padding(.trailing, HermexAttachmentPickerLayoutMetrics.menuLeadingPadding)
                .padding(.bottom, 74)
                .opacity(isVisible ? 1 : 0)
                .scaleEffect(isVisible ? 1 : 0.96, anchor: .bottomTrailing)
                .offset(y: isVisible ? 0 : 8)
                .allowsHitTesting(!isDismissing)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Send choices")
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismiss)
        .onAppear(perform: present)
        .onDisappear { transitionTask?.cancel(); transitionTask = nil }
    }

    private func present() {
        guard !isVisible else { return }
        guard !reduceMotion else { isVisible = true; return }
        transitionTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.2)) { isVisible = true }
            transitionTask = nil
        }
    }

    private func dismiss() { finish(onDismiss) }

    private func finish(_ completion: @escaping () -> Void) {
        guard !isDismissing else { return }
        isDismissing = true
        transitionTask?.cancel()
        guard !reduceMotion else { completion(); return }
        withAnimation(.easeInOut(duration: 0.16)) { isVisible = false }
        transitionTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard !Task.isCancelled else { return }
            completion()
        }
    }
}
