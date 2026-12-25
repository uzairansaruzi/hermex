import Foundation

@MainActor final class DeviceAccessResponder {
    static let toolPrefix = "mobile_"

    private static let idleInterval: Duration = .seconds(5)
    private static let toolIntervals: [Duration] = [.milliseconds(300), .seconds(1), .seconds(2)]
    private static let lease: Duration = .seconds(30)

    private struct Batch {
        let standing: DeviceAccess.Standing
        let claimedAt = ContinuousClock.now
    }

    private let server: URL
    private let profile: String
    private let client: HermesDeviceAccessClient
    private let access: DeviceAccess
    private var run = 0
    private var isFollowingTurn = false
    private var hasReregistered = false
    private var intervals: [Duration] = []
    private var pause: Task<Void, Never>?

    init(server: URL, profile: String, client: HermesDeviceAccessClient, access: DeviceAccess = .shared) {
        self.server = server
        self.profile = profile
        self.client = client
        self.access = access
    }

    deinit { pause?.cancel() }

    func turnDidStart() {
        guard !isFollowingTurn, access.activeProfiles(server: server).contains(profile) else { return }
        isFollowingTurn = true
        hasReregistered = false
        run += 1
        Task { [weak self, run] in
            while let pause = await self?.answerThenPause(run: run) { await pause.value }
        }
    }

    func toolDidStart(_ name: String?) {
        guard isFollowingTurn, name?.hasPrefix(Self.toolPrefix) == true else { return }
        intervals = Self.toolIntervals
        pause?.cancel()
    }

    func turnDidEnd() {
        isFollowingTurn = false
        pause?.cancel()
    }

    func answerPending() async {
        do {
            try await access.syncIfNeeded(server: server, profile: profile, client: client)
            let batch = Batch(standing: access.standing(server: server, profile: profile))
            guard batch.standing.share.sharesAnything else { return }
            for request in try await claim() where mayStart(batch) { await respond(to: request, in: batch) }
        } catch {}
    }

    private func answerThenPause(run: Int) async -> Task<Void, Never>? {
        guard isFollowingTurn, run == self.run else { return nil }
        await answerPending()
        guard isFollowingTurn, run == self.run else { return nil }
        let interval = intervals.isEmpty ? Self.idleInterval : intervals.removeFirst()
        let pause = Task { _ = try? await Task.sleep(for: interval) }
        self.pause = pause
        return pause
    }

    private func claim() async throws -> [DeviceAccessRequest] {
        guard let credential = access.credential(server: server) else { return [] }
        do {
            return try await client.claim(as: credential, profile: profile)
        } catch BotFailure.rejected(403) where !hasReregistered {
            hasReregistered = true
            try await access.syncIfNeeded(server: server, profile: profile, client: client, force: true)
            return try await client.claim(as: credential, profile: profile)
        }
    }

    private func isUnchanged(_ batch: Batch) -> Bool { access.standing(server: server, profile: profile) == batch.standing }

    private func mayStart(_ batch: Batch) -> Bool { isUnchanged(batch) && batch.claimedAt.duration(to: .now) < Self.lease }

    private func respond(to request: DeviceAccessRequest, in batch: Batch) async {
        guard let answer = await answer(request, in: batch), let credential = access.credential(server: server) else { return }
        for attempt in 0..<3 {
            do {
                return try await client.answer(request, with: answer, as: credential, profile: profile) { [self] in
                    guard isUnchanged(batch) else { throw BotFailure.stale }
                }
            } catch BotFailure.stale {
                return
            } catch BotFailure.rejected(let status) where status != 503 {
                return
            } catch {
                try? await Task.sleep(for: .seconds(attempt + 1))
            }
        }
    }

    private static let grants = [
        "calendar.events": "calendar.read", "calendar.create": "calendar.write",
        "reminders.list": "reminders.read", "reminders.create": "reminders.write",
        "reminders.update": "reminders.write", "reminders.complete": "reminders.write",
        "contacts.search": "contacts.read", "location.current": "location.read",
        "alarms.list": "alarms.manage", "alarms.create": "alarms.manage", "alarms.cancel": "alarms.manage", "timers.start": "alarms.manage",
        "health.summary": "health.read", "health.log": "health.write"
    ]

