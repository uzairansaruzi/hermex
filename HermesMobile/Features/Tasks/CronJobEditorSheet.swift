import SwiftUI

struct CronJobEditorSheet: View {
    let title: String
    let saveTitle: String
    let isSaving: Bool
    let errorMessage: String?
    let onSave: (_ draft: CronJobEditorDraft, _ original: CronJobEditorDraft) async -> Bool
    private let server: URL
    private let client: any CronDataClient
    private let locksProfile: Bool
    private let offersMissedRuns: Bool

    private enum Field { case name, prompt, schedule }
    @Environment(\.calendar) private var calendar
    @FocusState private var focusedField: Field?
    @State private var initialDraft: CronJobEditorDraft
    @State private var schedule: TaskScheduleSelection
    @State private var showsDiscardConfirmation = false
    @State private var saveRequested = false
    @State private var draft: CronJobEditorDraft
    @State private var configuration: CronJobEditorConfigurationLoader
    @State private var isPresentingModelPicker = false
    @State private var isPresentingProfilePicker = false
    @State private var isPresentingSkillsPicker = false
    @State private var draftAtProfilePick: CronJobEditorDraft?
    @Environment(\.dismiss) private var dismiss

    private let serverDeliveryOptions: [CronDeliveryOption]?

    private var deliverPickerOptions: [CronDeliverPickerOption]? {
        CronDeliverPicker.options(
            serverOptions: configuration.deliveryOptions ?? serverDeliveryOptions,
            currentValue: draft.deliver,
            initialValue: initialDraft.deliver
        )
    }

    init(
        title: String,
        server: URL,
        draft: CronJobEditorDraft,
        saveTitle: String,
        isSaving: Bool,
        errorMessage: String?,
        deliveryOptions: [CronDeliveryOption]? = nil,
        client: (any CronDataClient)? = nil,
        locksProfile: Bool = false,
        offersMissedRuns: Bool = false,
        onSave: @escaping (_ draft: CronJobEditorDraft, _ original: CronJobEditorDraft) async -> Bool
    ) {
        let client = client ?? APIClient(baseURL: server)
        self.title = title
        self.saveTitle = saveTitle
        self.isSaving = isSaving
        self.errorMessage = errorMessage
        self.onSave = onSave
        self.server = server
        self.client = client
        self.locksProfile = locksProfile
        self.offersMissedRuns = offersMissedRuns
        self.serverDeliveryOptions = deliveryOptions
        _initialDraft = State(initialValue: draft)
        _schedule = State(initialValue: TaskScheduleSelection(draft.trimmedSchedule))
        _draft = State(initialValue: draft)
        _configuration = State(initialValue: CronJobEditorConfigurationLoader(
            server: server, client: client, profile: draft.trimmedProfile
        ))
    }

