import SwiftUI
import UIKit

struct BotPendingRequestCard: View {
    static let cornerRadius: CGFloat = 14

    let request: BotPendingRequest
    let identity: String
    let isEnabled: Bool
    let canStop: Bool
    let isAnswering: Bool
    let resolution: BotRequestResolution?
    let onApprove: (BotApprovalRequest.Choice) -> Void
    let onAnswer: ([BotQuestionAnswer]) -> Void
    let onSkip: () -> Void
    let onCredential: (String) -> Void
    let onStop: () -> Void
    let onConnection: (BotConnectionOperation.Answer) -> Void
    var subject: HermesRequestSubject = .bot
    var summary: ApprovalSummaryPresentation? = nil
    var questionDraft: BotQuestionDraft?
    var compact = false
    @State private var localQuestionDraft = BotQuestionDraft()
    @Environment(\.pendingRequestExpansion) private var expansion

    var body: some View {
        if expansion == nil {
            content.pendingRequestCardSurface(cornerRadius: Self.cornerRadius)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            switch request {
            case .approval(let approval):
                BotApprovalRequestBody(
                    approval: approval, identity: identity, isEnabled: isEnabled,
                    isAnswering: isAnswering, onApprove: onApprove, summary: summary
                )
            case .question(let question):
                BotQuestionRequestBody(
                    question: question, draft: questionDraft ?? localQuestionDraft, compact: compact,
                    identity: identity, isEnabled: isEnabled,
                    isAnswering: isAnswering, onAnswer: onAnswer, onSkip: onSkip
                )
            case .credential(let credential):
                BotCredentialRequestBody(
                    credential: credential, identity: identity, isEnabled: isEnabled,
                    isAnswering: isAnswering, onCredential: onCredential
                )
                .id(credential.requestID)
            case .desktopTask(let task):
                HermesDesktopTaskRequestBody(task: task, identity: identity, subject: subject, canStop: canStop, onStop: onStop)
            case .connection(let operation):
                HermesConnectionRequestBody(
                    operation: operation, identity: identity, subject: subject, isEnabled: isEnabled,
                    isAnswering: isAnswering, onConnection: onConnection
                )
                .id(operation.opID)
            }
            if let resolution {
                Text(resolution.message(subject))
                    .font(AppFont.caption())
                    .foregroundStyle(resolution.outcome == .answered ? Color(.appTextSecondary) : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, compact ? 8 : 16)
        .frame(maxWidth: 560, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onChange(of: request.requestID, initial: true) { announce() }
    }

    private func announce() {
        guard UIAccessibility.isVoiceOverRunning else { return }
        let summary: String
        switch request {
        case .approval(let approval):
            summary = approval.target?.name ?? approval.consequence ?? approval.command ?? String(localized: "Approval required")
        case .question(let question):
            summary = question.questions.first?.prompt ?? String(localized: "Input needed")
        case .credential(let credential):
            summary = credential.title
        case .desktopTask(let task):
            summary = task.kind.title(subject)
        case .connection:
            summary = String(localized: "Connect apps")
        }
        AccessibilityNotification.Announcement(String(localized: "Input needed: \(summary)")).post()
    }
}

private struct BotApprovalRequestBody: View {
    let approval: BotApprovalRequest
    let identity: String
    let isEnabled: Bool
    let isAnswering: Bool
    let onApprove: (BotApprovalRequest.Choice) -> Void
    var summary: ApprovalSummaryPresentation? = nil
    @AppStorage(ApprovalSummaries.enabledKey) private var explainsApprovals = ApprovalSummaries.enabledByDefault

    var body: some View {
        HermesRequestHeader(
            systemImage: approval.target?.systemImage ?? "exclamationmark.triangle.fill",
            tint: .orange,
            title: approval.target?.title ?? String(localized: "Approval required"), identity: identity
        )
        if let target = approval.target {
            ApprovalTargetDetails(target: target, risk: approval.risk, offersOnce: approval.choices.contains(.once))
        } else {
            commandDetails
        }
        if let scope = approval.scopeLine {
            Text(scope)
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        ApprovalActions(
            content: approval.requestContent(pendingCount: 1),
            isResponding: !isEnabled || isAnswering,
            onChoice: { choice in
                guard let answer = BotApprovalRequest.Choice(rawValue: choice.rawValue) else { return }
                onApprove(answer)
            }
        )
    }

    @ViewBuilder private var commandDetails: some View {
        if let consequence = approval.consequence {
            Text(consequence)
                .font(AppFont.subheadline())
                .foregroundStyle(.appPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let command = approval.command {
            ApprovalCommandText(command: command)
        }
        if explainsApprovals, let summary {
            ApprovalSummaryLine(presentation: summary)
        }
    }
}

private struct BotQuestionRequestBody: View {
    let question: BotQuestionRequest
    let draft: BotQuestionDraft
    let compact: Bool
    let identity: String
    let isEnabled: Bool
    let isAnswering: Bool
    let onAnswer: ([BotQuestionAnswer]) -> Void
    let onSkip: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var focusedQuestion: String?

    private var submitsOnTap: Bool {
        !question.isBatch && question.questions.first?.allowsMultipleChoices == false
    }

    private var headerPrompt: String? {
        guard question.questions.count == 1, let prompt = question.questions.first?.prompt,
              !prompt.contains(where: \.isNewline), prompt.count <= 100 else { return nil }
        return prompt
    }

    private var unanswered: [BotQuestionRequest.Question] { question.questions.filter { !$0.isAnswered } }

    private var canSubmit: Bool { isEnabled && !isAnswering && hasAnswer }

    private var hasAnswer: Bool {
        !unanswered.isEmpty && unanswered.allSatisfy { item in
            !(draft.picked[item.id]?.isEmpty ?? true)
                || !(draft.typed[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        HermesRequestHeader(
            systemImage: "questionmark.circle", tint: Color(.appTextSecondary),
            title: question.questions.count > 1
                ? String(localized: "\(question.questions.count) questions")
                : headerPrompt ?? String(localized: "Input needed"),
            identity: question.questions.count > 1
                ? String(localized: "\(question.unansweredCount) still to answer · \(identity)")
                : identity
        )
        .onAppear { focusedQuestion = draft.focusedQuestion }
        .onChange(of: focusedQuestion) { _, id in draft.focusedQuestion = id }
        ForEach(question.questions) { item in
            VStack(alignment: .leading, spacing: compact ? 6 : 10) {
                if headerPrompt == nil {
                    Text(item.prompt)
                        .font(AppFont.body(weight: .medium))
                        .foregroundStyle(.appPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let locked = item.lockedAnswer {
                    Label(locked, systemImage: "checkmark.circle.fill")
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                        .accessibilityLabel(Text("Already answered: \(locked)"))
                } else {
                    ForEach(item.choices) { choice in
                        choiceButton(choice, in: item)
                    }
                    responseField(for: item)
                }
            }
        }
        if !submitsOnTap {
            HStack(spacing: 8) {
                Button { onAnswer(answers()) } label: {
                    Label("Send answers", systemImage: "arrow.up.circle.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.chatDecision(.primary))
                .disabled(!canSubmit)

                Button(action: onSkip) {
                    Text("Skip").frame(maxWidth: .infinity)
                }
                .buttonStyle(.chatDecision(.secondary))
                .disabled(!isEnabled || isAnswering)
            }
        }
    }

    @ViewBuilder
    private func choiceButton(_ choice: BotQuestionRequest.Choice, in item: BotQuestionRequest.Question) -> some View {
        let isPicked = draft.picked[item.id]?.contains(choice.id) == true
        Button {
            if submitsOnTap {
                onAnswer([BotQuestionAnswer(questionID: item.wireID, text: choice.wireLabel)])
            } else {
                toggle(choice, in: item)
            }
        } label: {
            HStack(spacing: 8) {
                if !submitsOnTap {
                    Image(systemName: selectionSymbol(isPicked: isPicked, item: item))
                        .foregroundStyle(isPicked ? Color.accentColor : Color(.appTextSecondary))
                        .accessibilityHidden(true)
                }
                Text(choice.label)
                    .font(AppFont.callout(weight: .semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if choice.isRecommended {
                    Text("Recommended")
                        .font(AppFont.caption2(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .foregroundStyle(.appPrimary)
            .pendingRequestChoiceSurface(reduceTransparency: reduceTransparency)
        }
        .buttonStyle(.chatTactile(.capsule))
        .disabled(!isEnabled || isAnswering)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func responseField(for item: BotQuestionRequest.Question) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Type a response", text: binding(for: item), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused($focusedQuestion, equals: item.id)
                .tint(Color(.appAccent))
                .pendingRequestFieldSurface(focused: focusedQuestion == item.id)
                .disabled(!isEnabled || isAnswering)

            if submitsOnTap {
                PendingRequestSubmitButton(isBusy: isAnswering, canSubmit: canSubmit) { onAnswer(answers()) }
                    .accessibilityLabel("Send answer")
            }
        }
    }

    private func selectionSymbol(isPicked: Bool, item: BotQuestionRequest.Question) -> String {
        if item.allowsMultipleChoices { return isPicked ? "checkmark.square.fill" : "square" }
        return isPicked ? "largecircle.fill.circle" : "circle"
    }

    private func binding(for item: BotQuestionRequest.Question) -> Binding<String> {
        Binding(get: { draft.typed[item.id] ?? "" }, set: { draft.typed[item.id] = $0 })
    }

    private func toggle(_ choice: BotQuestionRequest.Choice, in item: BotQuestionRequest.Question) {
        var selection = draft.picked[item.id] ?? []
        if item.allowsMultipleChoices {
            if selection.contains(choice.id) { selection.remove(choice.id) } else { selection.insert(choice.id) }
        } else {
            selection = selection.contains(choice.id) ? [] : [choice.id]
        }
        draft.picked[item.id] = selection
    }

    private func answers() -> [BotQuestionAnswer] {
        unanswered.map { item in
            let labels = item.choices.filter { draft.picked[item.id]?.contains($0.id) == true }.map(\.wireLabel)
            let free = (draft.typed[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if item.allowsMultipleChoices {
                return BotQuestionAnswer(questionID: item.wireID, selections: labels + (free.isEmpty ? [] : [free]))
            }
            return BotQuestionAnswer(questionID: item.wireID, text: free.isEmpty ? (labels.first ?? "") : free)
        }
    }
}

private struct BotCredentialRequestBody: View {
    private enum Field { case identifier, value }

    let credential: BotCredentialRequest
    let identity: String
    let isEnabled: Bool
    let isAnswering: Bool
    let onCredential: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focus: Field?
    @State private var value = ""
    @State private var identifier = ""

    private var isSaveLogin: Bool { credential.kind == .vaultSaveLogin }

    private var outgoing: String? {
        guard !value.isEmpty else { return nil }
        return isSaveLogin ? BotCredentialRequest.saveLoginValue(identifier: identifier, password: value) : value
    }

    private var canSubmit: Bool { isEnabled && !isAnswering && outgoing != nil }

    private var canEdit: Bool { isEnabled && !isAnswering }

    private var fieldTint: Color { PendingRequestSubmitButton.fill(canSubmit: canSubmit, colorScheme: colorScheme) }

    var body: some View {
        HermesRequestHeader(systemImage: symbol, tint: Color(.appTextSecondary), title: credential.title, identity: identity)
        if let detail = credential.detail {
            Text(detail)
                .font(AppFont.subheadline())
                .foregroundStyle(.appPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let block = isSaveLogin ? credential.origin : credential.envVar {
            Text(verbatim: block)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .pendingRequestBlockSurface()
        }
        VStack(alignment: .leading, spacing: 8) {
            if isSaveLogin {
                TextField("Email or username", text: $identifier)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .identifier)
                    .onSubmit { focus = .value }
                    .tint(fieldTint)
                    .pendingRequestFieldSurface(focused: focus == .identifier)
                    .disabled(!canEdit)
            }
            HStack(alignment: .bottom, spacing: 10) {
                valueField
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($focus, equals: .value)
                    .onSubmit(submit)
                    .tint(fieldTint)
                    .pendingRequestFieldSurface(focused: focus == .value)
                    .disabled(!canEdit)

                PendingRequestSubmitButton(isBusy: isAnswering, canSubmit: canSubmit, action: submit)
                    .accessibilityLabel(sendLabel)
            }
        }
        .preserveNavigationOnResize(while: focus != nil || !value.isEmpty || !identifier.isEmpty)
        if let handling = credential.handling {
            Text(handling)
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Button { onCredential("") } label: {
            Text("Skip").frame(maxWidth: .infinity)
        }
        .buttonStyle(.chatDecision(.secondary))
        .disabled(!canEdit)
        .accessibilityHint(Text(credential.kind.skipConsequence))
    }

    @ViewBuilder private var valueField: some View {
        if credential.kind == .vaultCode {
            TextField(fieldPrompt, text: $value)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .font(.system(.body, design: .monospaced))
        } else {
            SecureField(fieldPrompt, text: $value)
                .textContentType(.password)
        }
    }

    private var symbol: String {
        switch credential.kind {
        case .sudo: return "lock.shield.fill"
        case .secret: return "key.fill"
        case .vaultUnlock: return "lock.fill"
        case .vaultSaveLogin: return "person.badge.key.fill"
        case .vaultCode: return "123.rectangle.fill"
        }
    }

    private var fieldPrompt: LocalizedStringKey {
        switch credential.kind {
        case .sudo: return "Administrator password"
        case .secret: return "Secret value"
        case .vaultUnlock: return "Master password"
        case .vaultSaveLogin: return "Password"
        case .vaultCode: return "Verification code"
        }
    }

    private var sendLabel: LocalizedStringKey {
        switch credential.kind {
        case .sudo, .vaultUnlock: return "Send password"
        case .secret: return "Send secret"
        case .vaultSaveLogin: return "Save login"
        case .vaultCode: return "Send code"
        }
    }

    private func submit() {
        guard canSubmit, let outgoing else { return }
        value = ""
        identifier = ""
        onCredential(outgoing)
    }
}

struct BotRequestWithdrawalNote: View {
    let withdrawal: BotRequestWithdrawal

    var body: some View {
        Label(withdrawal.message, systemImage: withdrawal.systemImage)
            .font(AppFont.caption())
            .foregroundStyle(.appSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .onChange(of: withdrawal, initial: true) {
                guard UIAccessibility.isVoiceOverRunning else { return }
                AccessibilityNotification.Announcement(withdrawal.message).post()
            }
    }
}
