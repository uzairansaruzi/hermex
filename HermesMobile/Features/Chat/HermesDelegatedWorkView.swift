import SwiftUI
import UIKit

struct HermesWorkCountButton: View {
    let symbol: String
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text(verbatim: count > 99 ? 99.formatted() + "+" : count.formatted())
                    .font(AppFont.subheadline(weight: .semibold))
                    .monospacedDigit()
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
    }
}

struct HermesBackgroundProcessesView: View {
    let model: HermesBackgroundProcesses
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            AppList {
                if let error = model.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.appSecondary)
                        ProcessRefreshButton(model: model)
                    }
                }
                if model.processes.isEmpty {
                    if model.errorMessage == nil {
                        ContentUnavailableView {
                            Label("No processes", systemImage: "terminal")
                        } actions: {
                            ProcessRefreshButton(model: model)
                        }
                    }
                } else {
                    Section {
                        ForEach(model.processes, id: \.identity) { process in
                            HermesProcessRow(process: process, model: model)
                        }
                    } appFooter: {
                        if model.totalCount > model.processes.count {
                            Text("Showing \(model.processes.count) of \(model.totalCount) processes")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .themedPageBackground()
            .navigationTitle("Processes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
            .task { await model.refresh() }
            .refreshable { await model.refresh() }
            .onChange(of: model.context) { dismiss() }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct ProcessRefreshButton: View {
    let model: HermesBackgroundProcesses

    var body: some View {
        Button { model.requestRefresh() } label: {
            Text("Refresh").frame(minHeight: 44)
        }
        .buttonStyle(.borderless)
        .disabled(model.isRefreshing || model.stoppingID != nil)
    }
}

private struct HermesProcessRow: View {
    let process: HermesBackgroundProcess
    let model: HermesBackgroundProcesses

    @State private var stopAction: HermesBackgroundProcesses.StopAction?
    @AppStorage(CodeDisplaySettings.customSizeKey) private var customCodeSize: Double?

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                output
                ViewThatFits(in: .horizontal) {
                    HStack {
                        ProcessRefreshButton(model: model)
                        Spacer()
                        stopButton
                    }
                    VStack(alignment: .leading) {
                        ProcessRefreshButton(model: model)
                        stopButton
                    }
                }
                .alert("Stop “\(process.command)”?", item: $stopAction) { action in
                    Button("Stop", role: .destructive) { Task { await model.stop(action) } }
                    Button("Cancel", role: .cancel) {}
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: process.command)
                    .font(AppFont.mono(style: .subheadline, weight: .medium))
                    .foregroundStyle(.appPrimary)
                HStack(spacing: 6) {
                    if process.status == .running {
                        Circle().fill(.green).frame(width: 7, height: 7).accessibilityHidden(true)
                    }
                    Text(verbatim: summary)
                        .font(AppFont.footnote())
                        .foregroundStyle(.appSecondary)
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var stopButton: some View {
        if process.status == .running {
            Button(role: .destructive) {
                stopAction = model.prepareStop(process)
            } label: {
                Text(model.stoppingID == process.id ? "Stopping…" : "Stop")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(model.stoppingID != nil)
        }
    }

    private var summary: String {
        let status = switch process.status {
        case .running: String(localized: "Running")
        case .exited: String(localized: "Exited")
        case .stopped: String(localized: "Stopped")
        case .other(let value): value.isEmpty ? String(localized: "Unknown Status") : value
        }
        if let code = process.exitCode { return status + " · " + String(localized: "Exit code: \(code)") }
        if process.status == .running, let uptime = process.uptime {
            return status + " · " + Duration.seconds(uptime).formatted(
                .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2)
            )
        }
        return status
    }

    private var output: some View {
        let text = process.output
        return ScrollView {
            Text(verbatim: text.isEmpty ? String(localized: "No output yet.") : SourceFileRows.lines(in: text).joined(separator: "\n"))
                .font(AppFont.code(style: .footnote, customSize: customCodeSize))
                .foregroundStyle(.appPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 240)
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 10))
    }
}

struct HermesDelegatedWorkInlineView: View, Equatable {
    let work: HermesDelegatedWork
    let onOpen: () -> Void

    private let maximumPreviewCount = 3

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.work === rhs.work }

    var body: some View {
        if work.activeCount > 0 {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Label("Active workers", systemImage: "person.2")
                            .font(AppFont.subheadline(weight: .semibold))
                        Spacer(minLength: 8)
                        Text(work.activeCount, format: .number)
                            .font(AppFont.subheadline().monospacedDigit())
                    }

                    ForEach(work.workers.prefix(maximumPreviewCount)) { worker in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: worker.goal)
                                .font(AppFont.subheadline(weight: .medium))
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    workerStatus(worker)
                                    workerTool(worker)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    workerStatus(worker)
                                    workerTool(worker)
                                }
                            }
                            .font(AppFont.caption())
                            .foregroundStyle(.appSecondary)
                        }
                        .padding(.leading, CGFloat(min(worker.depth, 2)) * 12)
                    }

                    HStack(spacing: 4) {
                        Text("View all")
                        Image(systemName: "chevron.forward")
                    }
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.tint)
                }
                .foregroundStyle(.appPrimary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: 15))
                .chatTimelineAccessorySurface(fallbackMaterial: .thinMaterial, cornerRadius: 15)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Shows worker status, recent output, and interrupt controls."))
        }
    }

    private func workerStatus(_ worker: HermesDelegatedWorker) -> some View {
        Text(verbatim: worker.status)
            .textCase(.uppercase)
    }

    @ViewBuilder private func workerTool(_ worker: HermesDelegatedWorker) -> some View {
        if let tool = worker.lastTool {
            toolRow(Text(verbatim: tool))
        } else if let count = worker.toolCount {
            toolRow(Text("\(count) tools"))
        }
    }

    private func toolRow(_ title: Text) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "hammer")
                .accessibilityHidden(true)
            title
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct HermesWorkerCheckoutsRow: View {
    let count: Int
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                Label("\(count) worker checkouts", systemImage: "person.2")
                    .font(AppFont.subheadline(weight: .semibold))
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appTertiary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.appPrimary)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 15))
            .chatTimelineAccessorySurface(fallbackMaterial: .thinMaterial, cornerRadius: 15)
        }
        .buttonStyle(.plain)
    }
}

