import SwiftUI

struct KanbanCardDetailView: View {
    let featureModel: KanbanFeatureState
    @State private var state: KanbanCardDetailState?

    init(featureModel: KanbanFeatureState, cardID: String) {
        self.featureModel = featureModel
        _state = State(initialValue: featureModel.makeCardDetailState(cardID: cardID))
    }

    var body: some View {
        Group {
            if let state {
                KanbanCardDetailContent(featureModel: featureModel, state: state)
            } else {
                ContentUnavailableView("Unavailable", systemImage: "exclamationmark.triangle")
            }
        }
        .themedPageBackground()
        .navigationTitle("Card")
        .editorNavigationBar()
        .preserveNavigationOnResize()
        .transcriptLinks()
    }
}

private struct KanbanCardDetailContent: View {
    let featureModel: KanbanFeatureState
    @Bindable var state: KanbanCardDetailState
    @State private var showsOperationalHistory = false
    @State private var cardEditor: KanbanCardEditorState?
    @State private var pendingRunningAction: KanbanPendingCardAction?
    @State private var pendingWorkerStop: KanbanPendingCardAction?
    @State private var pendingCompletion: KanbanCard?
    @State private var showsPrerequisites = false
    @FocusState private var commentFieldIsFocused: Bool
    @State private var toast = ActionToastState()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private static let commentID = "kanban-comment-input"

    private var canWrite: Bool {
        state.board == featureModel.selectedBoardSlug && featureModel.canWriteDetail(state.detail)
    }

    private var canComment: Bool { canWrite && featureModel.canAddComments }

    private var canEdit: Bool {
        canWrite && featureModel.canEditCards && !featureModel.isMutatingCard(state.cardID)
    }

