import Foundation
import Observation

enum KanbanCardEditorMode: Equatable, Sendable {
    case create
    case edit(cardID: String)
}

enum KanbanReviewField: Hashable {
    case title, body, status, priority, assignee, tenant, model, thinking
}

enum KanbanCardEditorField: Equatable, Sendable {
    case title
    case priority
    case status
    case workspacePath
    case maximumRuntime
    case prerequisite
}

enum KanbanCardEditorSubmission: Equatable, Sendable {
    case idle
    case validationFailed(KanbanCardEditorField)
    case saving
    case checkingResult
    case conflict
    case succeeded(cardID: String)
    case failed
    case outcomeUncertain

    var isInFlight: Bool {
        self == .saving || self == .checkingResult
    }
}

@MainActor
@Observable
final class KanbanCardEditorState: Identifiable {
    static let workspaceKinds = ["scratch", "worktree", "dir"]

    let id = UUID()

    let mode: KanbanCardEditorMode
    let board: String
    let idempotencyKey: String
    let profileOptions: [String]
    let tenantOptions: [String]
    let prerequisiteOptions: [KanbanCard]

    var title = ""
    var body = ""
    var status = "triage"
    var priorityText = "0"
    var assignee: String?
    var tenant = ""
    var workspaceKind: String {
        get { pickedWorkspaceKind ?? defaultWorkspaceKind }
        set { pickedWorkspaceKind = newValue }
    }
    var workspacePath = ""
    var skillsText = ""
    var maximumRuntimeText = ""
    var prerequisiteID = ""
    var modelOverride: ModelCatalogOption?
    var thinking: String?

    private(set) var modelGroups: [ModelCatalogGroup]?
    private(set) var submission: KanbanCardEditorSubmission = .idle
    private(set) var remoteCard: KanbanCard?
    private(set) var failureMessage: String?
    private(set) var notice: String?

    private let client: any KanbanDataClient
    private let backend: KanbanBackend
    private let defaultWorkspaceKind: String
    private var pickedWorkspaceKind: String?
    private let onCapabilityUnavailable: (KanbanWriteCapability) -> Void
    private var baselineCard: KanbanCard?
    private let baselineMatchingCardIDs: Set<String>
    private var activeAttemptID: UUID?
    private var statusAtOpen = "triage"
    private var remotePrerequisiteID: String?

    private enum MutationIntent {
        case create(KanbanCreateCardRequest)
        case edit(KanbanEditCardRequest)
    }

    init(
        mode: KanbanCardEditorMode,
        board: String,
        client: any KanbanDataClient,
        card: KanbanCard? = nil,
        prerequisiteID: String? = nil,
        defaultWorkspaceKind: String? = nil,
        profileOptions: [String] = [],
        tenantOptions: [String] = [],
        prerequisiteOptions: [KanbanCard] = [],
        baselineCards: [KanbanCard] = [],
        idempotencyKey: String = UUID().uuidString,
        onCapabilityUnavailable: @escaping (KanbanWriteCapability) -> Void = { _ in }
    ) {
        self.mode = mode
        self.board = board
        self.client = client
        backend = client.backend
        self.defaultWorkspaceKind = client.backend == .hermes
            ? defaultWorkspaceKind.flatMap { Self.workspaceKinds.contains($0) ? $0 : nil } ?? "scratch"
            : "scratch"
        self.profileOptions = profileOptions
        self.tenantOptions = tenantOptions
        self.prerequisiteOptions = prerequisiteOptions
        self.idempotencyKey = idempotencyKey
        self.onCapabilityUnavailable = onCapabilityUnavailable
        baselineCard = card
        baselineMatchingCardIDs = Set(baselineCards.compactMap(\.cardID))
        if let card {
            populate(from: card, prerequisiteID: prerequisiteID)
        }
    }

    var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    var originalStatus: String? {
        baselineCard?.status?.rawValue
    }

    var createStatuses: [String] { backend.createStatuses }

    var canEditTenant: Bool { !isEditing || backend == .webui }

    var offersWorkspacePath: Bool { backend == .webui }

    var offersModelOverrides: Bool { modelGroups != nil && originalStatus != "archived" }

    var overridesApplyOnNextRun: Bool { isEditing && originalStatus == "running" }

    var thinkingLevels: [String] {
        let levels = HermesModelCatalog.effortLevels
        guard let thinking, !levels.contains(thinking) else { return levels }
        return levels + [thinking]
    }

