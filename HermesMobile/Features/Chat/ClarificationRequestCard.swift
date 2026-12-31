import SwiftUI
import UIKit

struct ClarificationRequestInset: View {
    let prompt: ClarificationPromptState
    let maximumExpandedHeight: CGFloat
    let isResponding: Bool
    let isStopping: Bool
    let errorMessage: String?
    let onSubmit: (String) -> Void
    let onStop: () -> Void
    let isComposerFocused: Bool
    let onDismissKeyboard: () -> Void
    let onFootprintChange: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = true
    @State private var draftResponse = ""

    var body: some View {
        ClarificationRequestBar(
            summary: ClarificationRequestBar.summary(for: prompt.question),
            isStopping: isStopping,
            onExpand: { setExpanded(true) },
            onStop: onStop
        )
        .underRequestCard(isExpanded)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            onFootprintChange(height)
        }
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                if isExpanded {
                    ClarificationRequestCard(
                        prompt: prompt,
                        maximumExpandedHeight: maximumExpandedHeight,
                        isResponding: isResponding,
                        errorMessage: errorMessage,
                        draftResponse: $draftResponse,
                        onSubmit: onSubmit,
                        onCollapse: { setExpanded(false) },
                        onDismissKeyboard: onDismissKeyboard,
                        onCannotFit: { if !isComposerFocused { setExpanded(false) } }
                    )
                    .transition(.move(edge: .bottom))
                }
            }
            .clipped()
        }
        .collapsesWhileComposing(isComposerFocused, isExpanded: $isExpanded)
        .onChange(of: prompt.id, initial: true) {
            announceRequest()
        }
    }

    private func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        onDismissKeyboard()
        AppHaptics.play(.selection)
        withAnimation(ChatMotion.clarificationToggle(reduceMotion: reduceMotion)) {
            isExpanded = expanded
        }
    }

    private func announceRequest() {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let announcement = String(localized: "Input needed: \(ClarificationRequestBar.summary(for: prompt.question))")
        AccessibilityNotification.Announcement(announcement).post()
    }
}

struct ClarificationRequestBar: View {
    enum Kind: Equatable {
        case input
        case approval(pendingCount: Int)
    }

    let summary: String
    let isStopping: Bool
    let onExpand: () -> Void
    let onStop: () -> Void
    var kind: Kind = .input

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.composerOffersStop) private var composerOffersStop
    @ScaledMetric(relativeTo: .body) private var stopButtonSize: CGFloat = 32

    static func summary(for question: String) -> String {
        question
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onExpand) {
                HStack(spacing: 10) {
                    Image(systemName: isApproval ? "exclamationmark.triangle.fill" : "questionmark.circle")
                        .font(AppFont.subheadline(weight: .semibold))
                        .foregroundStyle(isApproval ? AnyShapeStyle(.orange) : AnyShapeStyle(.appSecondary))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(isApproval ? "Approval needed" : "Input needed")
                            .font(AppFont.footnote(weight: .semibold))
                            .foregroundStyle(.appPrimary)

                        Text(verbatim: summary)
                            .font(AppFont.subheadline())
                            .foregroundStyle(.appSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if approvalCount > 1 {
                        Text(approvalCount, format: .number)
                            .font(AppFont.caption(weight: .bold))
                            .foregroundStyle(.appPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1)
                            .background(Color.yellow.opacity(0.18), in: Capsule())
                            .accessibilityHidden(true)
                    }

                    Image(systemName: "chevron.up")
                        .font(AppFont.caption(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isApproval ? "Expand approval" : "Expand clarification")
            .accessibilityValue(accessibilityValue)

            if !composerOffersStop {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: stopButtonSize, height: stopButtonSize)
                        .background(Color.red.opacity(colorScheme == .dark ? 0.22 : 0.12), in: Circle())
                        .foregroundStyle(.red)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.chatTactile(.icon))
                .disabled(isStopping)
                .accessibilityLabel("Stop response")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, composerOffersStop ? 18 : 6)
        .padding(.vertical, 8)
        .frame(maxWidth: 560)
        .pendingRequestCardSurface(cornerRadius: ChatComposerMetrics.cardCornerRadius)
        .overlay {
            if isApproval {
                RoundedRectangle(cornerRadius: ChatComposerMetrics.cardCornerRadius, style: .continuous)
                    .strokeBorder(Color.yellow.opacity(0.45), lineWidth: 1)
            }
        }
        .accessibilityElement(children: .contain)
    }

    func underRequestCard(_ isExpanded: Bool) -> some View {
        ZStack {
            if isExpanded { hidden() } else { self }
        }
    }

    private var isApproval: Bool { kind != .input }

    private var approvalCount: Int {
        if case .approval(let pendingCount) = kind { return pendingCount }
        return 0
    }

    private var accessibilityValue: String {
        guard approvalCount > 1 else { return summary }
        return String(localized: "\(summary), \(approvalCount) pending")
    }
}

