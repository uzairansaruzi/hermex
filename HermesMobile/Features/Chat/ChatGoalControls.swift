import SwiftUI

struct GoalControlsMenu: View {
    let currentGoal: SubmittedGoal?
    let onOpenDetails: (() -> Void)?
    let isViewingCachedData: Bool
    let isSetGoalDisabled: Bool
    let isActionDisabled: Bool
    let onSetGoal: () -> Void
    let onSubmitCommand: (String) -> Void
    let automations: [BotSessionControl]
    let allowsAutomationChanges: Bool
    let isAutomationDisabled: Bool
    let onChangeAutomation: (BotSessionControl) -> Void

    var body: some View {
        Menu {
            if let onOpenDetails {
                Button(action: onOpenDetails) {
                    Label("Goal Details", systemImage: "list.bullet.rectangle")
                }
                Divider()
            }

            Button {
                onSetGoal()
            } label: {
                Label("Set Goal", systemImage: "target")
            }
            .disabled(isSetGoalDisabled)

            Divider()

            commandButton(String(localized: "Status"), systemImage: "list.bullet.clipboard", command: "status")
            commandButton(String(localized: "Pause"), systemImage: "pause.circle", command: "pause")
            commandButton(String(localized: "Resume"), systemImage: "play.circle", command: "resume")

            Divider()

            commandButton(String(localized: "Mark Done"), systemImage: "checkmark.circle", command: "done")
            commandButton(String(localized: "Clear"), systemImage: "xmark.circle", command: "clear")

            Button(role: .destructive) {
                onSubmitCommand("stop")
            } label: {
                Label("Stop", systemImage: "stop.circle")
            }
            .disabled(isActionDisabled)

            ForEach(automations) { control in
                automationSection(control)
            }
        } label: {
            Label("Goal", systemImage: goalIconName)
        }
        .disabled(isViewingCachedData)
        .accessibilityLabel("Goal controls")
    }

    private var goalIconName: String {
        switch currentGoal?.status?.lowercased() {
        case "active":
            return "target"
        case "paused":
            return "pause.circle"
        case "done":
            return "checkmark.circle"
        case "cleared":
            return "xmark.circle"
        default:
            return "target"
        }
    }

    @ViewBuilder
    private func automationSection(_ control: BotSessionControl) -> some View {
        let status = switch control.status {
        case "active": String(localized: "Active")
        case "paused": String(localized: "Paused")
        default: control.status
        }
        let title = Text(verbatim: "\(control.kind.title) · \(status)")
        if allowsAutomationChanges, control.action != nil {
            Section {
                Button {
                    onChangeAutomation(control)
                } label: {
                    Label(control.actionTitle, systemImage: control.status == "paused" ? "play.circle" : "pause.circle")
                }
                .disabled(isAutomationDisabled)
            } header: {
                title
            }
        } else {
            Section { title }
        }
    }

    private func commandButton(_ title: String, systemImage: String, command: String) -> some View {
        Button {
            onSubmitCommand(command)
        } label: {
            Label(title, systemImage: systemImage)
        }
        .disabled(isActionDisabled)
    }
}

