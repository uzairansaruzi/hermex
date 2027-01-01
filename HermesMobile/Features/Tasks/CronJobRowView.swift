import SwiftUI

struct CronJobRowView: View {
    let job: CronJob
    let group: TaskAgendaGroup
    let runningElapsed: Double?
    var profile: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.calendar) private var calendar

    var body: some View {
        let stacked = dynamicTypeSize >= .xxLarge
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        let timing = timingText
        let summary = summaryText
        HStack(spacing: 12) {
            if group == .needsAttention, let failure = job.failure {
                Image(systemName: failure.symbol)
                    .font(AppFont.body(weight: .medium))
                    .foregroundStyle(failure.color)
            }
            VStack(alignment: .leading, spacing: 4) {
                layout {
                    Text(job.displayName)
                        .font(AppFont.body(weight: .semibold))
                        .foregroundStyle(group == .paused ? .appSecondary : .appPrimary)
                        .lineLimit(stacked ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let timing {
                        Text(timing)
                            .font(AppFont.subheadline(weight: .medium))
                            .monospacedDigit()
                            .layoutPriority(1)
                    }
                }
                layout {
                    Text(summary)
                        .font(AppFont.footnote())
                        .lineLimit(stacked ? nil : group == .needsAttention ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let profile {
                        Text(verbatim: profile)
                            .font(AppFont.footnote())
                            .lineLimit(stacked ? nil : 1)
                    }
                }
                .foregroundStyle(.appSecondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel(timing: timing, summary: summary)))
    }

    private func accessibilityLabel(timing: String?, summary: String) -> String {
        var parts = [job.displayName, statusWord]
        if group == .now, let runningElapsed {
            parts.append(ChatWorkingElapsedFormatter.spokenLabel(seconds: runningElapsed))
        } else if let timing {
            parts.append(timing)
        }
        if group != .now { parts.append(summary) }
        if let profile { parts += [String(localized: "Profile"), profile] }
        return parts.joined(separator: ", ")
    }

    private var timingText: String? {
        switch group {
        case .now:
            runningElapsed.map { ChatWorkingElapsedFormatter.label(seconds: $0) }
        case .needsAttention:
            job.state == "paused" ? String(localized: "Paused") : nil
        case .paused:
            nil
        case .laterToday, .tomorrow, .thisWeek, .later:
            job.nextRunAt.map { nextRunText($0.date) }
        }
    }

    private var summaryText: String {
        switch group {
        case .now:
            return runningStatus
        case .needsAttention:
            guard let failure = job.failure else { return job.scheduleError ?? scheduleSentence }
            return [failure.label, failure.reason?.firstLineSummary()].compactMap { $0 }.joined(separator: " · ")
        case .paused:
            return scheduleSentence
        case .laterToday, .tomorrow, .thisWeek, .later:
            return job.nextRunAt?.date == nil ? scheduleSentence : scheduleRecurrence
        }
    }

    private var runningStatus: String {
        job.isLive ? String(localized: "Running") : String(localized: "Running, schedule paused")
    }

    private var scheduleSentence: String {
        job.scheduleDescription?.sentence ?? job.scheduleText ?? String(localized: "Not available")
    }

    private var scheduleRecurrence: String {
        job.scheduleDescription?.recurrence ?? job.scheduleText ?? String(localized: "Not available")
    }

    private func nextRunText(_ date: Date) -> String {
        if calendar.isDateInToday(date) || calendar.isDateInTomorrow(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month().day().hour().minute())
    }

    private var statusWord: String {
        switch group {
        case .now:
            return runningStatus
        case .needsAttention:
            return String(localized: "Needs Attention")
        case .paused:
            return String(localized: "Paused")
        case .laterToday, .tomorrow, .thisWeek, .later:
            return String(localized: "Active")
        }
    }
}