struct ClarificationRequestCard: View {
    let prompt: ClarificationPromptState
    let maximumExpandedHeight: CGFloat
    let isResponding: Bool
    let errorMessage: String?
    @Binding var draftResponse: String
    let onSubmit: (String) -> Void
    let onCollapse: () -> Void
    let onDismissKeyboard: () -> Void
    let onCannotFit: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var minimumBodyHeight: CGFloat = 44
    @State private var headerHeight: CGFloat?
    @State private var responseHeight: CGFloat?
    @State private var footerHeight: CGFloat?
    @State private var bodyContentHeight: CGFloat?
    private let contentSpacing: CGFloat = 14
    private let verticalPadding: CGFloat = 32
    var body: some View {
        cardContent
            .frame(maxWidth: 560, alignment: .leading)
            .pendingRequestCardSurface(cornerRadius: ChatComposerMetrics.cardCornerRadius)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(hasMeasuredBaseContent ? 1 : 0)
            .allowsHitTesting(hasMeasuredBaseContent && canFit != false)
            .accessibilityElement(children: .contain)
            .onChange(of: canFit, initial: true) { _, canFit in
                if canFit == false {
                    onCannotFit()
                }
            }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "questionmark.circle")
                .font(AppFont.headline())
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Clarification Required")
                    .font(AppFont.headline())

