import SwiftUI
import UIKit

enum TranscriptLogRowMetrics {
    static let minimumHeight: CGFloat = 44
    static let bodyWindowHeight: CGFloat = 240
}

struct TranscriptLogRowBodyWindowLayout: Equatable {
    let frameHeight: CGFloat
    let scrolls: Bool

    static func resolve(contentHeight: CGFloat?, cap: CGFloat) -> Self {
        guard let contentHeight else {
            return Self(frameHeight: 0, scrolls: false)
        }
        return Self(frameHeight: min(contentHeight, cap), scrolls: contentHeight > cap)
    }
}

struct TranscriptLogRowBodyWindow<Content: View>: View {
    let disclosureKey: TranscriptDisclosures.Key?
    @ViewBuilder let content: () -> Content

    @Environment(\.transcriptDisclosures) private var disclosures
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentHeight: CGFloat?

    var body: some View {
        let initialAnchor = disclosureKey.flatMap { disclosures?.readingAnchors[$0] }
        let cap = TranscriptLogRowMetrics.bodyWindowHeight
        let layout = TranscriptLogRowBodyWindowLayout.resolve(
            contentHeight: contentHeight ?? (initialAnchor == nil ? nil : cap),
            cap: cap
        )

        ScrollView(.vertical) {
            content()
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    if contentHeight == nil {
                        withAnimation(ChatMotion.disclosure(reduceMotion: reduceMotion)) {
                            contentHeight = height
                        }
                    } else {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            contentHeight = height
                        }
                    }
                }
        }
        .defaultScrollAnchor(initialAnchor, for: .initialOffset)
        .onScrollGeometryChange(for: CGFloat?.self) { geometry in
            let travel = geometry.contentSize.height - geometry.containerSize.height
            guard geometry.containerSize.height >= cap, travel > 0 else { return nil }
            return min(1, max(0, geometry.contentOffset.y / travel))
        } action: { previous, progress in
            guard previous != nil, let progress, let disclosureKey else { return }
            disclosures?.readingAnchors[disclosureKey] = progress > 0 ? UnitPoint(x: 0, y: progress) : nil
        }
        .scrollDisabled(!layout.scrolls)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: layout.frameHeight)
    }
}

struct TranscriptLogRowView<Icon: View, Accessory: View, ExpandedBody: View>: View {
    let summary: String
    let detail: String?
    var isFailure = false
    var isActive = false
    var monospacedDetail = false
    var startedAt: Date?
    var disclosureKey: TranscriptDisclosures.Key?
    let isExpanded: Bool
    let accessibilityLabel: String
    let copyText: () -> String
    let toggleExpansion: () -> Void
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let expandedBody: () -> ExpandedBody

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.chatDisclosureToggled) private var chatDisclosureToggled
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true
    @State private var isPressed = false
    @State private var showsCopied = false
    @State private var copiedResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            rowLine

            VStack(alignment: .leading, spacing: 0) {
                if isExpanded {
                    TranscriptLogRowBodyWindow(disclosureKey: disclosureKey, content: expandedBody)
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                        .transition(
                            .asymmetric(
                                insertion: .opacity,
                                removal: ChatMotion.disclosureTransition(reduceMotion: reduceMotion)
                            )
                        )
                }
            }
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onDisappear { copiedResetTask?.cancel() }
    }

    private var rowLine: some View {
        HStack(spacing: 9) {
            icon()
                .frame(width: 20)
                .accessibilityHidden(true)

            label
                .frame(maxWidth: .infinity, alignment: .leading)

            if showsCopied {
                Image(systemName: "checkmark")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            } else if !dynamicTypeSize.isAccessibilitySize {
                accessory()
                    .fixedSize()
            }

            Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.appSecondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isActive || isFailure ? 10 : 6)
        .frame(minHeight: TranscriptLogRowMetrics.minimumHeight)
        .background {
            let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
            if isFailure {
                shape.fill(.red.opacity(0.09))
            } else if isActive {
                shape.fill(.tint.opacity(0.10))
            }
            if isPressed {
                shape.fill(Color(.appText).opacity(0.06))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .onLongPressGesture(minimumDuration: 0.45, perform: copy) { pressing in
            isPressed = pressing
        }
        .accessibilityElement(children: startedAt == nil ? .ignore : .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: accessibilityLabel), isEnabled: startedAt == nil)
        .accessibilityValue(isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
        .accessibilityHint(
            isExpanded
                ? "Double tap to hide details. Long press to copy."
                : "Double tap to show details. Long press to copy."
        )
        .accessibilityAction { toggle() }
        .accessibilityAction(named: Text("Copy")) { copy() }
    }

    @ViewBuilder
    private var label: some View {
        if dynamicTypeSize.isAccessibilitySize || isActive || isFailure {
            VStack(alignment: .leading, spacing: 3) {
                if dynamicTypeSize.isAccessibilitySize {
                    summaryText.fixedSize(horizontal: false, vertical: true)
                    timer
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        summaryText
                        if startedAt != nil {
                            Spacer(minLength: 0)
                            timer
                        }
                    }
                }
                if let detail {
                    Text(detail)
                        .font(monospacedDetail ? AppFont.footnote().monospaced() : AppFont.footnote())
                        .foregroundStyle(Color(.appText).opacity(0.74))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .truncationMode(monospacedDetail ? .middle : .tail)
                        .forcedLeftToRight(monospacedDetail)
                }
                if dynamicTypeSize.isAccessibilitySize { accessory() }
            }
        } else if let detail {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                summaryText.layoutPriority(1)
                Text(detail)
                    .font(AppFont.subheadline())
                    .foregroundStyle(Color(.appText).opacity(0.63))
                    .forcedLeftToRight(monospacedDetail)
            }
            .lineLimit(1)
        } else {
            summaryText.lineLimit(1)
        }
    }

    @ViewBuilder
    private var timer: some View {
        if let startedAt {
            TranscriptElapsed(startedAt: startedAt)
                .foregroundStyle(Color(.appAccent).mix(with: Color(.appText), by: 0.2))
                .fixedSize()
        }
    }

    private var summaryText: some View {
        Text(summary)
            .font(AppFont.subheadline(weight: isActive || isFailure ? .semibold : .medium))
            .foregroundStyle(isFailure ? Color.red.mix(with: Color(.appText), by: 0.22) : Color(.appText))
    }

    private func toggle() {
        chatDisclosureToggled()
        withAnimation(ChatMotion.disclosure(reduceMotion: reduceMotion)) {
            toggleExpansion()
        }
    }

    private func copy() {
        isPressed = false
        UIPasteboard.general.string = copyText()
        ChatHaptics.copied(isEnabled: isHapticsEnabled)

        withAnimation(ChatMotion.quickState(reduceMotion: reduceMotion)) {
            showsCopied = true
        }

        copiedResetTask?.cancel()
        copiedResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withAnimation(ChatMotion.quickState(reduceMotion: reduceMotion)) {
                showsCopied = false
            }
        }
    }
}

struct TranscriptElapsed: View {
    let startedAt: Date

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            Text(ChatWorkingElapsedFormatter.label(startedAt: startedAt, now: context.date))
                .font(AppFont.footnote(weight: .medium).monospacedDigit())
                .accessibilityLabel(ChatWorkingElapsedFormatter.spokenLabel(startedAt: startedAt, now: context.date))
        }
    }
}
