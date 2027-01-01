import SwiftUI

struct TaskDetailView: View {
    let server: URL
    let onMutation: (CronJobListMutation) -> Void

    @State private var viewModel: TaskDetailViewModel
    @State private var isPresentingEditTask = false
    @State private var isConfirmingDelete = false
    @State private var isConfirmingRunNow = false
    @State private var isConfirmingStop = false
    @State private var runNowTask: Task<Void, Never>?
    @State private var stopTask: Task<Void, Never>?
    @State private var selectedRun: CronRunHistoryItem?
    @State private var refreshing: Task<Void, Never>?
    @State private var fixAfterRunCloses: FailedTaskRun?
    @State private var fixOpening: Task<Void, Never>?
    @State private var fixChat: HermesSessionChat?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        job: CronJob,
        runningElapsed: Double?,
        tracksLiveRuns: Bool = false,
        server: URL,
        client: (any CronDataClient)? = nil,
        readList: (@MainActor () async throws -> CronJobList?)? = nil,
        onMutation: @escaping (CronJobListMutation) -> Void = { _ in }
    ) {
        self.server = server
        self.onMutation = onMutation
        let viewModel = TaskDetailViewModel(
            job: job, runningElapsed: runningElapsed, tracksLiveRuns: tracksLiveRuns, server: server, client: client
        )
        viewModel.readList = readList
        _viewModel = State(initialValue: viewModel)
    }

    private var features: CronFeatures { viewModel.client.cronFeatures }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TaskDetailHeaderCard(
                    job: viewModel.job,
                    runningElapsed: viewModel.runningElapsed,
                    isBusy: isActionDisabled,
                    canSeeFullOutput: viewModel.latestRun != nil,
                    showsRunNow: features.offersRunNow(for: viewModel.job),
                    runNowState: viewModel.runNowState,
                    showsStop: viewModel.offersStop,
                    isStopping: viewModel.isStopping,
                    runNow: requestRunNow,
                    stop: { isConfirmingStop = true },
                    togglePauseResume: { Task { await togglePauseResume() } },
                    seeFullOutput: {
                        if let latest = viewModel.latestRun { open(latest) }
                    },
                    failedDeliveryService: viewModel.failedDeliveryService,
                    canOpenFix: viewModel.failedLastRun.map { viewModel.canOpenFix(for: $0) } ?? false,
                    fixInChat: viewModel.failedLastRun.map { failed in { fixInChat(failed) } }
                )

                actionStatusSection
                promptCard
                latestOutputCard
                configurationCard

                if !viewModel.isHistoryUnavailable {
                    TaskRunHistorySection(
                        runs: viewModel.runs,
                        total: viewModel.runTotal,
                        isLoading: viewModel.isLoadingHistory,
                        isLoadingMore: viewModel.isLoadingMoreRuns,
                        canLoadMore: viewModel.canLoadMoreRuns,
                        remainingCount: viewModel.remainingRunCount,
                        errorMessage: viewModel.historyErrorMessage,
                        outcome: viewModel.outcome,
                        selectRun: open,
                        retry: { Task { await viewModel.loadHistory() } },
                        loadMore: { Task { await viewModel.loadMoreRuns() } }
                    )
                }
            }
            .padding()
        }
        .themedPageBackground()
        .navigationTitle("Task")
        .editorNavigationBar()
        .adaptiveReadableScrollContent(maxWidth: AdaptiveReadableContentWidth.secondaryDestination)
        .preserveNavigationOnResize()
        .refreshable { await refresh() }
        .toolbar { toolbarContent }
        .sheet(isPresented: $isPresentingEditTask, onDismiss: viewModel.clearActionError) {
            CronJobEditorSheet(
                title: String(localized: "Edit Task"),
                server: server,
                draft: CronJobEditorDraft(job: viewModel.job),
                saveTitle: String(localized: "Save"),
                isSaving: viewModel.isMutating,
                errorMessage: viewModel.actionErrorMessage,
                deliveryOptions: viewModel.deliveryOptions,
                client: viewModel.client,
                locksProfile: features.isProfileScoped,
                offersMissedRuns: viewModel.offersMissedRuns
            ) { draft, original in
                let didUpdate = await viewModel.update(from: draft, original: original)
                handleActionResult(didUpdate)
                return didUpdate
            }
        }
        .sheet(item: $selectedRun, onDismiss: finishRunSheet) { run in
            TaskRunOutputSheet(
                run: run,
                output: viewModel.runOutput,
                isLoading: viewModel.isLoadingRunOutput,
                errorMessage: viewModel.runOutputErrorMessage,
                retry: { Task { await viewModel.loadRunOutput(for: run) } },
                failure: viewModel.outcome(of: run)?.failure,
                canOpenFix: viewModel.failedRun(run).map { viewModel.canOpenFix(for: $0) } ?? false,
                fixInChat: viewModel.failedRun(run).map { failed in
                    {
                        fixAfterRunCloses = failed
                        selectedRun = nil
                    }
                }
            )
        }
        .navigationDestination(item: $fixChat) { chat in
            ChatView(hermesSession: chat, onReplace: { fixChat = $0 })
                .modifier(SessionScreenModifier(chat: chat))
                .id(chat.id)
                .preserveNavigationOnResize()
        }
        .alert("Task Profile not found", isPresented: $viewModel.isOwnerMissing) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Hermex could not find this Task's Profile, so no chat was opened.")
        }
        .alert("Delete Task?", isPresented: $isConfirmingDelete) {
            Button("Delete", role: .destructive) {
                Task { await deleteTask() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("“\(viewModel.job.displayName)” will be removed from the Hermes server.")
        }
        .alert("Run Now?", isPresented: $isConfirmingRunNow) {
            Button("Run Now", action: startRunNow)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This also resumes the Task.")
        }
        .alert("Stop this run?", isPresented: $isConfirmingStop) {
            Button("Stop", role: .destructive, action: startStop)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The Task keeps its schedule.")
        }
        .task {
            await loadDetail()
        }
        .onDisappear {
            runNowTask?.cancel()
            runNowTask = nil
            stopTask?.cancel()
            stopTask = nil
            refreshing?.cancel()
            refreshing = nil
            fixOpening?.cancel()
            fixOpening = nil
            fixAfterRunCloses = nil
        }
    }

    @ViewBuilder
    private var actionStatusSection: some View {
        if viewModel.isMutating {
            HStack(spacing: 8) {
                ProgressView()
                Text("Updating task...")
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
            }
        } else if let actionErrorMessage = viewModel.actionErrorMessage {
            Text(actionErrorMessage)
                .font(AppFont.footnote())
                .foregroundStyle(.red)
        } else if let actionNotice = viewModel.actionNotice {
            Text(actionNotice)
                .font(AppFont.footnote())
                .foregroundStyle(.appSecondary)
        }
    }

    @ViewBuilder
    private var promptCard: some View {
        if let prompt = viewModel.job.prompt, !prompt.isEmpty {
            SectionCard(title: String(localized: "Prompt")) {
                Text(prompt)
                    .font(AppFont.callout())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var latestOutputCard: some View {
        if viewModel.job.failure != nil || viewModel.isHistoryUnavailable,
           let output = viewModel.outputs.first,
           let content = output.content,
           !content.isEmpty {
            SectionCard(title: String(localized: "Run Output")) {
                Text(content.strippingANSIEscapes())
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var configurationCard: some View {
        let fields = TaskConfigurationField.fields(for: viewModel.job)

        return SectionCard {
            DisclosureGroup {
                configurationFields(fields)
                    .padding(.top, 12)
            } label: {
                Label("Configuration", systemImage: "slider.horizontal.3")
                    .font(AppFont.callout(weight: .medium))
                    .foregroundStyle(.appPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
    }

    private func configurationFields(_ fields: [TaskConfigurationField]) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(fields) { field in
                        VStack(alignment: .leading, spacing: 1) {
                            configurationLabel(field)
                            configurationValue(field)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(fields) { field in
                        GridRow {
                            configurationLabel(field)
                                .gridColumnAlignment(.leading)
                            configurationValue(field)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .font(AppFont.subheadline())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func configurationLabel(_ field: TaskConfigurationField) -> some View {
        Text(field.title)
            .foregroundStyle(.appSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func configurationValue(_ field: TaskConfigurationField) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(field.value)
                .foregroundStyle(.appPrimary)
                .textSelection(.enabled)

            if let detail = field.detail {
                Text(detail)
                    .font(AppFont.caption().monospaced())
                    .foregroundStyle(.appSecondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                viewModel.clearActionError()
                isPresentingEditTask = true
            } label: {
                Label("Edit Task", systemImage: "pencil")
            }
            .disabled(isActionDisabled)

            Menu {
                if viewModel.offersStop {
                    Button {
                        isConfirmingStop = true
                    } label: {
                        Label(viewModel.isStopping ? String(localized: "Stopping…") : String(localized: "Stop"),
                              systemImage: "stop.fill")
                    }
                    .disabled(isActionDisabled || viewModel.isStopping)
                } else if features.offersRunNow(for: viewModel.job) {
                    Button(action: requestRunNow) {
                        Label("Run Now", systemImage: "play.fill")
                    }
                    .disabled(isActionDisabled || viewModel.runNowState != .idle)
                }

                Button {
                    Task { await togglePauseResume() }
                } label: {
                    Label(viewModel.job.pauseResumeTitle, systemImage: viewModel.job.pauseResumeSystemImage)
                }
                .disabled(isActionDisabled)

                Button {
                    Task { await refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(viewModel.isLoading)

                Divider()

                Button(role: .destructive) {
                    isConfirmingDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(isActionDisabled)
            } label: {
                Label("Task Actions", systemImage: "ellipsis.circle")
            }
            .disabled(viewModel.isMutating)
        }
    }

    private var isActionDisabled: Bool {
        viewModel.isMutating || viewModel.job.jobId == nil
    }

    private func open(_ run: CronRunHistoryItem) {
        selectedRun = run
        Task { await viewModel.loadRunOutput(for: run) }
    }

    private func finishRunSheet() {
        viewModel.clearRunOutput()
        guard let failed = fixAfterRunCloses else { return }
        fixAfterRunCloses = nil
        fixInChat(failed)
    }

    private func fixInChat(_ failed: FailedTaskRun) {
        guard fixOpening == nil else { return }
        fixOpening = Task {
            let chat = await viewModel.openFix(for: failed)
            guard !Task.isCancelled else { return }
            fixOpening = nil
            guard selectedRun == nil, !isPresentingEditTask else { return }
            fixChat = chat
        }
    }

    private func refresh() async {
        refreshing?.cancel()
        let load = Task { await loadDetail() }
        refreshing = load
        await load.value
    }

    private func loadDetail() async {
        await viewModel.load()

        guard !Task.isCancelled else { return }
        if let mutation = viewModel.lastMutation {
            onMutation(mutation)
        }
    }

    private func requestRunNow() {
        if features.runNowResumes(viewModel.job) {
            isConfirmingRunNow = true
        } else {
            startRunNow()
        }
    }

    private func startRunNow() {
        guard runNowTask == nil else { return }
        let run = Task {
            let didRun = await viewModel.runNow()
            guard !Task.isCancelled else { return }
            runNowTask = nil
            handleActionResult(didRun)
        }
        if features.runNowWaitsForRun {
            runNowTask = run
        }
    }

    private func startStop() {
        guard stopTask == nil else { return }
        stopTask = Task {
            let didStop = await viewModel.stop()
            guard !Task.isCancelled else { return }
            stopTask = nil
            handleActionResult(didStop)
        }
    }

    private func togglePauseResume() async {
        let didMutate: Bool
        if viewModel.job.shouldResume {
            didMutate = await viewModel.resume()
        } else {
            didMutate = await viewModel.pause()
        }
        handleActionResult(didMutate)
    }

    private func deleteTask() async {
        let didDelete = await viewModel.delete()
        handleActionResult(didDelete)

        if didDelete {
            dismiss()
        }
    }

    private func handleActionResult(_ success: Bool) {
        guard success, let mutation = viewModel.lastMutation else {
            return
        }

        onMutation(mutation)
    }
}
