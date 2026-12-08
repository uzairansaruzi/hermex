import SwiftUI
import UIKit

struct ApprovalRequestContent: Equatable {
    let description: String?
    let command: String?
    let scopeLine: AttributedString?
    let pendingCount: Int
    let choices: [ApprovalChoice]
    var target: BotApprovalRequest.Target? = nil
    var risk: String? = nil
}

extension ApprovalPromptState {
    var requestContent: ApprovalRequestContent {
        ApprovalRequestContent(description: pending.description, command: pending.command, scopeLine: scopeLine,
                               pendingCount: pendingCount, choices: ApprovalChoice.allCases)
    }
}

extension BotApprovalRequest {
    func requestContent(pendingCount: Int) -> ApprovalRequestContent {
        ApprovalRequestContent(description: consequence, command: command, scopeLine: scopeLine,
                               pendingCount: max(pendingCount, 1),
                               choices: choices.compactMap { ApprovalChoice(rawValue: $0.rawValue) },
                               target: target, risk: risk)
    }
}

extension BotApprovalRequest.Target {
    var title: String {
        switch self {
        case .folder: return String(localized: "Folder access")
        case .site: return String(localized: "Website access")
        }
    }

    var systemImage: String {
        switch self {
        case .folder: return "folder.fill"
        case .site: return "globe"
        }
    }

    var alwaysTitle: String {
        switch self {
        case .folder: return String(localized: "Always allow this folder?")
        case .site: return String(localized: "Always allow this site?")
        }
    }

    static let alwaysConsequence = String(localized: "Hermes won’t ask again for it in any chat.")

    static func choiceTitle(_ choice: ApprovalChoice) -> String? {
        switch choice {
        case .once: return String(localized: "Allow")
        case .always: return String(localized: "Always allow…")
        case .session, .deny: return nil
        }
    }
}

struct ApprovalTargetDetails: View {
    let target: BotApprovalRequest.Target
    let risk: String?
    let offersOnce: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: target.name)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .pendingRequestBlockSurface()
            if case .folder(_, let access?) = target {
                Label(access == .readWrite ? String(localized: "Read and write") : String(localized: "Read only"),
                      systemImage: access == .readWrite ? "pencil" : "eye")
                    .font(AppFont.subheadline(weight: .semibold))
                    .foregroundStyle(.appPrimary)
            }
            if let risk {
                Text(verbatim: risk)
                    .font(AppFont.subheadline())
                    .foregroundStyle(.appPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if offersOnce {
                Text("Allow lasts until the sandbox is switched off.")
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct ApprovalRequestInset: View {
    let content: ApprovalRequestContent
    let maximumExpandedHeight: CGFloat
    let isResponding: Bool
    let isStopping: Bool
    let errorMessage: String?
    var summary: ApprovalSummaryPresentation? = nil
    let isHapticsEnabled: Bool
    let onChoice: (ApprovalChoice, String?) -> Void
    let onSkipAll: () -> Void
    let onStop: () -> Void
    let onDismissKeyboard: () -> Void
    let onFootprintChange: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var minimumCardHeight: CGFloat = 88
    @State private var isExpanded = true
    @State private var contentHeight: CGFloat?

    var body: some View {
        ClarificationRequestBar(
            summary: Self.barSummary(for: content),
            isStopping: isStopping,
            onExpand: {
                if !canFit { onDismissKeyboard() }
                setExpanded(true)
            },
            onStop: onStop,
            kind: .approval(pendingCount: content.pendingCount)
        )
        .opacity(isExpanded ? 0 : 1)
        .accessibilityHidden(isExpanded)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            onFootprintChange(height)
        }
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                card
                    .offset(y: isExpanded ? 0 : maximumExpandedHeight)
                    .allowsHitTesting(isExpanded)
                    .accessibilityHidden(!isExpanded)
            }
            .clipped()
        }
        .onChange(of: canFit, initial: true) { _, canFit in
            if !canFit { setExpanded(false) }
        }
        .onAppear(perform: announceRequest)
    }

    static func barSummary(for content: ApprovalRequestContent) -> String {
        [content.target?.name, content.command, content.description]
            .map { ClarificationRequestBar.summary(for: $0 ?? "") }
            .first { !$0.isEmpty } ?? ""
    }

    private var canFit: Bool { maximumExpandedHeight >= minimumCardHeight }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: ChatComposerMetrics.cardCornerRadius, style: .continuous)
        return ScrollView {
            ApprovalRequestCard(
                content: content, isResponding: isResponding, errorMessage: errorMessage,
                onChoice: onChoice, onSkipAll: onSkipAll, summary: summary,
                onCollapse: { setExpanded(false) }
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                contentHeight = height
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: max(0, min(contentHeight ?? maximumExpandedHeight, maximumExpandedHeight)))
        .clipShape(shape)
        .pendingRequestCardSurface(cornerRadius: ChatComposerMetrics.cardCornerRadius)
        .frame(maxWidth: 560)
        .opacity(contentHeight == nil ? 0 : 1)
    }

    private func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        if !expanded {
            onDismissKeyboard()
        }
        ChatHaptics.disclosureToggled(isEnabled: isHapticsEnabled)
        withAnimation(ChatMotion.clarificationToggle(reduceMotion: reduceMotion)) {
            isExpanded = expanded
        }
    }

    private func announceRequest() {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let announcement = String(localized: "Approval needed: \(Self.barSummary(for: content))")
        AccessibilityNotification.Announcement(announcement).post()
    }
}

