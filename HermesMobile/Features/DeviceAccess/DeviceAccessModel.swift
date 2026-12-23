import Foundation
import Observation

@MainActor @Observable final class DeviceAccessModel {
    enum State: Equatable {
        case loading
        case ready
        case blocked(HermesDeviceAccessPlugin.Obstacle)
        case failed(String)
    }

    enum CalendarToggle { case read, add }

    private(set) var state = State.loading
    private(set) var profiles: [String] = []
    private(set) var profile: String?
    private(set) var calendars: [DeviceCalendarInfo] = []
    private(set) var permission: DeviceCalendarPermission
    private(set) var saving = 0
    private(set) var failure: String?
    private(set) var wanted: DeviceAccessShare?
    var consentAsked: CalendarToggle?

    private let server: URL
    private let client: HermesDeviceAccessClient
    private let access: DeviceAccess
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var unsaved: DeviceAccessShare?

    init(server: URL, client: HermesDeviceAccessClient, access: DeviceAccess = .shared) {
        self.server = server
        self.client = client
        self.access = access
        permission = access.calendar.permission
    }

    var share: DeviceAccessShare {
        guard let profile else { return DeviceAccessShare() }
        return wanted ?? access.share(server: server, profile: profile)
    }

    var sharesAnything: Bool { !access.sharingProfiles(server: server).isEmpty }

    func names(_ calendar: DeviceCalendarInfo) -> (title: String, account: String?) {
        let isAmbiguous = calendars.contains { $0.id != calendar.id && $0.title == calendar.title }
        return (calendar.title, isAmbiguous ? calendar.account : nil)
    }

    var needsRetry: Bool { saving == 0 && (failure != nil || !unsynced.isEmpty) }

    private var unsynced: [String] {
        access.activeProfiles(server: server).filter { access.needsSync(server: server, profile: $0) }
    }

    func load() async {
        loads += 1
        let load = loads
        if profile == nil { state = .loading }
        do {
            let listed = try await client.profiles()
            await access.settle(server: server)
            guard load == loads else { return }
            profiles = listed.names
            if profile.map(listed.names.contains) != true { show(listed.initial) }
        } catch {
            if load == loads, !Task.isCancelled { state = .failed(error.localizedDescription) }
            return
        }
        await refreshCalendars()
        await checkSetup(load)
    }

    func select(_ name: String) async {
        guard name != profile, saving == 0 else { return }
        loads += 1
        show(name)
        await checkSetup(loads)
    }

    private func show(_ name: String) {
        profile = name
        wanted = nil
        unsaved = nil
        failure = nil
        consentAsked = nil
        state = .loading
    }

    func refreshCalendars() async {
        permission = access.calendar.permission
        calendars = await access.calendar.calendars().sorted {
            $0.account == $1.account
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : $0.account.localizedStandardCompare($1.account) == .orderedAscending
        }
    }

    func set(_ toggle: CalendarToggle, to isOn: Bool) {
        if isOn, toggle == .read || !share.sharesCalendar {
            consentAsked = toggle
            return
        }
        var next = share
        switch toggle {
        case .read: next.readsCalendars = isOn
        case .add: next.addsEvents = isOn
        }
        save(next)
    }

    func agree(to toggle: CalendarToggle) async {
        let profile = profile
        if access.calendar.permission != .granted { _ = await access.calendar.requestPermission() }
        await refreshCalendars()
        guard permission == .granted, profile == self.profile else { return }
        var next = share
        switch toggle {
        case .read: next.readsCalendars = true
        case .add: next.addsEvents = true
        }
        next.calendarIDs.formIntersection(calendars.map(\.id))
        if next.calendarIDs.isEmpty, let first = calendars.first(where: \.isDefault) ?? calendars.first {
            next.calendarIDs = [first.id]
        }
        save(next)
    }

    func toggleCalendar(_ id: String) {
        var next = share
        if next.calendarIDs.remove(id) == nil { next.calendarIDs.insert(id) }
        if next.calendarIDs.isEmpty {
            next.readsCalendars = false
            next.addsEvents = false
        }
        save(next)
    }

    func retry() {
        failure = nil
        let unsynced = unsynced
        for name in unsynced where name != profile { send(access.share(server: server, profile: name), to: name) }
        if let profile, unsaved != nil || unsynced.contains(profile) { save(unsaved ?? share) }
    }

    func stopSharingEverything() {
        for name in access.activeProfiles(server: server) {
            if name == profile { save(DeviceAccessShare()) } else { send(DeviceAccessShare(), to: name) }
        }
    }

    private func save(_ next: DeviceAccessShare) {
        guard let profile else { return }
        wanted = next
        unsaved = nil
        send(next, to: profile)
    }

    private func send(_ next: DeviceAccessShare, to name: String) {
        edits += 1
        let edit = edits
        saving += 1
        failure = nil
        Task {
            do {
                try await access.change(to: next, server: server, profile: name, client: client)
            } catch {
                if edit == edits {
                    failure = error.localizedDescription
                    if name == profile { unsaved = wanted }
                }
            }
            saving -= 1
            if edit == edits { wanted = nil }
        }
    }

    private func checkSetup(_ load: Int) async {
        guard let profile else { return }
        do {
            try await client.checkSetup(profile: profile)
            if load == loads { state = .ready }
        } catch let obstacle as HermesDeviceAccessPlugin.Obstacle {
            if load == loads { state = .blocked(obstacle) }
        } catch {
            if load == loads, !Task.isCancelled { state = .failed(error.localizedDescription) }
        }
    }
}
