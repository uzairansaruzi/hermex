import SwiftUI

struct KanbanRelatedCardLabel: View {
    let id: String
    let card: KanbanCard

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title = card.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: title)
                    .font(AppFont.body(weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let status = card.status {
                let presentation = KanbanStatusPresentation(status.rawValue)
                Text(verbatim: "\(presentation.title) · \(id)")
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
            } else {
                Text(verbatim: id)
                    .font(AppFont.mono(style: .callout))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct KanbanPrerequisitePicker: View {
    let cards: [KanbanCard]
    let selection: String?
    var allowsPick = true
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? cards : cards.filter { $0.matchesSearch(query) }
        NavigationStack {
            AppList {
                if selection != nil && query.isEmpty {
                    Button("None") { choose("") }
                }
                ForEach(matches, id: \.cardID) { card in
                    if let id = card.cardID {
                        Button { choose(id) } label: {
                            HStack(spacing: 12) {
                                KanbanRelatedCardLabel(id: id, card: card)
                                if selection == nil {
                                    Image(systemName: "plus.circle").foregroundStyle(.tint)
                                } else if selection == id {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!allowsPick)
                        .accessibilityAddTraits(selection == id ? .isSelected : [])
                    }
                }
            }
            .overlay {
                if matches.isEmpty {
                    ContentUnavailableView("No matching Cards", systemImage: "rectangle.stack")
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Cards")
            .themedPageBackground()
            .navigationTitle(selection == nil ? String(localized: "Add Prerequisite") : String(localized: "Choose Prerequisite"))
            .editorNavigationBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func choose(_ id: String) {
        onPick(id)
        dismiss()
    }
}

struct KanbanCardEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var state: KanbanCardEditorState
    let allowsMutation: Bool
    let onSaved: @MainActor () async -> Void

    @FocusState private var focusedField: Field?
    @State private var showsReadyWarning = false
    @State private var showsReloadConfirmation = false
    @State private var showsDiscardConfirmation = false
    @State private var showsRunningWarning = false
    @State private var showsReview = false
    @State private var saveRequest: SaveRequest?
    @State private var showsModelPicker = false
    @State private var showsPrerequisitePicker = false

    private enum Field: Hashable {
        case title, body, tenant, priority, workspacePath, skills, maximumRuntime, prerequisite
    }

    private enum SaveRequest {
        case save, createReady
    }

    private enum Anchor {
        case result
    }

    private var isBusy: Bool { saveRequest != nil || state.submission.isInFlight }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                AppForm {
                    submissionSection
                    primaryFields
                    assignmentFields
                    if state.offersModelOverrides {
                        modelFields
                    }
                    createOnlyFields.disabled(state.isEditing)
                }
                .scrollDismissesKeyboard(.immediately)
                .disabled(isBusy)
                .onChange(of: state.submission) { _, result in
                    switch result {
                    case .failed, .outcomeUncertain, .conflict, .checkingResult:
                        scroll.scrollTo(Anchor.result, anchor: .top)
                    case .validationFailed:
                        focusInvalidField()
                    default:
                        break
                    }
                }
            }
            .themedPageBackground()
            .navigationTitle(state.isEditing ? String(localized: "Edit Card") : String(localized: "New Card"))
            .editorNavigationBar()
            .toolbar { editorToolbar }
            .task {
                if !state.isEditing && !state.hasChanges { focusedField = .title }
                await state.loadModelOptions()
            }
            .task(id: saveRequest) { await submit() }
            .sheet(isPresented: $showsReview) {
                EditReview(changes: state.reviewChanges) { state.reloadServerVersion(keepingDraft: $0) }
            }
            .sheet(isPresented: $showsModelPicker) { modelPicker }
            .sheet(isPresented: $showsPrerequisitePicker) {
                KanbanPrerequisitePicker(cards: state.prerequisiteOptions, selection: state.prerequisiteID) { id in
                    state.prerequisiteID = id
                }
            }
            .alert("Discard local changes?", isPresented: $showsDiscardConfirmation) {
                Button("Discard Changes", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
            .alert("Leave Running?", isPresented: $showsRunningWarning) {
                Button("Cancel", role: .cancel) {}
                Button("Continue", role: .destructive) { saveRequest = .save }
            } message: {
                Text("Leaving Running may clear the Card's claim and worker state.")
            }
            .alert("Create Ready, Unassigned Card?", isPresented: $showsReadyWarning) {
                Button("Cancel", role: .cancel) {}
                Button("Create") { saveRequest = .createReady }
            } message: {
                Text("The Dispatcher skips Ready Cards without an Assigned Profile.")
            }
            .alert("Reload Server Version?", isPresented: $showsReloadConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Reload", role: .destructive) { state.reloadServerVersion() }
            } message: {
                Text("Your local draft will be discarded.")
            }
        }
        .interactiveDismissDisabled(isBusy || state.hasChanges)
        .preserveNavigationOnResize()
    }

    private var primaryFields: some View {
        Section {
            validated(.title) {
                TextField("Title", text: $state.title)
                    .font(AppFont.headline())
                    .focused($focusedField, equals: .title)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .body }
                    .accessibilityLabel(Text("Title"))
                    .accessibilityHint(Text("Required"))
            }

            TextField("Description", text: $state.body, axis: .vertical)
                .lineLimit(2...12)
                .focused($focusedField, equals: .body)

            Picker("Status", selection: $state.status) {
                if state.isEditing, let originalStatus = state.originalStatus,
                   !state.createStatuses.contains(originalStatus) {
                    Text(KanbanStatusPresentation(originalStatus).title)
                        .tag(originalStatus)
                        .disabled(true)
                }
                ForEach(state.createStatuses, id: \.self) { status in
                    Text(KanbanStatusPresentation(status).title).tag(status)
                }
            }

            validationLabel(for: .status)

            validated(.priority) {
                LabeledContent("Priority") {
                    TextField("Priority", text: $state.priorityText)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .priority)
                        .accessibilityLabel(Text("Priority"))
                        .accessibilityHint(Text("A whole number from -100 through 100."))
                }
            }
        } appFooter: {
            if state.isEditing, let originalStatus = state.originalStatus,
               !state.createStatuses.contains(originalStatus) {
                Text("Current Status: \(KanbanStatusPresentation(originalStatus).title). Choose a permitted Status only if you want to move the Card.")
            }
        }
    }

    private var assignmentFields: some View {
        Section {
            Picker("Profile", selection: $state.assignee) {
                Text("Unassigned").tag(String?.none)
                ForEach(state.profileOptions, id: \.self) { profile in
                    Text(verbatim: profile).tag(Optional(profile))
                }
            }

            TextField("Tenant", text: $state.tenant)
                .focused($focusedField, equals: .tenant)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(!state.canEditTenant)

            if !state.tenantOptions.isEmpty, state.canEditTenant {
                Menu("Choose Tenant") {
                    Button("None") { state.tenant = "" }
                    ForEach(state.tenantOptions, id: \.self) { tenant in
                        Button(tenant) { state.tenant = tenant }
                    }
                }
            }
        } header: {
            Text("Assignment")
        }
    }

    private var modelFields: some View {
        Section {
            Button { showsModelPicker = true } label: {
                LabeledContent("Model") {
                    HStack(spacing: 6) {
                        Text(verbatim: modelTitle).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(AppFont.caption2(weight: .semibold))
                            .foregroundStyle(.appTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Picker("Thinking", selection: $state.thinking) {
                Text("Profile default").tag(String?.none)
                ForEach(state.thinkingLevels, id: \.self) { level in
                    Text(verbatim: KanbanCardEditorState.thinkingTitle(level)).tag(Optional(level))
                }
            }
        } header: {
            Text("Model")
        } appFooter: {
            if state.overridesApplyOnNextRun {
                Text("Applies the next time this Card runs.")
            }
        }
    }

    private var modelTitle: String {
        state.modelOverride.map { ModelDisplayNames.displayLabel(for: $0.id, displayName: $0.displayName) }
            ?? String(localized: "Profile default")
    }

    private var modelPicker: some View {
        ModelPickerSheet(
            configuration: ModelPickerConfiguration(
                navigationTitle: "Choose Model", dismissTitle: "Done", dismissPlacement: .topBarTrailing,
                customActionTitle: "Use Custom", requiresCustomProviderID: true,
                showsCustomFavoriteStar: false, showsModelFavoriteStars: false,
                showsCurrentCustomModelGroup: true, showsSavedCustomModelGroup: false, dismissesOnCommit: true
            ),
            modelGroups: state.modelGroups ?? [], selectedModelID: state.modelOverride?.id,
            selectedModelProviderID: state.modelOverride?.providerID,
            isSelected: { $0.matchesSelection(modelID: state.modelOverride?.id, providerID: state.modelOverride?.providerID) },
            clearAction: ModelPickerClearAction(title: "Profile default", isSelected: state.modelOverride == nil) {
                state.modelOverride = nil
            },
            onSelect: { state.modelOverride = $0 }
        )
    }

    private var createOnlyFields: some View {
        Section {
            Picker("Workspace", selection: $state.workspaceKind) {
                Text("Scratch").tag("scratch")
                Text("Worktree").tag("worktree")
                Text("Directory").tag("dir")
            }

            if state.offersWorkspacePath, state.workspaceKind != "scratch" || state.isEditing {
                validated(.workspacePath) {
                    TextField("Workspace path", text: $state.workspacePath)
                        .focused($focusedField, equals: .workspacePath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }

            TextField("Skills", text: $state.skillsText)
                .focused($focusedField, equals: .skills)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityHint(Text("Separate skill names with commas."))

            validated(.maximumRuntime) {
                LabeledContent("Maximum Runtime") {
                    TextField("Maximum Runtime", text: $state.maximumRuntimeText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .maximumRuntime)
                        .accessibilityLabel(Text("Maximum Runtime"))
                        .accessibilityHint(Text("Optional number of seconds."))
                }
            }

            validated(.prerequisite) {
                TextField("Prerequisite", text: $state.prerequisiteID)
                    .focused($focusedField, equals: .prerequisite)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            if !state.prerequisiteOptions.isEmpty {
                Button("Choose Prerequisite") {
                    focusedField = nil
                    showsPrerequisitePicker = true
                }
            }
        } header: {
            Text("Execution")
        }
    }

    private func validated(_ field: KanbanCardEditorField, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
            validationLabel(for: field)
        }
    }

    @ViewBuilder private func validationLabel(for field: KanbanCardEditorField) -> some View {
        if let message = state.validationMessage(for: field) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text(verbatim: message)
                    .foregroundStyle(.appPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(AppFont.footnote(weight: .medium))
        }
    }

    @ViewBuilder
    private var submissionSection: some View {
        switch state.submission {
        case .idle, .saving, .succeeded, .validationFailed:
            EmptyView()
        case .checkingResult:
            Section {
                Label("Checking Result", systemImage: "arrow.triangle.2.circlepath")
                    .id(Anchor.result)
            }
        case .failed:
            Section {
                Label("Failed", systemImage: "exclamationmark.circle")
                    .id(Anchor.result)
                    .foregroundStyle(.red)
                if let message = state.failureMessage {
                    Text(verbatim: message)
                        .font(AppFont.footnote())
                        .textSelection(.enabled)
                }
                Button("Try Again") { beginSubmit() }
            }
        case .outcomeUncertain:
            Section {
                Label("Outcome Uncertain", systemImage: "questionmark.circle")
                    .id(Anchor.result)
                    .foregroundStyle(.orange)
                Text("Refresh the Board before trying again.")
                Button("Try Again") { beginSubmit() }
            }
        case .conflict:
            Section {
                Label("Conflict", systemImage: "arrow.triangle.branch")
                    .id(Anchor.result)
                    .foregroundStyle(.orange)
                Text("This Card changed on the server after the editor opened. Your draft has been preserved.")
                if let remote = state.remoteCard {
                    LabeledContent("Server Title") { Text(remote.title ?? String(localized: "Untitled Card")) }
                    LabeledContent("Server Status") {
                        Text(KanbanStatusPresentation(remote.status?.rawValue ?? "").title)
                    }
                }
                Button("Reload Server Version") { showsReloadConfirmation = true }
                if !state.reviewChanges.isEmpty {
                    Button("Review and Overwrite") {
                        focusedField = nil
                        showsReview = true
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
                if state.hasChanges { showsDiscardConfirmation = true } else { dismiss() }
            }
            .disabled(isBusy)
        }
        ToolbarItem(placement: .confirmationAction) {
            Button {
                beginSubmit()
            } label: {
                if isBusy {
                    Text("Saving")
                } else {
                    Text(state.isEditing ? "Save" : "Create")
                }
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(isBusy || !allowsMutation || !state.canSubmit || (state.isEditing && !state.hasChanges))
        }
    }

    private func beginSubmit() {
        guard allowsMutation, !isBusy else { return }
        guard state.validate() else { focusInvalidField(); return }
        focusedField = nil
        if state.needsReadyUnassignedConfirmation {
            showsReadyWarning = true
        } else if state.needsRunningExitConfirmation {
            showsRunningWarning = true
        } else {
            saveRequest = .save
        }
    }

    private func submit() async {
        guard let request = saveRequest else { return }
        await state.save(allowsMutation: allowsMutation, readyUnassignedConfirmed: request == .createReady)
        guard !Task.isCancelled else { return }
        if case .succeeded = state.submission {
            await onSaved()
            if !Task.isCancelled { dismiss() }
        } else {
            saveRequest = nil
        }
    }

    private func focusInvalidField() {
        guard case let .validationFailed(field) = state.submission else { return }
        switch field {
        case .title: focusedField = .title
        case .priority: focusedField = .priority
        case .workspacePath: focusedField = .workspacePath
        case .maximumRuntime: focusedField = .maximumRuntime
        case .prerequisite: focusedField = .prerequisite
        case .status: focusedField = nil
        }
    }
}