    static func thinkingTitle(_ level: String) -> String {
        level == "none" ? String(localized: "Off") : ReasoningEffortOption.title(for: level)
    }

    func loadModelOptions() async {
        guard backend == .hermes, modelGroups == nil else { return }
        let groups = try? await client.kanbanModelOptions()
        guard !Task.isCancelled else { return }
        modelGroups = groups
    }

    var needsReadyUnassignedConfirmation: Bool {
        !isEditing && status == "ready" && normalized(assignee) == nil
    }

    var needsRunningExitConfirmation: Bool {
        guard isEditing, status != statusAtOpen else { return false }
        return originalStatus == "running"
    }

    var hasChanges: Bool {
        if title != (baselineCard?.title ?? "") || body != (baselineCard?.body ?? "") ||
            priorityText != String(baselineCard?.priority ?? 0) || status != statusAtOpen ||
            assignee != normalized(baselineCard?.assignee) || tenant != (baselineCard?.tenant ?? "") ||
            modelOverride?.favoriteKey != baselineCard.flatMap(Self.modelOverride)?.favoriteKey ||
            thinking != normalized(baselineCard?.reasoningEffort) {
            return true
        }
        return !isEditing && (workspaceKind != defaultWorkspaceKind || !workspacePath.isEmpty || !skillsText.isEmpty ||
            !maximumRuntimeText.isEmpty || !prerequisiteID.isEmpty)
    }

    var canSubmit: Bool {
        switch submission {
        case .conflict, .checkingResult, .saving, .succeeded: false
        default: true
        }
    }

    func validationMessage(for field: KanbanCardEditorField) -> String? {
        guard submission == .validationFailed(field), invalidField == field else { return nil }
        switch field {
        case .title:
            return String(localized: "Title is required.")
        case .priority:
            return String(localized: "Priority must be a whole number from -100 through 100.")
        case .status:
            return String(localized: "Choose a supported Status.")
        case .workspacePath:
            return String(localized: "Workspace path is required for this workspace kind.")
        case .maximumRuntime:
            return String(localized: "Maximum Runtime must be a whole number of seconds greater than 0.")
        case .prerequisite:
            return String(localized: "Choose a valid Prerequisite.")
        }
    }

    func save(allowsMutation: Bool, readyUnassignedConfirmed: Bool = false) async {
        guard !Task.isCancelled, canSubmit else { return }
        guard allowsMutation else {
            submission = .failed
            return
        }
        guard validate() else { return }
        if needsReadyUnassignedConfirmation && !readyUnassignedConfirmed {
            return
        }

        let attemptID = UUID()
        activeAttemptID = attemptID
        failureMessage = nil
        submission = .saving

        if case let .edit(cardID) = mode {
            do {
                let detail = try await client.kanbanCardDetail(
                    KanbanCardDetailRequest(cardID: cardID, board: board)
                )
                try KanbanCardDetailValidator.validate(detail, requestedCardID: cardID)
                guard isCurrent(attemptID), let latest = detail.card else { return }
                guard detail.readOnly != true, latest.hasSupportedStatus else {
                    failureMessage = latest.hasSupportedStatus ? String(localized: "Read-only") : String(localized: "Unknown Status")
                    submission = .failed
                    activeAttemptID = nil
                    return
                }
                if hasRemoteChange(latest) {
                    remoteCard = latest
                    remotePrerequisiteID = detail.links?.prerequisites?.first
                    submission = .conflict
                    activeAttemptID = nil
                    return
                }
            } catch {
                guard isCurrent(attemptID) else { return }
                submission = .failed
                activeAttemptID = nil
                return
            }
        }

        guard validate() else {
            activeAttemptID = nil
            return
        }
        if needsReadyUnassignedConfirmation && !readyUnassignedConfirmed {
            submission = .idle
            activeAttemptID = nil
            return
        }
        let intent: MutationIntent
        switch mode {
        case .create:
            intent = .create(createRequest())
        case let .edit(cardID):
            intent = .edit(editRequest(cardID: cardID))
        }
        submission = .saving
        do {
            let envelope: KanbanCardMutationEnvelope
            switch intent {
            case let .create(request):
                envelope = try await client.createKanbanCard(request)
            case let .edit(request):
                envelope = try await client.editKanbanCard(request)
            }
            guard isCurrent(attemptID) else { return }
            let card = try KanbanCardMutationValidator.validate(
                envelope,
                expectedCardID: editedCardID
            )
            guard intendedValuesAppear(in: card, intent: intent) else {
                throw KanbanContractViolation.missingCardStatus
            }
            notice = envelope.warning
            complete(with: card, attemptID: attemptID)
        } catch {
            guard isCurrent(attemptID) else { return }
            if KanbanEndpointCompatibility.isMissingCapability(error) {
                onCapabilityUnavailable(isEditing ? .editCard : .createCard)
            }
            if isDefinitiveWriteFailure(error) {
                failureMessage = KanbanWriteRefusal.message(for: error)
                submission = .failed
                activeAttemptID = nil
            } else {
                await reconcileAmbiguousOutcome(intent: intent, attemptID: attemptID)
            }
        }
    }

