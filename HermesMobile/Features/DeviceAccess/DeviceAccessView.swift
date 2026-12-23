import SwiftUI

struct DeviceAccessView: View {
    @State private var model: DeviceAccessModel
    @State private var isConfirmingStop = false
    @Environment(\.scenePhase) private var scenePhase
    private let connection: BotConnection
    private let server: URL

    init(connection: BotConnection, server: URL) {
        self.connection = connection
        self.server = server
        _model = State(initialValue: DeviceAccessModel(server: server, client: HermesDeviceAccessClient(saved: connection, server: server)))
    }

    var body: some View {
        AppList {
            if let profile = model.profile {
                ServerProfileRow(profiles: model.profiles, selection: profile) { name in
                    Task { await model.select(name) }
                }
                .disabled(model.saving > 0)
            }
            content
            if model.sharesAnything {
                Section {
                    Button("Stop Sharing Everything", role: .destructive) { isConfirmingStop = true }
                        .confirmationDialog("Stop sharing with every Profile on this server?", isPresented: $isConfirmingStop,
                                            titleVisibility: .visible) {
                            Button("Stop Sharing Everything", role: .destructive) { model.stopSharingEverything() }
                        }
                }
            }
        }
        .settingsPage(String(localized: "Device Access"))
        .task { await model.load() }
        .refreshable { await model.load() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await model.refreshCalendars() } }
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
                Label("Couldn't Load Device Access", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: message)
            } actions: {
                Button("Try Again") { Task { await model.load() } }
            }
            .listRowBackground(Color.clear)
        case .blocked(let obstacle):
            ContentUnavailableView {
                Label(obstacle.title, systemImage: "iphone.slash")
            } actions: {
                if obstacle == .pluginOff {
                    NavigationLink("Plugins") { PluginsView(connection: connection, server: server) }
                } else {
                    Button("Refresh") { Task { await model.load() } }
                }
            }
            .listRowBackground(Color.clear)
        case .ready:
            Section {
                NavigationLink {
                    DeviceCalendarAccessView(model: model)
                } label: {
                    LabeledContent {
                        Text(calendarSummary)
                    } label: {
                        SettingsLabel(title: String(localized: "Calendar"), systemImage: "calendar")
                    }
                }
            } appFooter: {
                Text("Goes to this Hermes host and the chat’s AI provider.")
            }
            DeviceAccessRetrySection(model: model)
        }
    }

    private var calendarSummary: String {
        let share = model.share
        guard share.sharesCalendar else { return String(localized: "Off") }
        return String(localized: "\(share.calendarIDs.count) calendars")
    }
}

private struct DeviceCalendarAccessView: View {
    @Bindable var model: DeviceAccessModel

    var body: some View {
        AppList {
            if model.permission == .refused {
                Section {
                    Text("Calendar is off for Hermex")
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Open Settings", destination: url)
                    }
                }
            }
            Section {
                toggle("Read Calendars", .read, isOn: model.share.sharesCalendar && model.share.readsCalendars)
                toggle("Add Events", .add, isOn: model.share.sharesCalendar && model.share.addsEvents)
            }
            .disabled(model.permission == .refused && !model.share.sharesCalendar)
            if model.share.sharesCalendar, model.permission == .granted {
                Section("Calendars") {
                    ForEach(model.calendars) { calendar in row(calendar) }
                }
            }
            DeviceAccessRetrySection(model: model)
        }
        .settingsPage(String(localized: "Calendar"))
        .alert("Share your calendar with \(model.profile ?? "")?",
               isPresented: Binding(get: { model.consentAsked != nil }, set: { if !$0 { model.consentAsked = nil } }),
               presenting: model.consentAsked) { toggle in
            Button("Cancel", role: .cancel) {}
            Button("Share") { Task { await model.agree(to: toggle) } }
        } message: { _ in
            Text("Events it reads go to this Hermes host and the chat’s AI provider, and stay in the chat.")
        }
    }

    private func toggle(_ title: LocalizedStringKey, _ kind: DeviceAccessModel.CalendarToggle, isOn: Bool) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { model.set(kind, to: $0) }))
    }

    private func row(_ calendar: DeviceCalendarInfo) -> some View {
        let isShared = model.share.calendarIDs.contains(calendar.id)
        let names = model.names(calendar)
        return Button {
            model.toggleCalendar(calendar.id)
        } label: {
            HStack(spacing: 12) {
                Circle().fill(calendar.color).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(verbatim: names.title).foregroundStyle(.appPrimary)
                if let account = names.account { Text(verbatim: account).foregroundStyle(.appSecondary) }
                Spacer(minLength: 8)
                if isShared {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isShared ? .isSelected : [])
    }
}

private struct DeviceAccessRetrySection: View {
    let model: DeviceAccessModel

    var body: some View {
        if model.needsRetry {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn't Update Sharing")
                    if let failure = model.failure {
                        Text(verbatim: failure).font(AppFont.footnote()).foregroundStyle(.appSecondary)
                    }
                }
                Button("Try Again") { model.retry() }
            }
        }
    }
}

private extension HermesDeviceAccessPlugin.Obstacle {
    var title: LocalizedStringKey {
        switch self {
        case .hostTooOld: "Update Hermes to use Device Access"
        case .pluginOff: "Turn on the Hermes Mobile plugin to use Device Access"
        case .notMounted: "Restart Hermes to use Device Access"
        case .failedToLoad: "The Hermes Mobile plugin failed to load"
        }
    }
}
