import SwiftUI
import UIKit

struct HermesDelegatedWorkButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        ChatToolbarActionCluster {
            Button(action: action) {
                HStack(spacing: 4) {
                    Image(systemName: "person.2")
                    Text(min(count, 99), format: .number)
                        .font(AppFont.subheadline(weight: .semibold))
                        .monospacedDigit()
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Delegated work, \(count) active workers")
            .accessibilityHint(Text("Shows worker status, recent output, and interrupt controls."))
        }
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

@MainActor struct HermesDelegatedWorkView: View {
    let work: HermesDelegatedWork
    @Environment(\.dismiss) private var dismiss
    @State private var interruptAction: HermesDelegatedWork.InterruptAction?
    @State private var steerAction: HermesDelegatedWork.SteerAction?
    @State private var steerText = ""

    var body: some View {
        NavigationStack {
            AppList {
                if let error = work.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(AppFont.footnote())
                            .foregroundStyle(.appSecondary)
                    }
                }

                if work.workers.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("No active workers", systemImage: "person.2")
                        } description: {
                            if work.isRefreshing {
                                Text("Refreshing delegated work…")
                            }
                        }
                    }
                } else {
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
                        Task { await work.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(work.isRefreshing)
                    .accessibilityLabel("Refresh delegated work")
                }
            }
            .refreshable { await work.refresh() }
            .confirmationDialog(
                interruptTitle,
                isPresented: Binding(
                    get: { interruptAction != nil },
                    set: { if !$0 { interruptAction = nil } }
                ),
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
            .alert("Steer worker", isPresented: Binding(
                get: { steerAction != nil }, set: { if !$0 { steerAction = nil } }
            ), presenting: steerAction) { action in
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
        }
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
    @AppStorage(AppHaptics.isEnabledKey) private var isHapticsEnabled = true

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
                        ChatHaptics.copied(isEnabled: isHapticsEnabled)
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