    var body: some View {
        Group {
            switch state.loadState {
            case .idle, .loading:
                ProgressView("Loading")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded:
                ScrollViewReader { proxy in
                    detailList
                        .onScrollGeometryChange(for: CGSize.self) { geometry in
                            geometry.visibleRect.size
                        } action: { before, after in
                            if commentFieldIsFocused, after.width != before.width || after.height < before.height {
                                proxy.scrollTo(Self.commentID, anchor: .top)
                            }
                        }
                        .onChange(of: commentFieldIsFocused) { _, focused in
                            if focused { proxy.scrollTo(Self.commentID, anchor: .top) }
                        }
                }
            case .missingCard:
                unavailable(
                    title: "No Content",
                    detail: "This Card no longer exists on this Board. The Board has been refreshed.",
                    systemImage: "rectangle.portrait.slash"
                )
            case .missingBoard:
                unavailable(
                    title: "No Content",
                    detail: "This Board no longer exists. Return to Kanban to choose another Board.",
                    systemImage: "rectangle.stack.badge.minus"
                )
            case .failed:
                unavailable(
                    title: "Error",
                    detail: "The server response could not be read.",
                    systemImage: "exclamationmark.triangle"
                )
            }
        }
        .task { await state.load() }
        .task(id: featureModel.detailRefreshRevision) {
            await state.reconcile(revision: featureModel.detailRefreshRevision)
        }
        .overlay(alignment: .top) {
            ActionToastView(state: toast, edge: .top)
                .frame(maxWidth: 420)
                .padding(.horizontal, 24)
                .padding(.top, 12)
        }
        .onDisappear { toast.dismiss() }
        .onChange(of: featureModel.mutationState(for: state.cardID)) { _, mutation in
            if mutation?.phase == .succeeded {
                confirm(String(localized: "Updated"))
            } else if mutation != nil {
                toast.dismiss()
            }
        }
        .onChange(of: state.commentSubmission) { _, submission in
            if submission == .succeeded {
                if state.commentDraft.isEmpty { commentFieldIsFocused = false }
                confirm(String(localized: "Added"))
            }
            if submission == .validationFailed || submission == .failed {
                commentFieldIsFocused = true
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Edit") {
                    guard let detail = state.detail else { return }
                    cardEditor = featureModel.makeEditCardEditorState(detail: detail)
                }
                .disabled(!canEdit || state.loadState != .loaded)
                if let card = state.detail?.card {
                    cardActionsMenu(card)
                }
            }
        }
        .sheet(item: $cardEditor) { editor in
            KanbanCardEditorView(
                state: editor,
                allowsMutation: canEdit,
                onSaved: {
                    await featureModel.reconcileAfterCardMutation(notice: editor.notice)
                    await state.refresh()
                }
            )
        }
        .alert(
            "Leave Running?",
            isPresented: Binding(
                get: { pendingRunningAction != nil },
                set: { if !$0 { pendingRunningAction = nil } }
            ),
            presenting: pendingRunningAction
        ) { pending in
            Button("Cancel", role: .cancel) { pendingRunningAction = nil }
            Button("Continue", role: .destructive) {
                pendingRunningAction = nil
                perform(pending.action, for: pending.card, confirmingRunningExit: true)
            }
        } message: { _ in
            Text("Leaving Running may clear the Card's claim and worker state.")
        }
        .kanbanCompletionPrompt(card: $pendingCompletion) { card, note in
            perform(.complete(result: note), for: card, confirmingRunningExit: true)
        }
        .alert(
            pendingWorkerStop?.action == .reclaim ? Text("Reclaim this Card?") : Text("Stop this run?"),
            isPresented: Binding(
                get: { pendingWorkerStop != nil },
                set: { if !$0 { pendingWorkerStop = nil } }
            ),
            presenting: pendingWorkerStop
        ) { pending in
            Button("Cancel", role: .cancel) { pendingWorkerStop = nil }
            Button(role: .destructive) {
                pendingWorkerStop = nil
                perform(pending.action, for: pending.card)
            } label: {
                pending.action == .reclaim ? Text("Reclaim") : Text("Terminate Run")
            }
        } message: { pending in
            Text("The worker stops. The Card may start again.")
        }
    }

    private func confirm(_ message: String) {
        toast.show(ActionToast(message: message, systemImage: "checkmark.circle.fill",
                               accessibilityLabel: message, tone: .success, edge: .top))
    }

    private var detailList: some View {
        AppList {
            if featureModel.isOffline || featureModel.loadedDetailIsStale {
                Label("Offline—showing previously loaded data", systemImage: "wifi.slash")
                    .foregroundStyle(.orange)
                    .accessibilityLabel(Text("Offline—showing previously loaded data"))
            }

            if let card = state.detail?.card {
                let displayedCard = featureModel.displayedCard(card)
                descriptionSection(displayedCard)
                mutationSection(displayedCard)
            }
            commentsSection
            dependenciesSection
            operationalHistorySection
        }
        .refreshable { await state.refresh() }
        .scrollDismissesKeyboard(.interactively)
        .adaptiveReadableScrollContent(maxWidth: AdaptiveReadableContentWidth.secondaryDestination)
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .environment(\.markdownTableEdgeFadeColor, Color(.appGroupedSurface))
    }

    @ViewBuilder
    private func descriptionSection(_ card: KanbanCard) -> some View {
        let status = KanbanStatusPresentation(card.status?.rawValue ?? "")
        Section {
            VStack(alignment: .leading, spacing: 12) {
                let title = nonEmpty(card.title) ?? featureModel.allCards.first { $0.cardID == card.cardID }?.title
                Text(verbatim: title ?? state.cardID)
                    .font(AppFont.title3().bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { summaryMetadata(status, card: card) }
                    VStack(alignment: .leading, spacing: 8) { summaryMetadata(status, card: card) }
                }
                .font(AppFont.subheadline(weight: .medium))
                if let body = nonEmpty(card.body) {
                    MarkdownRenderer(content: body)
                        .textSelection(.enabled)
                }
            }
            .padding(.vertical, 4)
            DisclosureGroup("Metadata") { metadata(card) }
                .tint(Color(.appTextSecondary))
        }
    }

    @ViewBuilder
    private func summaryMetadata(_ status: KanbanStatusPresentation, card: KanbanCard) -> some View {
        HStack(spacing: 6) {
            Circle().fill(status.color).frame(width: 9, height: 9)
            Text(status.title)
        }
        if let priority = card.priority {
            Text(verbatim: "P\(priority)")
                .font(AppFont.mono(style: .caption, weight: .semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color(.appFillTertiary), in: .rect(cornerRadius: 6))
                .accessibilityLabel("Priority")
                .accessibilityValue(priority.formatted())
        }
        Label(card.assignee ?? String(localized: "Unassigned"), systemImage: "person")
            .foregroundStyle(.appSecondary)
    }

    @ViewBuilder
    private func metadata(_ card: KanbanCard) -> some View {
        Group {
            LabeledContent("Card ID") { selectable(card.cardID) }
            if let tenant = nonEmpty(card.tenant) {
                LabeledContent("Tenant") { Text(verbatim: tenant).textSelection(.enabled) }
            }
            if let created = KanbanDetailDateFormatter.format(card.createdAt) {
                LabeledContent("Created") { Text(verbatim: created) }
            }
            if let updated = KanbanDetailDateFormatter.format(card.updatedAt) {
                LabeledContent("Updated") { Text(verbatim: updated) }
            }
            if let skills = card.skills, !skills.isEmpty {
                LabeledContent("Skills") {
                    Text(verbatim: skills.joined(separator: ", ")).textSelection(.enabled)
                }
            }
            if let runtime = card.maxRuntimeSeconds {
                LabeledContent("Maximum Runtime") {
                    Text(KanbanDurationFormatter.full(runtime))
                }
            }
            if let model = nonEmpty(card.modelOverride) {
                LabeledContent("Model") { Text(verbatim: model).textSelection(.enabled) }
            }
            if let thinking = nonEmpty(card.reasoningEffort) {
                LabeledContent("Thinking") { Text(verbatim: KanbanCardEditorState.thinkingTitle(thinking)) }
            }
        }
    }

    private var commentsSection: some View {
        Section {
            let comments = state.detail?.comments ?? []
            if !comments.isEmpty {
                ForEach(comments, id: \.presentationID) { comment in
                    VStack(alignment: .leading) {
                        if let body = nonEmpty(comment.body) {
                            MarkdownRenderer(content: body)
                                .textSelection(.enabled)
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { commentMetadata(comment) }
                            VStack(alignment: .leading) { commentMetadata(comment) }
                        }
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField("Comment", text: $state.commentDraft, axis: .vertical)
                    .lineLimit(1...(dynamicTypeSize.isAccessibilitySize ? 3 : 6))
                    .frame(minHeight: 44)
                    .focused($commentFieldIsFocused)
                    .disabled(!canComment || state.commentSubmission.isInFlight)
                    .accessibilityHint(Text("Comments cannot be edited or deleted after sending."))

                PendingRequestSubmitButton(
                    isBusy: state.commentSubmission.isInFlight,
                    canSubmit: canComment && state.canSubmitDraft
                ) {
                    Task { await state.submitComment(allowsMutation: canComment) }
                }
                .accessibilityLabel(state.commentSubmission == .failed ? Text("Try Again") : Text("Send"))
            }
            .id(Self.commentID)

            commentSubmissionMessage
        } header: {
            Text(KanbanCountFormatter.comments(state.detail?.comments?.count ?? 0))
        } appFooter: {
            if !featureModel.canAddComments, featureModel.isOffline {
                Text("Offline Data")
            } else if featureModel.unavailableWriteCapabilities.contains(.comments) {
                Text("Unavailable")
            } else if !canComment {
                Text("Read-only")
            } else if !state.commentDraft.isEmpty {
                Text("Comments cannot be edited or deleted after sending.")
            }
        }
    }

    @ViewBuilder
    private var commentSubmissionMessage: some View {
        switch state.commentSubmission {
        case .idle:
            EmptyView()
        case .validationFailed:
            Label("Comment cannot be blank.", systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
        case .submitting:
            Label("Loading", systemImage: "paperplane")
        case .checkingResult:
            Label("Checking Result", systemImage: "arrow.triangle.2.circlepath")
        case .succeeded:
            EmptyView()
        case .failed:
            VStack(alignment: .leading) {
                Label("Failed", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                if let message = state.commentFailureMessage {
                    Text(verbatim: message)
                        .font(AppFont.footnote())
                }
            }
        case .outcomeUncertain:
            VStack(alignment: .leading) {
                Label("Outcome Uncertain", systemImage: "questionmark.circle")
                    .foregroundStyle(.orange)
                Button("Refresh") { Task { await state.refresh() } }
            }
        }
    }

    @ViewBuilder
    private var dependenciesSection: some View {
        if let card = state.detail?.card, let cardID = card.cardID {
            let ids = featureModel.displayedPrerequisites(for: cardID, canonical: state.detail?.links?.prerequisites ?? [])
            let dependents = state.detail?.links?.dependents ?? []
            let cards = featureModel.allCards
            let excluded = Set(ids).union([cardID])
            let choices = cards.filter { $0.cardID.map { !excluded.contains($0) } == true }
            let enabled = canChangeLinks(for: card)
            Section("Dependencies") {
                if !ids.isEmpty {
                    Text(KanbanCountFormatter.prerequisites(ids.count))
                        .font(AppFont.headline()).accessibilityAddTraits(.isHeader)
                    ForEach(ids, id: \.self) { id in
                        HStack(spacing: 8) {
                            relatedCard(id, in: cards)
                            Button(role: .destructive) { changePrerequisite(id, adding: false) } label: {
                                Image(systemName: "minus.circle")
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .disabled(!enabled)
                            .accessibilityLabel(Text("Remove \(id) as Prerequisite"))
                        }
                    }
                }
                Button("Add Prerequisite", systemImage: "plus") {
                    commentFieldIsFocused = false
                    showsPrerequisites = true
                }
                .frame(minHeight: 44)
                .disabled(!enabled || choices.isEmpty)
                .sheet(isPresented: $showsPrerequisites) {
                    KanbanPrerequisitePicker(cards: choices, selection: nil, allowsPick: enabled) { id in
                        changePrerequisite(id, adding: true)
                    }
                }
                if !dependents.isEmpty {
                    Text(KanbanCountFormatter.dependents(dependents.count))
                        .font(AppFont.headline()).accessibilityAddTraits(.isHeader)
                    ForEach(dependents, id: \.self) { id in
                        relatedCard(id, in: cards)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func relatedCard(_ id: String, in cards: [KanbanCard]) -> some View {
        if let related = cards.first(where: { $0.cardID == id }), state.board == featureModel.selectedBoardSlug {
            NavigationLink {
                KanbanCardDetailView(featureModel: featureModel, cardID: id)
            } label: {
                KanbanRelatedCardLabel(id: id, card: related)
            }
        } else {
            Text(verbatim: id).font(AppFont.mono(style: .callout)).textSelection(.enabled)
        }
    }

    private func canChangeLinks(for card: KanbanCard) -> Bool {
        canWrite && featureModel.canMutateCard(card) && !featureModel.isMutatingCard(card.cardID)
    }

    private func changePrerequisite(_ id: String, adding: Bool) {
        Task {
            guard let card = state.detail?.card, canChangeLinks(for: card) else { return }
            if adding {
                guard featureModel.allCards.contains(where: { $0.cardID == id }),
                      state.detail?.links?.prerequisites?.contains(id) != true else { return }
                await featureModel.addPrerequisite(id, to: card)
            } else {
                await featureModel.removePrerequisite(id, from: card)
            }
        }
    }

    @ViewBuilder
    private func mutationSection(_ card: KanbanCard) -> some View {
        let showsUndo = featureModel.hasAvailableArchiveUndo && featureModel.archiveUndo?.cardID == card.cardID
        if let mutation = featureModel.mutationState(for: card.cardID), mutation.phase != .succeeded || showsUndo {
            Section {
                switch mutation.phase {
                case .updating:
                    Label("Updating…", systemImage: "arrow.triangle.2.circlepath")
                case .checkingResult:
                    Label("Checking Result", systemImage: "arrow.triangle.2.circlepath")
                case .succeeded:
                    EmptyView()
                case .failed:
                    Label("The server refused or did not apply this update.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                    if let message = mutation.message {
                        Text(verbatim: message)
                            .font(AppFont.footnote())
                            .textSelection(.enabled)
                    }
                    if case .undoArchive = mutation.kind {
                        EmptyView()
                    } else if mutation.kind.offersRetry {
                        Button("Try Again") { retryMutation(for: card) }.disabled(!canWrite)
                    }
                case .outcomeUncertain:
                    Label("Outcome Uncertain", systemImage: "questionmark.circle")
                        .foregroundStyle(.orange)
                    if case .undoArchive = mutation.kind {
                        EmptyView()
                    } else {
                        Button("Refresh") { Task { await featureModel.checkUncertainMutation(for: card) } }
                    }
                }
                if showsUndo {
                    if mutation.phase == .outcomeUncertain,
                       case .undoArchive = mutation.kind {
                        Button("Refresh") {
                            Task { await featureModel.checkUncertainMutation(for: card) }
                        }
                    } else {
                        Button(mutation.phase == .failed ? "Try Again" : "Undo Archive") {
                            Task { await featureModel.undoArchive() }
                        }
                    }
                }
            }
        }
    }

    private func cardActionsMenu(_ card: KanbanCard) -> some View {
        Menu {
            let destinations = featureModel.moveDestinations(for: card)
            if !destinations.isEmpty {
                Menu("Move") {
                    ForEach(destinations, id: \.self) { destination in
                        Button(KanbanStatusPresentation(destination).title) {
                            request(.move(destination), for: card)
                        }
                    }
                }
            }
            if card.status?.rawValue == "blocked" {
                Button("Unblock") { request(.unblock, for: card) }
            } else if featureModel.canBlock(card) {
                Button("Block") { request(.block, for: card) }
            }
            if featureModel.canComplete(card) {
                Button("Complete") { request(.complete(result: nil), for: card) }
            }
            if featureModel.canStopWorker(card) {
                Button("Reclaim") { pendingWorkerStop = KanbanPendingCardAction(card: card, action: .reclaim) }
                    .accessibilityLabel(Text("Reclaim Card"))
            }
            if card.status?.rawValue != "archived" {
                Button("Archive", role: .destructive) { request(.archive, for: card) }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .disabled(!canWrite || !featureModel.canMutateCard(card) || featureModel.isMutatingCard(card.cardID))
        .accessibilityLabel(Text("Card Actions"))
    }

    private func request(_ action: KanbanCardAction, for card: KanbanCard) {
        if action == .complete(result: nil), featureModel.completionNeedsResult(card) {
            pendingCompletion = card
        } else if card.status?.rawValue == "running" {
            pendingRunningAction = KanbanPendingCardAction(card: card, action: action)
        } else {
            perform(action, for: card)
        }
    }

    private func perform(
        _ action: KanbanCardAction,
        for card: KanbanCard,
        confirmingRunningExit: Bool = false
    ) {
        Task {
            guard canWrite else { return }
            switch action {
            case let .move(status):
                await featureModel.moveCard(card, to: status, confirmingRunningExit: confirmingRunningExit)
            case .block:
                await featureModel.blockCard(card, reason: nil, confirmingRunningExit: confirmingRunningExit)
            case .unblock: await featureModel.unblockCard(card)
            case let .complete(result):
                await featureModel.completeCard(card, result: result, confirmingRunningExit: confirmingRunningExit)
            case .archive:
                await featureModel.archiveCard(card, confirmingRunningExit: confirmingRunningExit)
            case .reclaim:
                await featureModel.reclaimCard(card)
            case let .terminateRun(runID):
                await featureModel.terminateRun(runID, of: card)
            }
            await state.refresh()
        }
    }

    private func retryMutation(for card: KanbanCard) {
        guard card.status?.rawValue == "running",
              let mutation = featureModel.mutationState(for: card.cardID) else {
            Task { await featureModel.retryMutation(for: card) }
            return
        }
        switch mutation.kind {
        case let .status(status): request(.move(status), for: card)
        case let .complete(result): request(.complete(result: result), for: card)
        case .block: request(.block, for: card)
        case .archive: request(.archive, for: card)
        default: Task { await featureModel.retryMutation(for: card) }
        }
    }

    private var operationalHistorySection: some View {
        Section("Operational History") {
            if !showsOperationalHistory {
                Button("View all") {
                    showsOperationalHistory = true
                }
                .frame(minHeight: 44)
            } else {
                eventsContent
                dispatchRunsContent
                sensitiveMetadataContent
                workerLogContent
            }
        }
    }

    private var eventsContent: some View {
        DisclosureGroup("Events") {
            let events = state.detail?.events ?? []
            if events.isEmpty {
                Text("No Content").foregroundStyle(.appSecondary)
            } else {
                ForEach(events, id: \.presentationID) { event in
                    VStack(alignment: .leading) {
                        Text(verbatim: eventSummary(event))
                            .textSelection(.enabled)
                        if let date = KanbanDetailDateFormatter.format(event.createdAt) {
                            Text(verbatim: date)
                                .font(AppFont.caption())
                                .foregroundStyle(.appSecondary)
                        }
                    }
                }
            }
        }
    }

    private var dispatchRunsContent: some View {
        DisclosureGroup("Dispatch Runs") {
            let runs = state.detail?.runs ?? []
            if runs.isEmpty {
                Text("No Content").foregroundStyle(.appSecondary)
            } else {
                ForEach(runs, id: \.presentationID) { run in
                    VStack(alignment: .leading) {
                        Text(verbatim: [run.status, run.outcome].compactMap { $0 }.joined(separator: " · "))
                            .font(AppFont.headline())
                        if let summary = nonEmpty(run.summary) {
                            Text(verbatim: summary).textSelection(.enabled)
                        }
                        if let error = nonEmpty(run.error) {
                            Text(verbatim: error)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                        }
                        if let range = runDateRange(run) {
                            Text(verbatim: range)
                                .font(AppFont.caption())
                                .foregroundStyle(.appSecondary)
                        }
                        if let runID = nonEmpty(run.runID) {
                            LabeledContent("Run ID") { selectable(runID) }
                        }
                        if canWrite, let card = state.detail?.card, let runID = run.openRunID, featureModel.canStopWorker(card) {
                            Button("Terminate Run", role: .destructive) {
                                pendingWorkerStop = KanbanPendingCardAction(card: card, action: .terminateRun(runID))
                            }
                            .buttonStyle(.borderless)
                            .disabled(featureModel.isMutatingCard(card.cardID))
                            .frame(minHeight: 44)
                            .accessibilityLabel(Text("Stop this run"))
                        }
                        if let workerID = nonEmpty(run.workerID) {
                            LabeledContent("Worker ID") { selectable(workerID) }
                        }
                        if let tail = nonEmpty(run.logTail) {
                            Text(verbatim: tail)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var sensitiveMetadataContent: some View {
        if let card = state.detail?.card {
            DisclosureGroup("Operational Metadata") {
                if let kind = nonEmpty(card.workspaceKind) {
                    LabeledContent("Workspace") { selectable(kind) }
                }
                if let path = nonEmpty(card.workspacePath) {
                    selectable(path)
                }
                if let runID = nonEmpty(card.currentRunID) {
                    LabeledContent("Run ID") { selectable(runID) }
                }
                if let claim = nonEmpty(card.claimLock) {
                    LabeledContent("Claim ID") { selectable(claim) }
                }
                if let expiry = KanbanDetailDateFormatter.format(card.claimExpires) {
                    LabeledContent("Claim Expires") { Text(verbatim: expiry) }
                }
                if let worker = nonEmpty(card.workerID) {
                    LabeledContent("Worker ID") { selectable(worker) }
                }
            }
        }
    }

    @ViewBuilder
    private var workerLogContent: some View {
        DisclosureGroup("Worker Log") {
            switch state.workerLogState {
            case .idle:
                Button("Load Worker Log") { Task { await state.loadWorkerLog() } }
                    .frame(minHeight: 44)
            case .loading:
                ProgressView("Loading")
            case .absent:
                Text("No Content")
                    .foregroundStyle(.appSecondary)
            case let .loaded(log):
                if log.truncated == true {
                    Label("Only the last part of this log is shown.", systemImage: "scissors")
                        .font(AppFont.footnote())
                        .foregroundStyle(.orange)
                }
                Text(verbatim: log.content ?? "")
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Button("Refresh") { Task { await state.loadWorkerLog() } }
            case .failed:
                Label("Failed", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                Button("Try Again") { Task { await state.loadWorkerLog() } }
            }
        }
    }

    @ViewBuilder
    private func commentMetadata(_ comment: KanbanComment) -> some View {
        if let author = nonEmpty(comment.author) { Text(verbatim: author) }
        if let date = KanbanDetailDateFormatter.format(comment.createdAt) { Text(verbatim: date) }
    }

    private func eventSummary(_ event: KanbanDetailEvent) -> String {
        let details = [
            event.payload?.status,
            event.payload?.reason,
            event.payload?.summary,
            event.payload?.fields?.joined(separator: ", ")
        ].compactMap(nonEmpty)
        return ([event.kind].compactMap { $0 } + details).joined(separator: ": ")
    }

    private func runDateRange(_ run: KanbanDispatchRun) -> String? {
        let dates = [run.startedAt, run.finishedAt].compactMap(KanbanDetailDateFormatter.format)
        return dates.isEmpty ? nil : dates.joined(separator: " → ")
    }

    private func selectable(_ value: String?) -> some View {
        Text(verbatim: value ?? String(localized: "Unknown"))
            .textSelection(.enabled)
    }

    private func unavailable(title: LocalizedStringKey, detail: LocalizedStringKey, systemImage: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(detail)
        } actions: {
            if state.loadState == .failed {
                Button("Try Again") { Task { await state.refresh() } }
                    .frame(minHeight: 44)
            }
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

private enum KanbanDetailDateFormatter {
    static func format(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        let date: Date?
        if let seconds = Double(value) {
            date = Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1_000 : seconds)
        } else {
            date = iso8601.date(from: value)
        }
        guard let date else { return value }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private static let iso8601 = ISO8601DateFormatter()
}

private enum KanbanDurationFormatter {
    static func full(_ seconds: Int) -> String {
        formatter.string(from: TimeInterval(max(0, seconds))) ?? String(localized: "Unknown")
    }

    private static let formatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .full
        return formatter
    }()
}