    var reviewChanges: [EditChange<KanbanReviewField>] {
        guard let current = remoteCard, let opened = baselineCard, submission == .conflict else { return [] }
        var changes: [EditChange<KanbanReviewField>] = []
        func append(_ key: KanbanReviewField, _ label: String, _ server: String?, _ draft: String?, edited: Bool,
                    differs: Bool? = nil) {
            guard differs ?? (server != draft) else { return }
            changes.append(EditChange(id: key, label: label, server: server, draft: draft, suggested: edited ? .draft : .server))
        }
        func modelName(_ model: ModelCatalogOption?) -> String? {
            guard let model else { return nil }
            return model.providerID.map { $0 + " · " + model.id } ?? model.id
        }
        append(.title, String(localized: "Title"), current.title ?? "", title, edited: title != (opened.title ?? ""))
        append(.body, String(localized: "Description"), current.body ?? "", body, edited: body != (opened.body ?? ""))
        if createStatuses.contains(status), let remote = current.status?.rawValue {
            append(.status, String(localized: "Status"), KanbanStatusPresentation(remote).title,
                   KanbanStatusPresentation(status).title, edited: status != statusAtOpen, differs: remote != status)
        }
        append(.priority, String(localized: "Priority"), String(current.priority ?? 0), priorityText,
               edited: priorityText != String(opened.priority ?? 0))
        append(.assignee, String(localized: "Assigned Profile"), normalized(current.assignee), assignee,
               edited: assignee != normalized(opened.assignee))
        if canEditTenant {
            append(.tenant, String(localized: "Tenant"), normalized(current.tenant), normalized(tenant),
                   edited: tenant != (opened.tenant ?? ""))
        }
        if backend == .hermes, current.status?.rawValue != "archived" {
            append(.model, String(localized: "Model"), modelName(Self.modelOverride(of: current)), modelName(modelOverride),
                   edited: modelOverride?.favoriteKey != Self.modelOverride(of: opened)?.favoriteKey)
            append(.thinking, String(localized: "Thinking"), normalized(current.reasoningEffort).map(Self.thinkingTitle),
                   thinking.map(Self.thinkingTitle), edited: thinking != normalized(opened.reasoningEffort))
        }
        return changes
    }

    func reloadServerVersion(keepingDraft fields: Set<KanbanReviewField> = []) {
        guard let remoteCard, submission == .conflict else { return }
        populate(from: remoteCard, prerequisiteID: remotePrerequisiteID, keepingDraft: fields)
        baselineCard = remoteCard
        self.remoteCard = nil
        remotePrerequisiteID = nil
        submission = .idle
    }

    func dismissError() {
        guard !submission.isInFlight else { return }
        submission = .idle
    }

    private var editedCardID: String? {
        guard case let .edit(cardID) = mode else { return nil }
        return cardID
    }

    func validate() -> Bool {
        guard let field = invalidField else { return true }
        submission = .validationFailed(field)
        return false
    }

    private var invalidField: KanbanCardEditorField? {
        guard normalized(title) != nil else { return .title }
        guard let priority = Int(priorityText), (-100...100).contains(priority) else { return .priority }
        guard createStatuses.contains(status) || (isEditing && status == statusAtOpen) else { return .status }
        guard !isEditing else { return nil }
        guard Self.workspaceKinds.contains(workspaceKind) else { return .workspacePath }
        if offersWorkspacePath, workspaceKind != "scratch", normalized(workspacePath) == nil { return .workspacePath }
        if !maximumRuntimeText.isEmpty, Int(maximumRuntimeText).map({ $0 > 0 }) != true { return .maximumRuntime }
        if prerequisiteID.count > 255 { return .prerequisite }
        return nil
    }

