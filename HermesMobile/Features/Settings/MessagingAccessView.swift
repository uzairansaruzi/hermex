import SwiftUI

struct MessagingAccessView: View {
    @State private var model: MessagingAccessModel
    @State private var changes: HermesChangeFeed
    @State private var confirmation: MessagingAccessConfirmation?

    init(connection: BotConnection, server: URL) {
        let http = HermesConnections.shared.connection(for: connection, server: server)
        _model = State(initialValue: MessagingAccessModel(client: HermesMessagingAccessClient(http: http)))
        _changes = State(initialValue: HermesChangeFeed(connection: http, events: ["pairing.changed"]))
    }

    var body: some View {
        AppList {
            if model.state != .unsupported {
                if let profile = model.profile {
                    ServerProfileRow(profiles: model.profiles, selection: profile) { name in
                        Task { await model.select(name) }
                    }
                }
                if let notice = model.notice {
                    Section { MessagingAccessNoticeRow(notice: notice) }
                }
            }
            content
        }
        .settingsPage(String(localized: "Messaging Access"))
        .listSectionSpacing(.compact)
        .task { await model.load() }
        .refreshable { await Task { await model.load() }.value }
        .followsHermesChanges(changes) { await model.refresh() }
        .alert(confirmation?.title ?? "", isPresented: Binding(isPresenting: $confirmation), presenting: confirmation) { confirmation in
            Button("Cancel", role: .cancel) {}
            Button(confirmation.action.title, role: confirmation.action.role) {
                Task { await model.perform(confirmation.action, on: confirmation.person) }
            }
        } message: { confirmation in
            Text(verbatim: confirmation.message)
        }
        .onChange(of: model.notice) { _, notice in
            if let notice { AccessibilityNotification.Announcement(notice.text).post() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Load Messaging Access", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
            .listRowBackground(Color.clear)
        case .unsupported:
            ContentUnavailableView("Update Hermes to manage Messaging Access", systemImage: "person.2")
                .listRowBackground(Color.clear)
        case .loaded(let list) where list.isEmpty:
            ContentUnavailableView("No Requests or Approvals", systemImage: "person.2")
                .listRowBackground(Color.clear)
        case .loaded(let list):
            section(String(localized: "messagingAccess.waiting", defaultValue: "Waiting",
                           comment: "Section header: people waiting for approval to message the agent"),
                    list.waiting, .approve)
            section(String(localized: "messagingAccess.approved", defaultValue: "Approved",
                           comment: "Section header: people approved to message the agent"),
                    list.approved, .revoke)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ people: [MessagingAccessPerson], _ action: MessagingAccessModel.Action) -> some View {
        if !people.isEmpty {
            Section(title) {
                ForEach(people) { person in
                    MessagingAccessRow(person: person, action: action, write: model.writes[person.id]) {
                        confirmation = MessagingAccessConfirmation(action: action, person: person)
                    }
                }
            }
        }
    }
}

private struct MessagingAccessRow: View {
    let person: MessagingAccessPerson
    let action: MessagingAccessModel.Action
    let write: MessagingAccessModel.Action?
    let onTap: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: person.displayName)
                    .font(AppFont.subheadline(weight: .semibold))
                    .foregroundStyle(.appPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                Group {
                    switch action {
                    case .approve: TimelineView(.everyMinute) { context in detail(when: age(at: context.date)) }
                    case .revoke: detail(when: approvalDay)
                    }
                }
                .font(AppFont.footnote())
                .foregroundStyle(.appSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button(role: action.role, action: onTap) {
                Text(verbatim: write == action ? action.runningTitle : action.title)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .font(AppFont.footnote(weight: .semibold))
            .fixedSize()
            .disabled(write != nil)
            .accessibilityLabel(action.accessibilityLabel(for: person.displayName, isRunning: write == action))
        }
    }

    private func detail(when: String?) -> Text {
        Text(verbatim: [person.platformName, when].compactMap { $0 }.joined(separator: " · "))
    }

    private func age(at now: Date) -> String? {
        guard let date = person.date else { return nil }
        let minutes = max(0, (now.timeIntervalSince(date) / 60).rounded(.down))
        return Date.now.addingTimeInterval(-minutes * 60).formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }

    private var approvalDay: String? {
        guard let date = person.date else { return nil }
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return date.formatted(Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) ? day : day.year())
    }
}

private struct MessagingAccessNoticeRow: View {
    let notice: MessagingAccessModel.Notice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
                switch notice {
                case .refused: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                case .unconfirmed: Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
                }
            }
            .accessibilityHidden(true)
            Text(verbatim: notice.text)
                .foregroundStyle(.appPrimary)
        }
        .font(AppFont.footnote())
    }
}

private struct MessagingAccessConfirmation {
    let action: MessagingAccessModel.Action
    let person: MessagingAccessPerson

    var title: String {
        switch action {
        case .approve: String(localized: "Approve \(person.displayName)?")
        case .revoke: String(localized: "Revoke access for \(person.displayName)?")
        }
    }

    var message: String {
        let platform = person.platformName
        let consequence = switch action {
        case .approve: String(localized: "They can message your agent on \(platform), and it will act for them.")
        case .revoke: String(localized: "This removes their approval on \(platform). Host settings may still let them in.")
        }
        guard person.name != nil else { return consequence }
        return consequence + "\n\n" + String(localized: "\(platform) ID \(person.id.user)")
    }
}

private extension MessagingAccessModel.Action {
    var role: ButtonRole? { self == .revoke ? .destructive : nil }

    var title: String {
        switch self {
        case .approve: String(localized: "Approve")
        case .revoke: String(localized: "Revoke")
        }
    }

    var runningTitle: String {
        switch self {
        case .approve: String(localized: "Approving…")
        case .revoke: String(localized: "Revoking…")
        }
    }

    func accessibilityLabel(for name: String, isRunning: Bool) -> String {
        switch (self, isRunning) {
        case (.approve, false): String(localized: "Approve \(name)")
        case (.approve, true): String(localized: "Approving \(name)")
        case (.revoke, false): String(localized: "Revoke access for \(name)")
        case (.revoke, true): String(localized: "Revoking access for \(name)")
        }
    }
}
