import Foundation

@MainActor final class DeviceAccessResponder {
    static let toolPrefix = "mobile_"

    private static let idleInterval: Duration = .seconds(5)
    private static let toolIntervals: [Duration] = [.milliseconds(300), .seconds(1), .seconds(2)]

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
            let share = access.share(server: server, profile: profile)
            guard share.sharesAnything else { return }
            for request in try await claim() where access.share(server: server, profile: profile) == share {
                await respond(to: request, sharing: share)
            }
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

    private func respond(to request: DeviceAccessRequest, sharing share: DeviceAccessShare) async {
        let answer = await answer(request, sharing: share)
        guard let credential = access.credential(server: server) else { return }
        for attempt in 0..<3 {
            do {
                return try await client.answer(request, with: answer, as: credential, profile: profile) { [access, server, profile] in
                    guard access.share(server: server, profile: profile) == share else { throw BotFailure.stale }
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
        "contacts.search": "contacts.read", "location.current": "location.read"
    ]

    private func answer(_ request: DeviceAccessRequest, sharing share: DeviceAccessShare) async -> DeviceAccessAnswer {
        guard let grant = Self.grants[request.operation], let area = grant.split(separator: ".").first.map(String.init).flatMap(DeviceAccessArea.init)
        else { return .unavailable("Hermex cannot do this yet.") }
        guard share.grants.contains(grant) else { return Self.notShared }
        guard access.sources[area].permission == .granted else { return Self.turnedOff }
        let calendar = DeviceCalendarAnswers(calendar: access.sources.calendar, share: share)
        let reminders = DeviceReminderAnswers(reminders: access.sources.reminders)
        switch request.operation {
        case "calendar.events": return await calendar.events(request.arguments)
        case "calendar.create": return await writeOnce(request, sharing: share, await calendar.create(request.arguments))
        case "reminders.list": return await reminders.list(request.arguments)
        case "reminders.create": return await writeOnce(request, sharing: share, await reminders.create(request.arguments))
        case "reminders.update": return await writeOnce(request, sharing: share, await reminders.update(request.arguments))
        case "reminders.complete": return await writeOnce(request, sharing: share, await reminders.complete(request.arguments))
        case "contacts.search": return await DeviceContactAnswers(contacts: access.sources.contacts, share: share).search(request.arguments)
        default: return await DeviceLocationAnswers(location: access.sources.location).current()
        }
    }

    private func writeOnce(_ request: DeviceAccessRequest, sharing share: DeviceAccessShare, _ write: PreparedWrite) async -> DeviceAccessAnswer {
        switch access.write(request.id, server: server) {
        case .answered(let answer): return answer
        case .unfinished: return .failed("Hermex may have already done this. Check before trying again.")
        case .new: break
        }
        guard access.share(server: server, profile: profile) == share else { return Self.notShared }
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
        let client = HermesDeviceAccessClient(saved: connection, server: server)
        for profile in profiles {
            await DeviceAccessResponder(server: server, profile: profile, client: client, access: self).answerPending()
        }
    }
}