    private func createRequest() -> KanbanCreateCardRequest {
        KanbanCreateCardRequest(
            board: board,
            title: normalized(title)!,
            body: normalized(body) == nil ? nil : body,
            status: status,
            priority: Int(priorityText) == 0 ? nil : Int(priorityText),
            assignee: normalized(assignee),
            tenant: normalized(tenant),
            workspaceKind: backend == .hermes && pickedWorkspaceKind == nil && workspaceKind == "scratch"
                ? nil : workspaceKind,
            workspacePath: offersWorkspacePath ? normalized(workspacePath) : nil,
            skills: parsedSkills,
            maxRuntimeSeconds: Int(maximumRuntimeText),
            prerequisiteID: normalized(prerequisiteID),
            idempotencyKey: idempotencyKey,
            modelOverride: modelOverride,
            reasoningEffort: thinking
        )
    }

    private func editRequest(cardID: String) -> KanbanEditCardRequest {
        let current = baselineCard
        return KanbanEditCardRequest(
            cardID: cardID,
            board: board,
            title: normalized(title)!,
            body: body,
            tenant: normalized(tenant),
            priority: Int(priorityText)!,
            assignee: normalized(assignee),
            status: status == statusAtOpen ? nil : status,
            changesAssignee: normalized(assignee) != normalized(current?.assignee),
            modelOverride: modelOverride?.favoriteKey == current.flatMap(Self.modelOverride)?.favoriteKey
                ? nil : modelOverride.map { .set($0) } ?? .inherit,
            reasoningEffort: thinking == normalized(current?.reasoningEffort) ? nil : thinking.map { .set($0) } ?? .inherit
        )
    }

    private var parsedSkills: [String]? {
        let values = skillsText
            .split(separator: ",")
            .compactMap { normalized(String($0)) }
        return values.isEmpty ? nil : values
    }

    private func reconcileAmbiguousOutcome(intent: MutationIntent, attemptID: UUID) async {
        submission = .checkingResult
        do {
            switch mode {
            case .create:
                let snapshot = try await client.kanbanBoard(KanbanBoardRequest(board: board))
                guard isCurrent(attemptID) else { return }
                let matches = (snapshot.columns ?? [])
                    .flatMap { $0.cards ?? [] }
                    .filter { card in
                        guard let id = card.cardID, !baselineMatchingCardIDs.contains(id) else { return false }
                        return intendedValuesAppear(in: card, intent: intent)
                    }
                if matches.count == 1, let card = matches.first {
                    complete(with: card, attemptID: attemptID)
                } else if matches.isEmpty {
                    submission = .failed
                    activeAttemptID = nil
                } else {
                    submission = .outcomeUncertain
                    activeAttemptID = nil
                }
            case let .edit(cardID):
                let detail = try await client.kanbanCardDetail(
                    KanbanCardDetailRequest(cardID: cardID, board: board)
                )
                try KanbanCardDetailValidator.validate(detail, requestedCardID: cardID)
                guard isCurrent(attemptID), let card = detail.card else { return }
                if intendedValuesAppear(in: card, intent: intent) {
                    complete(with: card, attemptID: attemptID)
                } else {
                    remoteCard = card
                    remotePrerequisiteID = detail.links?.prerequisites?.first
                    submission = .failed
                    activeAttemptID = nil
                }
            }
        } catch {
            guard isCurrent(attemptID) else { return }
            submission = .outcomeUncertain
            activeAttemptID = nil
        }
    }

    private func complete(with card: KanbanCard, attemptID: UUID) {
        guard isCurrent(attemptID), let cardID = normalized(card.cardID) else { return }
        baselineCard = card
        remoteCard = nil
        remotePrerequisiteID = nil
        submission = .succeeded(cardID: cardID)
        activeAttemptID = nil
    }

