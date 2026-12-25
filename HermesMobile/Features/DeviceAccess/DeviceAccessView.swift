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
        _model = State(initialValue: DeviceAccessModel(server: server, client: HermesDeviceAccessClient(http: HermesConnections.shared.connection(for: connection, server: server))))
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
            if scenePhase == .active { Task { await model.refresh() } }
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
                ForEach(DeviceAccessArea.offered) { area in
                    NavigationLink {
                        DeviceAreaAccessView(model: model, area: area)
                    } label: {
                        LabeledContent {
                            Text(verbatim: area.summary(of: model.share))
                        } label: {
                            SettingsLabel(title: area.title, systemImage: area.systemImage)
                        }
                    }
                }
            } appFooter: {
                Text("Goes to this Hermes host and the chat’s AI provider.")
            }
            DeviceAccessRetrySection(model: model)
        }
    }
}

private struct DeviceAreaAccessView: View {
    @Bindable var model: DeviceAccessModel
    let area: DeviceAccessArea
    @State private var alarms = DeviceAlarmsModel()

    var body: some View {
        AppList {
            if model.permissions[area] == .refused {
                Section {
                    Text(area.offTitle)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Open Settings", destination: url)
                    }
                }
            } else if model.permissions[area] == .notAsked, model.share.shares(area) {
                Section {
                    Text(area.offTitle)
                    Button("Allow") { Task { await model.requestPermission(for: area) } }
                }
            }
            if area == .health {
                DeviceHealthSections(model: model)
            } else {
                Section {
                    ForEach(area.toggles, id: \.self) { toggle in
                        Toggle(toggle.title, isOn: Binding(get: { toggle.isOn(in: model.share) }, set: { model.set(toggle, to: $0) }))
                    }
                }
                .disabled(model.permissions[area] == .refused && !model.share.shares(area))
            }
            if area == .calendar, model.share.sharesCalendar, model.permissions[area] == .granted {
                Section("Calendars") {
                    ForEach(model.calendars) { calendar in row(calendar) }
                }
            }
            if area == .alarms { DeviceAlarmsSection(model: alarms) }
            DeviceAccessRetrySection(model: model)
        }
        .settingsPage(area.title)
        .task { if area == .alarms { await alarms.follow() } }
        .alarmDeletionAlert(alarms)
        .alert(area.consentTitle(profile: model.profile ?? ""),
               isPresented: Binding(get: { model.consentAsked != nil }, set: { if !$0 { model.consentAsked = nil } }),
               presenting: model.consentAsked) { toggle in
            Button("Cancel", role: .cancel) {}
            Button("Share") { Task { await model.agree(to: toggle) } }
        } message: { _ in
            Text("What it reads goes to this Hermes host and the chat’s AI provider, and stays in the chat.")
        }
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

private extension DeviceAccessArea {
    var title: String {
        switch self {
        case .calendar: String(localized: "Calendar")
        case .reminders: String(localized: "Reminders")
        case .contacts: String(localized: "Contacts")
        case .location: String(localized: "Location")
        case .alarms: String(localized: "Alarms and Timers")
        case .health: String(localized: "Health")
        }
    }

    var systemImage: String {
        switch self {
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.circle"
        case .location: "location"
        case .alarms: "alarm"
        case .health: "heart"
        }
    }

    var offTitle: LocalizedStringKey {
        switch self {
        case .calendar: "Calendar is off for Hermex"
        case .reminders: "Reminders are off for Hermex"
        case .contacts: "Contacts are off for Hermex"
        case .location: "Location is off for Hermex"
        case .alarms: "Alarms are off for Hermex"
        case .health: "Some categories are off for Hermex in Health"
        }
    }

    func consentTitle(profile: String) -> LocalizedStringKey {
        switch self {
        case .calendar: "Share your calendar with \(profile)?"
        case .reminders: "Share your reminders with \(profile)?"
        case .contacts: "Share your contacts with \(profile)?"
        case .location: "Share your location with \(profile)?"
        case .alarms: "Alarms and Timers"
        case .health: "Share your health data with \(profile)?"
        }
    }

    func summary(of share: DeviceAccessShare) -> String {
        guard share.shares(self) else { return String(localized: "Off") }
        switch self {
        case .calendar: return String(localized: "\(share.calendarIDs.count) calendars")
        case .reminders:
            guard share.editsReminders else { return String(localized: "Read only") }
            return share.readsReminders ? String(localized: "Read and edit") : String(localized: "Edit only")
        case .contacts:
            return DeviceContactField.allCases.filter(share.contactFields.contains).map(\.shortTitle).formatted(.list(type: .and, width: .narrow))
        case .health: return String(localized: "\(share.healthMetrics.union(share.loggedHealthMetrics).count) categories")
        case .location, .alarms: return String(localized: "On")
        }
    }
}

private extension DeviceContactField {
    var shortTitle: String {
        switch self {
        case .phone: String(localized: "Phone")
        case .email: String(localized: "Email")
        case .birthday: String(localized: "Birthday")
        case .address: String(localized: "Address")
        }
    }
}

private extension DeviceAccessToggle {
    var title: LocalizedStringKey {
        switch self {
        case .readCalendars: "Read Calendars"
        case .addEvents: "Add Events"
        case .readReminders: "Read Reminders"
        case .editReminders: "Create, Edit and Complete"
        case .contact(.phone): "Phone Numbers"
        case .contact(.email): "Email Addresses"
        case .contact(.birthday): "Birthdays"
        case .contact(.address): "Postal Addresses"
        case .location: "Current Location"
        case .alarms: "Set Alarms and Timers"
        case .readHealth, .logHealth: "Health"
        }
    }
}
