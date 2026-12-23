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
            Section {
                ForEach(area.toggles, id: \.self) { toggle in
                    Toggle(toggle.title, isOn: Binding(get: { toggle.isOn(in: model.share) }, set: { model.set(toggle, to: $0) }))
                }
            }
            .disabled(model.permissions[area] == .refused && !model.share.shares(area))
            if area == .calendar, model.share.sharesCalendar, model.permissions[area] == .granted {
                Section("Calendars") {
                    ForEach(model.calendars) { calendar in row(calendar) }
                }
            }
            if area == .alarms, !model.alarms.isEmpty {
                Section { ForEach(model.alarms) { alarm in row(alarm) } }
            }
            DeviceAccessRetrySection(model: model)
        }
        .settingsPage(area.title)
        .task { if area == .alarms { await model.followAlarms() } }
        .alert("Couldn't Delete", isPresented: Binding(get: { model.deletionFailure != nil }, set: { if !$0 { model.deletionFailure = nil } }),
               presenting: model.deletionFailure) { _ in } message: { Text(verbatim: $0) }
        .alert(area.consentTitle(profile: model.profile ?? ""),
               isPresented: Binding(get: { model.consentAsked != nil }, set: { if !$0 { model.consentAsked = nil } }),
               presenting: model.consentAsked) { toggle in
            Button("Cancel", role: .cancel) {}
            Button("Share") { Task { await model.agree(to: toggle) } }
        } message: { _ in
            Text("What it reads goes to this Hermes host and the chat’s AI provider, and stays in the chat.")
        }
    }

    private func row(_ alarm: DeviceAlarm) -> some View {
        LabeledContent {
            switch alarm.schedule {
            case .once(let date): Text(date, format: .dateTime.weekday().day().month().hour().minute())
            case .clock(_, _, let weekdays):
                VStack(alignment: .trailing, spacing: 2) {
                    if let next = alarm.firesAt() { Text(next, format: .dateTime.hour().minute()) }
                    if !weekdays.isEmpty { Text(verbatim: weekdays.summary).font(AppFont.footnote()) }
                }
            case .timer(_, let end):
                if let end { Text(timerInterval: Date()...max(Date(), end), countsDown: true).monospacedDigit() }
            }
        } label: {
            if let label = alarm.label { Text(verbatim: label) } else { Text(alarm.isTimer ? "Timer" : "Alarm") }
        }
        .swipeActions {
            Button(role: .destructive) { Task { await model.delete(alarm) } } label: { Label("Delete", systemImage: "trash") }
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

private extension [Locale.Weekday] {
    var summary: String {
        if count == 7 { return String(localized: "Daily") }
        let symbols = Calendar.current.shortWeekdaySymbols
        return compactMap(\.dayOfWeek).sorted().map { symbols[$0 - 1] }.formatted(.list(type: .and, width: .narrow))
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
        }
    }

    var systemImage: String {
        switch self {
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.circle"
        case .location: "location"
        case .alarms: "alarm"
        }
    }

    var offTitle: LocalizedStringKey {
        switch self {
        case .calendar: "Calendar is off for Hermex"
        case .reminders: "Reminders are off for Hermex"
        case .contacts: "Contacts are off for Hermex"
        case .location: "Location is off for Hermex"
        case .alarms: "Alarms are off for Hermex"
        }
    }

    func consentTitle(profile: String) -> LocalizedStringKey {
        switch self {
        case .calendar: "Share your calendar with \(profile)?"
        case .reminders: "Share your reminders with \(profile)?"
        case .contacts: "Share your contacts with \(profile)?"
        case .location: "Share your location with \(profile)?"
        case .alarms: "Alarms and Timers"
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
        }
    }
}
