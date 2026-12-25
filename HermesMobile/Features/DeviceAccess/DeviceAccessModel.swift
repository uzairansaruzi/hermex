import Foundation
import Observation

@MainActor @Observable final class DeviceAccessModel {
    enum State: Equatable {
        case loading
        case ready
        case blocked(HermesDeviceAccessPlugin.Obstacle)
        case failed(String)
    }

    private(set) var state = State.loading
    private(set) var profiles: [String] = []
    private(set) var profile: String?
    private(set) var calendars: [DeviceCalendarInfo] = []
    private(set) var permissions: [DeviceAccessArea: DevicePermission] = [:]
    private(set) var refusedLogging: Set<DeviceHealthMetric> = []
    private(set) var saving = 0
    private(set) var failure: String?
    private(set) var wanted: DeviceAccessShare?
    var consentAsked: DeviceAccessToggle?

    private let server: URL
    private let client: HermesDeviceAccessClient
    private let access: DeviceAccess
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private var withdrawals: [DeviceAccessArea: Int] = [:]
    @ObservationIgnored private var unsaved: DeviceAccessShare?

    init(server: URL, client: HermesDeviceAccessClient, access: DeviceAccess = .shared) {
        self.server = server
        self.client = client
        self.access = access
        refreshPermissions()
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
            let listed = try await client.http.profileNames()
            await access.settle(server: server)
            guard load == loads else { return }
            profiles = listed.names
            if profile.map(listed.names.contains) != true { show(listed.initial) }
        } catch {
            if load == loads, !Task.isCancelled { state = .failed(error.localizedDescription) }
            return
        }
        await refresh()
        await checkSetup(load)
    }

    func select(_ name: String) async {
        guard name != profile, saving == 0 else { return }
        loads += 1
        let load = loads
        show(name)
        await refresh()
        await checkSetup(load)
    }

    private func show(_ name: String) {
        profile = name
        wanted = nil
        unsaved = nil
        failure = nil
        consentAsked = nil
        state = .loading
    }

    private func refreshPermissions() {
        for area in DeviceAccessArea.allCases where area != .health || permissions[area] == nil { permissions[area] = access.sources[area].permission }
    }

    private func refreshHealth() async {
        let health = access.sources.health, share = share
        let isUndecided = await health.needsPermission(toRead: share.healthMetrics, toLog: share.loggedHealthMetrics)
        var refused: Set<DeviceHealthMetric> = []
        for metric in DeviceHealthMetric.loggable where await health.refusesLogging(metric) { refused.insert(metric) }
        refusedLogging = refused
        if share == self.share { permissions[.health] = isUndecided ? .notAsked : health.permission }
    }

    func refresh() async {
        refreshPermissions()
        await refreshHealth()
        calendars = await access.sources.calendar.calendars().sorted {
            $0.account == $1.account
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : $0.account.localizedStandardCompare($1.account) == .orderedAscending
        }
    }

    func set(_ toggle: DeviceAccessToggle, to isOn: Bool) {
        if isOn, toggle.needsConsent(from: share) {
            consentAsked = toggle
            return
        }
        if isOn, toggle.area == .health || permissions[toggle.area] != .granted {
            Task { await agree(to: toggle) }
            return
        }
        if !isOn { withdrawals[toggle.area, default: 0] += 1 }
        var next = share
        toggle.set(isOn, in: &next)
        save(next)
    }

    func agree(to toggle: DeviceAccessToggle) async {
        let profile = profile, withdrawal = withdrawals[toggle.area]
        var toggle = toggle
        switch toggle {
        case .readHealth(let metrics):
            guard await requestHealth(toRead: metrics) else { return }
        case .logHealth(let metrics):
            guard await requestHealth(toLog: metrics) else { return }
            toggle = .logHealth(metrics.subtracting(refusedLogging))
        default: await requestPermission(for: toggle.area)
        }
        guard permissions[toggle.area] == .granted, profile == self.profile, withdrawal == withdrawals[toggle.area] else { return }
        var next = share
        toggle.set(true, in: &next)
        if toggle.area == .calendar {
            next.calendarIDs.formIntersection(calendars.map(\.id))
            if next.calendarIDs.isEmpty, let first = calendars.first(where: \.isDefault) ?? calendars.first {
                next.calendarIDs = [first.id]
            }
        }
        save(next)
    }

    func requestPermission(for area: DeviceAccessArea) async {
        if area == .health {
            _ = await requestHealth()
            return
        }
        let source = access.sources[area]
        if source.permission != .granted { _ = await source.requestPermission() }
        await refresh()
    }

    private func requestHealth(toRead: Set<DeviceHealthMetric> = [], toLog: Set<DeviceHealthMetric> = []) async -> Bool {
        let isAnswered = await access.sources.health.requestPermission(toRead: share.healthMetrics.union(toRead),
                                                                       toLog: share.loggedHealthMetrics.union(toLog))
        await refresh()
        return isAnswered
    }

    func toggleCalendar(_ id: String) {
        withdrawals[.calendar, default: 0] += 1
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
        for area in DeviceAccessArea.allCases { withdrawals[area, default: 0] += 1 }
        unsaved = nil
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