                if prompt.pendingCount > 1 {
                    Text("1 of \(prompt.pendingCount) pending")
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                }
            }

            Spacer(minLength: 8)

            expirationView

            PendingRequestCollapseButton(action: onCollapse)
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismissKeyboard)
        .accessibilityElement(children: .contain)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            headerHeight = height
        }
    }

    private var question: some View {
        Text(prompt.question)
            .font(AppFont.subheadline())
            .foregroundStyle(.appPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .pendingRequestBlockSurface()
    }

    private var choicesList: some View {
        VStack(spacing: 8) {
            ForEach(prompt.choices, id: \.self) { choice in
                choiceButton(choice)
            }
        }
    }

    private var scrollableBody: some View {
        let content = VStack(alignment: .leading, spacing: 14) {
            question

            if !prompt.choices.isEmpty {
                choicesList
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            bodyContentHeight = height
        }

        return ScrollView {
            content
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(height: resolvedBodyHeight ?? minimumBodyHeight)
    }

    private var responseField: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Type a response", text: $draftResponse, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(2...5)
                .tint(PendingRequestSubmitButton.fill(canSubmit: canSubmit, colorScheme: colorScheme))
                .pendingRequestFieldSurface()
                .disabled(isResponding)

            PendingRequestSubmitButton(isBusy: isResponding, canSubmit: canSubmit, action: submitDraft)
                .accessibilityLabel("Submit clarification")
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            responseHeight = height
        }
    }

    private var canSubmit: Bool { !isResponding && !trimmedDraft.isEmpty }

    @ViewBuilder
    private var footer: some View {
        if let errorMessage = errorMessage?.nonEmpty {
            Text(errorMessage)
                .font(AppFont.caption())
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    footerHeight = height
                }
        }
    }

    @ViewBuilder
    private var expirationView: some View {
        if prompt.pending.expiresAt != nil || prompt.pending.timeoutSeconds != nil {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                expirationBadge(now: context.date)
            }
        }
    }

    private func expirationBadge(now: Date) -> some View {
        let remaining = remainingSeconds(now: now)

        return VStack(alignment: .trailing, spacing: 5) {
            Text(expirationText(remaining: remaining))
                .font(AppFont.caption2(weight: .semibold))
                .foregroundStyle(.appSecondary)

            if !reduceMotion {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.primary.opacity(0.10))
                        Capsule()
                            .fill(progressFill)
                            .frame(width: max(0, proxy.size.width * remainingFraction(now: now)))
                    }
                }
                .frame(width: 68, height: 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Clarification expiration")
        .accessibilityValue(expirationText(remaining: remaining))
    }

    private var trimmedDraft: String {
        draftResponse.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            scrollableBody
            responseField
            footer
        }
        .padding(16)
    }

    private var canFit: Bool? {
        guard measurements != nil else { return nil }
        return resolvedBodyHeight != nil
    }

    private var hasMeasuredBaseContent: Bool { headerHeight != nil && responseHeight != nil && bodyContentHeight != nil }

    private var resolvedBodyHeight: CGFloat? {
        guard let measurements else { return nil }
        return ClarificationRequestHeightPolicy.bodyHeight(
            maximumExpandedHeight: maximumExpandedHeight,
            fixedContentHeight: measurements.fixedContentHeight,
            bodyContentHeight: measurements.bodyContentHeight,
            minimumBodyHeight: minimumBodyHeight
        )
    }

    private var measurements: (fixedContentHeight: CGFloat, bodyContentHeight: CGFloat)? {
        guard let headerHeight, let responseHeight, let bodyContentHeight else { return nil }
        let hasFooter = errorMessage?.nonEmpty != nil
        guard !hasFooter || footerHeight != nil else { return nil }

        let visibleSectionCount = hasFooter ? 4 : 3
        let fixedContentHeight = verticalPadding
            + headerHeight
            + responseHeight
            + (hasFooter ? (footerHeight ?? 0) : 0)
            + CGFloat(visibleSectionCount - 1) * contentSpacing
        return (fixedContentHeight, bodyContentHeight)
    }

    @ViewBuilder
    private func choiceButton(_ choice: String) -> some View {
        Button {
            onSubmit(choice)
        } label: {
            Text(choice)
                .font(AppFont.callout(weight: .semibold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .foregroundStyle(.appPrimary)
                .pendingRequestChoiceSurface(reduceTransparency: reduceTransparency)
        }
        .buttonStyle(.chatTactile(.capsule))
        .disabled(isResponding)
    }

    private var progressFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.72) : Color.black.opacity(0.58)
    }

    private func submitDraft() {
        let value = trimmedDraft
        guard !value.isEmpty else { return }
        onSubmit(value)
    }

    private func remainingSeconds(now: Date) -> TimeInterval? {
        guard let expiresAt = prompt.pending.expiresAt else { return nil }
        return max(0, expiresAt - now.timeIntervalSince1970)
    }

    private func remainingFraction(now: Date) -> CGFloat {
        guard let remaining = remainingSeconds(now: now),
              let timeoutSeconds = prompt.pending.timeoutSeconds,
              timeoutSeconds > 0
        else {
            return 1
        }

        return CGFloat(min(1, max(0, remaining / Double(timeoutSeconds))))
    }

    private func expirationText(remaining: TimeInterval?) -> String {
        guard let remaining else {
            guard let timeoutSeconds = prompt.pending.timeoutSeconds else { return "" }
            return String(localized: "Timeout \(Self.durationText(Double(timeoutSeconds)))")
        }

        if remaining <= 0 {
            return String(localized: "Expired")
        }

        return String(localized: "\(Self.durationText(remaining)) left")
    }

    private static func durationText(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds.rounded(.up)))
        let minutes = value / 60
        let seconds = value % 60

        guard minutes > 0 else {
            return "\(seconds)s"
        }

        return "\(minutes)m \(seconds)s"
    }
}

struct PendingRequestInset<Card: View, Footer: View>: View {
    let summary: String
    let kind: ClarificationRequestBar.Kind
    let maximumExpandedHeight: CGFloat
    let isStopping: Bool
    let onStop: () -> Void
    let isComposerFocused: Bool
    let onDismissKeyboard: () -> Void
    let onFootprintChange: (CGFloat) -> Void
    @ViewBuilder let card: Card
    @ViewBuilder let footer: Footer

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var minimumScrollHeight: CGFloat = 88
    @State private var isExpanded = true
    @State private var contentHeight: CGFloat?
    @State private var footerHeight: CGFloat = 0
    @State private var focusedField: UUID?