    private func answer(_ request: DeviceAccessRequest, in batch: Batch) async -> DeviceAccessAnswer? {
        let share = batch.standing.share
        guard let grant = Self.grants[request.operation], let area = grant.split(separator: ".").first.map(String.init).flatMap(DeviceAccessArea.init)
        else { return .unavailable("Hermex cannot do this yet.") }
        guard share.grants.contains(grant) else { return Self.notShared }
        if let earlier = earlierAnswer(to: request) { return earlier }
        guard access.sources[area].permission == .granted, let credential = access.credential(server: server) else { return Self.turnedOff }
        let calendar = DeviceCalendarAnswers(calendar: access.sources.calendar, share: share)
        let reminders = DeviceReminderAnswers(reminders: access.sources.reminders)
        let alarms = DeviceAlarmAnswers(alarms: access.sources.alarms, owner: .init(deviceID: credential.deviceID, profile: profile))
        let health = DeviceHealthAnswers(health: access.sources.health, share: share)
        switch request.operation {
        case "calendar.events": return await calendar.events(request.arguments)
        case "calendar.create": return await writeOnce(request, in: batch, await calendar.create(request.arguments))
        case "reminders.list": return await reminders.list(request.arguments)
        case "reminders.create": return await writeOnce(request, in: batch, await reminders.create(request.arguments))
        case "reminders.update": return await writeOnce(request, in: batch, await reminders.update(request.arguments))
        case "reminders.complete": return await writeOnce(request, in: batch, await reminders.complete(request.arguments))
        case "alarms.list": return await alarms.list()
        case "alarms.create": return await writeOnce(request, in: batch, alarms.create(request.arguments))
        case "timers.start": return await writeOnce(request, in: batch, alarms.start(request.arguments))
        case "alarms.cancel": return await writeOnce(request, in: batch, await alarms.cancel(request.arguments))
        case "health.summary": return await health.summary(request.arguments)
        case "health.log": return await writeOnce(request, in: batch, await health.log(request.arguments))
        case "contacts.search": return await DeviceContactAnswers(contacts: access.sources.contacts, share: share).search(request.arguments)
        default: return await DeviceLocationAnswers(location: access.sources.location).current()
        }
    }

    private func earlierAnswer(to request: DeviceAccessRequest) -> DeviceAccessAnswer? {
        switch access.write(request.id, server: server) {
        case .answered(let answer): answer
        case .unfinished: .failed("Hermex may have already done this. Check before trying again.")
        case .new: nil
        }
    }

    private func writeOnce(_ request: DeviceAccessRequest, in batch: Batch, _ write: PreparedWrite) async -> DeviceAccessAnswer? {
        if let earlier = earlierAnswer(to: request) { return earlier }
        guard mayStart(batch) else { return nil }
        switch write {
        case .refused(let answer): return answer
        case .ready(let save):
            do { try access.startWrite(request.id, server: server) } catch {
                return .failed("Hermex could not record this action, so it did nothing.")
            }
            let answer = await save()
            access.finishWrite(request.id, with: answer, server: server)
            return answer
        }
    }

    private static let notShared = DeviceAccessAnswer.unavailable("This is not shared with this agent. The user can share it in Hermex under Settings, Device Access.")
    private static let turnedOff = DeviceAccessAnswer.unavailable("Hermex does not have this permission in iOS Settings.")
}

extension DeviceAccess {
    func answerPending(server: URL) async {
        let profiles = activeProfiles(server: server)
        guard !profiles.isEmpty, let connection = try? BotConnectionStore().load(server: server) else { return }
        let client = HermesDeviceAccessClient(http: HermesConnections.shared.connection(for: connection, server: server))
        for profile in profiles {
            await DeviceAccessResponder(server: server, profile: profile, client: client, access: self).answerPending()
        }
    }
}
