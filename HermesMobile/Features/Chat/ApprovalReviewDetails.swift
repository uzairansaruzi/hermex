import SwiftUI

extension ApprovalReview {
    static let changeTitle = String(localized: "Edit file")

    var title: String? {
        if change != nil { return Self.changeTitle }
        if let effect { return effect.title }
        return machine == nil ? nil : String(localized: "Run command")
    }

    var systemImage: String? {
        if change != nil { return "square.and.pencil" }
        if let effect { return effect.systemImage }
        return machine == nil ? nil : "terminal"
    }

    func changeNote(in command: String?) -> String? {
        guard case .patch? = change?.content, let command else { return nil }
        return command.split(separator: "\n").prefix(2)
            .prefix { line in !["@@", "***", "+", "-", " ", "⚠"].contains { line.hasPrefix($0) } }
            .joined(separator: "\n").nonEmpty
    }

    var replacesCommand: Bool { change != nil || effect?.hasDetails == true }
}

extension ApprovalReview.FileChange {
    var warning: String? {
        if isPartial { return String(localized: "Partial diff") }
        return isExcerpt ? String(localized: "Excerpt only") : nil
    }
}

extension ApprovalReview.Effect {
    var title: String {
        switch action {
        case .send: return String(localized: "Send message")
        case .draft: return String(localized: "Save draft")
        case .delete: return String(localized: "Delete item")
        }
    }

    var systemImage: String {
        switch action {
        case .send: return "paperplane"
        case .draft: return "envelope"
        case .delete: return "trash"
        }
    }

    var recipientSummary: String {
        if hasUnreadRecipients {
            return recipients.isEmpty
                ? String(localized: "Unchecked recipients")
                : String(localized: "\(recipients.count) known + unchecked recipients")
        }
        return recipients.isEmpty ? String(localized: "Not read by Hermes") : String(localized: "\(recipients.count) recipients")
    }

    var undoSummary: String {
        switch isReversible {
        case true?: return String(localized: "Can be undone")
        case false?: return String(localized: "Cannot be undone")
        case nil: return String(localized: "Undo status unknown")
        }
    }
}

extension ApprovalReview.Machine {
    var summary: String {
        [place.title, isolation?.network.summary].compactMap { $0 }.joined(separator: " · ")
    }
}

extension ApprovalReview.Machine.Place {
    var title: String {
        switch self {
        case .hermesHost: return String(localized: "Runs on Hermes host, no sandbox")
        case .personalDevice: return String(localized: "Runs on your computer")
        case .ssh: return String(localized: "Runs on remote machine over SSH")
        case .backend(let name): return String(localized: "Runs on \(name)")
        }
    }
}

extension ApprovalReview.Machine.Network {
    var summary: String {
        switch self {
        case .on: return String(localized: "network on")
        case .off: return String(localized: "network off")
        case .unrestricted: return String(localized: "network unrestricted")
        case .unknown: return String(localized: "network unknown")
        }
    }

    var value: String {
        switch self {
        case .on: return String(localized: "On")
        case .off: return String(localized: "Off")
        case .unrestricted: return String(localized: "Unrestricted")
        case .unknown: return String(localized: "Not reported")
        }
    }
}

struct ApprovalReviewDetails: View {
    private enum Row: Hashable { case change, effect, machine }