    var body: some View {
        ClarificationRequestBar(
            summary: summary,
            isStopping: isStopping,
            onExpand: { setExpanded(true) },
            onStop: onStop,
            kind: kind
        )
        .underRequestCard(isExpanded)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            onFootprintChange(height)
        }
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                scrollingCard
                    .offset(y: isExpanded ? 0 : maximumExpandedHeight)
                    .allowsHitTesting(isExpanded)
                    .accessibilityHidden(!isExpanded)
            }
            .clipped()
        }
        .onChange(of: canFit, initial: true) { _, canFit in
            if !canFit, maximumExpandedHeight > 0, focusedField == nil, !isComposerFocused { setExpanded(false) }
        }
        .collapsesWhileComposing(isComposerFocused, isExpanded: $isExpanded)
    }

    private var canFit: Bool { maximumExpandedHeight >= minimumScrollHeight }

    private var pinsFooter: Bool { maximumExpandedHeight - footerHeight >= minimumScrollHeight }

    private var measuredFooter: some View {
        footer.fixedSize(horizontal: false, vertical: true).onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            footerHeight = height
        }
    }

    private var scrollingCard: some View {
        VStack(spacing: 0) {
            scrollingContent
            if pinsFooter { measuredFooter }
        }
        .frame(height: max(0, min(contentHeight.map { $0 + (pinsFooter ? footerHeight : 0) } ?? maximumExpandedHeight, maximumExpandedHeight)))
        .clipShape(.rect(cornerRadius: ChatComposerMetrics.cardCornerRadius))
        .pendingRequestCardSurface(cornerRadius: ChatComposerMetrics.cardCornerRadius)
        .frame(maxWidth: 560)
        .opacity(contentHeight == nil ? 0 : 1)
    }

    private var scrollingContent: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    card
                        .environment(\.pendingRequestExpansion, Binding(get: { isExpanded }, set: setExpanded))
                    if !pinsFooter { measuredFooter }
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    contentHeight = height
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .onPreferenceChange(PendingRequestFocus.self) { id in
                focusedField = id
                if let id { reader.scrollTo(id, anchor: .center) }
            }
            .onScrollGeometryChange(for: CGSize.self) { geometry in
                CGSize(width: geometry.containerSize.width, height: max(0, geometry.contentSize.height - geometry.containerSize.height))
            } action: { previous, current in
                if let focusedField, current.height > previous.height || current.width != previous.width {
                    reader.scrollTo(focusedField, anchor: .center)
                }
            }
        }
    }

    private func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        onDismissKeyboard()
        AppHaptics.play(.selection)
        withAnimation(ChatMotion.clarificationToggle(reduceMotion: reduceMotion)) {
            isExpanded = expanded
        }
    }
}

extension PendingRequestInset where Footer == EmptyView {
    init(summary: String, kind: ClarificationRequestBar.Kind, maximumExpandedHeight: CGFloat, isStopping: Bool,
         onStop: @escaping () -> Void, isComposerFocused: Bool, onDismissKeyboard: @escaping () -> Void,
         onFootprintChange: @escaping (CGFloat) -> Void, @ViewBuilder card: () -> Card) {
        self.init(summary: summary, kind: kind, maximumExpandedHeight: maximumExpandedHeight, isStopping: isStopping,
                  onStop: onStop, isComposerFocused: isComposerFocused, onDismissKeyboard: onDismissKeyboard,
                  onFootprintChange: onFootprintChange, card: card, footer: { EmptyView() })
    }
}

extension BotPendingRequest {
    var barSummary: String {
        switch self {
        case .question(let question): return ClarificationRequestBar.summary(for: question.questions.first?.prompt ?? "")
        case .credential(let credential): return credential.title
        case .desktopTask(let task): return task.kind.title
        case .connection: return String(localized: "Connect apps")
        case .approval: return ""
        }
    }
}

private struct CollapsesWhileComposing: ViewModifier {
    let isComposerFocused: Bool
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.onChange(of: isComposerFocused, initial: true) { wasFocused, isFocused in
            guard isFocused, isExpanded else { return }
            withAnimation(wasFocused ? nil : ChatMotion.clarificationToggle(reduceMotion: reduceMotion)) {
                isExpanded = false
            }
        }
    }
}

extension View {
    func collapsesWhileComposing(_ isComposerFocused: Bool, isExpanded: Binding<Bool>) -> some View {
        modifier(CollapsesWhileComposing(isComposerFocused: isComposerFocused, isExpanded: isExpanded))
    }
}

struct ClarificationRequestHeightPolicy {
    static let bodyHeightCap: CGFloat = 300

    static func bodyHeight(
        maximumExpandedHeight: CGFloat,
        fixedContentHeight: CGFloat,
        bodyContentHeight: CGFloat,
        minimumBodyHeight: CGFloat
    ) -> CGFloat? {
        let availableBodyHeight = maximumExpandedHeight - fixedContentHeight
        guard maximumExpandedHeight.isFinite,
              fixedContentHeight.isFinite,
              bodyContentHeight.isFinite,
              minimumBodyHeight.isFinite,
              availableBodyHeight >= minimumBodyHeight
        else {
            return nil
        }

        return min(bodyContentHeight, bodyHeightCap, availableBodyHeight)
    }
}
