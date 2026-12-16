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

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                titleRow
                nextRunBlock

                if let failure = job.failureSummary {
                    failureBlock(failure)
                } else if runningElapsed == nil, let stop = job.lastRunStop {
                    stoppedLine(stop)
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

    @ViewBuilder
    private func failureBlock(_ failure: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(failure)
                    .font(AppFont.footnote())
                    .foregroundStyle(.appPrimary)
                    .lineLimit(3)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Last run failed. \(failure)"))

            if canSeeFullOutput {
                Button("See full output", action: seeFullOutput)
                    .font(AppFont.footnote(weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.tint)
            }
        }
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
                title: String(localized: "Run now"),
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