struct ApprovalRequestCard: View {
    let content: ApprovalRequestContent
    let isResponding: Bool
    let errorMessage: String?
    let onChoice: (ApprovalChoice, String?) -> Void
    let onSkipAll: () -> Void
    var summary: ApprovalSummaryPresentation? = nil
    var onCollapse: (() -> Void)? = nil
    @AppStorage(ApprovalSummaries.enabledKey) private var explainsApprovals = ApprovalSummaries.enabledByDefault
    @ScaledMetric(relativeTo: .body) private var collapseButtonSize: CGFloat = 28
    @State private var confirmingAlways = false
    @State private var denying = false
    @State private var denyReason = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            details
            actions
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: content.target?.systemImage ?? "exclamationmark.triangle.fill")
                .foregroundStyle(content.target == nil ? .yellow : .orange)
                .accessibilityHidden(true)

            Text(content.target?.title ?? String(localized: "Approval required"))
                .font(AppFont.headline())

            Spacer(minLength: 8)

            if let onCollapse {
                Button(action: onCollapse) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: collapseButtonSize, height: collapseButtonSize)
                        .background(.primary.opacity(0.08))
                        .foregroundStyle(.appSecondary)
                        .clipShape(Circle())
                }
                .buttonStyle(.chatTactile(.icon))
                .accessibilityLabel("Collapse approval")
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let target = content.target {
                ApprovalTargetDetails(target: target, risk: content.risk, offersOnce: content.choices.contains(.once))
            } else {
                commandDetails
            }

            if let scope = content.scopeLine {
                Text(scope)
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if content.pendingCount > 1 {
                Text("1 of \(content.pendingCount) pending")
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
            }

            if let errorMessage = nonEmpty(errorMessage) {
                Text(errorMessage)
                    .font(AppFont.caption())
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var commandDetails: some View {
        if let description = nonEmpty(content.description) {
            Text(description)
                .font(AppFont.subheadline())
                .foregroundStyle(.appPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }

        if let command = nonEmpty(content.command) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(command)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(uiColor: .appRaised), in: RoundedRectangle(cornerRadius: 8))
        }

        if explainsApprovals, let summary {
            ApprovalSummaryLine(presentation: summary)
        }
    }

    private var actions: some View {
        VStack(spacing: 8) {
            if denying {
                denyReasonForm
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        ForEach(row, id: \.self) { choice in
                            approvalButton(choice)
                        }
                    }
                }

                if content.target == nil {
                    Button {
                        onSkipAll()
                    } label: {
                        Label("Skip all this session", systemImage: "bolt.slash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.chatDecision(.secondary))
                    .disabled(isResponding)
                }
            }
        }
        .confirmationDialog(content.target?.alwaysTitle ?? "", isPresented: $confirmingAlways, titleVisibility: .visible) {
            Button("Always allow") { onChoice(.always, nil) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(BotApprovalRequest.Target.alwaysConsequence)
        }
    }

    @ViewBuilder private var denyReasonForm: some View {
        TextField("Tell Hermes why (optional)", text: $denyReason, axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...4)
            .pendingRequestFieldSurface()
            .disabled(isResponding)
        HStack(spacing: 8) {
            Button {
                denying = false
                denyReason = ""
            } label: {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(.chatDecision(.secondary))
            .disabled(isResponding)

            Button(role: .destructive) {
                onChoice(.deny, denyReason)
            } label: {
                Label("Deny", systemImage: Self.symbol(for: .deny)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.chatDecision(.destructive))
            .disabled(isResponding)
        }
    }

    private var rows: [[ApprovalChoice]] {
        stride(from: 0, to: content.choices.count, by: 2).map {
            Array(content.choices[$0..<min($0 + 2, content.choices.count)])
        }
    }

    private func approvalButton(_ choice: ApprovalChoice) -> some View {
        Button(role: choice == .deny ? .destructive : nil) {
            switch (content.target, choice) {
            case (.some, .always): confirmingAlways = true
            case (.some, .deny): denying = true
            default: onChoice(choice, nil)
            }
        } label: {
            Label(title(for: choice), systemImage: Self.symbol(for: choice))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.chatDecision(Self.emphasis(for: choice)))
        .disabled(isResponding)
    }

    private func title(for choice: ApprovalChoice) -> String {
        if content.target != nil, let title = BotApprovalRequest.Target.choiceTitle(choice) { return title }
        switch choice {
        case .once: return String(localized: "Allow once")
        case .session: return String(localized: "Allow session")
        case .always: return String(localized: "Always allow")
        case .deny: return String(localized: "Deny")
        }
    }

    private static func symbol(for choice: ApprovalChoice) -> String {
        switch choice {
        case .once: return "checkmark.circle.fill"
        case .session: return "lock.open"
        case .always: return "star.fill"
        case .deny: return "xmark.circle.fill"
        }
    }

    private static func emphasis(for choice: ApprovalChoice) -> ChatDecisionButtonStyle.Emphasis {
        switch choice {
        case .once: return .primary
        case .session, .always: return .secondary
        case .deny: return .destructive
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}