@MainActor struct HermesDelegatedWorkView: View {
    let work: HermesDelegatedWork
    let checkouts: HermesWorkerCheckouts
    let progress: ReviewProgressStore
    let checkoutGit: (HermesWorkerCheckout) -> HermesGitClient?
    @State private var path: [HermesWorkerCheckout] = []
    @State private var detent = PresentationDetent.medium
    @Environment(\.dismiss) private var dismiss
    @State private var interruptAction: HermesDelegatedWork.InterruptAction?
    @State private var steerAction: HermesDelegatedWork.SteerAction?
    @State private var steerText = ""

    var body: some View {
        NavigationStack(path: $path) {
            AppList {
                if let error = work.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(AppFont.footnote())
                            .foregroundStyle(.appSecondary)
                    }
                }

                if work.workers.isEmpty, checkouts.checkouts.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("No active workers", systemImage: "person.2")
                        } description: {
                            if work.isRefreshing {
                                Text("Refreshing delegated work…")
                            }
                        }
                    }
                } else if !work.workers.isEmpty {
                    Section {
                        ForEach(work.workers) { worker in
                            workerRow(worker)
                        }
                    } header: {
                        Text("Active workers")
                    } appFooter: {
                        if work.omittedWorkerCount > 0 {
                            Text("Showing the first \(HermesDelegatedWork.maximumWorkers) workers. \(work.omittedWorkerCount) more are active.")
                        }
                    }
                }

                if !checkouts.checkouts.isEmpty {
                    Section {
                        ForEach(checkouts.checkouts) { checkout in
                            NavigationLink(value: checkout) {
                                HermesCheckoutLabel(checkout: checkout)
                            }
                        }
                    } header: {
                        Text("Checkouts")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .themedPageBackground()
            .navigationTitle("Delegated work")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(work.isRefreshing)
                    .accessibilityLabel("Refresh delegated work")
                }
            }
            .refreshable { await refresh() }
            .confirmationDialog(
                interruptTitle,
                isPresented: Binding(isPresenting: $interruptAction),
                titleVisibility: .visible
            ) {
                if let action = interruptAction {
                    Button("Interrupt worker", role: .destructive) {
                        interruptAction = nil
                        Task { await work.interrupt(action) }
                    }
                }
            } message: {
                Text("This stops this delegated worker now. Hermex cannot resume it. The parent and sibling workers keep running.")
            }
            .alert("Steer worker", isPresented: Binding(isPresenting: $steerAction), presenting: steerAction) { action in
                TextField("Message", text: $steerText)
                Button("Send") {
                    let text = steerText
                    Task {
                        if await work.steer(action, text: text) {
                            steerText = ""
                        }
                    }
                }
                .disabled(steerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) { steerText = "" }
            } message: { _ in
                Text("The worker reads this after its current tool. If it is already finishing, it may not see it.")
            }
            .onChange(of: work.attachSerial) {
                steerAction = nil
                interruptAction = nil
            }
            .navigationDestination(for: HermesWorkerCheckout.self) { checkout in
                HermesCheckoutReviewView(checkout: checkout, git: checkoutGit(checkout), progress: progress)
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onChange(of: path) { if path.isEmpty { checkouts.refreshSoon() } else { detent = .large } }
        .onChange(of: checkouts.replacements) { path = [] }
    }

    private func refresh() async {
        async let workers: Void = work.refresh()
        async let folders: Void = checkouts.refresh()
        _ = await (workers, folders)
    }

    private var interruptTitle: String {
        guard let identity = interruptAction?.worker,
              let worker = work.workers.first(where: { $0.identity == identity }) else {
            return String(localized: "Interrupt this worker?")
        }
        return String(localized: "Interrupt “\(worker.goal)”?")
    }

    @ViewBuilder
    private func workerRow(_ worker: HermesDelegatedWorker) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(worker.goal)
                    .font(AppFont.body(weight: .semibold))
                    .foregroundStyle(.appPrimary)
                Spacer(minLength: 8)
                Text(worker.status.localizedUppercase)
                    .font(AppFont.caption2(weight: .bold))
                    .foregroundStyle(.appSecondary)
            }

            HStack(spacing: 6) {
                if let model = worker.model {
                    Label(model, systemImage: "cpu")
                }
                if let tool = worker.lastTool {
                    Label(tool, systemImage: "hammer")
                } else if let count = worker.toolCount {
                    Label("\(count) tools", systemImage: "hammer")
                }
            }
            .font(AppFont.caption())
            .foregroundStyle(.appSecondary)
            .lineLimit(1)

            if work.loadingTail == worker.identity {
                Text("Loading tail…")
                    .font(AppFont.caption())
                    .foregroundStyle(.appSecondary)
            } else if let tail = work.tail, tail.worker == worker.identity {
                tailView(tail)
            }

            if work.steeredWorker == worker.identity {
                Label("Steer sent", systemImage: "arrow.triangle.turn.up.right.circle")
                    .font(AppFont.caption(weight: .semibold))
                    .foregroundStyle(.appSecondary)
            }

            HStack(spacing: 12) {
                Button(work.tail?.worker == worker.identity ? "Hide tail" : "Show tail") {
                    if work.tail?.worker == worker.identity {
                        work.hideTail()
                    } else {
                        Task { await work.loadTail(for: worker) }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(work.loadingTail != nil || work.interruptingWorker != nil)

                Spacer()

                Button("Steer…") {
                    steerAction = work.prepareSteer(worker)
                }
                .buttonStyle(.bordered)
                .disabled(!worker.canInterrupt || work.steeringWorker != nil || work.interruptingWorker != nil
                          || work.interruptedWorker == worker.identity)
                .accessibilityLabel("Steer worker")

                if work.interruptedWorker == worker.identity {
                    Label("Interrupt sent", systemImage: "stop.circle")
                        .font(AppFont.caption(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                } else {
                    Button("Interrupt", role: .destructive) {
                        interruptAction = work.prepareInterrupt(worker)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!worker.canInterrupt || work.interruptingWorker != nil)
                }
            }
        }
        .padding(.leading, CGFloat(min(worker.depth, 4)) * 16)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func tailView(_ tail: HermesDelegatedTail) -> some View {
        if tail.available {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.vertical) {
                    Text(tail.text.isEmpty ? String(localized: "No output yet.") : tail.text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
                if tail.truncated {
                    Label("Showing the latest 16 KB", systemImage: "scissors")
                        .font(AppFont.caption2())
                        .foregroundStyle(.appSecondary)
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        } else {
            Text("Live output is no longer available for this worker.")
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
        }
    }
}

private struct HermesCheckoutLabel: View {
    let checkout: HermesWorkerCheckout
    var head: HermesCheckoutHead?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if checkout.workers.isEmpty {
                title(Text("Other checkout"))
            } else {
                ForEach(checkout.workers, id: \.self) { title(Text(verbatim: $0)) }
            }
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.branch")
                    .foregroundStyle(.appSecondary)
                    .accessibilityHidden(true)
                branch
                    .font(AppFont.mono(style: .subheadline))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(verbatim: checkout.path)
                .font(AppFont.mono(style: .caption))
                .foregroundStyle(.appSecondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .accessibilityElement(children: .combine)
    }

    private func title(_ text: Text) -> some View {
        text
            .font(AppFont.body(weight: .semibold))
            .foregroundStyle(.appPrimary)
            .lineLimit(2)
    }

    private var branch: Text {
        switch head {
        case .branch(let name): Text(verbatim: name)
        case .detached(let sha): Text("Detached HEAD at \(String(sha.prefix(7)))")
        case nil: checkout.branch.map { Text(verbatim: $0) } ?? Text("Detached")
        }
    }
}

@MainActor private struct HermesCheckoutReviewView: View {
    let checkout: HermesWorkerCheckout
    let progress: ReviewProgressStore
    @State private var review: HermesCheckoutReview
    @State private var headerHeight: CGFloat = 0
    @State private var height: CGFloat = 0
    @State private var retryTask: Task<Void, Never>?

    init(checkout: HermesWorkerCheckout, git: HermesGitClient?, progress: ReviewProgressStore) {
        self.checkout = checkout
        self.progress = progress
        _review = State(initialValue: HermesCheckoutReview(git: git, listedBranch: checkout.branch))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                header.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(headerHeight, height / 2))
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .themedPageBackground()
        .navigationTitle("Checkout")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if #available(iOS 26, *) {
                ToolbarItem(placement: .topBarTrailing) { readOnlyTag }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarTrailing) { readOnlyTag }
            }
        }
        .task {
            guard case .loading = review.phase else { return }
            await review.load()
        }
        .task(id: review.revision) { await review.loadPullRequest() }
        .onDisappear { retryTask?.cancel() }
    }

    private var readOnlyTag: some View {
        Text("Read-only")
            .font(AppFont.footnote(weight: .semibold))
            .foregroundStyle(.appSecondary)
            .fixedSize()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HermesCheckoutLabel(checkout: checkout, head: review.head)
            if let pullRequest = review.pullRequest { pullRequestRow(pullRequest) }
            if case .ready(let contents) = review.phase {
                if contents.branch != nil {
                    Picker("Changes", selection: $review.scope) {
                        Text("Uncommitted").tag(GitReviewScope.uncommitted)
                        Text("This Branch").tag(GitReviewScope.branch)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                summary(contents)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pullRequestRow(_ pullRequest: GitPullRequest) -> some View {
        Button { SafariView.present(pullRequest.url) } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.pull").accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pull Request #\(String(pullRequest.number))")
                        .font(AppFont.subheadline(weight: .semibold))
                    if let title = pullRequest.title {
                        Text(verbatim: title)
                            .font(AppFont.footnote())
                            .foregroundStyle(.appSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let state = pullRequest.state {
                    Text(state.title)
                        .font(AppFont.footnote(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                }
                Image(systemName: "arrow.up.right")
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.appPrimary)
            .padding(12)
            .frame(minHeight: 44)
            .background(Color(.appSurface), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func summary(_ contents: HermesCheckoutReview.Contents) -> some View {
        let files = files(contents)
        return HStack {
            Text("\(files.count) files changed")
                .font(AppFont.subheadline(weight: .semibold))
            Spacer()
            DiffCountsLabel(additions: files.reduce(0) { $0 + ($1.additions ?? 0) },
                            deletions: files.reduce(0) { $0 + ($1.deletions ?? 0) })
        }
        .accessibilityElement(children: .combine)
    }

    private func files(_ contents: HermesCheckoutReview.Contents) -> [GitFile] {
        review.scope == .branch ? contents.branch?.files ?? [] : contents.status.trackedFiles
    }

    @ViewBuilder private var content: some View {
        switch review.phase {
        case .loading:
            ProgressView("Loading…")
        case .failed(let message):
            ContentUnavailableView {
                Label("Could Not Load Changes", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Try Again") {
                    retryTask?.cancel()
                    retryTask = Task { await review.load() }
                }
            }
        case .ready(let contents):
            let files = files(contents)
            if files.isEmpty {
                ScrollView {
                    ContentUnavailableView("No Changes", systemImage: "checkmark.circle")
                }
                .refreshable { await review.load() }
            } else {
                GitDiffView(git: contents.reader, files: files, initialFile: files.first, scope: review.scope,
                            base: contents.branch?.base, progress: progress, onReload: review.load)
                    .id("\(review.revision)|\(review.scope)")
            }
        }
    }
}

struct HermesDelegationCompletionCard: View {
    let completion: HermesDelegationCompletion
    @State private var showingResults = false

    var body: some View {
        Button { showingResults = true } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: completion.hasFailures ? "exclamationmark.triangle.fill" : "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(iconColor)
                        .frame(width: 28, height: 28)
                        .background(iconColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(AppFont.subheadline(weight: .semibold))
                            .foregroundStyle(.appPrimary)
                        Text(summary)
                            .font(AppFont.caption())
                            .foregroundStyle(.appSecondary)
                            .monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.forward")
                        .font(AppFont.caption(weight: .semibold))
                        .foregroundStyle(.appTertiary)
                        .padding(.top, 6)
                }

                HStack(spacing: 8) {
                    if let delegationID = completion.delegationID {
                        Text(delegationID)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.appTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Text("View results")
                        .font(AppFont.caption(weight: .semibold))
                        .foregroundStyle(.tint)
                }
                .padding(.top, 9)
                .overlay(alignment: .top) { Divider() }
            }
            .padding(12)
            .contentShape(RoundedRectangle(cornerRadius: 15))
            .background(.appMaterial(.thinMaterial), in: RoundedRectangle(cornerRadius: 15))
            .overlay {
                RoundedRectangle(cornerRadius: 15)
                    .stroke(.quaternary, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(summary)")
        .accessibilityHint("Opens the complete delegated work report.")
        .sheet(isPresented: $showingResults) {
            HermesDelegationResultsSheet(completion: completion)
                .themedPageBackground()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var title: String {
        if completion.taskCount == 1 {
            return completion.hasFailures
                ? String(localized: "1 worker finished")
                : String(localized: "1 worker completed")
        }
        return completion.hasFailures
            ? String(localized: "\(completion.taskCount) workers finished")
            : String(localized: "\(completion.taskCount) workers completed")
    }

    private var summary: String {
        var parts: [String] = []
        if completion.completedCount > 0 {
            parts.append(completion.completedCount == 1
                         ? String(localized: "1 succeeded")
                         : String(localized: "\(completion.completedCount) succeeded"))
        }
        if completion.failedCount > 0 {
            parts.append(completion.failedCount == 1
                         ? String(localized: "1 failed")
                         : String(localized: "\(completion.failedCount) failed"))
        }
        if let duration = completion.durationSeconds {
            parts.append(Duration.seconds(duration).formatted(
                .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2)
            ))
        }
        return parts.joined(separator: " · ")
    }

    private var iconColor: Color { completion.hasFailures ? .orange : .green }
}

struct HermesDelegationResultsSheet: View {
    let completion: HermesDelegationCompletion
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label {
                        Text(summary)
                    } icon: {
                        Image(systemName: completion.hasFailures
                              ? "exclamationmark.triangle.fill"
                              : "checkmark.circle.fill")
                            .foregroundStyle(completion.hasFailures ? .orange : .green)
                    }
                    .font(AppFont.subheadline(weight: .semibold))

                    if let delegationID = completion.delegationID {
                        Text(delegationID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.appSecondary)
                            .textSelection(.enabled)
                    }

                    Divider()

                    if completion.report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView {
                            Label("No report", systemImage: "doc.text")
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        MarkdownRenderer(content: completion.report)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16)
            }
            .themedPageBackground()
            .navigationTitle("Delegated work")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = completion.report
                        AppHaptics.play(.light)
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .accessibilityLabel("Copy")
                    .disabled(completion.report.isEmpty)
                }
            }
        }
        .transcriptLinks()
    }

    private var summary: String {
        var parts: [String] = []
        if completion.completedCount > 0 {
            parts.append(completion.completedCount == 1
                         ? String(localized: "1 succeeded")
                         : String(localized: "\(completion.completedCount) succeeded"))
        }
        if completion.failedCount > 0 {
            parts.append(completion.failedCount == 1
                         ? String(localized: "1 failed")
                         : String(localized: "\(completion.failedCount) failed"))
        }
        if let duration = completion.durationSeconds {
            parts.append(Duration.seconds(duration).formatted(
                .units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2)
            ))
        }
        return parts.joined(separator: " · ")
    }
}