    var body: some View {
        NavigationStack {
            AppForm {
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(AppFont.callout())
                            .foregroundStyle(.red)
                    }
                }

                Section("Task") {
                    TextField("Name (optional)", text: $draft.name)
                        .focused($focusedField, equals: .name)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .prompt }

                    TextField("Prompt", text: $draft.prompt, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($focusedField, equals: .prompt)

                    if client.cronFeatures != .hermes {
                        TextField("Schedule", text: $draft.schedule)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                if client.cronFeatures == .hermes {
                    scheduleSection
                }

                Section("Delivery") {
                    if let deliverPickerOptions {
                        Picker("Deliver", selection: $draft.deliver) {
                            ForEach(deliverPickerOptions) { option in
                                Group {
                                    if option.isCustom {
                                        Text("\(option.label) (custom)")
                                    } else {
                                        Text(option.label)
                                    }
                                }
                                .tag(option.value)
                            }
                        }
                    } else {
                        TextField("Deliver", text: $draft.deliver)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if client.cronFeatures.hasToastNotifications {
                        Toggle("Toast Notifications", isOn: $draft.toastNotifications)
                    }

                    if offersMissedRuns {
                        Picker("Missed runs", selection: $draft.missedRuns) {
                            ForEach(CronMissedRuns.allCases) { choice in
                                Text(choice.label).tag(choice)
                            }
                        }
                    }
                }

                Section {
                    CronJobPickerRow(
                        title: "Skills",
                        value: draft.skills.isEmpty ? String(localized: "None") : draft.skills.joined(separator: ", "),
                        isPlaceholder: draft.skills.isEmpty,
                        hint: "Opens the task skills picker.",
                        errorMessage: configuration.skillsErrorMessage,
                        onRetry: { Task { await configuration.loadSkills() } },
                        action: { isPresentingSkillsPicker = true }
                    )

                    CronJobPickerRow(
                        title: "Model",
                        value: modelSelection.map { ModelDisplayNames.displayLabel(for: $0.id, displayName: $0.displayName) }
                            ?? String(localized: "Server default"),
                        detail: modelSelection?.providerID,
                        hint: "Opens the task model picker.",
                        action: { isPresentingModelPicker = true }
                    )

                    if locksProfile {
                        LabeledContent("Profile") {
                            Text(verbatim: profileTitle)
                                .lineLimit(2)
                        }
                    } else {
                        CronJobPickerRow(
                            title: "Profile",
                            value: profileTitle,
                            hint: "Opens the task profile picker.",
                            errorMessage: configuration.profilesErrorMessage,
                            onRetry: { Task { await configuration.loadProfiles() } },
                            action: { isPresentingProfilePicker = true }
                        )
                    }
                } header: {
                    Text("Configuration")
                }
            }
            .disabled(isBusy)
            .scrollDismissesKeyboard(.immediately)
            .themedPageBackground()
            .navigationTitle(title)
            .editorNavigationBar()
            .task(id: ObjectIdentifier(configuration)) {
                let loader = configuration
                await loader.load()
                guard let earlier = draftAtProfilePick, !Task.isCancelled else { return }
                draftAtProfilePick = nil
                draft.keepChoices(madeBefore: earlier, offeredTargets: loader.deliveryOptions?.compactMap(\.value),
                                  offeredSkills: loader.skillsErrorMessage == nil ? loader.skills.compactMap(\.name) : nil)
            }
            .onChange(of: draft.trimmedProfile) { _, profile in
                guard client.cronFeatures.isProfileScoped else { return }
                if draftAtProfilePick == nil { draftAtProfilePick = draft }
                configuration = CronJobEditorConfigurationLoader(server: server, client: client, profile: profile)
            }
            .sheet(isPresented: $isPresentingModelPicker) {
                ModelPickerSheet(
                    configuration: .cronJob,
                    modelGroups: configuration.modelGroups,
                    selectedModelID: draft.trimmedModel,
                    selectedModelProviderID: draft.trimmedProvider,
                    isSelected: { option in
                        option.matchesSelection(
                            modelID: draft.trimmedModel,
                            providerID: draft.trimmedProvider
                        )
                    },
                    loadStatus: modelLoadStatus,
                    clearAction: ModelPickerClearAction(
                        title: "Server default",
                        isSelected: draft.trimmedModel == nil,
                        action: { draft.applyModelSelection(nil) }
                    ),
                    onSelect: { option in
                        draft.applyModelSelection(option)
                    }
                )
            }
            .sheet(isPresented: $isPresentingSkillsPicker) {
                CronJobSkillsPickerSheet(
                    skills: configuration.skills,
                    selection: draft.skills,
                    isLoading: configuration.isLoadingSkills,
                    errorMessage: configuration.skillsErrorMessage,
                    onRetry: { Task { await configuration.loadSkills() } },
                    onToggle: { name in
                        draft.applySkillSelection(
                            CronJobEditorDraft.togglingSkill(name, in: draft.skills)
                        )
                    },
                    onClear: { draft.applySkillSelection([]) }
                )
            }
            .sheet(isPresented: $isPresentingProfilePicker) {
                CronJobProfilePickerSheet(
                    profiles: configuration.profiles,
                    selectedProfileName: draft.profile,
                    isLoading: configuration.isLoadingProfiles,
                    errorMessage: configuration.profilesErrorMessage,
                    onRetry: { Task { await configuration.loadProfiles() } },
                    onSelect: { name in
                        draft.applyProfileSelection(name)
                    }
                )
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges {
                            showsDiscardConfirmation = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isBusy)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        focusedField = nil
                        saveRequested = true
                    } label: {
                        if isBusy {
                            ProgressView()
                        } else {
                            Text(saveTitle)
                        }
                    }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(isBusy || !hasChanges || draft.validationMessage != nil || isPast || becomesOneTime)
                }
            }
        }
        .task(id: saveRequested) {
            guard saveRequested else { return }
            guard !isPast, !becomesOneTime else {
                saveRequested = false
                return
            }
            let saved = await onSave(draft, initialDraft)
            guard !Task.isCancelled else { return }
            saveRequested = false
            if saved { dismiss() }
        }
        .interactiveDismissDisabled(isBusy || hasChanges)
        .alert("Discard local changes?", isPresented: $showsDiscardConfirmation) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .adaptiveFormPresentation()
    }

    private var isBusy: Bool { isSaving || saveRequested }
    private var hasChanges: Bool { draft != initialDraft }
    private var isPast: Bool {
        guard client.cronFeatures == .hermes, draft.schedule != initialDraft.schedule else { return false }
        let runAt = schedule.kind == .once ? schedule.runAt : CronDateValue.isoDate(from: draft.trimmedSchedule)
        return runAt.map { $0 <= .now } ?? false
    }

    private var becomesOneTime: Bool {
        !offersOnce && draft.trimmedSchedule != initialDraft.trimmedSchedule
            && TaskScheduleSelection.runsOnce(draft.trimmedSchedule)
    }

    private var offersOnce: Bool {
        client.cronFeatures != .hermes || initialDraft.trimmedSchedule.isEmpty
            || TaskScheduleSelection.runsOnce(initialDraft.trimmedSchedule)
    }

    private var scheduleSection: some View {
        Section {
            Picker("Schedule", selection: $schedule.kind) {
                if schedule.kind == nil {
                    Text("Choose…").tag(TaskScheduleSelection.Kind?.none).disabled(true)
                }
                ForEach(TaskScheduleSelection.Kind.allCases.filter { $0 != .once || offersOnce }, id: \.self) { kind in
                    Text(kind.label).tag(kind as TaskScheduleSelection.Kind?)
                }
            }
            switch schedule.kind {
            case .none:
                EmptyView()
            case .once:
                DatePicker("Run at", selection: $schedule.runAt, in: min(schedule.runAt, .now)...)
                    .datePickerStyle(.compact)
            case .weekly, .weekdays, .weekends, .daily:
                if schedule.kind == .weekly {
                    Picker("Day", selection: $schedule.weekday) {
                        ForEach(0..<7, id: \.self) { index in
                            let day = (calendar.firstWeekday - 1 + index) % 7
                            Text(calendar.standaloneWeekdaySymbols[day]).tag(day)
                        }
                    }
                }
                DatePicker("Hermes time", selection: $schedule.time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.compact)
                    .environment(\.timeZone, .gmt)
            case .custom:
                TextField("Schedule", text: $schedule.custom, axis: .vertical)
                    .font(AppFont.body().monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .schedule)
            }
        } footer: {
            if becomesOneTime {
                Text("Repeating tasks can't become one-time runs.")
            } else if isPast {
                Text("Choose a future time.")
            } else if schedule.kind == .custom, let summary = CronScheduleHumanizer.describe(schedule.custom) {
                Text(summary.sentence)
            }
        }
        .onChange(of: schedule) { previous, selection in
            if selection.kind != previous.kind {
                focusedField = selection.kind == .custom ? .schedule : nil
            }
            if selection.kind == .custom, previous.kind != .custom, selection.custom.isEmpty {
                schedule.custom = draft.schedule
            } else {
                draft.schedule = selection.expression(preserving: initialDraft.schedule)
            }
        }
    }

    private var profileTitle: String {
        guard let name = draft.trimmedProfile else { return String(localized: "Server default") }
        return configuration.profiles.first { $0.normalizedName == name }?.displayName ?? name
    }

    private var modelSelection: ModelCatalogOption? {
        CronJobModelSelection.resolve(
            modelID: draft.model,
            providerID: draft.provider,
            in: configuration.modelGroups
        )
    }

    private var modelLoadStatus: ModelPickerLoadStatus {
        if configuration.isLoadingModels, configuration.modelGroups.isEmpty { return .loading }
        if let message = configuration.modelsErrorMessage, configuration.modelGroups.isEmpty {
            return .failed(message)
        }
        return .loaded
    }
}
