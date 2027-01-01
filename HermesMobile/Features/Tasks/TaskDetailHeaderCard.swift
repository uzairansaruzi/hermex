import SwiftUI

struct TaskDetailHeaderCard: View {
    let job: CronJob
    let runningElapsed: Double?
    let isBusy: Bool
    let canSeeFullOutput: Bool
    var showsRunNow = true
    var runNowState: TaskDetailViewModel.RunNowState = .idle
    var showsStop = false
    var isStopping = false
    let runNow: () -> Void
    var stop: () -> Void = {}
    let togglePauseResume: () -> Void
    let seeFullOutput: () -> Void
    var failedDeliveryService: String?
    var canOpenFix = false
    var fixInChat: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                titleRow
                nextRunBlock

                if let failure = job.failure {
                    TaskLastRunSteps(
                        failure: failure,
                        ranAt: job.lastRunAt?.date,
                        deliveryService: failedDeliveryService,
                        seeFullOutput: canSeeFullOutput ? seeFullOutput : nil,
                        canOpenFix: canOpenFix,
                        fixInChat: fixInChat
                    )
                } else if runningElapsed == nil, let stop = job.lastRunStop {
                    stoppedLine(stop)
                }

                if let scheduleError = job.scheduleError {
                    scheduleErrorBlock(scheduleError)
                }
            }
        } footer: {
            actionFooter
        }
    }

    private var titleRow: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(job.displayName)
                    .font(AppFont.title3().bold())
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)

                Text(scheduleSentence)
                    .font(AppFont.subheadline())
                    .foregroundStyle(.appSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            StatusBadge(text: statusText, color: statusColor)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var nextRunBlock: some View {
        if let running = runningElapsed {
            VStack(alignment: .leading, spacing: 1) {
                Text(ChatWorkingElapsedFormatter.label(seconds: running))
                    .font(AppFont.title2(weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.tint)
                    .accessibilityLabel(ChatWorkingElapsedFormatter.spokenLabel(seconds: running))
                Text("Running now")
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
            }
            .accessibilityElement(children: .combine)
        } else if let next = job.nextRunAt?.date {
            VStack(alignment: .leading, spacing: 1) {
                Text(CronScheduleHumanizer.countdown(to: next))
                    .font(AppFont.title2(weight: .semibold))
                Text("Next run · \(next.formatted(date: .abbreviated, time: .shortened))")
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
            }
            .accessibilityElement(children: .combine)
        } else if let last = job.lastRunAt?.date {
            VStack(alignment: .leading, spacing: 1) {
                Text("Not scheduled")
                    .font(AppFont.title3(weight: .semibold))
                    .foregroundStyle(.appSecondary)
                Text("Last run · \(last.formatted(date: .abbreviated, time: .shortened))")
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func scheduleErrorBlock(_ message: String) -> some View {
        Label {
            Text(message)
                .font(AppFont.footnote())
                .foregroundStyle(.appPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func stoppedLine(_ stop: CronRunStop) -> some View {
        Label {
            Group {
                if let reason = stop.reason {
                    Text("Last run stopped: \(reason)")
                } else {
                    Text("Last run stopped")
                }
            }
            .font(AppFont.footnote())
            .foregroundStyle(.appSecondary)
            .lineLimit(3)
        } icon: {
            Image(systemName: "stop.circle")
                .foregroundStyle(.appSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var primaryButton: some View {
        if showsStop {
            footerButton(
                title: isStopping ? String(localized: "Stopping…") : String(localized: "Stop"),
                systemImage: "stop.fill",
                isWaiting: isStopping,
                action: stop
            )
            .disabled(isStopping)
        } else {
            footerButton(
                title: String(localized: "Run Now"),
                systemImage: "play.fill",
                isWaiting: runNowState == .requested,
                action: runNow
            )
            .disabled(runNowState != .idle)
        }
    }

    @ViewBuilder
    private var actionFooter: some View {
        let runButton = primaryButton
        let pauseButton = footerButton(
            title: job.pauseResumeTitle,
            systemImage: job.pauseResumeSystemImage,
            action: togglePauseResume
        )

        Group {
            if !showsRunNow && !showsStop {
                pauseButton
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 0) {
                    runButton
                    Divider()
                    pauseButton
                }
            } else {
                HStack(spacing: 0) {
                    runButton
                    Divider()
                    pauseButton
                }
            }
        }
        .disabled(isBusy)
    }

    private func footerButton(
        title: String,
        systemImage: String,
        isWaiting: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if isWaiting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                        .font(AppFont.footnote(weight: .semibold))
                        .foregroundStyle(.appSecondary)
                }
                Text(title)
                    .font(AppFont.subheadline(weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var scheduleSentence: String {
        if job.nextRunAt != nil, let recurrence = job.scheduleDescription?.recurrence {
            return recurrence
        }
        return job.scheduleDescription?.sentence ?? job.scheduleText ?? String(localized: "Not available")
    }

    private var statusText: String {
        runningElapsed == nil ? job.status.label : String(localized: "Running")
    }

    private var statusColor: Color {
        guard runningElapsed == nil else { return .accentColor }

        switch job.status {
        case .active:
            return .green
        case .paused, .off:
            return .orange
        case .error:
            return .red
        case .needsAttention:
            return .yellow
        }
    }
}

extension TaskFailure {
    var label: String {
        switch self {
        case .run: String(localized: "Run failed")
        case .delivery: String(localized: "Delivery failed")
        }
    }

    var symbol: String {
        switch self {
        case .run: "exclamationmark.circle.fill"
        case .delivery: "paperplane"
        }
    }

    var color: Color {
        switch self {
        case .run: .red
        case .delivery: .orange
        }
    }
}

private struct TaskLastRunSteps: View {
    let failure: TaskFailure
    let ranAt: Date?
    let deliveryService: String?
    let seeFullOutput: (() -> Void)?
    let canOpenFix: Bool
    let fixInChat: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var symbolWidth: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
                .padding(.horizontal, -16)

            sideBySide {
                Text("Last run")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let ranAt {
                    Text(ranAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                }
            }
            .font(AppFont.footnote())
            .foregroundStyle(.appSecondary)
            .accessibilityElement(children: .combine)

            switch failure {
            case .run(let reason):
                step(String(localized: "Run"), result: String(localized: "Failed"), symbol: "exclamationmark.circle.fill",
                     color: failure.color, reason: reason) {
                    fixButton
                    outputButton
                }
            case .delivery(let reason):
                step(String(localized: "Run"), result: String(localized: "Report finished"), symbol: "checkmark.circle",
                     color: .green, isResultQuiet: true, reason: nil, leadsToNext: true) {
                    outputButton
                }
                step(String(localized: "Delivery"),
                     result: deliveryService.map { String(localized: "\($0) failed") } ?? String(localized: "Failed"),
                     symbol: "exclamationmark.circle.fill", color: failure.color, reason: reason) {
                    fixButton
                }
            }
        }
    }

    private func sideBySide(@ViewBuilder content: () -> some View) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        return layout(content)
    }

    private func step(
        _ name: String,
        result: String,
        symbol: String,
        color: Color,
        isResultQuiet: Bool = false,
        reason: String?,
        leadsToNext: Bool = false,
        @ViewBuilder actions: () -> some View
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(AppFont.subheadline(weight: .medium))
                .foregroundStyle(color)
                .frame(width: symbolWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 2) {
                    sideBySide {
                        Text(name)
                            .font(AppFont.subheadline(weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(result)
                            .font(AppFont.subheadline())
                            .foregroundStyle(isResultQuiet ? AnyShapeStyle(.appSecondary) : AnyShapeStyle(color))
                    }
                    if let reason = reason?.firstLineSummary(limit: 240) {
                        Text(reason)
                            .font(AppFont.footnote())
                            .foregroundStyle(.appPrimary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 5)
                    }
                }
                .accessibilityElement(children: .combine)

                sideBySide(content: actions)
            }
        }
        .background(alignment: .topLeading) {
            if leadsToNext {
                Capsule()
                    .fill(.appSecondary.opacity(0.35))
                    .frame(width: 2)
                    .padding(.leading, symbolWidth / 2 - 1)
                    .padding(.top, symbolWidth + 4)
                    .padding(.bottom, -4)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var fixButton: some View {
        if let fixInChat {
            Button(action: fixInChat) {
                Label("Fix in Chat", systemImage: "bubble.left")
                    .labelStyle(.titleAndIcon)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(AppFont.footnote(weight: .semibold))
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .disabled(!canOpenFix)
        }
    }

    @ViewBuilder
    private var outputButton: some View {
        if let seeFullOutput {
            Button(action: seeFullOutput) {
                Text("See full output")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(AppFont.footnote(weight: .semibold))
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
        }
    }
}