struct HermesGoalDetailsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let tasks: HermesChatSideTasks

    var body: some View {
        NavigationStack {
            AppList {
                if let details = tasks.goalDetails {
                    Section {
                        summary(details)
                    } header: {
                        Text(verbatim: details.goal.goal ?? "")
                            .font(AppFont.headline())
                            .foregroundStyle(.appPrimary)
                            .textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                    }
                    contract(details)
                    if !details.checks.isEmpty {
                        Section("Checks") {
                            ForEach(details.checks.indices, id: \.self) { index in
                                check(details.checks[index])
                            }
                        }
                    }
                    if !details.subgoals.isEmpty {
                        Section("Subgoals") {
                            ForEach(details.subgoals.indices, id: \.self) { index in
                                Text(verbatim: details.subgoals[index])
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .themedPageBackground()
            .navigationTitle("Goal Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }

    private func summary(_ details: HermesGoalDetails) -> some View {
        let goal = details.goal
        let status = status(details)
        return VStack(alignment: .leading, spacing: 6) {
            Label(status.title, systemImage: status.symbol)
                .font(AppFont.headline())
                .foregroundStyle(.tint)
            if let reason = status.reason {
                Text(verbatim: reason)
            }
            if let used = goal.turnsUsed {
                Group {
                    if let limit = goal.maxTurns, limit > 0 {
                        Text("Turns \(used) of \(limit)")
                    } else {
                        Text("Turns used \(used)")
                    }
                }
                .font(AppFont.subheadline().monospacedDigit())
                .foregroundStyle(.appSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func status(_ details: HermesGoalDetails) -> (title: String, symbol: String, reason: String?) {
        let goal = details.goal
        switch details.wait {
        case .until(let date):
            let time = date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
            return (String(localized: "Waiting until \(time)"), "clock", details.reason)
        case .session: return (String(localized: "Waiting on another session"), "clock", details.reason)
        case .process: return (String(localized: "Waiting on a process"), "clock", details.reason)
        case nil: break
        }
        if goal.status == "paused" {
            if goal.pausedReason == "user-paused" { return (String(localized: "Paused manually"), "pause.circle", nil) }
            let title = goal.lastVerdict == "blocked" ? String(localized: "Blocked") : String(localized: "Paused")
            return (title, "pause.circle", goal.pausedReason ?? goal.lastReason)
        }
        switch goal.lastVerdict ?? goal.status {
        case "done": return (String(localized: "Done"), "checkmark.circle", goal.lastReason)
        case "blocked": return (String(localized: "Blocked"), "exclamationmark.circle", goal.lastReason)
        case "continue": return (String(localized: "In progress"), "arrow.forward.circle", goal.lastReason)
        case "skipped": return (String(localized: "Skipped"), "forward.end.circle", goal.lastReason)
        case "wait": return (String(localized: "Waiting"), "clock", goal.lastReason)
        case "active": return (String(localized: "Active"), "target", goal.lastReason)
        default: return (goal.lastVerdict ?? goal.status ?? String(localized: "Goal"), "target", goal.lastReason)
        }
    }

    @ViewBuilder private func contract(_ details: HermesGoalDetails) -> some View {
        let outcome = [details.outcome, details.verification].compactMap { $0 }
        let bounds = [details.constraints, details.boundaries].compactMap { $0 }
        if !outcome.isEmpty || !bounds.isEmpty || details.stopWhen != nil {
            Section("Done when") {
                if !outcome.isEmpty { criteria(outcome) }
                if !bounds.isEmpty { criteria(bounds) }
                if let stop = details.stopWhen { criteria([String(localized: "Stop when"), stop]) }
            }
        }
    }

    private func criteria(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(lines.indices, id: \.self) { index in
                Text(verbatim: lines[index])
                    .font(index == 0 ? AppFont.body() : AppFont.subheadline())
                    .foregroundStyle(index == 0 ? .appPrimary : .appSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func check(_ check: HermesGoalDetails.Check) -> some View {
        var parts: [String] = []
        if let attempts = check.attempts { parts.append(String(localized: "Attempts \(attempts)")) }
        if let retries = check.retries { parts.append(String(localized: "Retry limit \(retries)")) }
        if let timeout = check.timeout, timeout > 0 {
            let duration = Duration.seconds(timeout).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
            parts.append(String(localized: "Timeout \(duration)"))
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: check.command)
                .font(AppFont.mono(style: .subheadline))
                .textSelection(.enabled)
            if !parts.isEmpty {
                Text(verbatim: parts.joined(separator: " · "))
                    .font(AppFont.footnote())
                    .foregroundStyle(.appSecondary)
            }
            if let code = check.exitCode {
                Text("Exit code: \(code)")
                    .font(AppFont.subheadline(weight: .medium))
                    .foregroundStyle(code == 0 ? Color.green : Color.red)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct GoalSubmissionSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var goalDraft: String
    let isSubmitting: Bool
    let onSubmit: (String) -> Void

    var body: some View {
        NavigationStack {
            TextEditor(text: $goalDraft)
                .font(AppFont.body())
                .padding()
                .scrollContentBackground(.hidden)
                .background(Color(.appGroupedCanvas))
                .themedPageBackground()
                .navigationTitle("Set Goal")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Set") {
                            let submittedGoal = goalDraft
                            dismiss()
                            onSubmit(submittedGoal)
                        }
                        .disabled(goalDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting)
                    }
                }
        }
        .themedPageBackground()
        .presentationDetents([.medium, .large])
        .adaptiveFormPresentation()
    }
}