    let review: ApprovalReview
    let command: String?
    @State private var expanded: Set<Row> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let change = review.change { changeRow(change) }
            if let effect = review.effect { effectFacts(effect) }
            if let machine = review.machine { machineFacts(machine) }
        }
        .onChange(of: review) { expanded = [] }
    }

    private func changeRow(_ change: ApprovalReview.FileChange) -> some View {
        ApprovalReviewRow(
            systemImage: "doc.text", title: change.name, subtitle: change.location,
            warning: change.warning, isExpanded: isExpanded(.change)
        ) {
            VStack(alignment: .leading, spacing: 0) {
                if let note = review.changeNote(in: command) {
                    ApprovalFact(label: "Command", values: [note]).padding(12)
                }
                ApprovalDiffView(content: change.content)
            }
        }
    }

    @ViewBuilder private func effectFacts(_ effect: ApprovalReview.Effect) -> some View {
        ApprovalFact(label: "Account", values: [effect.account ?? String(localized: "Unknown")])
        Text(effect.undoSummary)
            .font(AppFont.subheadline(weight: .semibold))
            .foregroundStyle(effect.isReversible == true ? AnyShapeStyle(.appSecondary) : AnyShapeStyle(.orange))
            .fixedSize(horizontal: false, vertical: true)
        if effect.hasDetails {
            ApprovalReviewRow(
                systemImage: "person.2", title: effect.recipientSummary,
                subtitle: (effect.recipients.isEmpty ? effect.unreadable : effect.recipients).joined(separator: ", "),
                warning: effect.unreadable.isEmpty || effect.recipients.isEmpty ? nil : String(localized: "Not read by Hermes"),
                isExpanded: isExpanded(.effect)
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    if !effect.recipients.isEmpty { ApprovalFact(label: "Recipients", values: effect.recipients) }
                    if !effect.unreadable.isEmpty { ApprovalFact(label: "Not read by Hermes", values: effect.unreadable) }
                    if let command = command?.nonEmpty { ApprovalFact(label: "Command", values: [command]) }
                }
                .padding(12)
            }
        }
    }

    @ViewBuilder private func machineFacts(_ machine: ApprovalReview.Machine) -> some View {
        if machine.isUnavailable {
            Label("Machine not reachable", systemImage: "exclamationmark.triangle.fill")
                .font(AppFont.subheadline(weight: .semibold))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let isolation = machine.isolation {
            ApprovalReviewRow(
                systemImage: "desktopcomputer", title: machine.summary,
                warning: isolation.reachesHostFiles ? hostAccess : nil, isExpanded: isExpanded(.machine)
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    ApprovalFact(label: "File access", values: fileAccess(isolation))
                    ApprovalFact(label: "Network", values: [isolation.network.value])
                }
                .padding(12)
            }
        } else {
            Label(machine.summary, systemImage: "desktopcomputer")
                .font(AppFont.subheadline(weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var hostAccess: String { String(localized: "Can also access host files") }

    private func fileAccess(_ isolation: ApprovalReview.Machine.Isolation) -> [String] {
        let values: [String]
        switch isolation.files {
        case .unlimited: values = [String(localized: "All files, no sandbox")]
        case .unknown: values = [String(localized: "Not reported")]
        case .listed(let paths): values = paths.isEmpty ? [String(localized: "No files mounted")] : paths
        }
        return isolation.reachesHostFiles ? values + [hostAccess] : values
    }

    private func isExpanded(_ row: Row) -> Binding<Bool> {
        Binding(get: { expanded.contains(row) },
                set: { isExpanded in if isExpanded { expanded.insert(row) } else { expanded.remove(row) } })
    }
}

private struct ApprovalFact: View {
    let label: LocalizedStringKey
    let values: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(AppFont.caption())
                .foregroundStyle(.appSecondary)
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text(verbatim: value)
                    .font(AppFont.subheadline())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct ApprovalReviewRow<Details: View>: View {
    let systemImage: String
    let title: String
    var subtitle: String? = nil
    var warning: String? = nil
    @Binding var isExpanded: Bool
    @ViewBuilder let details: Details

    var body: some View {
        VStack(spacing: 0) {
            Button { isExpanded.toggle() } label: { label }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: [title, subtitle, warning].compactMap { $0 }.joined(separator: ", ")))
                .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
                .accessibilityAddTraits(.isButton)
            if isExpanded {
                Divider()
                details
            }
        }
        .background(.primary.opacity(0.05), in: shape)
        .clipShape(shape)
        .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 1))
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.appSecondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(AppFont.subheadline(weight: .semibold))
                    .foregroundStyle(.appPrimary)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(AppFont.caption())
                        .foregroundStyle(.appSecondary)
                }
                if let warning {
                    Text(verbatim: warning)
                        .font(AppFont.caption(weight: .semibold))
                        .foregroundStyle(.orange)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: isExpanded ? "chevron.down" : "chevron.forward")
                .font(AppFont.caption(weight: .semibold))
                .foregroundStyle(.appSecondary)
        }
        .padding(12)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

private struct ApprovalDiffView: View {
    let content: ApprovalReview.FileChange.Content
    @State private var loaded: (content: ApprovalReview.FileChange.Content, diff: ApprovalDiff)?

    private static let theme = ReviewDiffTheme()

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if let loaded, loaded.content == content {
                if loaded.diff.lines.isEmpty {
                    Text("No Changes")
                        .font(AppFont.subheadline())
                        .foregroundStyle(.appSecondary)
                        .padding(12)
                }
                ForEach(loaded.diff.lines, content: row)
            } else {
                Text("Loading…")
                    .font(AppFont.subheadline())
                    .foregroundStyle(.appSecondary)
                    .padding(12)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .task(id: content) {
            let content = content
            let diff = await Task.detached(priority: .userInitiated) { ApprovalDiff(content) }.value
            if !Task.isCancelled { loaded = (content, diff) }
        }
    }

    @ViewBuilder private func row(_ line: ApprovalDiffLine) -> some View {
        switch line.kind {
        case .gap:
            Label("The host did not send the middle of this diff.", systemImage: "exclamationmark.triangle.fill")
                .font(AppFont.footnote(weight: .semibold))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.12), in: Rectangle())
        case .heading:
            Text(verbatim: line.text)
                .font(AppFont.mono(style: .caption))
                .foregroundStyle(.appSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: Self.theme.hunkBackground), in: Rectangle())
        case .added, .removed, .context:
            codeRow(line)
        }
    }

    private func codeRow(_ line: ApprovalDiffLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "\(line.number.map(String.init) ?? "") \(marker(line.kind))")
                .foregroundStyle(.appSecondary)
                .frame(minWidth: 36, alignment: .trailing)
            Text(verbatim: line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                .foregroundStyle(.appPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(AppFont.mono(style: .caption))
        .padding(.horizontal, 8)
        .padding(.vertical, 1.5)
        .background(background(line.kind), in: Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken(line)))
    }

    private func marker(_ kind: ApprovalDiffLine.Kind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "−"
        case .context, .heading, .gap: return " "
        }
    }

    private func background(_ kind: ApprovalDiffLine.Kind) -> Color {
        switch kind {
        case .added: return Color(uiColor: Self.theme.addBackground)
        case .removed: return Color(uiColor: Self.theme.deleteBackground)
        case .context, .heading, .gap: return .clear
        }
    }

    private func spoken(_ line: ApprovalDiffLine) -> String {
        let text = line.text.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "blank") : line.text
        switch line.kind {
        case .added: return String(localized: "added") + ", " + text
        case .removed: return String(localized: "removed") + ", " + text
        case .context, .heading, .gap: return text
        }
    }
}
