import SwiftUI

struct TasksView: View {
    let server: URL
    let onAPIError: (Error) -> Void
    private let newTaskProfile: String?

    @State private var viewModel: TasksViewModel
    @State private var changes: HermesChangeFeed?
    @State private var isPresentingCreateTask = false
    @State private var toast = ActionToastState()
    @State private var jobPendingDeletion: CronJob?
    @State private var jobPendingRunConfirmation: CronJob?
    @State private var jobPendingStop: CronJob?
    @State private var runNowTasks: [String: Task<Void, Never>] = [:]
    @State private var stopTasks: [String: Task<Void, Never>] = [:]
    @State private var isShowingAllRecentRuns = false

    private static let compactRecentRunCount = 3

    init(
        server: URL,
        onAPIError: @escaping (Error) -> Void,
        client: (any CronDataClient)? = nil,
        newTaskProfile: String? = nil,
        changes connection: HermesConnection? = nil
    ) {
        self.server = server
        self.onAPIError = onAPIError
        self.newTaskProfile = newTaskProfile
        _viewModel = State(initialValue: TasksViewModel(server: server, client: client))
        _changes = State(initialValue: connection.map { HermesChangeFeed(connection: $0, events: ["cron.changed"]) })
    }

    private var features: CronFeatures { viewModel.client.cronFeatures }

    var body: some View {
        content
            .themedPageBackground()
            .navigationTitle("Tasks")
            .editorNavigationBar()
            .preserveNavigationOnResize(while: viewModel.filter != .all || isShowingAllRecentRuns)
            .onAppear { UsageReports.shared.record(.tasks) }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        viewModel.clearActionError()
                        isPresentingCreateTask = true
                    } label: {
                        Label("New Task", systemImage: "plus")
                    }
                    .disabled(viewModel.isMutating)

