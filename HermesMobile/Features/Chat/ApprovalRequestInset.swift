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
    var schedule: BotScheduleSelection? = nil
    var review: ApprovalReview? = nil

    var barSummary: String {
        if schedule != nil { return String(localized: "Schedule Tasks?") }
        if let change = review?.change { return "\(ApprovalReview.changeTitle) · \(change.name)" }
        if let effect = review?.effect { return effect.title }
        return [target?.name, command, description]
            .map { ClarificationRequestBar.summary(for: $0 ?? "") }
            .first { !$0.isEmpty } ?? ""
    }
}

extension ApprovalPromptState {
    var requestContent: ApprovalRequestContent {
        ApprovalRequestContent(description: pending.description, command: pending.command, scopeLine: scopeLine,
                               pendingCount: pendingCount, choices: ApprovalChoice.allCases)
    }
}

extension BotApprovalRequest {
    func requestContent(pendingCount: Int, schedule: BotScheduleSelection? = nil) -> ApprovalRequestContent {
        ApprovalRequestContent(description: consequence, command: command, scopeLine: scopeLine,
                               pendingCount: max(pendingCount, 1),
                               choices: choices.compactMap { ApprovalChoice(rawValue: $0.rawValue) },
                               target: target, risk: risk, schedule: schedule, review: review)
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

    static let alwaysConsequence = String(localized: "Hermes won’t ask again for it in any chat on this profile.")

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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var targetLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            targetLayout {
                Text(verbatim: target.name)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if case .folder(_, let access?) = target {
                    Label(access == .readWrite ? String(localized: "Read and write") : String(localized: "Read only"),
                          systemImage: access == .readWrite ? "pencil" : "eye")
                        .font(AppFont.footnote(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                }
            }
            .pendingRequestBlockSurface()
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

struct ApprovalRequestCard: View {
    let content: ApprovalRequestContent
    var identity: String? = nil
    let isResponding: Bool
    let errorMessage: String?
    let onChoice: (ApprovalChoice) -> Void
    var onSkipAll: (() -> Void)? = nil
    var summary: ApprovalSummaryPresentation? = nil
    var onToggleJob: (Int) -> Void = { _ in }
    var pinsReviewActions = false
    @Environment(\.pendingRequestExpansion) private var expansion
    @AppStorage(ApprovalSummaries.enabledKey) private var explainsApprovals = ApprovalSummaries.enabledByDefault

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            details
            if !pinsActions {
                ApprovalActions(content: content, isResponding: isResponding, onChoice: onChoice, onSkipAll: onSkipAll)
            }
        }
        .padding(16)
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onAppear(perform: announceRequest)
    }

    private var pinsActions: Bool { content.schedule != nil || (pinsReviewActions && content.review != nil) }

    private func announceRequest() {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let announcement = String(localized: "Approval needed: \(content.barSummary)")
        AccessibilityNotification.Announcement(announcement).post()
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: content.target?.systemImage ?? content.review?.systemImage ?? "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(content.target?.title ?? content.review?.title ?? String(localized: "Approval required"))
                    .font(AppFont.headline())
                if let identity {
                    Text(identity).font(AppFont.caption()).foregroundStyle(.appSecondary)
                }
            }

            Spacer(minLength: 8)

            if let expansion {
                PendingRequestCollapseButton(isApproval: true) { expansion.wrappedValue = false }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let target = content.target {
                ApprovalTargetDetails(target: target, risk: content.risk, offersOnce: content.choices.contains(.once))
            } else if let schedule = content.schedule {
                ApprovalScheduleList(selection: schedule, isResponding: isResponding, onToggle: onToggleJob)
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

            if !pinsActions, let errorMessage = errorMessage?.nonEmpty {
                ApprovalErrorText(message: errorMessage)
            }
        }
    }

    @ViewBuilder private var commandDetails: some View {
        if let description = content.description?.nonEmpty {
            Text(description)
                .font(AppFont.subheadline())
                .foregroundStyle(.appPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }

        if let reason = content.review?.reason {
            Text(verbatim: reason)
                .font(AppFont.footnote())
                .foregroundStyle(.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        if let command = content.command?.nonEmpty, content.review?.replacesCommand != true {
            ApprovalCommandText(command: command)
        }

        if let review = content.review {
            ApprovalReviewDetails(review: review, command: content.command)
        }

        if explainsApprovals, let summary {
            ApprovalSummaryLine(presentation: summary)
        }
    }
}

private struct ApprovalErrorText: View {
    let message: String

    var body: some View {
        Text(message)
            .font(AppFont.caption())
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ApprovalScheduleList: View {
    let selection: BotScheduleSelection
    let isResponding: Bool
    let onToggle: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Schedule Tasks?")
                .font(AppFont.subheadline())
                .fixedSize(horizontal: false, vertical: true)

            ForEach(selection.batch.jobs) { job in
                if job.id != selection.batch.jobs.first?.id { Divider() }
                row(job, isKept: selection.kept.contains(job.index))
            }

            if let note = selection.batch.note {
                Text(verbatim: note)
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }
        }
    }

    private func row(_ job: BotApprovalRequest.ScheduleBatch.Job, isKept: Bool) -> some View {
        Button { onToggle(job.index) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: isKept ? "checkmark.circle.fill" : "circle")
                    .font(AppFont.headline())
                    .foregroundStyle(isKept ? .appPrimary : .appSecondary)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: job.name)
                        .font(AppFont.callout(weight: .semibold))
                        .foregroundStyle(isKept ? .appPrimary : .appSecondary)
                    if let details = job.details {
                        Text(verbatim: details)
                            .font(AppFont.subheadline())
                            .foregroundStyle(.appSecondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isResponding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [job.name, job.details].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(isKept ? Text("Selected") : Text("Not selected"))
        .accessibilityAddTraits([.isButton, .isToggle])
    }
}

struct ApprovalScheduleFooter: View {
    let content: ApprovalRequestContent
    let selection: BotScheduleSelection
    let isResponding: Bool
    let errorMessage: String?
    let onChoice: (ApprovalChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorMessage = errorMessage?.nonEmpty {
                ApprovalErrorText(message: errorMessage)
            }
            Group {
                if selection.kept.isEmpty {
                    Text("Select at least one Task to allow.")
                } else {
                    Text("\(selection.kept.count) of \(selection.batch.jobs.count) selected")
                }
            }
            .font(AppFont.subheadline())
            .foregroundStyle(.appSecondary)
            .fixedSize(horizontal: false, vertical: true)
            ApprovalActions(content: content, isResponding: isResponding, onChoice: onChoice)
        }
        .approvalFooterSurface()
    }
}

struct ApprovalReviewFooter: View {
    let content: ApprovalRequestContent
    let isResponding: Bool
    let errorMessage: String?
    let onChoice: (ApprovalChoice) -> Void
    let onSkipAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorMessage = errorMessage?.nonEmpty {
                ApprovalErrorText(message: errorMessage)
            }
            ApprovalActions(content: content, isResponding: isResponding, onChoice: onChoice, onSkipAll: onSkipAll)
        }
        .approvalFooterSurface()
    }
}

private extension View {
    func approvalFooterSurface() -> some View {
        padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .overlay(alignment: .top) { Divider() }
            .accessibilityElement(children: .contain)
    }
}

struct ApprovalActions: View {
    let content: ApprovalRequestContent
    let isResponding: Bool
    let onChoice: (ApprovalChoice) -> Void
    var onSkipAll: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var confirmingAlways = false
    @State private var confirmingSkip = false

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { choice in
                        approvalButton(choice)
                    }
                }
            }

            if content.target == nil, content.schedule == nil, content.choices.contains(.once), let onSkipAll {
                Button { confirmingSkip = true } label: {
                    Label("Skip all this session", systemImage: "bolt.slash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.chatDecision(.secondary))
                .disabled(isResponding)
                .confirmationDialog("Turn off approval prompts?", isPresented: $confirmingSkip, titleVisibility: .visible) {
                    Button("Skip all this session", role: .destructive, action: onSkipAll)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This chat runs commands without asking")
                }
            }
        }
        .confirmationDialog(content.target?.alwaysTitle ?? "", isPresented: $confirmingAlways, titleVisibility: .visible) {
            Button("Always allow") { onChoice(.always) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(BotApprovalRequest.Target.alwaysConsequence)
        }
    }

    private var rows: [[ApprovalChoice]] {
        let choices = [ApprovalChoice.once, .deny, .session, .always].filter(content.choices.contains)
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return stride(from: 0, to: choices.count, by: columns).map {
            Array(choices[$0..<min($0 + columns, choices.count)])
        }
    }

    private func approvalButton(_ choice: ApprovalChoice) -> some View {
        Button(role: choice == .deny ? .destructive : nil) {
            if content.target != nil, choice == .always { confirmingAlways = true } else { onChoice(choice) }
        } label: {
            Label(title(for: choice), systemImage: Self.symbol(for: choice))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.chatDecision(Self.emphasis(for: choice)))
        .disabled(isResponding || (choice != .deny && content.schedule?.kept.isEmpty == true))
    }

    private func title(for choice: ApprovalChoice) -> String {
        if content.target != nil, let title = BotApprovalRequest.Target.choiceTitle(choice) { return title }
        if choice == .once, let kept = content.schedule?.kept.count {
            return kept == 0 ? String(localized: "Allow Tasks") : String(localized: "Allow \(kept) Tasks")
        }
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
}