    private func intendedValuesAppear(in card: KanbanCard, intent: MutationIntent) -> Bool {
        switch intent {
        case let .create(request):
            let hostDecides = backend == .hermes
            return normalized(card.title) == normalized(request.title)
                && normalized(card.body) == normalized(request.body)
                && normalized(card.assignee) == normalized(request.assignee)
                && (normalized(card.tenant) == normalized(request.tenant) || (hostDecides && request.tenant == nil))
                && (card.priority ?? 0) == (request.priority ?? 0)
                && backend.accepts(card.status?.rawValue, requested: request.status, from: nil)
                && (normalized(card.workspaceKind) == normalized(request.workspaceKind)
                    || (hostDecides && request.workspaceKind == nil))
                && normalized(card.workspacePath) == normalized(request.workspacePath)
                && (card.skills ?? []) == (request.skills ?? [])
                && card.maxRuntimeSeconds == request.maxRuntimeSeconds
                && Self.modelOverride(of: card)?.favoriteKey == request.modelOverride?.favoriteKey
                && normalized(card.reasoningEffort) == request.reasoningEffort
        case let .edit(request):
            return normalized(card.title) == normalized(request.title)
                && normalized(card.body) == normalized(request.body)
                && normalized(card.assignee) == normalized(request.assignee)
                && normalized(card.tenant) == normalized(request.tenant)
                && (card.priority ?? 0) == request.priority
                && (request.status.map { backend.accepts(card.status?.rawValue, requested: $0, from: statusAtOpen) } ?? true)
                && request.modelOverride.map { Self.modelOverride(of: card)?.favoriteKey == $0.value?.favoriteKey } ?? true
                && request.reasoningEffort.map { normalized(card.reasoningEffort) == $0.value } ?? true
        }
    }

    private func hasRemoteChange(_ card: KanbanCard) -> Bool {
        guard let baselineCard else { return true }
        return fingerprint(card) != fingerprint(baselineCard)
    }

    private func fingerprint(_ card: KanbanCard) -> [String] {
        [
            normalized(card.title) ?? "",
            card.body ?? "",
            normalized(card.assignee) ?? "",
            normalized(card.tenant) ?? "",
            String(card.priority ?? 0),
            normalized(card.status?.rawValue) ?? "",
            normalized(card.workspaceKind) ?? "",
            normalized(card.workspacePath) ?? "",
            (card.skills ?? []).joined(separator: "\u{1F}"),
            card.maxRuntimeSeconds.map(String.init) ?? "",
            normalized(card.modelOverride) ?? "",
            normalized(card.providerOverride) ?? "",
            normalized(card.reasoningEffort) ?? ""
        ]
    }

    private func populate(from card: KanbanCard, prerequisiteID: String?, keepingDraft fields: Set<KanbanReviewField> = []) {
        if !fields.contains(.title) { title = card.title ?? "" }
        if !fields.contains(.body) { body = card.body ?? "" }
        statusAtOpen = card.status?.rawValue ?? "triage"
        if !fields.contains(.status) || !createStatuses.contains(status) { status = statusAtOpen }
        if !fields.contains(.priority) { priorityText = String(card.priority ?? 0) }
        if !fields.contains(.assignee) { assignee = normalized(card.assignee) }
        if !fields.contains(.tenant) || !canEditTenant { tenant = card.tenant ?? "" }
        workspaceKind = card.workspaceKind.flatMap { Self.workspaceKinds.contains($0) ? $0 : nil } ?? "scratch"
        workspacePath = card.workspacePath ?? ""
        skillsText = (card.skills ?? []).joined(separator: ", ")
        maximumRuntimeText = card.maxRuntimeSeconds.map(String.init) ?? ""
        self.prerequisiteID = prerequisiteID ?? ""
        let keepsOverrides = card.status?.rawValue != "archived"
        if !fields.contains(.model) || !keepsOverrides { modelOverride = Self.modelOverride(of: card) }
        if !fields.contains(.thinking) || !keepsOverrides { thinking = normalized(card.reasoningEffort) }
    }

    private static func modelOverride(of card: KanbanCard) -> ModelCatalogOption? {
        guard let id = card.modelOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        let provider = card.providerOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ModelCatalogOption(id: id, displayName: id, providerID: provider?.isEmpty == false ? provider : nil)
    }

    private func isCurrent(_ attemptID: UUID) -> Bool {
        activeAttemptID == attemptID && !Task.isCancelled
    }

    private func isDefinitiveWriteFailure(_ error: Error) -> Bool {
        guard let apiError = error as? APIError else { return error is KanbanWriteRefusal }
        switch apiError {
        case .unauthorized, .invalidServerURL:
            return true
        case let .http(statusCode, _):
            return (400..<500).contains(statusCode) && statusCode != 408
        case .network, .decoding:
            return false
        }
    }

    private func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