                    Button {
                        Task { await loadTasks() }
                    } label: {
                        if viewModel.isLoading {
                            ProgressView()
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(viewModel.isLoading)
                }
            }
            .sheet(isPresented: $isPresentingCreateTask, onDismiss: {
                viewModel.clearActionError()
            }) {
                CronJobEditorSheet(
                    title: String(localized: "New Task"),
                    server: server,
                    draft: CronJobEditorDraft(profile: newTaskProfile ?? ""),
                    saveTitle: String(localized: "Create"),
                    isSaving: viewModel.isMutating,
                    errorMessage: viewModel.actionErrorMessage,
                    deliveryOptions: viewModel.deliveryOptions,
                    client: viewModel.client,
                    offersMissedRuns: viewModel.offersMissedRuns
                ) { draft, _ in
                    let didCreate = await viewModel.create(from: draft)
                    if let lastError = viewModel.lastError {
                        onAPIError(lastError)
                    }
                    return didCreate
                }
            }
            .alert("Delete Task?", isPresented: deletionConfirmationBinding, presenting: jobPendingDeletion) { job in
                Button("Delete", role: .destructive) {
                    Task { await performAction { await viewModel.delete(job) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: { job in
                Text("“\(job.displayName)” will be removed from the Hermes server.")
            }
            .alert("Run Now?", isPresented: runConfirmationBinding, presenting: jobPendingRunConfirmation) { job in
                Button("Run Now") { startRunNow(job) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This also resumes the Task.")
            }
            .alert("Stop this run?", isPresented: stopConfirmationBinding, presenting: jobPendingStop) { job in
                Button("Stop", role: .destructive) { startStop(job) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The Task keeps its schedule.")
            }
            .overlay(alignment: .bottom) {
                ActionToastView(state: toast)
                    .frame(maxWidth: 420)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
            }
            .onChange(of: viewModel.actionErrorMessage) { _, message in
                guard let message, !isPresentingCreateTask else { return }
                toast.show(.failure(message))
                viewModel.clearActionError()
            }
            .onChange(of: viewModel.actionNotice) { _, notice in
                guard let notice else { return }
                toast.show(ActionToast(message: notice, systemImage: "stop.circle", accessibilityLabel: notice))
                viewModel.clearActionNotice()
            }
            .alert("Saved", isPresented: saveWarningBinding) {
                Button("OK", role: .cancel) { viewModel.clearSaveWarning() }
            } message: {
                Text(verbatim: viewModel.saveWarning ?? "")
            }
            .task {
                await loadTasks()
            }
            .followsHermesChanges(changes) { await viewModel.refresh() }
            .onDisappear {
                toast.dismiss()
                runNowTasks.values.forEach { $0.cancel() }
                runNowTasks = [:]
                stopTasks.values.forEach { $0.cancel() }
                stopTasks = [:]
            }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.jobs.isEmpty {
            ProgressView("Loading tasks...")
        } else if let errorMessage = viewModel.errorMessage, viewModel.jobs.isEmpty {
            ContentUnavailableView {
                Label("Could Not Load Tasks", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    Task { await loadTasks() }
                }
            }
        } else if viewModel.jobs.isEmpty {
            ContentUnavailableView {
                Label("No Tasks", systemImage: "calendar.badge.clock")
            }
        } else {
            agenda
        }
    }

    @ViewBuilder
    private var agenda: some View {
        let sections = viewModel.sections()
        let showsHistory = viewModel.filter == .all && !viewModel.recentRuns.isEmpty
        let beforeHistory = sections.prefix { $0.group == .now || $0.group == .needsAttention }
        VStack(spacing: 0) {
            filterPicker
                .fixedSize(horizontal: false, vertical: true)
            if sections.isEmpty && !showsHistory && viewModel.schedulerStallAge == nil {
                noMatchingTasks
            } else {
                AppList {
                    schedulerNotice
                    if sections.isEmpty {
                        Section {
                            noMatchingTasks
                                .listRowBackground(Color.clear)
                        }
                    }

                    ForEach(beforeHistory) { section in
                        agendaSection(section)
                    }
                    if showsHistory { recentRunsSection }
                    ForEach(sections.dropFirst(beforeHistory.count)) { section in
                        agendaSection(section)
                    }
                }
                .listSectionSpacing(.compact)
                .refreshable {
                    await loadTasks()
                }
            }
        }
    }

    private func agendaSection(_ section: TaskAgendaSection) -> some View {
        Section {
            ForEach(section.jobs) { job in
                row(for: job, in: section.group)
            }
        } header: {
            HStack(spacing: 6) {
                Group {
                    switch section.group {
                    case .needsAttention:
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    case .now:
                        Image(systemName: "play.fill").foregroundStyle(.tint)
                    case .paused:
                        Image(systemName: "pause.fill").foregroundStyle(.appSecondary)
                    default:
                        EmptyView()
                    }
                }
                .accessibilityHidden(true)
                Text(section.group.title)
                    .font(AppFont.headline())
                    .foregroundStyle(.appPrimary)
                Text(section.jobs.count, format: .number)
                    .font(AppFont.subheadline())
                    .foregroundStyle(.appSecondary)
                    .monospacedDigit()
            }
            .textCase(nil)
            .accessibilityElement(children: .combine)
        }
    }

    private var noMatchingTasks: some View {
        ContentUnavailableView {
            Label("No Matching Tasks", systemImage: "line.3.horizontal.decrease.circle")
        } actions: {
            Button("Clear Filters") { viewModel.filter = .all }
        }
    }

    private var filterPicker: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(TaskFilter.allCases) { filter in
                    let selected = filter == viewModel.filter
                    Button {
                        viewModel.filter = filter
                    } label: {
                        Text(filter.title(count: viewModel.count(for: filter)))
                            .font(AppFont.subheadline(weight: selected ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(selected ? .appPrimary : .appSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(selected ? Color(.appFillSecondary) : .clear, in: Capsule())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            Menu {
                Picker("Filter", selection: $viewModel.filter) {
                    ForEach(TaskFilter.allCases) { filter in
                        Text(filter.title(count: viewModel.count(for: filter))).tag(filter)
                    }
                }
            } label: {
                Label(viewModel.filter.title(count: viewModel.count(for: viewModel.filter)),
                      systemImage: "line.3.horizontal.decrease.circle")
                    .font(AppFont.body(weight: .medium))
                    .foregroundStyle(.appPrimary)
                    .frame(minHeight: 44)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Filter"))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .background(.appMaterial(.bar))
    }

    @ViewBuilder
    private var schedulerNotice: some View {
        if let age = viewModel.schedulerStallAge {
            let stalled = Duration.seconds(age).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide,
                                                                 maximumUnitCount: 2))
            Section {
                Label {
                    Text("Scheduled Tasks aren't running. The host's scheduler hasn't checked in for \(stalled).")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .font(AppFont.footnote())
            }
        }
    }

    @ViewBuilder
    private var recentRunsSection: some View {
        let recentRuns = viewModel.recentRuns
        if !recentRuns.isEmpty {
            let isTruncated = recentRuns.count > Self.compactRecentRunCount && !isShowingAllRecentRuns
            let visibleRuns = isTruncated ? Array(recentRuns.prefix(Self.compactRecentRunCount)) : recentRuns

            Section {
                ForEach(visibleRuns) { completion in
                    if let job = viewModel.job(for: completion) {
                        NavigationLink {
                            detail(for: job)
                        } label: {
                            TaskRecentRunRowView(completion: completion)
                        }
                    } else {
                        TaskRecentRunRowView(completion: completion)
                    }
                }

                if recentRuns.count > Self.compactRecentRunCount {
                    Button {
                        isShowingAllRecentRuns.toggle()
                    } label: {
                        Text(isTruncated ? "Show All (\(recentRuns.count))" : "Show Less")
                            .font(AppFont.subheadline())
                    }
                }
            } header: {
                Text("Ran Recently")
                    .font(AppFont.headline())
                    .foregroundStyle(.appPrimary)
                    .textCase(nil)
            }
        }
    }

    private func detail(for job: CronJob) -> some View {
        TaskDetailView(
            job: job,
            runningElapsed: viewModel.runningElapsed(for: job),
            tracksLiveRuns: viewModel.tracksLiveRuns,
            server: server,
            client: viewModel.client,
            readList: viewModel.listReader,
            onAPIError: onAPIError,
            onMutation: { mutation in
                viewModel.apply(mutation)
            }
        )
    }

    private func row(for job: CronJob, in group: TaskAgendaGroup) -> some View {
        NavigationLink {
            detail(for: job)
        } label: {
            CronJobRowView(
                job: job,
                group: group,
                runningElapsed: viewModel.runningElapsed(for: job),
                profile: features.isProfileScoped ? job.profileLabel : nil
            )
        }
        .swipeActions(edge: .trailing) {
            pauseResumeButton(for: job)
            runOrStopButton(for: job)
        }
        .contextMenu {
            runOrStopButton(for: job)
            pauseResumeButton(for: job)

            Divider()

            Button(role: .destructive) {
                jobPendingDeletion = job
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(job.jobId == nil || viewModel.isPendingAction(job))
        }
    }

    @ViewBuilder
    private func runOrStopButton(for job: CronJob) -> some View {
        if viewModel.offersStop(for: job) {
            let isStopping = viewModel.isStopping(job)
            Button {
                jobPendingStop = job
            } label: {
                Label(isStopping ? String(localized: "Stopping…") : String(localized: "Stop"), systemImage: "stop.fill")
            }
            .tint(.red)
            .disabled(isStopping)
        } else if features.offersRunNow(for: job) {
            Button {
                if features.runNowResumes(job) {
                    jobPendingRunConfirmation = job
                } else {
                    startRunNow(job)
                }
            } label: {
                Label("Run Now", systemImage: "play.fill")
            }
            .tint(.blue)
            .disabled(job.jobId == nil || viewModel.isPendingAction(job))
        }
    }

    @ViewBuilder
    private func pauseResumeButton(for job: CronJob) -> some View {
        if job.isLive {
            Button {
                Task { await performAction { await viewModel.pause(job) } }
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .tint(.orange)
            .disabled(job.jobId == nil || viewModel.isPendingAction(job))
        } else {
            Button {
                Task { await performAction { await viewModel.resume(job) } }
            } label: {
                Label("Resume", systemImage: "play.circle")
            }
            .tint(.green)
            .disabled(job.jobId == nil || viewModel.isPendingAction(job))
        }
    }

    private func startRunNow(_ job: CronJob) {
        guard let jobID = job.jobId, runNowTasks[jobID] == nil else { return }
        let run = Task {
            await performAction { await viewModel.runNow(job) }
            if !Task.isCancelled { runNowTasks[jobID] = nil }
        }
        if features.runNowWaitsForRun {
            runNowTasks[jobID] = run
        }
    }

    private func startStop(_ job: CronJob) {
        guard let jobID = job.jobId, stopTasks[jobID] == nil else { return }
        stopTasks[jobID] = Task {
            await performAction { await viewModel.stop(job) }
            if !Task.isCancelled { stopTasks[jobID] = nil }
        }
    }

    private var stopConfirmationBinding: Binding<Bool> {
        Binding(
            get: { jobPendingStop != nil },
            set: { if !$0 { jobPendingStop = nil } }
        )
    }

    private var deletionConfirmationBinding: Binding<Bool> {
        Binding(
            get: { jobPendingDeletion != nil },
            set: { if !$0 { jobPendingDeletion = nil } }
        )
    }

    private var runConfirmationBinding: Binding<Bool> {
        Binding(
            get: { jobPendingRunConfirmation != nil },
            set: { if !$0 { jobPendingRunConfirmation = nil } }
        )
    }

    private var saveWarningBinding: Binding<Bool> {
        Binding(
            get: { viewModel.saveWarning != nil && !isPresentingCreateTask },
            set: { if !$0 { viewModel.clearSaveWarning() } }
        )
    }

    private func performAction(_ action: () async -> Void) async {
        await action()

        if let lastError = viewModel.lastError {
            onAPIError(lastError)
        }
    }

    private func loadTasks() async {
        await viewModel.load()

        if let lastError = viewModel.lastError {
            onAPIError(lastError)
        }
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(AppFont.caption2())
            .fontWeight(.semibold)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.12), in: Capsule())
            .lineLimit(1)
    }
}
